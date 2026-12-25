import Darwin
import Foundation
import HippoCore

/// One model measured on this Mac ("Auf diesem Mac testen").
public struct ModelLabResult: Codable, Equatable, Identifiable, Sendable {
    public var id: String { modelID }
    public let modelID: String
    public let name: String
    /// Mean reciprocal rank of the source passage within the first 10 hits (0…1).
    public let mrr10: Double
    public let top1: Double
    public let top10: Double
    public let queryP50Ms: Double
    public let chunksPerSecond: Double
    public let loadSeconds: Double
    /// Footprint the model added besides its weights (llama.cpp maps the weights from the file, they are not counted).
    public let memoryMB: Double
    public let corpusSize: Int
    public let questionCount: Int
    public let energyMode: String
    public let date: Date
    /// Rerankers: the text model that found the candidates and its MRR@10 without re-sorting (nil for text models).
    public var baseModelID: String? = nil
    public var baseMRR10: Double? = nil
}

/// Measures the installed text models on a sample of the own library. Quality task "Wiederfinden": a sentence is
/// taken out of a passage and asked as the question; the model has to find that passage (now without the sentence)
/// among the sample. Same sample and questions for every model, so the numbers compare; they are not those of the reference
/// test (that needs an AI model to write questions) and run on this Mac's energy mode.
public enum ModelLab {
    public struct Probe: Sendable, Equatable {
        public let chunkIndex: Int
        public let question: String
    }

    public struct Sample: Sendable {
        public let documents: [(title: String?, body: String)]
        public let probes: [Probe]
    }

    /// Deterministic sample: passages of medium length (in id order, ids are random), probes from those with at least
    /// three sentences.
    public static func sample(from db: HippoDatabase, corpusSize: Int = 1000, questions: Int = 100) throws -> Sample {
        var rows: [(title: String, breadcrumb: String, content: String)] = []
        try db.query("""
            SELECT d.title, ch.breadcrumb, ch.content FROM chunks ch JOIN documents d ON d.id = ch.document_id
            WHERE length(ch.content) BETWEEN 400 AND 2500 ORDER BY ch.id LIMIT ?
        """, [.int(corpusSize)]) { s in
            rows.append((String(cString: sqlite3_column_text(s, 0)), String(cString: sqlite3_column_text(s, 1)),
                         String(cString: sqlite3_column_text(s, 2))))
        }
        var documents: [(title: String?, body: String)] = []
        var probes: [Probe] = []
        for (i, row) in rows.enumerated() {
            var content = row.content
            if probes.count < questions, let sentence = probeSentence(in: content) {
                content = content.replacingOccurrences(of: sentence, with: " ")
                probes.append(Probe(chunkIndex: i, question: sentence))
            }
            documents.append((title: row.title, body: "\(row.breadcrumb)\n\(content)"))
        }
        return Sample(documents: documents, probes: probes)
    }

