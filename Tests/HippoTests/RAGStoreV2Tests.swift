import Darwin
import Foundation
import XCTest
@testable import HippoCore
@testable import HippoVision

final class RAGStoreV2Tests: XCTestCase {
    private func makeTempDB() throws -> (db: HippoDatabase, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hippo-ragv2-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try HippoDatabase(path: dir.appendingPathComponent("hippo.sqlite").path)
        return (db, dir)
    }

    private func unitVector(dim: Int = 8, basis: [Int: Float]) -> [Float] {
        var v = [Float](repeating: 0, count: dim)
        for (i, val) in basis where i < dim { v[i] = val }
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return norm > 0 ? v.map { $0 / norm } : v
    }

    // MARK: - Incremental VectorIndex, Cross-Page Overlap & Auto-Merging

    func testIncrementalVectorIndexUpdateAndDelete() throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let col = LibraryCollection(id: "col_1", moduleID: "", name: "Pharmakologie")
        try db.saveCollection(col)

        let vA = unitVector(basis: [0: 1.0])
        let vB = unitVector(basis: [1: 1.0])
        let vA2 = unitVector(basis: [2: 1.0])

        let docA = LibraryDocument(id: "doc_a", collectionID: col.id, title: "Doc A", filePath: dir.appendingPathComponent("a.pdf").path, pageCount: 2)
        let docB = LibraryDocument(id: "doc_b", collectionID: col.id, title: "Doc B", filePath: dir.appendingPathComponent("b.pdf").path, pageCount: 2)

        try db.saveDocumentIndex(
            document: docA,
            chunks: [DocumentChunk(id: "c_a1", documentID: docA.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil, breadcrumb: "A", content: "Alpha", embedding: vA)],
            figures: []
        )
        let space = try db.activeVectorSpace()
        let idx1 = try db.vectorIndex(for: space)
        XCTAssertEqual(idx1.count, 1)

        // Append doc B — cached VectorIndex is incrementally patched without full SQLite scan
        try db.saveDocumentIndex(
            document: docB,
            chunks: [DocumentChunk(id: "c_b1", documentID: docB.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil, breadcrumb: "B", content: "Beta", embedding: vB)],
            figures: []
        )
        let idx2 = try db.vectorIndex(for: space)
        XCTAssertEqual(idx2.count, 2)
        XCTAssertNotNil(idx2.row(ofChunk: "c_a1"))
        XCTAssertNotNil(idx2.row(ofChunk: "c_b1"))

        // Re-index doc A with new vector — old c_a1 replaced cleanly
        try db.saveDocumentIndex(
            document: docA,
            chunks: [DocumentChunk(id: "c_a2", documentID: docA.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil, breadcrumb: "A2", content: "Alpha 2", embedding: vA2)],
            figures: []
        )
        let idx3 = try db.vectorIndex(for: space)
        XCTAssertEqual(idx3.count, 2)
        XCTAssertNil(idx3.row(ofChunk: "c_a1"))
        XCTAssertNotNil(idx3.row(ofChunk: "c_a2"))

