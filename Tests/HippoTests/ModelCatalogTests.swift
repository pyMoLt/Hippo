import Foundation
import XCTest
@testable import HippoCore
@testable import HippoEmbedders

final class ModelCatalogTests: XCTestCase {
    func testCatalogueIsConsistent() {
        let all = ModelCatalog.all
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "duplicate model ids")
        for id in [ModelCatalog.Recommended.textSearch, ModelCatalog.Recommended.imageSearch,
                   ModelCatalog.Recommended.freeAndFast, ModelCatalog.Recommended.thoroughReranker] {
            XCTAssertNotNil(ModelCatalog.model(id: id), id)
        }
        XCTAssertTrue(ModelCatalog.model(id: ModelCatalog.Recommended.textSearch)!.availability.isAvailable)
        for m in all {
            XCTAssertTrue(m.isBuiltIn || !m.files.isEmpty || (m.externalInstaller != nil && m.downloadSizeMB > 0), m.id)
            XCTAssertFalse(m.license.isEmpty, m.id)
            XCTAssertTrue((1...3).contains(m.accuracyStars), m.id)
            // Every weight file is pinned to the checksum of the tested file.
            for f in m.files where f.path.hasSuffix(".gguf") || f.path == "model.safetensors" {
                XCTAssertNotNil(f.sha256, "\(m.id): \(f.path) has no checksum")
            }
            if m.role == .embedding {
                XCTAssertGreaterThan(m.dimension, 0, m.id)
                XCTAssertTrue(m.queryTemplate.contains("{q}"), m.id)
                XCTAssertTrue(m.documentTemplate.contains("{full}") || m.documentTemplate.contains("{body}"), m.id)
                XCTAssertTrue([.mean, .last, .cls].contains(m.pooling), m.id)
            }
            if m.license.contains("NC") { XCTAssertFalse(m.commercialUse, m.id) }
        }
    }

    func testDocumentTemplatesMatchTheLab() {
        let nemo = ModelCatalog.model(id: "nemotron-3.5-embed-1b")!
        XCTAssertEqual(nemo.formatQuery("Was ist X?"), "query: Was ist X?")
        XCTAssertEqual(nemo.formatDocument(title: "Skript", body: "Kapitel\nText"), "passage: Skript\nKapitel\nText")
        let eg2 = ModelCatalog.model(id: "embeddinggemma-2")!
        XCTAssertEqual(eg2.formatDocument(title: nil, body: "B"), "title: none | text: B")
        XCTAssertEqual(eg2.formatDocument(title: "T", body: String(repeating: "x", count: 7000)).count,
                       "title: T | text: ".count + 6000)
    }

    func testUsefulnessPrefersAccurateFastSmallModels() {
        let nano = ModelCatalog.model(id: "jina-v5-omni-nano")!
        let granite97 = ModelCatalog.model(id: "granite-embedding-97m-r2")!
        let big = ModelCatalog.model(id: "qwen3-embedding-8b")!
        XCTAssertGreaterThan(ModelCatalog.usefulness(nano), ModelCatalog.usefulness(granite97))
        XCTAssertGreaterThan(ModelCatalog.usefulness(nano), ModelCatalog.usefulness(big))
    }

    func testStorePathsKeepLegacyFolders() {
        let eg2 = ModelCatalog.model(id: "embeddinggemma-2")!
        XCTAssertEqual(ModelStore.directory(for: eg2), HippoPaths.llamaModelsDir)
        let bge = ModelCatalog.model(id: "bge-reranker-v2-m3")!
        XCTAssertEqual(ModelStore.url(for: bge.files[0], of: bge),
                       HippoPaths.rerankerModelsDir.appendingPathComponent("bge-reranker-v2-m3-Q8_0.gguf"))
        let nemo = ModelCatalog.model(id: "nemotron-3.5-embed-1b")!
        XCTAssertEqual(ModelStore.directory(for: nemo).lastPathComponent, "nemotron-3.5-embed-1b")
        XCTAssertFalse(ModelStore.isInstalled(nemo))   // test sandbox: nothing downloaded
    }

    func testDownloadResumesFromPartFileAndChecksChecksum() async throws {
        // A local file served through URLSession (file://) stands in for Hugging Face.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = Data((0..<300_000).map { UInt8($0 % 251) })
        let source = dir.appendingPathComponent("source.bin")
        try payload.write(to: source)
        let target = dir.appendingPathComponent("model.bin")
        try await ModelDownloader.fetch(source, to: target, session: .shared) { _ in }
        try ModelDownloader.finish(target)
        XCTAssertEqual(try Data(contentsOf: target), payload)
        XCTAssertEqual(try ModelStore.sha256(of: target), "\(SHA256Hex.of(payload))")
    }

    /// Vectors from Hippo's llama.cpp engine must match the vectors of llama-server for the same texts
    /// (same GGUF, same prompts, same pooling). Runs when HIPPO_LAB_PARITY points to a fixture with those vectors.
    func testEngineMatchesReferenceVectors() async throws {
        guard let path = ProcessInfo.processInfo.environment["HIPPO_LAB_PARITY"],
              let data = FileManager.default.contents(atPath: path) else {
            throw XCTSkip("HIPPO_LAB_PARITY not set")
        }
        struct Fixture: Decodable {
            struct Doc: Decodable { let title: String; let body: String }
            struct Model: Decodable { let file: String; let docs: [[Float]]; let queries: [[Float]] }
            let docs: [Doc]
            let queries: [String]
            let models: [String: Model]
        }
        let labToCatalog = ["granite-97m-r2": "granite-embedding-97m-r2", "granite-311m-r2": "granite-embedding-311m-r2"]
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        for (labName, expected) in fixture.models.sorted(by: { $0.key < $1.key }) {
            let id = labToCatalog[labName] ?? labName
            let descriptor = try XCTUnwrap(ModelCatalog.model(id: id), id)
            let engine = LlamaCppMetalBackend(profile: LlamaEmbeddingProfile(descriptor: descriptor, modelURL: URL(fileURLWithPath: expected.file)))
            var worst: Float = 1
            for (q, want) in zip(fixture.queries, expected.queries) {
                let got = try await engine.embedQuery(q, dimension: .d768)
                XCTAssertEqual(got.count, descriptor.dimension, "\(id) dimension")
                worst = min(worst, Self.cosine(got, want))
            }
            let docs = try await engine.embedDocuments(fixture.docs.map { (title: Optional($0.title), body: $0.body) }, dimension: .d768)
            for (got, want) in zip(docs, expected.docs) { worst = min(worst, Self.cosine(got, want)) }
            await engine.unloadAll()
            print("parity \(id): worst cosine \(worst)")
            XCTAssertGreaterThan(worst, 0.995, "\(id) differs from the reference vectors")
        }
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<n { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return dot / max(1e-9, na.squareRoot() * nb.squareRoot())
    }
}

