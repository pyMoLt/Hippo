import Foundation
import XCTest
@testable import HippoVision
import AppKit
@testable import HippoCore

final class SearchFiltersTests: XCTestCase {
    func testDocumentKindClassification() {
        XCTAssertEqual(DocumentKind.classify(title: "vl-7-kardiologie-ws2122", filePath: "/docs/Pediatrie/vl-7-kardiologie-ws2122.pdf", pageCount: 44), .slides)
        XCTAssertEqual(DocumentKind.classify(title: "Kardiologie", filePath: "/docs/Kardiologie.pptx", pageCount: 30), .slides)
        XCTAssertEqual(DocumentKind.classify(title: "Duale Reihe Gynäkologie", filePath: "/docs/Bücher/Duale Reihe.pdf", pageCount: 720), .book)
        XCTAssertEqual(DocumentKind.classify(title: "Innere", filePath: "/docs/Innere.epub", pageCount: 12), .book)
        XCTAssertEqual(DocumentKind.classify(title: "Vorlesung 3", filePath: "/audio/vl3.m4a", pageCount: 1), .recording)
        XCTAssertEqual(DocumentKind.classify(title: "Mammakarzinom", filePath: "/docs/Gynaekologie/Mammakarzinom.pdf", pageCount: 35), .script)
    }