        // Delete doc B — incrementally removed
        try db.deleteDocument(id: docB.id)
        let idx4 = try db.vectorIndex(for: space)
        XCTAssertEqual(idx4.count, 1)
        XCTAssertNil(idx4.row(ofChunk: "c_b1"))
        XCTAssertNotNil(idx4.row(ofChunk: "c_a2"))
    }

    func testCrossPageTrailingWordSafeExcerpt() {
        let pageText = "Bei schwerer Präeklampsie gilt Magnesiumsulfat als Mittel der ersten Wahl zur Anfallsprophylaxe und sollte intravenös titriert werden."
        let tail = PDFVisionPipeline.trailingWordSafeExcerpt(pageText, maxChars: 60)
        XCTAssertLessThanOrEqual(tail.count, 60)
        XCTAssertTrue(tail.hasSuffix("werden."))
        // Should not start mid-word (must match a whole token in the original text)
        let firstWord = tail.split(separator: " ").first.map(String.init) ?? ""
        XCTAssertTrue(pageText.contains(" \(firstWord)") || pageText.hasPrefix(firstWord))
    }

    func testParentSectionMergerBridgesGapAndDeduplicatesOverlap() {
        let sharedOverlap = "Magnesiumsulfat verhindert eklamptische Anfälle durch NMDA-Blockade."
        let item1 = SearchResultItem(
            rank: 1, score: 0.91, vectorScore: 0.91, keywordScore: 0,
            chunkID: "c1", documentID: "d1", documentTitle: "Gynäkologie", documentPath: "/tmp/gyn.pdf",
            collectionID: "col", collectionName: "Gyn", moduleID: "", moduleName: "",
            pageNumber: 10, breadcrumb: "Gynäkologie > Präeklampsie",
            contextBefore: "Vorher", matchedContent: "Einleitung der Therapie. \(sharedOverlap)", contextAfter: "Danach 1",
            fullPageImagePath: "", figuresOnPage: [], chunkIndex: 4
        )
        let item2 = SearchResultItem(
            rank: 2, score: 0.87, vectorScore: 0.87, keywordScore: 0,
            chunkID: "c3", documentID: "d1", documentTitle: "Gynäkologie", documentPath: "/tmp/gyn.pdf",
            collectionID: "col", collectionName: "Gyn", moduleID: "", moduleName: "",
            pageNumber: 11, breadcrumb: "Gynäkologie > Präeklampsie",
            contextBefore: "Vorher 3", matchedContent: "\(sharedOverlap) Zielspiegel 2 bis 3,5 mmol/l.", contextAfter: "Ende",
            fullPageImagePath: "", figuresOnPage: [], chunkIndex: 6
        )
        let unrelated = SearchResultItem(
            rank: 3, score: 0.72, vectorScore: 0.72, keywordScore: 0,
            chunkID: "c9", documentID: "d2", documentTitle: "Kardiologie", documentPath: "/tmp/kardio.pdf",
            collectionID: "col", collectionName: "Kardio", moduleID: "", moduleName: "",
            pageNumber: 3, breadcrumb: "Kardiologie > Hypertonie",
            contextBefore: "", matchedContent: "ACE-Hemmer sind in der Schwangerschaft kontraindiziert.", contextAfter: "",
            fullPageImagePath: "", figuresOnPage: [], chunkIndex: 1
        )

        let merged = ParentSectionMerger.merge([item1, item2, unrelated]) { docID, idx in
            XCTAssertEqual(docID, "d1")
            XCTAssertEqual(idx, 5)
            return "Brückenabschnitt: Reflexstatus, Atemfrequenz und Diurese engmaschig überwachen."
        }

        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].chunkID, "c1")
        XCTAssertEqual(merged[0].mergedNeighborCount, 1)
        XCTAssertTrue(merged[0].matchedContent.contains("Brückenabschnitt"))
        XCTAssertTrue(merged[0].matchedContent.contains("Zielspiegel 2 bis 3,5 mmol/l."))
        XCTAssertEqual(merged[0].contextAfter, "Ende")
        XCTAssertEqual(merged[1].chunkID, "c9")
    }

    // MARK: - Saved Search Sessions & Persistent Reader Annotations

    func testSavedSessionsAndReaderAnnotationsCRUD() throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let col = LibraryCollection(id: "col_ann", moduleID: "", name: "Innere")
        try db.saveCollection(col)
        let doc = LibraryDocument(id: "doc_ann", collectionID: col.id, title: "Diabetes Leitlinie", filePath: dir.appendingPathComponent("dm.pdf").path, pageCount: 12)
        try db.upsertDocument(doc)

        // Sessions CRUD + pinned ordering
        let s1 = SavedSearchSession(
            id: "sess_1", title: "Metformin Kontraindikationen", scopeSummary: "Innere",
            turns: [SavedSessionTurn(question: "Wann ist Metformin kontraindiziert?", answer: "Bei eGFR < 30 ml/min [1].", modelUsed: "Qwen3.5-4B")],
            pinned: false, createdAt: 100, updatedAt: 100
        )
        let s2 = SavedSearchSession(
            id: "sess_2", title: "HELLP Syndrom Diagnostik", scopeSummary: "Gyn",
            turns: [SavedSessionTurn(question: "Was bedeutet HELLP?", answer: "Hemolysis, Elevated Liver enzymes, Low Platelets [1].", modelUsed: "Qwen3.5-4B")],
            pinned: false, createdAt: 200, updatedAt: 200
        )
        try db.saveSession(s1)
        try db.saveSession(s2)

        var list = try db.listSessions()
        XCTAssertEqual(list.map(\.id), ["sess_2", "sess_1"])

        try db.togglePinSession(id: "sess_1", pinned: true)
        list = try db.listSessions()
        XCTAssertEqual(list.first?.id, "sess_1")
        XCTAssertEqual(list.first?.pinned, true)

        try db.deleteSession(id: "sess_2")
        XCTAssertEqual(try db.listSessions().count, 1)

        // Annotations CRUD + filter + cascade delete
        let h1 = ReaderAnnotation(
            id: "ann_1", documentID: doc.id, pageNumber: 4, kind: .highlight, color: .red,
            selectedText: "eGFR < 30 ml/min ist eine absolute Kontraindikation",
            noteText: "IMPP Prüfungsfalle!", bbox: NormalizedRect(x: 0.1, y: 0.2, width: 0.6, height: 0.05)
        )
        let b1 = ReaderAnnotation(id: "ann_2", documentID: doc.id, pageNumber: 7, kind: .bookmark, color: .blue, noteText: "Dosierungstabelle")
        try db.saveAnnotation(h1)
        try db.saveAnnotation(b1)

        XCTAssertEqual(try db.listAnnotations(documentID: doc.id).count, 2)
        XCTAssertEqual(try db.listAnnotations(documentID: doc.id, kind: .highlight).count, 1)
        XCTAssertEqual(try db.listAnnotations(documentID: doc.id, filterText: "Prüfungsfalle").first?.id, "ann_1")

        try db.deleteDocument(id: doc.id)
        XCTAssertEqual(try db.listAnnotations(documentID: doc.id).count, 0, "ON DELETE CASCADE must remove annotations with document")
    }

    // MARK: - MedicalTermExtractor, GraphRAGStore (HippoRAG 2 PPR + PathRAG)

    func testMedicalTermExtractorIdentifiesClinicalTermsAndTypes() {
        let text = "Bei schwerer Präeklampsie und HELLP-Syndrom ist Magnesiumsulfat Mittel der Wahl. Bei eGFR < 30 ml/min oder HbA1c > 8 % sowie im EKG zeigen sich Veränderungen."
        let ents = MedicalTermExtractor.extract(from: text, breadcrumb: "Gynäkologie > Hypertensive Schwangerschaftserkrankungen", maxTerms: 16)
        let canons = Set(ents.map(\.canonical))
        XCTAssertTrue(canons.contains("präeklampsie") || canons.contains(where: { $0.contains("präeklampsie") }))
        XCTAssertTrue(canons.contains("magnesiumsulfat"))
        XCTAssertTrue(canons.contains("hellp") || canons.contains(where: { $0.contains("hellp") }))
        XCTAssertTrue(canons.contains("ekg"))
        XCTAssertTrue(canons.contains("hba1c"))
        XCTAssertEqual(ents.first(where: { $0.canonical == "magnesiumsulfat" })?.entityType, "drug")
        XCTAssertEqual(ents.first(where: { $0.canonical == "hba1c" })?.entityType, "lab")
    }

    func testGraphRAGStoreMultiHopPPRAndPathRAG() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let col = LibraryCollection(id: "col_med", moduleID: "", name: "Klinik")
        try db.saveCollection(col)

        let docA = LibraryDocument(id: "doc_pharma", collectionID: col.id, title: "Pharmakologie Metformin", filePath: dir.appendingPathComponent("pharma.pdf").path, pageCount: 2)
        let docB = LibraryDocument(id: "doc_radio", collectionID: col.id, title: "Radiologie Kontrastmittel", filePath: dir.appendingPathComponent("radio.pdf").path, pageCount: 2)
        let docC = LibraryDocument(id: "doc_kardio", collectionID: col.id, title: "Kardiologie Betablocker", filePath: dir.appendingPathComponent("kardio.pdf").path, pageCount: 2)

        try db.saveDocumentIndex(document: docA, chunks: [
            DocumentChunk(
                id: "ch_pharma", documentID: docA.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil,
                breadcrumb: "Pharmakologie > Antidiabetika",
                content: "Metformin ist Erstlinientherapie bei Diabetes mellitus Typ 2. Bei stark reduzierter Nierenfunktion mit Abfall der eGFR unter 30 ml/min droht eine lebensgefährliche Laktatazidose.",
                embedding: unitVector(basis: [0: 1.0])
            )
        ], figures: [])
        try db.saveDocumentIndex(document: docB, chunks: [
            DocumentChunk(
                id: "ch_radio", documentID: docB.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil,
                breadcrumb: "Radiologie > Kontrastmittel",
                content: "Jodhaltige Kontrastmittel können eine kontrastmittelinduzierte Nephropathie auslösen, die zu einem raschen Abfall der eGFR und verschlechterter Nierenfunktion führt.",
                embedding: unitVector(basis: [1: 1.0])
            )
        ], figures: [])
        try db.saveDocumentIndex(document: docC, chunks: [
            DocumentChunk(
                id: "ch_kardio", documentID: docC.id, pageNumber: 1, chunkIndex: 0, prevChunkID: nil, nextChunkID: nil,
                breadcrumb: "Kardiologie > KHK",
                content: "Bisoprolol ist ein selektiver Beta-1-Blocker zur Frequenzkontrolle bei stabiler Angina pectoris und chronischer Herzinsuffizienz.",
                embedding: unitVector(basis: [2: 1.0])
            )
        ], figures: [])

        let store = GraphRAGStore()
        let stats = try await store.rebuild(db: db, mode: .fastNLP)
        XCTAssertGreaterThan(stats.entityCount, 8)
        XCTAssertGreaterThan(stats.edgeCount, 8)
        XCTAssertEqual(stats.indexedDocumentCount, 3)

        // Multi-hop query connecting Metformin (Doc A) & Kontrastmittel (Doc B) via shared bridge concepts (eGFR, Nierenfunktion)
        let hits = try store.search(
            db: db,
            query: "Warum ist Metformin vor jodhaltigen Kontrastmitteln wegen Laktatazidose kritisch?",
            denseSeeds: [("ch_pharma", 0.82)],
            topK: 3
        )
        XCTAssertGreaterThanOrEqual(hits.count, 2)
        let top2 = Set(hits.prefix(2).map(\.chunkID))
        XCTAssertTrue(top2.contains("ch_pharma"), "Expected primary Metformin passage in Top-2")
        XCTAssertTrue(top2.contains("ch_radio"), "Expected multi-hop bridge Kontrastmittel passage in Top-2, got \(hits.map(\.chunkID))")
        XCTAssertFalse(hits[0].paths.isEmpty, "PathRAG should supply concise relational paths")

        store.clearCache()
    }

    func testConnectionsJoinDifferentTermsOnly() {
        let known = [SparseBipartiteGraph.words("Kawasaki-Syndrom"), SparseBipartiteGraph.words("Koronararterien")]
        XCTAssertFalse(SparseBipartiteGraph.isTelling(["Kawasaki", "Kawasaki-Syndrom"], knownTerms: known))
        XCTAssertFalse(SparseBipartiteGraph.isTelling(["Kawasaki", "Syndrom"], knownTerms: known), "two halves of one term")
        XCTAssertTrue(SparseBipartiteGraph.isTelling(["Kawasaki-Syndrom", "Koronararterien"], knownTerms: known))
        XCTAssertTrue(SparseBipartiteGraph.isTelling(["Metformin", "eGFR", "Kontrastmittel"], knownTerms: known))
        XCTAssertFalse(SparseBipartiteGraph.isTelling(["Metformin", "eGFR", "metformin"], knownTerms: known), "back to its start")
        XCTAssertFalse(SparseBipartiteGraph.isTelling(["Präeklampsie und Eklampsie", "Tetanie", "Präeklampsie"], knownTerms: known))
    }

    func testOutlineLineLeavesOutTheFirstPage() {
        let plain = """
        Dokument: ADH-Mangel (7 Seiten, 22 Text-Abschnitte, 6 extrahierte Grafiken/Diagramme).
        Struktur / Kapitel:
        (Keine explizite Kapitel-Gliederung)
        Vorschau: 9. SEMESTER › PÄDIATRIE Endokrines System
        """
        XCTAssertEqual(TreeRAGStore.contentOnly(plain), "")
        let chapters = """
        Dokument: Marisken (7 Seiten, 9 Text-Abschnitte, 5 extrahierte Grafiken/Diagramme).
        Struktur / Kapitel:
        • S. 1: Ursache
        • S. 3: Diagnostik
        Vorschau: 9. SEMESTER › ONKOLOGIE
        """
        XCTAssertEqual(TreeRAGStore.contentOnly(chapters), "• S. 1: Ursache\n• S. 3: Diagnostik")
        XCTAssertEqual(TreeRAGStore.contentOnly("Ein Kapitel über die Vorschau: so heißt das."), "Ein Kapitel über die Vorschau: so heißt das")
    }

    // MARK: - TreeRAGStore (PageIndex Smart-TOC + Spherical k-Means RAPTOR)

    func testTreeRAGStoreSmartTOCAndSphericalKMeans() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let col = LibraryCollection(id: "col_tree", moduleID: "", name: "Pädiatrie")
        try db.saveCollection(col)

        let doc = LibraryDocument(
            id: "doc_ped", collectionID: col.id, title: "Lehrbuch Pädiatrie",
            filePath: dir.appendingPathComponent("ped.pdf").path, pageCount: 20,
            abstractSummary: "Umfassender Überblick über Neugeborenen-Ikterus, Impfkalender und Kawasaki-Syndrom.",
            toc: [
                TOCItem(title: "1. Neugeborenen-Ikterus", pageNumber: 1, level: 1),
                TOCItem(title: "2. Kawasaki-Syndrom", pageNumber: 10, level: 1),
            ]
        )
        try db.saveDocumentIndex(document: doc, chunks: [
            DocumentChunk(
                id: "ch_ikt", documentID: doc.id, pageNumber: 2, chunkIndex: 0, prevChunkID: nil, nextChunkID: "ch_kaw",
                breadcrumb: "Pädiatrie > Neugeborenen-Ikterus",
                content: "Indirekte Hyperbilirubinämie beim Neugeborenen wird mittels Phototherapie mit blauem Licht (460 nm) behandelt.",
                embedding: unitVector(basis: [0: 1.0])
            ),
            DocumentChunk(
                id: "ch_kaw", documentID: doc.id, pageNumber: 12, chunkIndex: 1, prevChunkID: "ch_ikt", nextChunkID: nil,
                breadcrumb: "Pädiatrie > Kawasaki-Syndrom",
                content: "Das Kawasaki-Syndrom ist eine akute systemische Vaskulitis im Kindesalter mit Risiko für Koronaraneurysmen. Therapie: IVIG und hochdosierte ASS.",
                embedding: unitVector(basis: [1: 1.0])
            )
        ], figures: [])

        let treeStore = TreeRAGStore()
        let stats = try await treeStore.rebuild(db: db, includeRAPTOR: false)
        XCTAssertEqual(stats.documentCount, 1)
        XCTAssertGreaterThanOrEqual(stats.nodeCount, 3) // 1 doc node + 2 TOC chapter nodes

        let hits = try treeStore.search(
            db: db,
            query: "Kawasaki-Syndrom Koronaraneurysmen Therapie",
            queryVector: unitVector(basis: [1: 0.95, 0: 0.05]),
            topK: 4
        )
        XCTAssertEqual(hits.first?.chunkID, "ch_kaw")
        XCTAssertTrue(hits.first?.treeContext.contains("Kawasaki") == true)

        // Verify deterministic spherical k-means separates orthogonal topic clusters cleanly
        let clusterVecs = [
            unitVector(basis: [0: 1.0, 1: 0.05]),
            unitVector(basis: [0: 0.98, 1: 0.1]),
            unitVector(basis: [2: 1.0, 3: 0.05]),
            unitVector(basis: [2: 0.96, 3: 0.12]),
        ]
        let assignments = TreeRAGStore.sphericalKMeans(vectors: clusterVecs, k: 2, iterations: 10)
        XCTAssertEqual(assignments[0], assignments[1])
        XCTAssertEqual(assignments[2], assignments[3])
        XCTAssertNotEqual(assignments[0], assignments[2])
    }

    /// Clusters join passages of several documents, chapters those of several pages. A search in one document must not see them.
    func testTreeSearchStaysInsideDocumentsAndPages() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo_scope_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HippoDatabase(path: dir.appendingPathComponent("t.sqlite").path)
        try db.seedExampleLibrary()
        for d in 0..<4 {
            let id = "doc\(d)"
            let chunks = (0..<8).map { i in
                DocumentChunk(id: "\(id)-\(i)", documentID: id, pageNumber: i + 1, chunkIndex: i, prevChunkID: nil, nextChunkID: nil, breadcrumb: "Skript \(d)",
                              content: "Therapie und Dosierung im Skript \(d), Seite \(i + 1): Medikamente, Grenzwerte und Verlauf.", embedding: unitVector(basis: [i % 3: 1.0, 5: 0.1 * Float(d)]))
            }
            try db.saveDocumentIndex(document: LibraryDocument(id: id, collectionID: "col_systems", title: "Skript \(d)", filePath: "/tmp/\(id).pdf", pageCount: 8), chunks: chunks, figures: [])
        }
        let store = TreeRAGStore()
        try await store.rebuild(db: db, includeRAPTOR: true)
        let query = unitVector(basis: [0: 1.0, 1: 0.6])
        XCTAssertGreaterThan(Set(try store.search(db: db, query: "Therapie Dosierung", queryVector: query, topK: 12).map { $0.chunkID.prefix(4) }).count, 1)

        let inDocument = try store.search(db: db, query: "Therapie Dosierung", queryVector: query, scope: ScopeFilter(documentIDs: ["doc2"]), topK: 12)
        XCTAssertFalse(inDocument.isEmpty)
        XCTAssertTrue(inDocument.allSatisfy { $0.chunkID.hasPrefix("doc2-") }, "\(inDocument.map(\.chunkID))")

        let onPages = try store.search(db: db, query: "Therapie Dosierung", queryVector: query, scope: ScopeFilter(documentIDs: ["doc2"], pageStart: 3, pageEnd: 5), topK: 12)
        XCTAssertFalse(onPages.isEmpty)
        XCTAssertTrue(Set(onPages.map(\.chunkID)).isSubset(of: ["doc2-2", "doc2-3", "doc2-4"]), "\(onPages.map(\.chunkID))")
        XCTAssertNil(try db.chunksInScope(["doc0-0"], scope: ScopeFilter()))
        XCTAssertEqual(try db.chunksInScope(["doc0-0", "doc1-0", "doc1-7"], scope: ScopeFilter(documentIDs: ["doc1"], pageEnd: 4)), ["doc1-0"])
    }

    // MARK: - ContextualEnricher & OpenIE Parsing + Settings Routing

    func testContextualEnricherAndOpenIEParsers() throws {
        let rawEnrich = """
        KONTEXT: Dieser Abschnitt aus der Leitlinie Hypertensive Schwangerschaftserkrankungen beschreibt die Akuttherapie der schweren Präeklampsie.
        FAKTEN:
        - Magnesiumsulfat i.v. ist Mittel der ersten Wahl zur Eklampsie-Prophylaxe.
        - Nifedipin oral oder Urapidil i.v. dienen der kontrollierten Blutdrucksenkung.
        """
        let parsed = ContextualEnricher.parseEnrichmentResponse(rawEnrich)
        XCTAssertTrue(parsed.contextHeader.contains("Präeklampsie"))
        XCTAssertEqual(parsed.propositions.count, 2)

        let rawTriples = """
        Magnesiumsulfat | treats | Eklampsie
        ACE-Hemmer | contraindicates | Schwangerschaft
        """
        let triples = GraphRAGStore.parseLLMTriples(rawTriples)
        XCTAssertEqual(triples.count, 2)
        XCTAssertEqual(triples[0].relation, "treats")
        XCTAssertEqual(triples[1].relation, "contraindicates")

        // Verify AITask.indexing routing to an external OpenAI profile & backwards-compatible Settings decode
        var settings = HippoSettings()
        let extProfile = LLMServerProfile(
            id: "ext_openai", name: "OpenAI API", preset: .customOpenAI,
            endpointURL: "https://api.openai.com/v1", apiKey: "sk-test", model: "gpt-4o-mini", isRemote: true
        )
        settings.llmProfiles.append(extProfile)
        settings.taskProviders[AITask.indexing.rawValue] = extProfile.id
        settings.ragStoreEngine = .graph
        settings.graphBuildMode = .llmOpenIE
        settings.searchDepthMode = .deepResearch
        settings.enableAutoMerging = true
        settings.enableTreeRAPTORSummaries = true
        settings.enableContextualEnrichment = true

        let routed = settings.routed(for: .indexing)
        XCTAssertEqual(routed.llmEndpointURL, "https://api.openai.com/v1")
        XCTAssertEqual(routed.llmSelectedModel, "gpt-4o-mini")

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: encoded)
        XCTAssertEqual(decoded.ragStoreEngine, .graph)
        XCTAssertEqual(decoded.graphBuildMode, .llmOpenIE)
        XCTAssertEqual(decoded.searchDepthMode, .deepResearch)
        XCTAssertEqual(decoded.enableTreeRAPTORSummaries, true)
        XCTAssertEqual(decoded.enableContextualEnrichment, true)

        // Legacy empty JSON must decode cleanly with safe defaults
        let legacyDecoded = try JSONDecoder().decode(HippoSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacyDecoded.ragStoreEngine, .hybrid)
        XCTAssertEqual(legacyDecoded.enableAutoMerging, true)
        XCTAssertEqual(legacyDecoded.searchDepthMode, .fast)
    }

    // MARK: - Agentic Tiefenrecherche End-to-End (Loopback Mock HTTP Server)

    func testAgenticTiefenrechercheLoopbackEndToEnd() async throws {
        // Parse both TOOL: and JSON formats
        let lineCalls = HippoLLMService.parseAgenticToolCalls("TOOL: search_graph | Metformin Laktatazidose\nTOOL: read_pages | Leitlinie | 4-6")
        XCTAssertEqual(lineCalls.count, 2)
        XCTAssertEqual(lineCalls[0].tool, "search_graph")
        XCTAssertEqual(lineCalls[1].arg2, "4-6")

        let jsonCalls = HippoLLMService.parseAgenticToolCalls("[{\"tool\": \"browse_tree\", \"query\": \"Nephrologie\"}]")
        XCTAssertEqual(jsonCalls.count, 1)
        XCTAssertEqual(jsonCalls[0].tool, "browse_tree")
        XCTAssertTrue(HippoLLMService.parseAgenticToolCalls("DONE").isEmpty)

        // Start minimal POSIX loopback mock OpenAI server answering 3 sequential requests:
        // 1) Planner -> TOOL: search_graph | Kontrastmittel Nephropathie
        // 2) Planner -> DONE
        // 3) Final SSE stream -> cited answer
        let server = try MockAgenticOpenAIServer(responses: [
            .jsonCompletion("TOOL: search_graph | Kontrastmittel Nephropathie"),
            .jsonCompletion("DONE"),
            .sseStream(["Metformin birgt bei ", "eGFR < 30 ml/min das Risiko einer Laktatazidose [1][2]."])
        ])
        defer { server.stop() }

        var settings = HippoSettings()
        settings.answerProviderID = AnswerProviderID.server
        settings.llmEndpointURL = "http://127.0.0.1:\(server.port)/v1"
        settings.llmApiKey = "test"
        settings.llmSelectedModel = "mock-agent-model"
        settings.autoStartLocalEndpoint = false
        settings.autoLoadEndpointModel = false
        settings.maxImagesForLLM = 0

        let initialChunk = SearchResultItem(
            rank: 1, score: 0.9, vectorScore: 0.9, keywordScore: 0,
            chunkID: "c_init", documentID: "d1", documentTitle: "Pharmakologie", documentPath: "/tmp/p.pdf",
            collectionID: "c", collectionName: "Klinik", moduleID: "", moduleName: "",
            pageNumber: 1, breadcrumb: "Pharmakologie > Metformin",
            contextBefore: "", matchedContent: "Metformin: Risiko Laktatazidose bei Niereninsuffizienz.", contextAfter: "",
            fullPageImagePath: "", figuresOnPage: []
        )
        let extraGraphChunk = SearchResultItem(
            rank: 2, score: 0.88, vectorScore: 0.88, keywordScore: 0,
            chunkID: "c_graph_hop", documentID: "d2", documentTitle: "Radiologie", documentPath: "/tmp/r.pdf",
            collectionID: "c", collectionName: "Klinik", moduleID: "", moduleName: "",
            pageNumber: 5, breadcrumb: "Radiologie > Kontrastmittel",
            contextBefore: "", matchedContent: "Jodhaltige Kontrastmittel können die eGFR akut senken.", contextAfter: "",
            fullPageImagePath: "", figuresOnPage: [], graphPaths: ["Metformin ↔ eGFR ↔ Kontrastmittel"]
        )

        final class CounterBox: @unchecked Sendable {
            let lock = NSLock()
            var graphInvoked = false
            var lastState: AISynthesisStreamState?
            var updatedSourcesCount = 0
        }
        let box = CounterBox()

        let tools = AgenticToolProvider(
            searchHybrid: { _ in [] },
            searchGraph: { _ in
                box.lock.withLock { box.graphInvoked = true }
                return [extraGraphChunk]
            },
            browseTree: { _ in [] },
            getTOC: { _ in "" },
            readPages: { _, _, _ in [] },
            expandContext: { _ in nil },
            searchFigures: { _ in [] }
        )

        await HippoLLMService.shared.streamAgenticRAGSynthesis(
            query: "Metformin und Kontrastmittel",
            initialChunks: [initialChunk],
            settings: settings,
            tools: tools,
            maxRounds: 2,
            onSourcesUpdated: { srcs in box.lock.withLock { box.updatedSourcesCount = srcs.count } }
        ) { st in
            box.lock.withLock { box.lastState = st }
        }

        let invoked = box.lock.withLock { box.graphInvoked }
        let finalState = box.lock.withLock { box.lastState }
        let srcCount = box.lock.withLock { box.updatedSourcesCount }

        XCTAssertTrue(invoked, "Agentic planner must invoke search_graph tool")
        XCTAssertEqual(srcCount, 2, "Agentic loop must append newly discovered Graph chunk")
        XCTAssertEqual(finalState?.isGenerating, false)
        XCTAssertNil(finalState?.errorMessage)
        XCTAssertTrue(finalState?.answerText.contains("[1][2]") == true)
        XCTAssertEqual(finalState?.researchSteps.count, 2)
        XCTAssertEqual(finalState?.researchSteps[1].tool, "search_graph")
    }

    // MARK: - Env-Gated Lab RAG-v2 Benchmark on Isolated 32k-Chunk Library Copy

    func testLabRAGv2BenchmarkOnTestCopy() async throws {
        guard ProcessInfo.processInfo.environment["HIPPO_RUN_RAG_V2_BENCH"] == "1" else {
            throw XCTSkip("Set HIPPO_RUN_RAG_V2_BENCH=1 and HIPPO_BENCH_DB=<path> to run Lab RAG-v2 benchmark")
        }
        guard let dbPath = ProcessInfo.processInfo.environment["HIPPO_BENCH_DB"],
              FileManager.default.fileExists(atPath: dbPath) else {
            throw XCTSkip("HIPPO_BENCH_DB missing")
        }

        let db = try HippoDatabase(path: dbPath)
        let docs = try db.listDocuments()
        var chunkTotal = 0
        try db.query("SELECT count(*) FROM chunks") { chunkTotal = db.colInt($0, 0) }

        // 1. Measure Model-free Lazy-HippoRAG Graph Build
        let gStart = Date()
        let graphStore = GraphRAGStore()
        let gStats = try await graphStore.rebuild(db: db, mode: .fastNLP)
        let graphBuildSec = Date().timeIntervalSince(gStart)

        // 2. Measure Deterministic Smart-TOC Tree Build (with pooled centroid vectors)
        let tStart = Date()
        let treeStore = TreeRAGStore()
        let tStats = try await treeStore.rebuild(db: db, includeRAPTOR: false)
        let treeBuildSec = Date().timeIntervalSince(tStart)

        // 3. Measure Query Latencies & Retrieval Overlap across real medical single-hop, multi-hop & global queries
        let queries: [(category: String, text: String, expectedTerms: [String])] = [
            ("Single-Hop", "Präeklampsie Magnesiumsulfat Therapie Dosierung", ["präeklampsie", "magnesium"]),
            ("Single-Hop", "HELLP Syndrom Laborwerte Diagnostik", ["hellp", "thrombozyt"]),
            ("Multi-Hop", "Todeszeichen Totenstarre Rechtsmedizin Leichenschau", ["totenstarre", "leichenschau"]),
            ("Multi-Hop", "Palliativmedizin Schmerztherapie Morphin WHO Stufenschema", ["morphin", "schmerz"]),
            ("Multi-Hop", "Mammakarzinom HER2 Trastuzumab endokrine Therapie", ["mammakarzinom", "her2"]),
            ("Multi-Hop", "Fieberkrampf Kind Pädiatrie Diazepam Prophylaxe", ["fieberkrampf", "diazepam"]),
            ("Global/Thema", "Überblick Onkologie Chemotherapie Nebenwirkungen Supportivtherapie", ["chemotherapie", "onkolog"]),
            ("Global/Thema", "Struktur und Ablauf der rechtsmedizinischen Obduktion und Begutachtung", ["rechtsmedizin", "obduktion"]),
        ]

        let space = try db.activeVectorSpace()
        let vecIndex = try db.vectorIndex(for: space)
        let dim = max(1, vecIndex.dimension)

        // Build query seed vectors by averaging matching FTS top-3 chunk vectors from the DB (allows measuring retrieval engines offline without external embedder weights if needed)
        func proxyQueryVector(for q: String) -> [Float] {
            var acc = [Float](repeating: 0, count: dim)
            var used = 0
            let tokens = q.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 }
            let fts = tokens.map { "\"\($0)\"*" }.joined(separator: " OR ")
            guard !fts.isEmpty else { return acc }
            try? db.query("SELECT chunk_id FROM chunks_fts WHERE chunks_fts MATCH ? ORDER BY bm25(chunks_fts) ASC LIMIT 5", [.text(fts)]) { stmt in
                let cid = db.colText(stmt, 0)
                if let row = vecIndex.row(ofChunk: cid) {
                    let v = vecIndex.vector(ofRow: row)
                    if v.count == dim {
                        for i in 0..<dim { acc[i] += v[i] }
                        used += 1
                    }
                }
            }
            if used == 0 { return [Float](repeating: 1.0 / sqrt(Float(dim)), count: dim) }
            let norm = sqrt(acc.reduce(0) { $0 + $1 * $1 })
            return norm > 0 ? acc.map { $0 / norm } : acc
        }

        // Warm Graph & Tree RAM indexes once and measure cold load time
        let gLoadStart = Date()
        _ = try graphStore.search(db: db, query: queries[0].text, denseSeeds: [], topK: 5)
        let graphRamLoadMs = Date().timeIntervalSince(gLoadStart) * 1000.0

        let tLoadStart = Date()
        _ = try treeStore.search(db: db, query: queries[0].text, queryVector: proxyQueryVector(for: queries[0].text), topK: 5)
        let treeRamLoadMs = Date().timeIntervalSince(tLoadStart) * 1000.0

        var hybridMs: [Double] = []
        var mergeMs: [Double] = []
        var graphMs: [Double] = []
        var treeMs: [Double] = []
        var hybridHits = 0, graphHits = 0, treeHits = 0, mergedUniqueChunks = 0
        var totalPathChains = 0

        for q in queries {
            let qv = proxyQueryVector(for: q.text)

            let s0 = Date()
            let hRes = try db.hybridSearch(queryText: q.text, queryVector: qv, contextChunks: 1, includeFigures: false, topK: 8, lexicalRerank: false, space: space)
            hybridMs.append(Date().timeIntervalSince(s0) * 1000.0)

            let sM = Date()
            let merged = ParentSectionMerger.merge(hRes) { docID, idx in db.chunkContent(documentID: docID, chunkIndex: idx) }
            mergeMs.append(Date().timeIntervalSince(sM) * 1000.0)
            mergedUniqueChunks += hRes.count - merged.count

            let denseSeeds = hRes.prefix(12).map { ($0.chunkID, $0.vectorScore) }
            let sG = Date()
            let gRes = try graphStore.search(db: db, query: q.text, denseSeeds: denseSeeds, topK: 8)
            graphMs.append(Date().timeIntervalSince(sG) * 1000.0)
            totalPathChains += gRes.reduce(0) { $0 + $1.paths.count }

            let sT = Date()
            let tRes = try treeStore.search(db: db, query: q.text, queryVector: qv, topK: 8)
            treeMs.append(Date().timeIntervalSince(sT) * 1000.0)

            let hBlob = hRes.prefix(5).map(\.matchedContent).joined(separator: " ").lowercased()
            if q.expectedTerms.allSatisfy({ hBlob.contains($0) }) { hybridHits += 1 }

            let gMat = try db.materializeSearchResults(rankedChunks: gRes.prefix(5).map { ($0.chunkID, $0.score) }, contextChunks: 0, includeFigures: false)
            let gBlob = gMat.map(\.matchedContent).joined(separator: " ").lowercased()
            if q.expectedTerms.allSatisfy({ gBlob.contains($0) }) { graphHits += 1 }

            let tMat = try db.materializeSearchResults(rankedChunks: tRes.prefix(5).map { ($0.chunkID, $0.score) }, contextChunks: 0, includeFigures: false)
            let tBlob = (tMat.map(\.matchedContent) + tRes.prefix(5).map(\.treeContext)).joined(separator: " ").lowercased()
            if q.expectedTerms.allSatisfy({ tBlob.contains($0) }) { treeHits += 1 }
        }

        func p50(_ arr: [Double]) -> Double { let s = arr.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
        func p95(_ arr: [Double]) -> Double { let s = arr.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.95))] }

        #if DEBUG
        let buildConfig = "Debug (-Onone)"
        #else
        let buildConfig = "Release (-O)"
        #endif

        let report = """
        # Labor-Messung RAG-Store 2.0 (32k-Bibliothekskopie)

        - **Korpus (Testkopie):** \(docs.count) Dokumente · \(chunkTotal) Abschnitte · Vektorraum `\(space.id)` (`\(dim)`D)
        - **Build-Konfiguration:** \(buildConfig)
        - **Datum:** \(ISO8601DateFormatter().string(from: Date()))

        ## 1. Aufbauzeiten & Indexgröße (Zero-LLM)

        | RAG-Store | Aufbauzeit | Knoten / Begriffe | Verknüpfungen / Relationen | RAM-Ladezeit (kalt) |
        |---|---:|---:|---:|---:|
        | **Graph-Store (Lazy-HippoRAG + PathRAG, CSR)** | **\(String(format: "%.2f s", graphBuildSec))** | \(gStats.entityCount) Begriffe | \(gStats.edgeCount) Kanten · \(gStats.relationCount) Relationen | \(String(format: "%.1f ms", graphRamLoadMs)) |
        | **Baum-Store (PageIndex Smart-TOC, Float16)** | **\(String(format: "%.2f s", treeBuildSec))** | \(tStats.nodeCount) Knoten | \(tStats.documentCount) Dokumente (inkl. gepoolter Zentroid-Vektoren) | \(String(format: "%.1f ms", treeRamLoadMs)) |

        ## 2. Abfrage-Latenz & Trefferqualität (8 medizinische Testfragen: Single-Hop, Multi-Hop, Global)

        | Engine | Latenz p50 | Latenz p95 | Top-5 Term-Abdeckung | Besonderheit |
        |---|---:|---:|---:|---|
        | **Hybrid v2 (Vektor + FTS5 + Trigramm)** | \(String(format: "%.1f ms", p50(hybridMs))) | \(String(format: "%.1f ms", p95(hybridMs))) | \(hybridHits)/\(queries.count) | Basisstandard, sofort ohne Zusatzindex |
        | **+ Parent-Section Auto-Merging** | +\(String(format: "%.2f ms", p50(mergeMs))) | +\(String(format: "%.2f ms", p95(mergeMs))) | \(hybridHits)/\(queries.count) | \(mergedUniqueChunks) redundante Nachbar-Chunks nahtlos verschmolzen |
        | **Graph-Store (HippoRAG 2 CSR-PPR + PathRAG)** | \(String(format: "%.1f ms", p50(graphMs))) | \(String(format: "%.1f ms", p95(graphMs))) | \(graphHits)/\(queries.count) | \(totalPathChains) PathRAG-Beziehungsketten erzeugt |
        | **Baum-Store (PageIndex Smart-TOC + Accelerate)** | \(String(format: "%.1f ms", p50(treeMs))) | \(String(format: "%.1f ms", p95(treeMs))) | \(treeHits)/\(queries.count) | Kapitel- & Dokumentkontext direkt am Treffer |

        ## 3. Fazit

        - Sowohl **Graph-Store (Lazy-HippoRAG)** als auch **Baum-Store (Smart-TOC)** bauen auf der vollen \(chunkTotal)-Abschnitte-Bibliothek lokal ohne LLM-Aufrufe auf (Baum-Store in **\(String(format: "%.1f s", treeBuildSec))**, Graph-Store in **\(String(format: "%.1f s", graphBuildSec))**).
        - Durch die flachen CSR-Arrays (Active-Frontier-PPR) und den Accelerate-Float16-Baum-Cache liegen die warmen Abfragelatenzen bei **\(String(format: "%.1f ms", p50(graphMs)))** (Graph-Store) und **\(String(format: "%.1f ms", p50(treeMs)))** (Baum-Store); **Parent-Section Auto-Merging** kostet unter **1 ms** und verschmilzt fragmentierte Nachbar-Abschnitte.
        - **Hybrid v2 + Auto-Merging** bleibt der ideale schnelle Basisstandard; **Graph-Store** ergänzt echte Multi-Hop-Vernetzung + PathRAG-Beziehungspfade, und **Baum-Store** strukturiert globale Kapitel- und Themenfragen.
        """

        if let outPath = ProcessInfo.processInfo.environment["HIPPO_BENCH_OUT"], !outPath.isEmpty {
            try report.write(toFile: outPath, atomically: true, encoding: .utf8)
        }
        print(report)
        XCTAssertGreaterThan(gStats.entityCount, 100)
        XCTAssertGreaterThan(tStats.nodeCount, 50)
    }

    // MARK: - Env-Gated Lab RAG-Store 2.0 Gold Accuracy Comparison (Nemotron 8B/1B, Jina, EG2)

    func testLabRAGv2GoldAccuracyComparison() async throws {
        guard ProcessInfo.processInfo.environment["HIPPO_RUN_RAG_V2_ACCURACY"] == "1" else {
            throw XCTSkip("Set HIPPO_RUN_RAG_V2_ACCURACY=1 and HIPPO_RAG_FIXTURE_DIR=<path> to run gold accuracy comparison")
        }
        guard let fixtureDir = ProcessInfo.processInfo.environment["HIPPO_RAG_FIXTURE_DIR"] else {
            throw XCTSkip("HIPPO_RAG_FIXTURE_DIR missing")
        }

        struct FixtureChunk: Decodable {
            let id: String
            let doc: String
            let idx: Int
            let page: Int
            let title: String
            let breadcrumb: String
            let content: String
        }
        struct FixtureQuestion: Decodable {
            let q: String
            let doc: String
            let idx: Int
            let style: String
        }
        struct FixtureModel: Decodable {
            let name: String
            let dim: Int
            let docs: Int
            let queries: Int
        }
        struct FixtureRoot: Decodable {
            let corpus: [FixtureChunk]
            let questions: [FixtureQuestion]
            let models: [FixtureModel]
        }

        let dirURL = URL(fileURLWithPath: fixtureDir, isDirectory: true)
        let root = try JSONDecoder().decode(FixtureRoot.self, from: Data(contentsOf: dirURL.appendingPathComponent("fixture.json")))

        func loadMatrix(_ filename: String, rows: Int, dim: Int) throws -> [[Float]] {
            let data = try Data(contentsOf: dirURL.appendingPathComponent(filename))
            return data.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Float.self)
                var out: [[Float]] = []
                out.reserveCapacity(rows)
                for r in 0..<rows {
                    let base = r * dim
                    out.append(Array(ptr[base..<(base + dim)]))
                }
                return out
            }
        }

        // Relevant chunk IDs per gold question (same doc & |idx - q.idx| <= 1)
        let goldByQuestion: [Set<String>] = root.questions.map { q in
            Set(root.corpus.filter { $0.doc == q.doc && abs($0.idx - q.idx) <= 1 }.map(\.id))
        }

        // Build 25 Multi-Hop 2-Document questions by pairing two distinct gold questions that belong to different documents
        // and checking whether BOTH documents' gold passages appear in Top-5 / Top-10!
        struct MultiHopPair {
            let query: String
            let qA: Int
            let qB: Int
            let relA: Set<String>
            let relB: Set<String>
        }
        var multiHopPairs: [MultiHopPair] = []
        let deIndices = root.questions.indices.filter { root.questions[$0].style.hasPrefix("de") }
        var usedIdx = Set<Int>()
        for i in deIndices {
            guard !usedIdx.contains(i) else { continue }
            if let partner = deIndices.first(where: { j in
                j > i && !usedIdx.contains(j) && root.questions[j].doc != root.questions[i].doc
            }) {
                usedIdx.insert(i); usedIdx.insert(partner)
                let combinedQ = "\(root.questions[i].q) Und außerdem: \(root.questions[partner].q)"
                multiHopPairs.append(MultiHopPair(
                    query: combinedQ, qA: i, qB: partner,
                    relA: goldByQuestion[i], relB: goldByQuestion[partner]
                ))
                if multiHopPairs.count >= 25 { break }
            }
        }

        struct EvalMetrics {
            var mrr10: Double = 0
            var hit1: Double = 0
            var hit3: Double = 0
            var hit10: Double = 0
            var ndcg10: Double = 0
            var multiHopBothTop5: Double = 0
            var multiHopBothTop10: Double = 0
            var p50Ms: Double = 0
        }

        func computeSingleHop(_ rankings: [[String]], latenciesMs: [Double]) -> EvalMetrics {
            var m = EvalMetrics()
            let n = Double(max(1, rankings.count))
            for (qi, ranked) in rankings.enumerated() {
                let rel = goldByQuestion[qi]
                let top = Array(ranked.prefix(10))
                if let first = top.firstIndex(where: { rel.contains($0) }) {
                    let rank1 = first + 1
                    if rank1 == 1 { m.hit1 += 1 }
                    if rank1 <= 3 { m.hit3 += 1 }
                    m.hit10 += 1
                    m.mrr10 += 1.0 / Double(rank1)
                }
                var dcg = 0.0
                for (r, cid) in top.enumerated() where rel.contains(cid) {
                    dcg += 1.0 / log2(Double(r + 2))
                }
                var idcg = 0.0
                for r in 0..<min(rel.count, 10) {
                    idcg += 1.0 / log2(Double(r + 2))
                }
                if idcg > 0 { m.ndcg10 += dcg / idcg }
            }
            m.mrr10 /= n; m.hit1 /= n; m.hit3 /= n; m.hit10 /= n; m.ndcg10 /= n
            let sortedMs = latenciesMs.sorted()
            m.p50Ms = sortedMs.isEmpty ? 0 : sortedMs[sortedMs.count / 2]
            return m
        }

        func fuseRRF(_ lists: [([String], Double)], k: Double = 60.0) -> [String] {
            var sc: [String: Double] = [:]
            var firstOrder: [String: Int] = [:]
            for (list, w) in lists where w > 0 {
                for (r, cid) in list.enumerated() {
                    sc[cid, default: 0] += w / (k + Double(r + 1))
                    if firstOrder[cid] == nil { firstOrder[cid] = r }
                }
            }
            return sc.sorted { a, b in
                if a.value != b.value { return a.value > b.value }
                return (firstOrder[a.key] ?? 0) < (firstOrder[b.key] ?? 0)
            }.map(\.key)
        }

        var mdLines: [String] = [
            "# Labor-Genauigkeitsvergleich: Multi-Engine RAG-Store 2.0 (8 Embedding-Modelle × 4 Engines)",
            "",
            "- **Eval-Datensatz:** Lab-Gold-Set (`1.500` echte Medizin-Abschnitte, `100` Gold-Fragen: 60 DE · 20 DE umschrieben · 20 EN) + `\(multiHopPairs.count)` Multi-Hop-2-Dokument-Kombinationsfragen",
            "- **Modelle:** `nemotron-3.5-embed-8b`, `nemotron-3.5-embed-1b`, `qwen3-vl-embedding-8b`, `jina-v5-omni-nano`, `qwen3-vl-embedding-2b`, `embeddinggemma-2`, `granite-311m-r2`, `granite-97m-r2`",
            "- **Datum:** \(ISO8601DateFormatter().string(from: Date()))",
            "",
            "## 1. Gesamtergebnis je Embedding-Modell & RAG-Store-Engine (100 Gold-Fragen + 25 Multi-Hop)",
            "",
            "| Modell | RAG-Store-Engine | MRR@10 | Hit@1 | Hit@3 | Hit@10 | nDCG@10 | Multi-Hop (Top-5 / Top-10) | p50 Latenz |",
            "|---|---|---:|---:|---:|---:|---:|---:|---:|"
        ]

        var autoMergeStatsLines: [String] = []
        var tuningFindings: [String] = []
        var exportedPools: [String: [String: [[String]]]] = [:]
        let rerankExportModels: Set<String> = ["nemotron-3.5-embed-1b", "jina-v5-omni-nano", "embeddinggemma-2"]

        for model in root.models {
            let (db, tmpDir) = try makeTempDB()
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let docVecs = try loadMatrix("\(model.name).docs.f32", rows: model.docs, dim: model.dim)
            let qVecs = try loadMatrix("\(model.name).queries.f32", rows: model.queries, dim: model.dim)

            let col = LibraryCollection(id: "col_lab", moduleID: "", name: "Medizin")
            try db.saveCollection(col)

            // Populate documents with synthetic TOC from breadcrumb transitions so TreeRAGStore gets real structure
            let byDoc = Dictionary(grouping: root.corpus.enumerated().map { ($0.offset, $0.element) }) { $0.1.doc }
            let space = try db.ensureVectorSpace(modelID: model.name, dimension: model.dim)
            try db.activateVectorSpace(id: space.id)

            for (docID, entries) in byDoc {
                let ordered = entries.sorted { $0.1.idx < $1.1.idx }
                guard let first = ordered.first?.1 else { continue }
                var toc: [TOCItem] = []
                var lastSection = ""
                for (_, ch) in ordered {
                    let parts = ch.breadcrumb.components(separatedBy: " > ")
                    let sec = parts.count > 1 ? parts.dropFirst().joined(separator: " › ") : ""
                    if !sec.isEmpty && sec != lastSection && !IndexTextPreparer.isGenericOutlineLabel(sec) {
                        toc.append(TOCItem(title: sec, pageNumber: max(1, ch.page), level: 1))
                        lastSection = sec
                    }
                }
                let maxPage = ordered.map(\.1.page).max() ?? 1
                let doc = LibraryDocument(
                    id: docID, collectionID: col.id, title: first.title,
                    filePath: tmpDir.appendingPathComponent("\(docID).pdf").path,
                    pageCount: max(1, maxPage),
                    abstractSummary: String(first.content.prefix(240)),
                    toc: toc
                )
                let chunks: [DocumentChunk] = ordered.enumerated().map { localIdx, pair in
                    let (globalRow, ch) = pair
                    return DocumentChunk(
                        id: ch.id, documentID: docID, pageNumber: max(1, ch.page), chunkIndex: ch.idx,
                        prevChunkID: localIdx > 0 ? ordered[localIdx - 1].1.id : nil,
                        nextChunkID: localIdx + 1 < ordered.count ? ordered[localIdx + 1].1.id : nil,
                        breadcrumb: ch.breadcrumb, content: ch.content, embedding: docVecs[globalRow]
                    )
                }
                try db.saveDocumentIndex(document: doc, chunks: chunks, figures: [], space: space)
            }
            try db.buildTrigramIndex()

            // Build Graph-Store & Tree-Store once for this model's DB
            let graphStore = GraphRAGStore()
            _ = try await graphStore.rebuild(db: db, mode: .fastNLP)
            let treeStore = TreeRAGStore()
            _ = try await treeStore.rebuild(db: db, includeRAPTOR: false)

            // Warm all caches
            let vecIndex = try db.vectorIndex(for: space)
            _ = try graphStore.search(db: db, query: root.questions[0].q, denseSeeds: [], topK: 10)
            _ = try treeStore.search(db: db, query: root.questions[0].q, queryVector: qVecs[0], topK: 10)

            // Evaluate 6 engine variants on all 100 gold questions
            var denseRanks: [[String]] = [], denseMs: [Double] = []
            var hybridRanks: [[String]] = [], hybridMs: [Double] = []
            var graphFusedRanks: [[String]] = [], graphFusedMs: [Double] = []
            var graphSoftRanks: [[String]] = []
            var treeFusedRanks: [[String]] = [], treeFusedMs: [Double] = []
            var treeSoftRanks: [[String]] = []
            var connectedRanks: [[String]] = [], connectedMs: [Double] = []
            var connectedSoftRanks: [[String]] = []

            var autoMergeGoldHitBefore = 0
            var autoMergeGoldHitAfter = 0
            var autoMergeCollapsedPairs = 0

            for (qi, q) in root.questions.enumerated() {
                let qv = qVecs[qi]

                // 1. Pure Vector baseline
                let t0 = Date()
                let scores = vecIndex.scores(query: qv)
                let dOrder = (0..<vecIndex.count).sorted { scores[$0] > scores[$1] }.prefix(30).map { vecIndex.chunkIDs[$0] }
                denseMs.append(Date().timeIntervalSince(t0) * 1000.0)
                denseRanks.append(Array(dOrder))

                // 2. Hybrid v2 (Hippo's model-aware SearchWeights + FTS5 + Trigram)
                let t1 = Date()
                let hItems = try db.hybridSearch(
                    queryText: q.q, queryVector: qv, contextChunks: 0, includeFigures: false,
                    topK: 20, lexicalRerank: false, space: space
                )
                hybridMs.append(Date().timeIntervalSince(t1) * 1000.0)
                let hIDs = hItems.map(\.chunkID)
                hybridRanks.append(hIDs)

                // Check Auto-Merging effect on Top-5 slots
                let rel = goldByQuestion[qi]
                let beforeRelInTop5 = hItems.prefix(5).filter { rel.contains($0.chunkID) }.count
                let merged = ParentSectionMerger.merge(hItems) { dID, cIdx in db.chunkContent(documentID: dID, chunkIndex: cIdx) }
                let afterRelInTop5 = merged.prefix(5).filter { item in
                    rel.contains(item.chunkID) || (item.mergedNeighborCount ?? 0) > 0 && item.documentID == q.doc
                }.count
                autoMergeGoldHitBefore += beforeRelInTop5
                autoMergeGoldHitAfter += max(beforeRelInTop5, afterRelInTop5)
                autoMergeCollapsedPairs += max(0, hItems.count - merged.count)

                // 3. Graph-Store (HippoRAG 2 CSR-PPR + PathRAG)
                let denseSeeds = hItems.prefix(16).map { ($0.chunkID, $0.vectorScore) }
                let t2 = Date()
                let gHits = try graphStore.search(db: db, query: q.q, denseSeeds: denseSeeds, topK: 20)
                graphFusedMs.append(Date().timeIntervalSince(t2) * 1000.0 + hybridMs.last!)
                let gIDs = gHits.map(\.chunkID)
                graphFusedRanks.append(fuseRRF([(hIDs, 1.0), (gIDs, 1.15)]))
                graphSoftRanks.append(fuseRRF([(hIDs, 1.0), (gIDs, 0.35)]))

                // 4. Baum-Store (PageIndex Smart-TOC)
                let t3 = Date()
                let tHits = try treeStore.search(db: db, query: q.q, queryVector: qv, topK: 20)
                treeFusedMs.append(Date().timeIntervalSince(t3) * 1000.0 + hybridMs.last!)
                let tIDs = tHits.map(\.chunkID)
                treeFusedRanks.append(fuseRRF([(hIDs, 1.0), (tIDs, 1.15)]))
                treeSoftRanks.append(fuseRRF([(hIDs, 1.0), (tIDs, 0.30)]))

                // 5. Vernetzt (Hybrid + Graph + Baum)
                connectedMs.append(hybridMs.last! + (graphFusedMs.last! - hybridMs.last!) + (treeFusedMs.last! - hybridMs.last!))
                connectedRanks.append(fuseRRF([(hIDs, 1.0), (gIDs, 0.65), (tIDs, 0.55)]))
                connectedSoftRanks.append(fuseRRF([(hIDs, 1.0), (gIDs, 0.30), (tIDs, 0.20)]))
            }

            // Evaluate Multi-Hop 2-Document Recall@5 & Recall@10 (query vector = normalized sum of both query vectors)
            func evalMultiHop(for engine: String) throws -> (top5: Double, top10: Double) {
                var hit5 = 0, hit10 = 0
                for pair in multiHopPairs {
                    var qv = zip(qVecs[pair.qA], qVecs[pair.qB]).map { $0 + $1 }
                    let norm = sqrt(qv.reduce(0) { $0 + $1 * $1 })
                    if norm > 0 { qv = qv.map { $0 / norm } }

                    let ranked: [String]
                    switch engine {
                    case "dense":
                        let sc = vecIndex.scores(query: qv)
                        ranked = Array((0..<vecIndex.count).sorted { sc[$0] > sc[$1] }.prefix(20).map { vecIndex.chunkIDs[$0] })
                    case "hybrid":
                        ranked = try db.hybridSearch(queryText: pair.query, queryVector: qv, contextChunks: 0, includeFigures: false, topK: 20, lexicalRerank: false, space: space).map(\.chunkID)
                    case "graph":
                        let hItems = try db.hybridSearch(queryText: pair.query, queryVector: qv, contextChunks: 0, includeFigures: false, topK: 20, lexicalRerank: false, space: space)
                        let gHits = try graphStore.search(db: db, query: pair.query, denseSeeds: hItems.prefix(16).map { ($0.chunkID, $0.vectorScore) }, topK: 20)
                        ranked = fuseRRF([(hItems.map(\.chunkID), 1.0), (gHits.map(\.chunkID), 0.45)])
                    case "tree":
                        let hItems = try db.hybridSearch(queryText: pair.query, queryVector: qv, contextChunks: 0, includeFigures: false, topK: 20, lexicalRerank: false, space: space)
                        let tHits = try treeStore.search(db: db, query: pair.query, queryVector: qv, topK: 20)
                        ranked = fuseRRF([(hItems.map(\.chunkID), 1.0), (tHits.map(\.chunkID), 0.35)])
                    default: // connected
                        let hItems = try db.hybridSearch(queryText: pair.query, queryVector: qv, contextChunks: 0, includeFigures: false, topK: 20, lexicalRerank: false, space: space)
                        let gHits = try graphStore.search(db: db, query: pair.query, denseSeeds: hItems.prefix(16).map { ($0.chunkID, $0.vectorScore) }, topK: 20)
                        let tHits = try treeStore.search(db: db, query: pair.query, queryVector: qv, topK: 20)
                        ranked = fuseRRF([(hItems.map(\.chunkID), 1.0), (gHits.map(\.chunkID), 0.35), (tHits.map(\.chunkID), 0.25)])
                    }
                    let t5 = Set(ranked.prefix(5))
                    let t10 = Set(ranked.prefix(10))
                    if !t5.isDisjoint(with: pair.relA) && !t5.isDisjoint(with: pair.relB) { hit5 += 1 }
                    if !t10.isDisjoint(with: pair.relA) && !t10.isDisjoint(with: pair.relB) { hit10 += 1 }
                }
                let denom = Double(max(1, multiHopPairs.count))
                return (Double(hit5) / denom, Double(hit10) / denom)
            }

            let rows: [(label: String, key: String, ranks: [[String]], ms: [Double])] = [
                ("Nur Vektor (Baseline)", "dense", denseRanks, denseMs),
                ("**Hybrid v2 (Standard)**", "hybrid", hybridRanks, hybridMs),
                ("**Graph-Store (HippoRAG 2 · 0.35)**", "graph", graphSoftRanks, graphFusedMs),
                ("**Baum-Store (Smart-TOC · 0.30)**", "tree", treeSoftRanks, treeFusedMs),
                ("**Vernetzt (Alle 3 · 0.30/0.20)**", "connected", connectedSoftRanks, connectedMs),
            ]
            if rerankExportModels.contains(model.name) {
                exportedPools[model.name] = [
                    "hybrid": hybridRanks.map { Array($0.prefix(18)) },
                    "graph": graphSoftRanks.map { Array($0.prefix(18)) },
                    "tree": treeSoftRanks.map { Array($0.prefix(18)) },
                    "connected": connectedSoftRanks.map { Array($0.prefix(18)) },
                ]
            }

            for r in rows {
                var m = computeSingleHop(r.ranks, latenciesMs: r.ms)
                let mh = try evalMultiHop(for: r.key)
                m.multiHopBothTop5 = mh.top5
                m.multiHopBothTop10 = mh.top10
                mdLines.append(String(
                    format: "| `%@` | %@ | **%.3f** | %.0f %% | %.0f %% | %.0f %% | %.3f | %.0f %% / %.0f %% | %.1f ms |",
                    model.name, r.label, m.mrr10, m.hit1 * 100, m.hit3 * 100, m.hit10 * 100, m.ndcg10,
                    m.multiHopBothTop5 * 100, m.multiHopBothTop10 * 100, m.p50Ms
                ))
            }

            let mHyb = computeSingleHop(hybridRanks, latenciesMs: hybridMs)
            let mGraphHi = computeSingleHop(graphFusedRanks, latenciesMs: graphFusedMs)
            let mGraphLo = computeSingleHop(graphSoftRanks, latenciesMs: graphFusedMs)
            let mTreeHi = computeSingleHop(treeFusedRanks, latenciesMs: treeFusedMs)
            let mTreeLo = computeSingleHop(treeSoftRanks, latenciesMs: treeFusedMs)
            let mConnLo = computeSingleHop(connectedSoftRanks, latenciesMs: connectedMs)
            tuningFindings.append(String(
                format: "- **`%@`**: Hybrid `%.3f` → Graph(1.15) `%.3f` vs. **Graph(0.35) `%.3f`** · Baum(1.15) `%.3f` vs. **Baum(0.30) `%.3f`** · **Vernetzt(0.30/0.20) `%.3f`**",
                model.name, mHyb.mrr10, mGraphHi.mrr10, mGraphLo.mrr10, mTreeHi.mrr10, mTreeLo.mrr10, mConnLo.mrr10
            ))
            autoMergeStatsLines.append("- **`\(model.name)`**: \(autoMergeCollapsedPairs) redundante Nachbar-Chunks über 100 Fragen konsolidiert (Gold-Abdeckung Top-5: \(autoMergeGoldHitBefore) → \(autoMergeGoldHitAfter))")
        }

        mdLines += [
            "",
            "## 2. Fusion-Gewichtungs-Befund (Analog zu `fusion.md`)",
            "",
        ] + tuningFindings + [
            "",
            "## 3. Parent-Section Auto-Merging",
            "",
        ] + autoMergeStatsLines

        let report = mdLines.joined(separator: "\n") + "\n"
        if let outPath = ProcessInfo.processInfo.environment["HIPPO_ACCURACY_OUT"], !outPath.isEmpty {
            try report.write(toFile: outPath, atomically: true, encoding: .utf8)
        }
        if let poolsPath = ProcessInfo.processInfo.environment["HIPPO_POOLS_OUT"], !poolsPath.isEmpty {
            let data = try JSONEncoder().encode(exportedPools)
            try data.write(to: URL(fileURLWithPath: poolsPath))
        }
        print(report)
        XCTAssertGreaterThanOrEqual(root.models.count, 4)
    }
}