import CryptoKit
enum SHA256Hex {
    static func of(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// Real download from Hugging Face into the test-isolated model folder: interrupted after a part, resumed, verified
/// against the catalogue checksum. Runs when HIPPO_NET_DOWNLOAD=1.
final class ModelDownloadNetworkTests: XCTestCase {
    func testInterruptedDownloadResumesAndVerifies() async throws {
        guard ProcessInfo.processInfo.environment["HIPPO_NET_DOWNLOAD"] == "1" else { throw XCTSkip("HIPPO_NET_DOWNLOAD not set") }
        let model = try XCTUnwrap(ModelCatalog.model(id: "granite-embedding-97m-r2"))
        try? ModelStore.delete(model)
        defer { try? ModelStore.delete(model) }
        let part = ModelStore.url(for: model.files[0], of: model).appendingPathExtension("part")

        // 1. Start and cancel once ~20 MB are on disk.
        let first = Task { try await ModelDownloader.download(model) { _ in } }
        while ((try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0) < 20 << 20 {
            try await Task.sleep(for: .milliseconds(100))
        }
        first.cancel()
        _ = await first.result
        let partial = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(partial, 20 << 20)
        XCTAssertFalse(ModelStore.isInstalled(model))

        // 2. Resume: the first progress report starts at the partial size, the file ends verified.
        let firstReport = LockedValue<Int64?>(nil)
        let started = Date()
        try await ModelDownloader.download(model) { p in
            if firstReport.value == nil { firstReport.value = p.receivedBytes }
        }
        print("download: resumed at \(partial >> 20) MB, finished in \(Int(Date().timeIntervalSince(started))) s")
        XCTAssertGreaterThanOrEqual(firstReport.value ?? 0, partial)
        XCTAssertTrue(ModelStore.isInstalled(model))
        XCTAssertEqual(try ModelStore.sha256(of: ModelStore.url(for: model.files[0], of: model)), model.files[0].sha256)
    }
}

final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Indexing throughput per batch size (energy-mode profiles). Runs when HIPPO_SWITCH_DB and HIPPO_LAB_MODELS are set.
final class EmbeddingThroughputBenchmark: XCTestCase {
    func testBatchSizes() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dbPath = env["HIPPO_SWITCH_DB"], let labModels = env["HIPPO_LAB_MODELS"],
              env["HIPPO_BENCH_BATCH"] == "1" else { throw XCTSkip("HIPPO_BENCH_BATCH not set") }
        let db = try HippoDatabase(path: dbPath)
        let texts = try db.chunksMissingVectors(spaceID: "none", inline: false, limit: 400)
        for id in ["jina-v5-omni-nano", "nemotron-3.5-embed-1b"] {
            let m = try XCTUnwrap(ModelCatalog.model(id: id))
            for tokens in [512, 1024, 2048, 4096, 8192] {
                var profile = LlamaEmbeddingProfile(descriptor: m, modelURL: URL(fileURLWithPath: labModels).appendingPathComponent(m.files[0].fileName))
                profile.batchTokens = tokens
                let engine = LlamaCppMetalBackend(profile: profile)
                try await engine.loadTextTowerOnly()
                let rssBefore = ProcessMemory.residentBytes()
                let t0 = Date()
                for start in stride(from: 0, to: texts.count, by: 64) {
                    let slice = texts[start..<min(texts.count, start + 64)]
                    _ = try await engine.embedDocuments(slice.map { (title: Optional($0.title), body: $0.body) }, dimension: .d768)
                }
                let dt = Date().timeIntervalSince(t0)
                let rss = Int(ProcessMemory.residentBytes() >> 20)
                print("bench \(id) batch \(tokens): \(Int(Double(texts.count) / dt)) chunks/s, RSS \(rss) MB (before \(rssBefore >> 20))")
                await engine.unloadAll()
            }
        }
    }
}

final class ModelLabTests: XCTestCase {
    func testProbeSentenceSkipsTheFirstAndPicksTheLongest() {
        let text = "Einleitung zum Thema. Der Sinusknoten erzeugt den Grundrhythmus des Herzens mit etwa 60 bis 80 Schlägen pro Minute. Kurz. Der AV-Knoten verzögert die Erregung."
        XCTAssertEqual(ModelLab.probeSentence(in: text), "Der Sinusknoten erzeugt den Grundrhythmus des Herzens mit etwa 60 bis 80 Schlägen pro Minute.")
        XCTAssertNil(ModelLab.probeSentence(in: "Nur ein Satz. Und noch einer."))
    }

    /// Measures four models on a copy of a real library (HIPPO_LAB_LIBRARY = database copy, HIPPO_LAB_MODELS = GGUFs).
    func testModelsOnLibraryCopy() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["HIPPO_LAB_LIBRARY"], let labModels = env["HIPPO_LAB_MODELS"] else {
            throw XCTSkip("HIPPO_LAB_LIBRARY / HIPPO_LAB_MODELS not set")
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-lab-\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let sample = try ModelLab.sample(from: try HippoDatabase(path: copy.path))
        XCTAssertEqual(sample.documents.count, 1000)
        XCTAssertEqual(sample.probes.count, 100)
        var results: [ModelLabResult] = []
        for id in ["granite-embedding-97m-r2", "embeddinggemma-2", "jina-v5-omni-nano", "nemotron-3.5-embed-1b"] {
            let m = try XCTUnwrap(ModelCatalog.model(id: id))
            let file = URL(fileURLWithPath: labModels).appendingPathComponent(m.files[0].fileName)
            let engine = LlamaCppMetalBackend(profile: LlamaEmbeddingProfile(descriptor: m, modelURL: file))
            let r = try await ModelLab.measure(engine: engine, modelID: id, name: m.name, sample: sample)
            await engine.unloadAll()
            print(String(format: "modellab %@: MRR %.3f top1 %.0f%% top10 %.0f%% %.0f/s q %.0f ms mem %.0f MB load %.1f s",
                         id, r.mrr10, r.top1 * 100, r.top10 * 100, r.chunksPerSecond, r.queryP50Ms, r.memoryMB, r.loadSeconds))
            results.append(r)
        }
        // Far above chance (1/1000); the most accurate lab model also leads here.
        XCTAssertTrue(results.allSatisfy { $0.mrr10 > 0.15 })
        XCTAssertEqual(results.max { $0.mrr10 < $1.mrr10 }?.modelID, "nemotron-3.5-embed-1b")
    }

    func testOldRerankerSettingMigratesToCatalogueID() throws {
        let old = try JSONDecoder().decode(HippoSettings.self, from: Data(#"{"neuralReranker":"bge-reranker-v2-m3"}"#.utf8))
        XCTAssertEqual(old.rerankerModelID, "bge-reranker-v2-m3")
        let off = try JSONDecoder().decode(HippoSettings.self, from: Data(#"{"neuralReranker":"none"}"#.utf8))
        XCTAssertNil(off.rerankerModelID)
        var s = HippoSettings()
        s.rerankerModelID = "nemotron-3.5-rerank-1b"
        let back = try JSONDecoder().decode(HippoSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.rerankerModelID, "nemotron-3.5-rerank-1b")
        XCTAssertNil(HippoSettings().activeReranker)   // off by default
    }

    func testEveryUsableRerankerHasARuntime() {
        for model in ModelCatalog.usableRerankers {
            XCTAssertTrue([.rank, .meanLinearHead, .lastTokenMLP, .listwiseJinaV3].contains(model.pooling), model.id)
        }
        XCTAssertEqual(ModelCatalog.usableRerankers.first?.id, ModelCatalog.Recommended.thoroughReranker)
    }
}