    /// Longest sentence after the first one, 50–300 characters (the first often repeats the heading).
    static func probeSentence(in text: String) -> String? {
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { sub, _, _, _ in
            if let s = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sentences.append(s) }
        }
        guard sentences.count >= 3 else { return nil }
        return sentences.dropFirst().filter { (50...300).contains($0.count) }.max { $0.count < $1.count }
    }

    /// Runs the task for one engine. `progress` gets a 0…1 fraction for this model.
    public static func measure(
        engine: any EmbeddingBackend, modelID: String, name: String, sample: Sample,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ModelLabResult {
        let memoryBefore = ProcessMemory.footprintBytes()
        let loadStart = Date()
        try await engine.loadTextTowerOnly()
        let loadSeconds = Date().timeIntervalSince(loadStart)

        var corpus: [[Float]] = []
        let embedStart = Date()
        for start in stride(from: 0, to: sample.documents.count, by: 32) {
            try Task.checkCancellation()
            let slice = Array(sample.documents[start..<min(sample.documents.count, start + 32)])
            corpus += try await engine.embedDocuments(slice, dimension: .d768)
            progress?(0.85 * Double(corpus.count) / Double(max(1, sample.documents.count)))
        }
        let chunksPerSecond = Double(corpus.count) / max(0.001, Date().timeIntervalSince(embedStart))
        let memoryMB = Double(max(0, Int64(ProcessMemory.footprintBytes()) - Int64(memoryBefore))) / 1_048_576

        var latencies: [Double] = []
        var reciprocal = 0.0, hits1 = 0, hits10 = 0
        for (n, probe) in sample.probes.enumerated() {
            try Task.checkCancellation()
            let t0 = Date()
            let q = try await engine.embedQuery(probe.question, dimension: .d768)
            latencies.append(Date().timeIntervalSince(t0) * 1000)
            let gold = cosine(q, corpus[probe.chunkIndex])
            let rank = 1 + corpus.indices.reduce(0) { $0 + ($1 != probe.chunkIndex && cosine(q, corpus[$1]) > gold ? 1 : 0) }
            if rank == 1 { hits1 += 1 }
            if rank <= 10 { hits10 += 1; reciprocal += 1 / Double(rank) }
            progress?(0.85 + 0.15 * Double(n + 1) / Double(max(1, sample.probes.count)))
        }
        latencies.sort()
        let count = Double(max(1, sample.probes.count))
        return ModelLabResult(
            modelID: modelID, name: name, mrr10: reciprocal / count, top1: Double(hits1) / count, top10: Double(hits10) / count,
            queryP50Ms: latencies.isEmpty ? 0 : latencies[latencies.count / 2], chunksPerSecond: chunksPerSecond,
            loadSeconds: loadSeconds, memoryMB: memoryMB, corpusSize: corpus.count, questionCount: sample.probes.count,
            energyMode: PowerManager.shared.activeThrottlingMode().rawValue, date: Date())
    }

    /// Rerankers on top of one text model: that model ranks the sample, each reranker re-sorts the first `pool` hits
    /// of every question (as in the search). Rerankers are slow, so only the first `questions` probes are used.
    /// Rank and latency are per question; "chunksPerSecond" holds the scored candidates per second.
    public static func measureRerankers(
        base: any EmbeddingBackend, baseModelID: String, rerankers: [ModelDescriptor], sample: Sample,
        pool: Int = 30, questions: Int = 50,
        progress: (@Sendable (_ model: Int, _ fraction: Double) -> Void)? = nil
    ) async throws -> [ModelLabResult] {
        try await base.loadTextTowerOnly()
        var corpus: [[Float]] = []
        for start in stride(from: 0, to: sample.documents.count, by: 32) {
            try Task.checkCancellation()
            corpus += try await base.embedDocuments(Array(sample.documents[start..<min(sample.documents.count, start + 32)]),
                                                    dimension: .d768)
            progress?(-1, 0.5 * Double(corpus.count) / Double(max(1, sample.documents.count)))
        }
        let probes = Array(sample.probes.prefix(questions))
        var pools: [[Int]] = []
        for (n, probe) in probes.enumerated() {
            let q = try await base.embedQuery(probe.question, dimension: .d768)
            let scores = corpus.map { cosine(q, $0) }
            pools.append(Array(scores.indices.sorted { scores[$0] > scores[$1] }.prefix(pool)))
            progress?(-1, 0.5 + 0.5 * Double(n + 1) / Double(max(1, probes.count)))
        }
        await base.unloadAll()
        func reciprocalRank(_ order: [Int], _ gold: Int) -> Double {
            order.prefix(10).firstIndex(of: gold).map { 1 / Double($0 + 1) } ?? 0
        }
        let count = Double(max(1, probes.count))
        let baseMRR = zip(pools, probes).reduce(0) { $0 + reciprocalRank($1.0, $1.1.chunkIndex) } / count

        var results: [ModelLabResult] = []
        let maxMode = PowerManager.shared.activeThrottlingMode() == .turbo
        for (m, model) in rerankers.enumerated() {
            let memoryBefore = ProcessMemory.footprintBytes()
            let loadStart = Date()
            let reranker = try LlamaReranker(descriptor: model, maxPerformance: maxMode)
            try await reranker.load()
            let loadSeconds = Date().timeIntervalSince(loadStart)
            var latencies: [Double] = []
            var reciprocal = 0.0, hits1 = 0, hits10 = 0
            for (n, (candidates, probe)) in zip(pools, probes).enumerated() {
                try Task.checkCancellation()
                let docs = candidates.map { i in
                    RerankPrompt.passage(title: sample.documents[i].title ?? "", breadcrumb: "", content: sample.documents[i].body)
                }
                let t0 = Date()
                let scores = try await reranker.score(query: probe.question, documents: docs)
                latencies.append(Date().timeIntervalSince(t0) * 1000)
                let order = scores.indices.sorted { scores[$0] > scores[$1] }.map { candidates[$0] }
                let rr = reciprocalRank(order, probe.chunkIndex)
                if rr == 1 { hits1 += 1 }
                if rr > 0 { hits10 += 1 }
                reciprocal += rr
                progress?(m, Double(n + 1) / count)
            }
            let memoryMB = Double(max(0, Int64(ProcessMemory.footprintBytes()) - Int64(memoryBefore))) / 1_048_576
            await reranker.unload()
            latencies.sort()
            let p50 = latencies.isEmpty ? 0 : latencies[latencies.count / 2]
            var result = ModelLabResult(
                modelID: model.id, name: model.name, mrr10: reciprocal / count, top1: Double(hits1) / count,
                top10: Double(hits10) / count, queryP50Ms: p50, chunksPerSecond: p50 > 0 ? Double(pool) / (p50 / 1000) : 0,
                loadSeconds: loadSeconds, memoryMB: memoryMB, corpusSize: corpus.count, questionCount: probes.count,
                energyMode: PowerManager.shared.activeThrottlingMode().rawValue, date: Date())
            result.baseModelID = baseModelID
            result.baseMRR10 = baseMRR
            results.append(result)
        }
        return results
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<n { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return dot / max(1e-9, (na * nb).squareRoot())
    }

    // MARK: Stored results

    public static var resultsURL: URL {
        HippoPaths.appSupport.appendingPathComponent("Lab/model-lab.json")
    }

    public static func loadResults() -> [ModelLabResult] {
        guard let data = try? Data(contentsOf: resultsURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ModelLabResult].self, from: data)) ?? []
    }

    /// Replaces the stored results of the measured models.
    public static func save(_ results: [ModelLabResult]) {
        var all = loadResults().filter { old in !results.contains { $0.modelID == old.modelID } }
        all += results
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: resultsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(all).write(to: resultsURL, options: .atomic)
    }
}

import SQLite3

extension ProcessMemory {
    /// Physical footprint (what Activity Monitor shows as memory), including GPU buffers in unified memory.
    public static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : residentBytes()
    }
}
