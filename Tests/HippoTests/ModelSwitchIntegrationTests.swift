import Foundation
import XCTest
@testable import HippoCore
@testable import HippoEmbedders
@testable import HippoIPC

/// Switches on a copy of a real library between three text models (EmbeddingGemma 2 → Granite 97M →
/// Jina v5 omni nano, a second multimodal model → back to EmbeddingGemma 2) without losing chunks or figures, and
/// every space finds passages by their own text. Runs when HIPPO_SWITCH_DB (a library copy, it is copied again) and
/// HIPPO_LAB_MODELS (folder with the GGUF files) are set.
final class ModelSwitchIntegrationTests: XCTestCase {
    func testSwitchBetweenThreeModelsWithoutDataLoss() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["HIPPO_SWITCH_DB"], let labModels = env["HIPPO_LAB_MODELS"] else {
            throw XCTSkip("HIPPO_SWITCH_DB / HIPPO_LAB_MODELS not set")
        }
        let fm = FileManager.default
        // Models into the (test-isolated) model folders, as links.
        try fm.createDirectory(at: HippoPaths.llamaModelsDir, withIntermediateDirectories: true)
        for name in [HippoModelDownloader.textModelFileName, HippoModelDownloader.mmprojModelFileName] {
            let link = HippoPaths.llamaModelsDir.appendingPathComponent(name)
            if !fm.fileExists(atPath: link.path) {
                try fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: labModels).appendingPathComponent(name).resolvingSymlinksInPath())
            }
        }
        let candidates = ["granite-embedding-97m-r2", "jina-v5-omni-nano"].compactMap(ModelCatalog.model(id:))
        for m in candidates {
            let dir = ModelStore.directory(for: m)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let link = ModelStore.url(for: m.files[0], of: m)
            if !fm.fileExists(atPath: link.path) {
                try fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: labModels).appendingPathComponent(m.files[0].fileName))
            }
            XCTAssertTrue(ModelStore.isInstalled(m), m.id)
        }

        let dbURL = fm.temporaryDirectory.appendingPathComponent("hippo-switch-\(UUID().uuidString).sqlite")
        try fm.copyItem(at: URL(fileURLWithPath: source), to: dbURL)
        defer { try? fm.removeItem(at: dbURL) }
        let db = try HippoDatabase(path: dbURL.path)
        let service = try HippoService(database: db)

        func counts() throws -> (Int, Int) {
            var c = 0, f = 0
            try db.query("SELECT COUNT(*) FROM chunks") { c = Int(sqlite3_column_int64($0, 0)) }
            try db.query("SELECT COUNT(*) FROM figures") { f = Int(sqlite3_column_int64($0, 0)) }
            return (c, f)
        }
        let before = try counts()
        XCTAssertGreaterThan(before.0, 0)

        // Probe passages: the first sentence of a few chunks must find its own chunk in the top 3.
        var probes: [(id: String, text: String)] = []
        try db.query("SELECT id, content FROM chunks WHERE length(content) > 300 ORDER BY id LIMIT 8") { s in
            let text = String(cString: sqlite3_column_text(s, 1))
            probes.append((String(cString: sqlite3_column_text(s, 0)), String(text.prefix(160))))
        }
        func selfRetrieval() async throws -> Int {
            var found = 0
            for p in probes {
                let r = try await service.search(query: p.text, topK: 3, source: "test", content: .text)
                if r.results.contains(where: { $0.chunkID == p.id }) { found += 1 }
            }
            return found
        }

        let legacy = try db.activeVectorSpace()
        XCTAssertTrue(legacy.inline)
        let baseline = try await selfRetrieval()
        print("switch: legacy \(legacy.id) self-retrieval \(baseline)/\(probes.count)")

        for m in candidates {
            let started = Date()
            let space = try await service.buildVectorSpace(modelID: m.id)
            XCTAssertEqual(space.status, .active, m.id)
            XCTAssertEqual(try db.activeVectorSpace().id, VectorSpace.makeID(model: m.id, dimension: m.dimension))
            XCTAssertTrue(try db.vectorProgress(spaceID: space.id).isComplete, m.id)
            let found = try await selfRetrieval()
            let figures = try await service.searchFigures(query: probes[0].text, topK: 5, source: "test")
            print("switch: \(space.id) built in \(Int(Date().timeIntervalSince(started))) s, self-retrieval \(found)/\(probes.count), figures \(figures.figures.count)")
            XCTAssertGreaterThanOrEqual(found, probes.count * 3 / 4, m.id)
            XCTAssertFalse(figures.figures.isEmpty, "\(m.id): figure search empty")
            let now = try counts()
            XCTAssertEqual(now.0, before.0, "chunks lost after \(m.id)")
            XCTAssertEqual(now.1, before.1, "figures lost after \(m.id)")
        }

        // Back to EmbeddingGemma 2: the old inline index is still complete, nothing is recomputed.
        let started = Date()
        let back = try await service.buildVectorSpace(modelID: VectorSpace.legacyModelID)
        XCTAssertEqual(back.id, legacy.id)
        XCTAssertTrue(back.inline)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let afterReturn = try await selfRetrieval()
        XCTAssertEqual(afterReturn, baseline)
        XCTAssertEqual(try db.vectorSpaces().count, 3)
    }
}

import SQLite3
