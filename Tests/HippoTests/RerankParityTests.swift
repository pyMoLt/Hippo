import XCTest
@testable import HippoCore
@testable import HippoEmbedders

/// The app's rerankers against llama-server on the same questions and
/// candidates. Skipped unless `HIPPO_RERANK_PARITY=<fixture.json>` (reference results) and
/// `HIPPO_LAB_RERANKERS=<folder with the GGUF files>` are set; `HIPPO_RERANK_ONLY=<id,…>` limits the models.
final class RerankParityTests: XCTestCase {
    struct Fixture: Decodable {
        struct Item: Decodable { let query: String; let docs: [String]; let pool: [Int]; let relevant: [Int] }
        struct Lab: Decodable { let top3: [[Int]]; let mrr10: Double }
        let items: [Item]
        let lab: [String: Lab]
    }

    func testCatalogueRerankersMatchTheReference() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let fixturePath = env["HIPPO_RERANK_PARITY"], let dir = env["HIPPO_LAB_RERANKERS"] else {
            throw XCTSkip("parity check not requested")
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: fixturePath)))
        let only = env["HIPPO_RERANK_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        var report: [String] = []
        for model in ModelCatalog.rerankers where model.availability.isAvailable {
            if let only, !only.contains(model.id) { continue }
            guard let lab = fixture.lab[model.id] else { continue }
            let reranker = try LlamaReranker(descriptor: model, directory: URL(fileURLWithPath: dir))
            var sameTop1 = 0, overlap = 0, rr = 0.0
            var ms: [Double] = []
            for (i, item) in fixture.items.enumerated() {
                let t = Date()
                let scores = try await reranker.score(query: item.query, documents: item.docs)
                ms.append(Date().timeIntervalSince(t) * 1000)
                let order = scores.indices.sorted { scores[$0] > scores[$1] }.map { item.pool[$0] }
                if order.first == lab.top3[i].first { sameTop1 += 1 }
                overlap += Set(order.prefix(3)).intersection(lab.top3[i]).count
                if let r = order.prefix(10).firstIndex(where: { item.relevant.contains($0) }) { rr += 1 / Double(r + 1) }
            }
            await reranker.unload()
            let n = fixture.items.count
            let line = String(format: "%@: Top-1 wie Labor %d/%d · Top-3-Überlappung %.0f %% · MRR@10 %.3f · %.0f ms/Frage (Median)",
                              model.id, sameTop1, n, 100 * Double(overlap) / Double(3 * n), rr / Double(n),
                              ms.sorted()[ms.count / 2])
            report.append(line)
            print(line)
            // Float16/Q8 kernels and batch layout differ slightly from llama-server: allow one swapped first hit.
            XCTAssertGreaterThanOrEqual(sameTop1, n - max(1, n / 10), "\(model.id): ranking differs from the reference")
        }
        XCTAssertFalse(report.isEmpty, "no lab reranker found in \(dir)")
    }
}