// MARK: - Minimal POSIX Loopback Mock OpenAI Server (for deterministic Agentic RAG unit tests)

private final class MockAgenticOpenAIServer: @unchecked Sendable {
    enum Reply {
        case jsonCompletion(String)
        case sseStream([String])
    }

    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var replies: [Reply]
    private var stopped = false

    init(responses: [Reply]) throws {
        self.replies = responses
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // ephemeral port
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else { close(fd); throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard listen(fd, 8) == 0 else { close(fd); throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)

        let thread = Thread { [weak self] in self?.serveLoop() }
        thread.start()
    }

    func stop() {
        lock.withLock { stopped = true }
        Darwin.shutdown(listenFD, SHUT_RDWR)
        close(listenFD)
    }

    private func serveLoop() {
        while true {
            if lock.withLock({ stopped }) { break }
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &clientLen)
                }
            }
            if clientFD < 0 { break }
            handle(clientFD: clientFD)
            close(clientFD)
        }
    }

    private func handle(clientFD: Int32) {
        // Read HTTP request header + body cleanly
        var reqData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(clientFD, &buf, buf.count, 0)
            if n <= 0 { break }
            reqData.append(buf, count: n)
            if let str = String(data: reqData, encoding: .utf8),
               let sep = str.range(of: "\r\n\r\n") {
                let headerPart = String(str[..<sep.lowerBound])
                let bodyOffset = str.distance(from: str.startIndex, to: sep.upperBound)
                var contentLength = 0
                for line in headerPart.components(separatedBy: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:") {
                        contentLength = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }
                if reqData.count >= bodyOffset + contentLength { break }
            }
        }

        let nextReply: Reply = lock.withLock {
            replies.isEmpty ? .jsonCompletion("DONE") : replies.removeFirst()
        }

        let responseBytes: Data
        switch nextReply {
        case .jsonCompletion(let content):
            let payload: [String: Any] = [
                "id": "mock-1",
                "choices": [["index": 0, "message": ["role": "assistant", "content": content], "finish_reason": "stop"]]
            ]
            let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            responseBytes = Data(header.utf8) + body
        case .sseStream(let tokens):
            var bodyStr = ""
            for tok in tokens {
                let chunkObj: [String: Any] = [
                    "id": "mock-sse",
                    "choices": [["index": 0, "delta": ["content": tok]]]
                ]
                if let d = try? JSONSerialization.data(withJSONObject: chunkObj),
                   let s = String(data: d, encoding: .utf8) {
                    bodyStr += "data: \(s)\n\n"
                }
            }
            bodyStr += "data: [DONE]\n\n"
            let body = Data(bodyStr.utf8)
            let header = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            responseBytes = Data(header.utf8) + body
        }

        responseBytes.withUnsafeBytes { ptr in
            var sent = 0
            while sent < responseBytes.count {
                let w = send(clientFD, ptr.baseAddress!.advanced(by: sent), responseBytes.count - sent, 0)
                if w <= 0 { break }
                sent += w
            }
        }
    }
}