    /// Tables are rare among the figures: a filter behind the ranking would find none of them here.
    func testTablesAreFoundBehindManyBetterFigures() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo_tables_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HippoDatabase(path: dir.appendingPathComponent("t.sqlite").path)
        try db.seedExampleLibrary()
        var near = [Float](repeating: 0, count: 768); near[0] = 1
        var far = near; far[1] = 0.6
        let length = Float(1.36).squareRoot()
        far = far.map { $0 / length }
        let figures = (1...60).map { page in
            let isTable = page > 56
            return DocumentFigure(id: "f\(page)", documentID: "d", pageNumber: page, breadcrumb: "", figureLabel: isTable ? "Tab. \(page).1" : "Abb. \(page).1", captionText: "Durchsatz", surroundingContext: "",
                                  croppedImagePath: "", fullPageImagePath: "", bbox: NormalizedRect(x: 0, y: 0, width: 1, height: 1), visualEmbedding: isTable ? far : near, captionEmbedding: isTable ? far : near)
        }
        try db.saveDocumentIndex(document: LibraryDocument(id: "d", collectionID: "col_systems", title: "D", filePath: "/tmp/d.pdf", pageCount: 60), chunks: [], figures: figures)
        XCTAssertTrue(try db.searchFigures(queryText: "", queryVector: near, topK: 40).allSatisfy { $0.label.hasPrefix("Abb.") })
        XCTAssertEqual(Set(try db.searchFigures(queryText: "", queryVector: near, topK: 40, tablesOnly: true).map(\.label)), ["Tab. 57.1", "Tab. 58.1", "Tab. 59.1", "Tab. 60.1"])
    }

    func testTableFilteringInSearchFusion() {
        let plainText = SearchResultItem(
            rank: 1, score: 0.9, vectorScore: 0.9, keywordScore: 0, chunkID: "c1", documentID: "d1",
            documentTitle: "Doc", documentPath: "/d1.pdf", collectionID: "col", collectionName: "C",
            moduleID: "mod", moduleName: "M", pageNumber: 1, breadcrumb: "Therapie",
            contextBefore: "", matchedContent: "Magnesiumsulfat ist das Mittel der Wahl bei Eklampsie.",
            contextAfter: "", fullPageImagePath: "", figuresOnPage: []
        )
        let tableText = SearchResultItem(
            rank: 2, score: 0.85, vectorScore: 0.85, keywordScore: 0, chunkID: "c2", documentID: "d1",
            documentTitle: "Doc", documentPath: "/d1.pdf", collectionID: "col", collectionName: "C",
            moduleID: "mod", moduleName: "M", pageNumber: 2, breadcrumb: "Übersicht",
            contextBefore: "", matchedContent: "Tab. 1.2: Dosierung der Antihypertensiva in der Schwangerschaft.",
            contextAfter: "", fullPageImagePath: "", figuresOnPage: []
        )
        let plainFig = FigureResultItem(
            figureID: "f1", documentID: "d1", documentTitle: "Doc", documentPath: "/d1.pdf",
            collectionName: "C", moduleName: "M", pageNumber: 3, breadcrumb: "",
            label: "Abb. 1", caption: "Blutdruckverlauf", surroundingContext: "",
            croppedImagePath: "", fullPageImagePath: "", bbox: NormalizedRect(x: 0, y: 0, width: 1, height: 1), score: 0.8
        )
        let tableFig = FigureResultItem(
            figureID: "f2", documentID: "d1", documentTitle: "Doc", documentPath: "/d1.pdf",
            collectionName: "C", moduleName: "M", pageNumber: 4, breadcrumb: "",
            label: "Tab. 2", caption: "Grenzwerte der Hypertonie", surroundingContext: "",
            croppedImagePath: "", fullPageImagePath: "", bbox: NormalizedRect(x: 0, y: 0, width: 1, height: 1), score: 0.78
        )

        let tables = SearchFusion.fuse(text: [plainText, tableText], figures: [plainFig, tableFig],
                                       mode: .tables, topK: 8, minFigureScore: 0.25)
        XCTAssertEqual(tables.count, 2)
        XCTAssertTrue(tables.contains { $0.chunkID == "c2" })
        XCTAssertTrue(tables.contains { $0.figure?.figureID == "f2" })
        XCTAssertFalse(tables.contains { $0.chunkID == "c1" })
        XCTAssertFalse(tables.contains { $0.figure?.figureID == "f1" })
    }

    func testScopeFilterByDocumentKindInDatabase() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-kind-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try HippoDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        try db.seedExampleLibrary()

        let book = LibraryDocument(id: "doc_book", collectionID: "col_systems", title: "Duale Reihe", filePath: "/Bücher/duale.pdf", pageCount: 600)
        let slides = LibraryDocument(id: "doc_slides", collectionID: "col_systems", title: "vl-1-gyn", filePath: "/vl-1-gyn.pdf", pageCount: 30)

        let vec: [Float] = [1, 0, 0, 0]
        try db.saveDocumentIndex(document: book, chunks: [
            DocumentChunk(id: "b1", documentID: book.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil,
                          breadcrumb: "Kapitel 1", content: "Präeklampsie im Lehrbuch", embedding: vec)
        ], figures: [])
        try db.saveDocumentIndex(document: slides, chunks: [
            DocumentChunk(id: "s1", documentID: slides.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil,
                          breadcrumb: "Folie 1", content: "Präeklampsie auf der Folie", embedding: vec)
        ], figures: [])

        let booksOnly = try db.hybridSearch(queryText: "Präeklampsie", queryVector: vec,
                                            scope: ScopeFilter(documentKinds: [.book]), topK: 8)
        XCTAssertEqual(booksOnly.map(\.documentID), [book.id])

        let slidesOnly = try db.hybridSearch(queryText: "Präeklampsie", queryVector: vec,
                                             scope: ScopeFilter(documentKinds: [.slides]), topK: 8)
        XCTAssertEqual(slidesOnly.map(\.documentID), [slides.id])

        let recordingsOnly = try db.hybridSearch(queryText: "Präeklampsie", queryVector: vec,
                                                 scope: ScopeFilter(documentKinds: [.recording]), topK: 8)
        XCTAssertTrue(recordingsOnly.isEmpty)
    }

    // MARK: Slides recognised by their pages

    private func makePDF(_ size: CGSize, pages: Int, charactersPerPage: Int, name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name).pdf")
        var box = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        let line = String(repeating: "Wort und Satz ", count: 8)
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            for row in 0..<(charactersPerPage / line.count) {
                context.textPosition = CGPoint(x: 20, y: size.height - 20 - CGFloat(row % 60) * 9)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 6)])), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    func testSlidesAreRecognisedByTheirPages() throws {
        let slides = try makePDF(CGSize(width: 720, height: 405), pages: 20, charactersPerPage: 300, name: "Kapitel 3")
        let script = try makePDF(CGSize(width: 595, height: 842), pages: 20, charactersPerPage: 300, name: "Skript")
        let twoPagesOnASheet = try makePDF(CGSize(width: 1190, height: 842), pages: 20, charactersPerPage: 4_500, name: "Scan")
        defer { for url in [slides, script, twoPagesOnASheet] { try? FileManager.default.removeItem(at: url) } }
        XCTAssertEqual(SlideDeckDetector.isSlideDeck(at: slides.path), true)
        XCTAssertEqual(SlideDeckDetector.isSlideDeck(at: script.path), false)
        XCTAssertEqual(SlideDeckDetector.isSlideDeck(at: twoPagesOnASheet.path), false, "a book scanned with two pages on a sheet")
        XCTAssertNil(SlideDeckDetector.isSlideDeck(at: "/gibt/es/nicht.pdf"))

        XCTAssertEqual(DocumentKind.classify(title: "Kapitel 3", filePath: "/d/Kapitel 3.pdf", pageCount: 120, isSlideDeck: true), .slides)
        XCTAssertEqual(DocumentKind.classify(title: "Kapitel 3", filePath: "/d/Kapitel 3.pdf", pageCount: 120, isSlideDeck: false), .book)
        XCTAssertEqual(DocumentKind.classify(title: "Atlas", filePath: "/Bücher/Atlas.pdf", pageCount: 300, isSlideDeck: true), .book, "the folder says what it is")
        XCTAssertEqual(DocumentKind.classify(title: "Kapitel 3", filePath: "/d/Kapitel 3.pdf", pageCount: 12), .script, "not looked at yet")
    }

    func testShapeIsAddedToAnOlderLibraryAndFiltersIt() throws {
        let slides = try makePDF(CGSize(width: 720, height: 405), pages: 5, charactersPerPage: 300, name: "Spurensicherung")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hippo_shape_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: slides); try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let db = try HippoDatabase(path: folder.appendingPathComponent("t.sqlite").path)
        try db.saveCollection(LibraryCollection(id: "c", moduleID: "", name: "Rechtsmedizin"))
        var document = LibraryDocument(id: "d", collectionID: "c", title: "Spurensicherung", filePath: slides.path, pageCount: 5, indexStatus: "indexed")
        try db.upsertDocument(document)
        XCTAssertEqual(try db.documentsWithoutShape().map(\.id), ["d"])
        XCTAssertEqual(try db.listDocuments().first?.documentKind, .script)

        try db.setSlideDeck(true, documentID: "d")
        XCTAssertTrue(try db.documentsWithoutShape().isEmpty)
        XCTAssertEqual(try db.listDocuments().first?.documentKind, .slides)
        // Saving a document that does not know its shape keeps what is known.
        document.title = "Spurensicherung neu"
        try db.upsertDocument(document)
        XCTAssertEqual(try db.listDocuments().first?.isSlideDeck, true)
        XCTAssertEqual(try db.getDocumentOverview(titleOrID: "d")?.document.documentKind, .slides)
    }
}
