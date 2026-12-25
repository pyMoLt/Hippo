import Foundation
import XCTest
@testable import HippoCore

final class VectorSpaceTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo_spaces_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func unit(_ dim: Int, _ hot: Int) -> [Float] {
        var v = [Float](repeating: 0, count: dim); v[hot] = 1; return v
    }

    private func document(_ id: String) -> LibraryDocument {
        LibraryDocument(id: id, collectionID: "col_systems", title: "Doc \(id)", filePath: "/tmp/\(id).pdf", pageCount: 2)
    }

    private func chunk(_ id: String, doc: String, _ index: Int, _ text: String, _ vec: [Float]) -> DocumentChunk {
        DocumentChunk(id: id, documentID: doc, pageNumber: 1, chunkIndex: index, prevChunkID: nil, nextChunkID: nil,
                      breadcrumb: "Kapitel", content: text, embedding: vec)
    }

    private func figure(_ id: String, doc: String, visual: [Float], caption: [Float]) -> DocumentFigure {
        DocumentFigure(id: id, documentID: doc, pageNumber: 1, breadcrumb: "Kapitel", figureLabel: "Abb. 1",
                       captionText: "Schema", surroundingContext: "", croppedImagePath: "/tmp/\(id).png",
                       fullPageImagePath: "/tmp/\(id)-page.png", bbox: NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5),
                       visualEmbedding: visual, captionEmbedding: caption)
    }

    /// The existing EmbeddingGemma 2 index becomes the active inline space with the stored dimension.
    func testExistingIndexBecomesLegacySpace() throws {
        let path = dir.appendingPathComponent("db.sqlite").path
        do {
            let db = try HippoDatabase(path: path)
            try db.seedExampleLibrary()
            try db.saveDocumentIndex(document: document("d1"), chunks: [chunk("c1", doc: "d1", 0, "Text", unit(256, 0))], figures: [])
        }
        // Simulate an old database: no vector_spaces table yet.
        do {
            let db = try HippoDatabase(path: path)
            try db.execute("DROP TABLE chunk_vectors; DROP TABLE figure_vectors; DROP TABLE vector_spaces;")
        }
        let db = try HippoDatabase(path: path)
        let active = try db.activeVectorSpace()
        XCTAssertEqual(active.id, "embeddinggemma-2@256")
        XCTAssertTrue(active.inline)
        XCTAssertEqual(try db.vectorProgress(spaceID: active.id), VectorSpaceProgress(chunksDone: 1, chunksTotal: 1, figuresDone: 0, figuresTotal: 0))
    }

    /// Building a second space, searching it, switching to it and deleting the old one keeps every chunk findable.
    func testSecondSpaceIsBuiltSwitchedAndOldOneDeleted() throws {
        let db = try HippoDatabase(path: dir.appendingPathComponent("db.sqlite").path)
        try db.seedExampleLibrary()
        let legacy = try db.activeVectorSpace()
        let old = legacy.dimension
        try db.saveDocumentIndex(document: document("d1"), chunks: [
            chunk("c1", doc: "d1", 0, "Konsens in verteilten Systemen", unit(old, 0)),
            chunk("c2", doc: "d1", 1, "Lastverteilung im Netz", unit(old, 1)),
        ], figures: [figure("f1", doc: "d1", visual: unit(old, 5), caption: unit(old, 0))])

        // New model with 4 dimensions: everything is missing at first.
        let space = try db.ensureVectorSpace(modelID: "test-model", dimension: 4)
        XCTAssertEqual(space.status, .building)
        XCTAssertEqual(try db.chunksMissingVectors(spaceID: space.id, inline: false, limit: 10).map(\.id).sorted(), ["c1", "c2"])
        XCTAssertEqual(try db.figuresMissingVectors(spaceID: space.id, inline: false, limit: 10).map(\.id), ["f1"])
        XCTAssertEqual(try db.chunksMissingVectors(spaceID: space.id, inline: false, limit: 10).first { $0.id == "c1" }?.body,
                       "Kapitel\nKonsens in verteilten Systemen")

        try db.storeChunkVectors([("c1", unit(4, 2)), ("c2", unit(4, 3))], space: space)
        try db.storeFigureVectors([("f1", unit(4, 2))], space: space)
        XCTAssertTrue(try db.vectorProgress(spaceID: space.id).isComplete)

        // Search in the new space while the old one is still active.
        let hits = try db.hybridSearch(queryText: "Lastverteilung", queryVector: unit(4, 3), topK: 2, space: space)
        XCTAssertEqual(hits.first?.chunkID, "c2")
        // Old space unchanged.
        XCTAssertEqual(try db.hybridSearch(queryText: "Konsens", queryVector: unit(old, 0), topK: 1).first?.chunkID, "c1")

        try db.activateVectorSpace(id: space.id)
        XCTAssertEqual(try db.activeVectorSpace().id, space.id)
        XCTAssertEqual(try db.vectorSpace(id: legacy.id)?.status, .retired)

        // Figures: caption vector from the new space, image vector compared with an EmbeddingGemma 2 question.
        let figs = try db.searchFigures(queryText: "", queryVector: unit(4, 2), topK: 1, imageQueryVector: unit(old, 5))
        XCTAssertEqual(figs.first?.figureID, "f1")
        XCTAssertGreaterThan(figs.first?.score ?? 0, 0.9)

        // A new document goes straight into the active catalogue space; its inline text column stays empty.
        try db.saveDocumentIndex(document: document("d2"), chunks: [chunk("c3", doc: "d2", 0, "Replikation", unit(4, 1))], figures: [])
        XCTAssertEqual(try db.hybridSearch(queryText: "Replikation", queryVector: unit(4, 1), topK: 1).first?.chunkID, "c3")
        XCTAssertEqual(try db.chunksMissingVectors(spaceID: legacy.id, inline: true, limit: 10).map(\.id), ["c3"])

        // The active space cannot be deleted; the old one can, and its inline vectors are emptied.
        XCTAssertFalse(try db.deleteVectorSpace(id: space.id))
        XCTAssertTrue(try db.deleteVectorSpace(id: legacy.id))
        XCTAssertNil(try db.vectorSpace(id: legacy.id))
        var inlineBytes = -1
        try db.query("SELECT SUM(length(embedding)) FROM chunks") { inlineBytes = Int(sqlite3_column_int64($0, 0)) }
        XCTAssertEqual(inlineBytes, 0)

        // Re-indexing a document removes its old vectors in every space (foreign keys).
        try db.saveDocumentIndex(document: document("d1"), chunks: [chunk("c9", doc: "d1", 0, "Neu", unit(4, 0))], figures: [])
        var rows = -1
        try db.query("SELECT COUNT(*) FROM chunk_vectors WHERE chunk_id IN ('c1','c2')") { rows = Int(sqlite3_column_int64($0, 0)) }
        XCTAssertEqual(rows, 0)
        XCTAssertEqual(try db.vectorProgress(spaceID: space.id).chunksDone, 2)
    }
}

import SQLite3
