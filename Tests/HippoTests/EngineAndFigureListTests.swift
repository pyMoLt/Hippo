import CoreAILanguageVendored
import Foundation
import XCTest
@testable import HippoCore

final class EngineAndFigureListTests: XCTestCase {

    func testParallelASRWorkerCountScalesWithEnergyMode() {
        let saver = EffectiveEnergyProfile.forTier(.saver)
        XCTAssertEqual(saver.maxConcurrentASRWorkers, 1)

        let balanced = EffectiveEnergyProfile.forTier(.balanced)
        XCTAssertEqual(balanced.maxConcurrentASRWorkers, 1)

        let maxProfile = EffectiveEnergyProfile.forTier(.maximum)
        XCTAssertGreaterThanOrEqual(maxProfile.maxConcurrentASRWorkers, 2, "Maximum mode should enable parallel ASR workers")
        XCTAssertLessThanOrEqual(maxProfile.maxConcurrentASRWorkers, 3, "ASR workers should stay bounded to protect memory")

        var maxSettings = HippoSettings()
        HippoEnergyMode.maximum.apply(to: &maxSettings)
        XCTAssertEqual(maxSettings.throttlingMode, .turbo)
    }

    func testCoreAILLMProviderRoutingDefaultsAndRegistration() {
        CoreAILLMRegistry.register(HippoCoreAILLMBridge.shared)

        var s = HippoSettings()
        XCTAssertFalse(s.allowCoreAILLM, "Experimental Core AI LLM must stay off by default")
        XCTAssertTrue(AnswerProviderID.isCoreAI(AnswerProviderID.coreAINeuralEngine))
        XCTAssertTrue(AnswerProviderID.isBuiltIn(AnswerProviderID.coreAINeuralEngine))

        // When disabled, even an explicit coreai-ane id routes safely back to server.
        s.answerProviderID = AnswerProviderID.coreAINeuralEngine
        XCTAssertEqual(s.provider(for: .answers), AnswerProviderID.server)

        // When explicitly enabled, routing honors coreai-ane.
        s.allowCoreAILLM = true
        XCTAssertEqual(s.provider(for: .answers), AnswerProviderID.coreAINeuralEngine)
        XCTAssertEqual(s.routed(for: .answers).answerProviderID, AnswerProviderID.coreAINeuralEngine)

        // Empty model path reports unavailable cleanly without throwing.
        let status = CoreAILLMRegistry.status(modelPath: "")
        XCTAssertFalse(status.available)
        XCTAssertFalse(status.message.isEmpty)
    }

    func testDatabaseListFiguresAndTablesFiltering() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("hippo-figs-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let db = try HippoDatabase(path: tmp.appendingPathComponent("test.sqlite").path)
        let mod = LibraryModule(id: "m1", name: "Medizin")
        let col = LibraryCollection(id: "c1", moduleID: "m1", name: "Pharmakologie")
        try db.saveModule(mod)
        try db.saveCollection(col)

        let docA = LibraryDocument(
            id: "doc-a", collectionID: "c1", title: "Antihypertensiva",
            filePath: tmp.appendingPathComponent("a.pdf").path, fileHash: "h-a", pageCount: 10
        )
        let docB = LibraryDocument(
            id: "doc-b", collectionID: "c1", title: "Kardiologie",
            filePath: tmp.appendingPathComponent("b.pdf").path, fileHash: "h-b", pageCount: 8
        )

        let fig1 = DocumentFigure(
            id: "f1", documentID: "doc-a", pageNumber: 2, breadcrumb: "Kapitel 1",
            figureLabel: "Abb. 1", captionText: "Renin-Angiotensin-Aldosteron-System",
            surroundingContext: "RAAS-Hemmung", croppedImagePath: "", fullPageImagePath: "",
            bbox: NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        )
        let tab1 = DocumentFigure(
            id: "f2", documentID: "doc-a", pageNumber: 4, breadcrumb: "Kapitel 2",
            figureLabel: "Tab. 2", captionText: "Übersichtstabelle ACE-Hemmer Dosierungen",
            surroundingContext: "Ramipril 5 mg", croppedImagePath: "", fullPageImagePath: "",
            bbox: NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        )
        let fig2 = DocumentFigure(
            id: "f3", documentID: "doc-b", pageNumber: 3, breadcrumb: "EKG",
            figureLabel: "Fig. 3", captionText: "ST-Hebung im Vorderwandinfarkt",
            surroundingContext: "STEMI", croppedImagePath: "", fullPageImagePath: "",
            bbox: NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        )

        try db.saveDocumentIndex(document: docA, chunks: [], figures: [fig1, tab1])
        try db.saveDocumentIndex(document: docB, chunks: [], figures: [fig2])

        let allFigs = try db.listFigures(documentIDs: nil, tablesOnly: false)
        XCTAssertEqual(allFigs.count, 3)

        let onlyTables = try db.listFigures(documentIDs: nil, tablesOnly: true)
        XCTAssertEqual(onlyTables.map(\.id), ["f2"], "tablesOnly must match table figures only")

        let scopedB = try db.listFigures(documentIDs: ["doc-b"], tablesOnly: false)
        XCTAssertEqual(scopedB.map(\.id), ["f3"])

        let filtered = try db.listFigures(documentIDs: nil, tablesOnly: false, filterText: "RAAS")
        XCTAssertEqual(filtered.map(\.id), ["f1"])
    }

    func testClearVectorIndexCacheRebuildsIdentically() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("hippo-vec-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let db = try HippoDatabase(path: tmp.appendingPathComponent("test.sqlite").path)
        let col = LibraryCollection(id: "c1", moduleID: "", name: "Test")
        try db.saveCollection(col)
        let doc = LibraryDocument(
            id: "d1", collectionID: "c1", title: "Skript",
            filePath: tmp.appendingPathComponent("s.pdf").path, fileHash: "hs", pageCount: 1
        )
        let v1: [Float] = [1, 0, 0, 0]
        let v2: [Float] = [0, 1, 0, 0]
        let c1 = DocumentChunk(id: "ch1", documentID: "d1", pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: "ch2", breadcrumb: "A", content: "Alpha", embedding: v1)
        let c2 = DocumentChunk(id: "ch2", documentID: "d1", pageNumber: 1, chunkIndex: 1, prevChunkID: "ch1", nextChunkID: nil, breadcrumb: "B", content: "Beta", embedding: v2)
        try db.saveDocumentIndex(document: doc, chunks: [c1, c2], figures: [])

        let space = try db.activeVectorSpace()
        let first = try db.vectorIndex(for: space)
        XCTAssertEqual(first.count, 2)
        let s1 = first.scores(query: v1)
        let best1 = s1.indices.max(by: { s1[$0] < s1[$1] }).map { first.chunkIDs[$0] }
        XCTAssertEqual(best1, "ch1")

        db.clearVectorIndexCache()

        let rebuilt = try db.vectorIndex(for: space)
        XCTAssertEqual(rebuilt.count, 2)
        let s2 = rebuilt.scores(query: v2)
        let best2 = s2.indices.max(by: { s2[$0] < s2[$1] }).map { rebuilt.chunkIDs[$0] }
        XCTAssertEqual(best2, "ch2")
    }
}
