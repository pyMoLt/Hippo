import AppKit
import Foundation
import PDFKit
import Testing
@testable import HippoApp
@testable import HippoAudio
@testable import HippoCore
@testable import HippoVision

@Suite("Reading progress, study queue & reader chats")
struct ReadingProgressTests {
    static func database() throws -> HippoDatabase {
        let db = try HippoDatabase(path: FileManager.default.temporaryDirectory.appendingPathComponent("hippo-d3-\(UUID().uuidString).sqlite").path)
        try db.saveModule(LibraryModule(id: "m", name: "M", iconName: "x"))
        try db.saveCollection(LibraryCollection(id: "c", moduleID: "m", name: "C"))
        return db
    }

    static func document(_ id: String, pages: Int = 10, hash: String = "") -> LibraryDocument {
        LibraryDocument(id: id, collectionID: "c", title: "Dokument \(id)", filePath: "/tmp/hippo-d3/\(id).pdf", fileHash: hash, pageCount: pages)
    }

    @Test("Status follows reading: unread, in progress, read at 90 % – learned only by the user")
    func statusTransitions() {
        var p = DocumentProgress(documentID: "d", totalPages: 10)
        #expect(p.status == .unread && p.fraction == 0)
        let first = p.markRead(page: 3, seconds: 4.5)
        #expect(first)
        #expect(p.status == .inProgress && p.lastPage == 3)
        let again = p.markRead(page: 3, seconds: 5)
        #expect(!again && p.pagesRead == [3] && p.readSeconds == 9.5)
        for page in [9, 1, 2, 4, 5, 6, 7] { p.markRead(page: page, seconds: 5) }
        #expect(p.pagesRead == [1, 2, 3, 4, 5, 6, 7, 9] && p.status == .inProgress)
        p.markRead(page: 8, seconds: 5)
        #expect(p.status == .read, "9 of 10 pages are 90 %")

        p.setStatus(.learned)
        #expect(p.learnedAt != nil && p.fraction == 1)
        p.markRead(page: 10, seconds: 5)
        #expect(p.status == .learned, "Reading must not change a decision of the user")
        p.setStatus(.reviewAgain)
        p.markRead(page: 1, seconds: 5)
        #expect(p.status == .reviewAgain && p.learnedAt != nil)
        p.setStatus(.unread)
        #expect(p.pagesRead.isEmpty && p.learnedAt == nil && p.readSeconds == 0)
    }

    @Test("Progress, chapters and conversations are stored and read back")
    func storage() throws {
        let db = try Self.database()
        var p = DocumentProgress(documentID: "d", totalPages: 24, zoomScale: 1.25, twoPages: true, paperMode: .sepia)
        p.markRead(page: 12, seconds: 6)
        p.lastTimestamp = 61.5
        try db.saveDocumentProgress(p)
        #expect(try db.documentProgress(id: "d") == p)
        p.setStatus(.learned)
        try db.saveDocumentProgress(p)
        #expect(try db.allDocumentProgress() == ["d": p])

        try db.setSectionProgress(documentID: "d", sectionID: "kap1", status: .learned)
        try db.setSectionProgress(documentID: "d", sectionID: "kap2", status: .read)
        try db.setSectionProgress(documentID: "d", sectionID: "kap2", status: .unread)
        #expect(try db.sectionProgress(documentID: "d") == ["kap1": .learned])

        let anchor = SourceAnchor(index: 1, documentID: "d", documentTitle: "D", pageNumber: 12, excerpt: "Auszug")
        var chat = ReaderChat(id: "chat", documentID: "d", mode: .document, messages: [
            ReaderChatMessage(role: .user, text: "Frage?", mode: .document, page: 12),
            ReaderChatMessage(role: .assistant, text: "Antwort [1]", mode: .document, page: 12, anchors: [anchor]),
        ])
        try db.saveReaderChat(chat)
        chat.messages.append(ReaderChatMessage(role: .user, text: "Und?"))
        try db.saveReaderChat(chat)
        let stored = try #require(try db.readerChats(documentID: "d").first)
        #expect(stored.messages == chat.messages && stored.mode == .document && stored.anchors == [anchor])
    }

    @Test("Re-indexing keeps what was read and learned and only adopts the number of pages")
    func reindexKeepsProgress() throws {
        let db = try Self.database()
        try db.saveDocumentIndex(document: Self.document("d", pages: 10), chunks: [], figures: [])
        var p = DocumentProgress(documentID: "d", totalPages: 10)
        p.markRead(page: 9, seconds: 5)
        p.setStatus(.learned)
        try db.saveDocumentProgress(p)
        try db.saveAnnotation(ReaderAnnotation(id: "a", documentID: "d", pageNumber: 2))

        try db.saveDocumentIndex(document: Self.document("d", pages: 8), chunks: [], figures: [])
        let kept = try #require(try db.documentProgress(id: "d"))
        #expect(kept.status == .learned && kept.pagesRead == [9] && kept.totalPages == 8 && kept.lastPage == 8)
        #expect(try db.listAnnotations(documentID: "d").count == 1)
    }

    @Test("Deleting a document removes its reading state; cards and artifacts keep their source text")
    func deleteCleansUp() throws {
        let db = try Self.database()
        try db.upsertDocument(Self.document("d"))
        try db.saveDocumentProgress(DocumentProgress(documentID: "d", status: .learned))
        try db.setSectionProgress(documentID: "d", sectionID: "x", status: .read)
        try db.saveReaderChat(ReaderChat(documentID: "d"))
        try db.saveStudyCard(StudyCard(id: "k", documentID: "d", sourceTitle: "Dokument d", front: "F", back: "B"))
        let anchor = SourceAnchor(index: 1, documentID: "d", documentTitle: "Dokument d", excerpt: "Wortlaut")
        try db.saveStudyArtifact(StudyArtifact(id: "s", kind: .studySheet, title: "S").withAnchors([anchor]))

        try db.deleteDocument(id: "d")
        #expect(try db.allDocumentProgress().isEmpty)
        #expect(try db.sectionProgress(documentID: "d").isEmpty)
        #expect(try db.readerChats(documentID: "d").isEmpty)
        #expect(try db.listStudyCards().first?.sourceTitle == "Dokument d")
        #expect(try db.studyArtifact(id: "s")?.anchors.first?.excerpt == "Wortlaut")
    }

    @Test("Removing a duplicate file moves highlights, cards and progress to the copy that stays")
    func duplicatesKeepUserData() throws {
        let db = try Self.database()
        try db.upsertDocument(Self.document("alt", hash: "same"))
        try db.upsertDocument(Self.document("neu", hash: "same"))
        for id in ["alt", "neu"] {
            try db.saveAnnotation(ReaderAnnotation(id: "ann-\(id)", documentID: id, pageNumber: 1))
            try db.saveDocumentProgress(DocumentProgress(documentID: id, status: id == "alt" ? .learned : .inProgress,
                                                         pagesRead: id == "alt" ? [1, 2] : [2, 3], totalPages: 10, updatedAt: id == "alt" ? 5 : 9))
        }
        #expect(try db.deduplicateDocuments() == 1)
        let left = try #require(try db.listDocuments().first)
        #expect(try db.listAnnotations(documentID: left.id).count == 2)
        let merged = try #require(try db.documentProgress(id: left.id))
        #expect(merged.pagesRead == [1, 2, 3] && merged.status == .learned)
    }

    @Test("Group progress counts learned documents and the mean of all")
    func groupProgress() {
        let progress = [
            "a": DocumentProgress(documentID: "a", status: .learned, totalPages: 10),
            "b": DocumentProgress(documentID: "b", status: .inProgress, pagesRead: [1, 2, 3, 4, 5], totalPages: 10),
        ]
        let group = GroupProgress(documentIDs: ["a", "b", "c", "d"], progress: progress)
        #expect(group.total == 4 && group.learned == 1 && group.learnedPercent == 25)
        #expect(abs(group.fraction - 0.375) < 0.0001)
        #expect(GroupProgress(documentIDs: [], progress: [:]).fraction == 0)
    }

    @Test("Study queue: learned documents are left out, the round ends when all are done")
    func queueNavigation() {
        var progress: [String: DocumentProgress] = [:]
        func learn(_ id: String) { progress[id] = DocumentProgress(documentID: id, status: .learned) }
        var queue = StudyQueueState(title: "Rechtsmedizin", documentIDs: ["a", "b", "c", "b", "d"], startAt: "b")
        #expect(queue.documentIDs == ["a", "b", "c", "d"] && queue.currentDocumentID == "b")
        learn("b"); learn("c")
        #expect(queue.advanceToUnlearned(progress: progress) == "d")
        learn("d")
        #expect(queue.advanceToUnlearned(progress: progress) == "a", "Continues at the beginning")
        #expect(!queue.hasPrevious && queue.skip() == "b" && queue.previous() == "a")
        learn("a")
        #expect(queue.advanceToUnlearned(progress: progress) == nil)
        var empty = StudyQueueState(title: "", documentIDs: [])
        #expect(empty.currentDocumentID == nil && empty.advanceToUnlearned(progress: [:]) == nil && empty.skip() == nil)
    }

    @Test("Study queue: removed documents disappear and the round goes on at the next one")
    func queueRemoval() {
        var queue = StudyQueueState(title: "", documentIDs: ["a", "b", "c", "d"], startAt: "b")
        queue.remove(["b"])
        #expect(queue.documentIDs == ["a", "c", "d"] && queue.currentDocumentID == "c")
        queue.remove(["c", "d"])
        #expect(queue.currentDocumentID == "a")
        queue.remove(["a"])
        #expect(queue.documentIDs.isEmpty && queue.currentDocumentID == nil)
        queue.remove(["x"])
        #expect(queue.currentIndex == 0)
    }

    @Test("Study queue: orderings keep the current document and can be undone")
    func queueOrdering() {
        let docs = Dictionary(uniqueKeysWithValues: ["a", "b", "c", "d"].map { ($0, Self.document($0)) })
        let progress = [
            "a": DocumentProgress(documentID: "a", status: .learned), "b": DocumentProgress(documentID: "b", status: .reviewAgain),
            "d": DocumentProgress(documentID: "d", status: .inProgress),
        ]
        var queue = StudyQueueState(title: "", documentIDs: ["d", "a", "c", "b"], startAt: "c")
        queue.order(by: .unreadFirst, documents: docs, progress: progress)
        #expect(queue.documentIDs == ["c", "d", "b", "a"] && queue.currentDocumentID == "c")
        queue.order(by: .reviewFirst, documents: docs, progress: progress)
        #expect(queue.documentIDs == ["b", "d", "c", "a"] && queue.currentIndex == 2)
        queue.order(by: .folderOrder, documents: docs, progress: progress)
        #expect(queue.documentIDs == ["a", "b", "c", "d"])
        queue.order(by: .planOrder, documents: docs, progress: progress)
        #expect(queue.documentIDs == ["d", "a", "c", "b"] && queue.currentDocumentID == "c")
        queue.move(from: 3, to: 0)
        #expect(queue.documentIDs == ["b", "d", "a", "c"] && queue.currentDocumentID == "c")
    }
}

@Suite("Context of reader questions & cross references")
struct ReaderContextTests {
    private let passage = ReaderContextBuilder.Passage(
        documentID: "d", documentTitle: "Gynäkologie", documentPath: "/tmp/d.pdf", page: 5, section: "Gestosen",
        pageText: "Seite fünf " + String(repeating: "Inhalt ", count: 100), previousText: "Seite vier Ende", nextText: "Seite sechs Anfang"
    )

    @Test("Current place: selection first, then the page, then its neighbours")
    func passageMode() {
        var p = passage
        #expect(ReaderContextBuilder.passageSources(p).map(\.pageNumber) == [5, 4, 6])
        p.selection = "Markierte Stelle über HELLP"
        let items = ReaderContextBuilder.passageSources(p)
        #expect(items.map(\.pageNumber) == [5, 5, 4, 6])
        #expect(items[0].matchedContent == "Markierte Stelle über HELLP")
        #expect(items.map(\.rank) == [1, 2, 3, 4])
        #expect(Set(items.map(\.chunkID)).count == 4)
        p.selection = ""; p.previousText = ""; p.nextText = ""
        #expect(ReaderContextBuilder.passageSources(p).count == 1)
    }

    @Test("A long page is cut to the budget; of the page before the end is kept")
    func passageBudget() {
        var p = passage
        p.pageText = String(repeating: "Wort ", count: 5000)
        p.previousText = String(repeating: "vorher ", count: 2000) + "ENDE"
        p.nextText = "ANFANG " + String(repeating: "danach ", count: 2000)
        let items = ReaderContextBuilder.passageSources(p, budget: 4000)
        #expect(items.reduce(0) { $0 + $1.matchedContent.count } <= 4000)
        #expect(items.first { $0.pageNumber == 4 }?.matchedContent.hasSuffix("ENDE") == true)
        #expect(items.first { $0.pageNumber == 6 }?.matchedContent.hasPrefix("ANFANG") == true)
    }

    @Test("Known sources keep their number when a conversation goes on")
    func stableNumbers() {
        let first = ReaderContextBuilder.passageSources(passage)
        var later = passage
        later.page = 6
        later.pageText = "Seite sechs vollständig"
        later.previousText = ""
        later.nextText = "Seite sieben"
        let merged = ReaderContextBuilder.merge(ReaderContextBuilder.passageSources(later), into: first)
        #expect(Array(merged.sources.prefix(3)) == first)
        #expect(merged.sources.map(\.pageNumber) == [5, 4, 6, 7] && merged.added == 1)
        #expect(ReaderContextBuilder.merge(first, into: first).added == 0)
    }

    @Test("Only the searching modes have a scope; \"this document\" is limited to it")
    func scopes() {
        #expect(ReaderContextBuilder.searchScope(.passage, documentID: "d", libraryScope: nil) == nil)
        #expect(ReaderContextBuilder.searchScope(.document, documentID: "d", libraryScope: ScopeFilter(documentIDs: ["x"]))?.documentIDs == ["d"])
        #expect(ReaderContextBuilder.searchScope(.library, documentID: "d", libraryScope: ScopeFilter(documentIDs: ["x"]))?.documentIDs == ["x"])
        #expect(ReaderContextBuilder.searchScope(.library, documentID: "d", libraryScope: nil)?.documentIDs == nil)
        #expect(ReaderContextBuilder.instruction(.passage, title: "T", page: 3, hasSelection: true).contains("markierte Stelle"))
        #expect(ReaderContextBuilder.instruction(.passage, title: "T", page: 3, timestamp: 75, hasSelection: false).contains("1:15"))
        #expect(ReaderContextBuilder.instruction(.library, title: "T", page: 3, hasSelection: false).contains("widersprechen"))
    }

    @Test("The page picture is offered only for models that see pictures")
    func visionGate() {
        var s = HippoSettings()
        s.answerProviderID = AnswerProviderID.server
        s.llmSelectedModel = "Qwen3.6-35B-A3B"
        #expect(ReaderContextBuilder.visionIsAvailable(settings: s))
        s.llmSelectedModel = "llama-3.1-8b-instruct"
        #expect(!ReaderContextBuilder.visionIsAvailable(settings: s))
        var profile = LLMModelProfile()
        profile.visionEnabled = true
        s.llmModelProfiles[LLMModelProfile.key(for: "llama-3.1-8b-instruct")] = profile
        #expect(ReaderContextBuilder.visionIsAvailable(settings: s), "An explicit setting of the user counts")
        s.answerProviderID = AnswerProviderID.appleOnDevice
        #expect(!ReaderContextBuilder.visionIsAvailable(settings: s))

        #expect(ReaderContextBuilder.recommendsPicture(pageText: "Kurze Folie", hasFigures: false, hasMarkedArea: false))
        #expect(!ReaderContextBuilder.recommendsPicture(pageText: String(repeating: "Text ", count: 400), hasFigures: true, hasMarkedArea: false))
        #expect(ReaderContextBuilder.recommendsPicture(pageText: String(repeating: "Text ", count: 400), hasFigures: false, hasMarkedArea: true))
    }

    @Test("Transcript window covers 90 seconds before and after")
    func recordingWindow() {
        let segments = (0..<20).map { TranscriptSegment(id: $0, startSeconds: Double($0) * 30, endSeconds: Double($0) * 30 + 29, text: "Satz \($0)") }
        let text = ReaderContextBuilder.recordingWindow(segments: segments, at: 300)
        #expect(!text.contains("Satz 5") && text.contains("Satz 7\n") && text.contains("Satz 13") && !text.contains("Satz 14"))
    }

    @Test("Files outside the library are searched by rare words; without a match the beginning answers")
    func unindexedFile() {
        var p = passage
        p.documentID = ""
        let pages = ["Einleitung zur Vorlesung über Gestosen.", "Magnesiumsulfat wird intravenös gegeben, Antidot ist Calciumgluconat.",
                     "Die Vorlesung endet mit einer Zusammenfassung der Vorlesung."]
        let hits = ReaderContextBuilder.unindexedSources(pages: pages, query: "Welches Antidot gibt es bei Magnesiumsulfat?", passage: p)
        #expect(hits.first?.pageNumber == 2 && hits.first?.matchedContent.contains("Calciumgluconat") == true)
        #expect(ReaderContextBuilder.unindexedSources(pages: pages, query: "Worum geht es?", passage: p).map(\.pageNumber) == [1, 2, 3])
        #expect(ReaderContextBuilder.unindexedSources(pages: ["", " "], query: "x", passage: p).isEmpty)
        let long = ReaderContextBuilder.unindexedSources(pages: [String(repeating: "Ein Satz über Gestosen. ", count: 300)], query: "Gestosen", passage: p)
        #expect(long.count == 6 && Set(long.map(\.chunkID)).count == long.count, "Windows of one page need different ids: \(long.map(\.chunkID))")
    }

    @Test("Image cards: the figure around the areas becomes the picture, masks lie at the same place")
    func occlusionGeometry() {
        let figure = NormalizedRect(x: 0.2, y: 0.3, width: 0.5, height: 0.4)
        let areas = [NormalizedRect(x: 0.3, y: 0.4, width: 0.1, height: 0.05), NormalizedRect(x: 0.5, y: 0.6, width: 0.1, height: 0.05)]
        let crop = ReaderRegion.crop(areas: areas, figures: [figure, NormalizedRect(x: 0, y: 0.9, width: 0.2, height: 0.1)])
        #expect(abs(crop.x - 0.19) < 1e-9 && abs(crop.y - 0.29) < 1e-9 && abs(crop.width - 0.52) < 1e-9 && abs(crop.height - 0.42) < 1e-9)
        let mask = ReaderRegion.masks(areas, in: crop)[0]
        #expect(abs(crop.x + mask.x * crop.width - 0.3) < 1e-9 && abs(crop.y + mask.y * crop.height - 0.4) < 1e-9)
        #expect(abs(mask.width * crop.width - 0.1) < 1e-9)
        // Without a figure the surroundings are shown, never beyond the page.
        let corner = ReaderRegion.crop(areas: [NormalizedRect(x: 0, y: 0, width: 0.1, height: 0.1)], figures: [])
        #expect(corner.x == 0 && corner.y == 0 && corner.width > 0.2 && corner.width <= 1)
    }

    @Test("Rectangles survive the way from the page to the stored form and back")
    func pageCoordinates() throws {
        let page = PDFPage()
        page.setBounds(CGRect(x: 20, y: 10, width: 400, height: 600), for: .mediaBox)
        let rect = CGRect(x: 100, y: 300, width: 80, height: 60)
        let back = ReaderController.rect(ReaderController.normalized(rect, on: page), on: page)
        #expect(abs(back.minX - rect.minX) < 1e-6 && abs(back.minY - rect.minY) < 1e-6 && abs(back.width - rect.width) < 1e-6)
    }

    @Test("Typical terms: words that occur in every document drop out")
    func characteristicTerms() throws {
        let db = try ReadingProgressTests.database()
        for i in 0..<20 {
            let own = i == 0 ? "Phakomatosen Neurofibromatose Neurofibromatose Hamartome" : "Anderes Krankheitsbild"
            try db.saveDocumentIndex(document: ReadingProgressTests.document("d\(i)"),
                                     chunks: [chunk("k\(i)", "d\(i)", page: 1, text: "Prüfungsrelevanz Lesezeit Lesezeit Lesezeit \(own)", vector: [1, 0, 0])], figures: [])
        }
        let terms = CrossReferenceRadar.characteristicTerms(db: db, texts: ["Lesezeit Lesezeit Lesezeit Prüfungsrelevanz Phakomatosen NEUROFIBROMATOSE Neurofibromatose Hamartome"], limit: 10)
        #expect(Set(terms) == ["Neurofibromatose", "Phakomatosen", "Hamartome"], "\(terms)")
    }

    @Test("Heatmap counts read and learned documents as worked on")
    func heatmap() {
        let documents = ["a", "b", "c", "d"].map { ReadingProgressTests.document($0) }
        let progress = ["a": DocumentProgress(documentID: "a", status: .learned), "b": DocumentProgress(documentID: "b", status: .read),
                        "c": DocumentProgress(documentID: "c", status: .unread, lastPage: 1)]
        let row = ExamQuestionImportService.buildCoverageHeatmap(collections: [LibraryCollection(id: "c", moduleID: "m", name: "C")], documents: documents,
                                                                 cards: [], highlights: [], mistakes: [], progress: progress)[0]
        #expect(row.touchedDocuments == 2 && row.learnedDocuments == 1 && row.readDocuments == 1)
        #expect(row.untouchedDocuments.map(\.id) == ["c", "d"])
    }

    @Test("A mark that ends within a word takes the whole word")
    func wholeWords() {
        let text = "Die Oberbauchschmerzen können den Laborwertveränderungen vorausgehen." as NSString
        func expand(_ part: String) -> String { text.substring(with: ReaderController.wholeWords(text.range(of: part), in: text)) }
        #expect(expand("bauchschmerzen können den Laborwertverände") == "Oberbauchschmerzen können den Laborwertveränderungen")
        #expect(expand("können den") == "können den" && expand("vorausgehen.") == "vorausgehen.")
        #expect(ReaderController.wholeWords(NSRange(location: 500, length: 3), in: text).length == 0)
    }

    @Test("Study mode starts with the closest folder, not with a collection of hundreds")
    func studyGroup() {
        func document(_ id: String, _ path: String, _ collection: String = "c") -> LibraryDocument { LibraryDocument(id: id, collectionID: collection, title: id, filePath: "/lib/\(path)/\(id).pdf") }
        let all = [document("a", "Gyn/Gestosen"), document("b", "Gyn/Gestosen"), document("c", "Gyn/Gestosen/Neu"), document("d", "Gyn/Geburt"), document("e", "Päd"), document("x", "Gyn/Gestosen", "andere")]
        let group = AppViewModel.studyGroup(of: all[0], in: all)
        #expect(group.folder == "Gestosen" && group.documents.map(\.id) == ["a", "b", "c"])
        #expect(AppViewModel.studyGroup(of: all[3], in: all).folder == "Gyn", "A folder with one document is too small")
        #expect(AppViewModel.studyGroup(of: all[4], in: all).folder == nil && AppViewModel.studyGroup(of: all[4], in: all).documents.count == 5)
    }

    @Test("Five main tabs in the agreed order")
    func tabs() {
        #expect(WorkspaceTab.allCases == [.ask, .reader, .create, .library, .agents])
        #expect(ReaderWorkspaceMode.allCases == [.read, .study, .studio])
    }

    // MARK: Radar

    private func chunk(_ id: String, _ document: String, page: Int, text: String, vector: [Float]) -> DocumentChunk {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return DocumentChunk(id: id, documentID: document, pageNumber: page, chunkIndex: page, prevChunkID: nil, nextChunkID: nil,
                             breadcrumb: "Titel > Kapitel", content: text, embedding: (vector + Array(repeating: 0, count: 768 - vector.count)).map { $0 / length })
    }

    @Test("Radar finds the most similar place of other documents, with shared terms from the graph store")
    func radar() throws {
        let db = try ReadingProgressTests.database()
        let texts = ["a": "Das HELLP-Syndrom zeigt Thrombozytopenie und Hämolyse.", "b": "Thrombozytopenie beim HELLP-Syndrom, Leberruptur.",
                     "c": "Knochenbruch am Unterschenkel.", "e": "Hämolyse und Thrombozytopenie bei Neugeborenen."]
        let vectors: [String: [Float]] = ["a": [1, 0, 0], "b": [0.95, 0.2, 0], "c": [0, 0, 1], "e": [0.6, 0.8, 0]]
        for id in ["a", "b", "c", "e"] {
            try db.saveDocumentIndex(document: ReadingProgressTests.document(id), chunks: [chunk("k-\(id)", id, page: 3, text: texts[id]!, vector: vectors[id]!)], figures: [])
        }
        let plain = try CrossReferenceRadar.references(db: db, documentID: "a", page: 3)
        #expect(plain.map(\.anchor.documentID) == ["b", "e"], "Unrelated and own document must not appear")
        #expect(plain[0].sharedTerms.contains("Thrombozytopenie") && plain[0].anchor.pageNumber == 3 && plain[0].anchor.chunkID == "k-b")
        #expect(try CrossReferenceRadar.references(db: db, documentID: "a", page: 99).isEmpty)

        // Graph store: "Hämolyse" and "Thrombozytopenie" connect a and e, although the vectors prefer b.
        for (entity, name, documents) in [(1, "Hämolyse", ["a", "e"]), (2, "Thrombozytopenie", ["a", "b", "e"]), (3, "Patient", ["a", "b", "c", "e"])] {
            try db.run("INSERT INTO graph_entities (id, canonical, display, doc_freq) VALUES (?, ?, ?, ?)",
                       [.int(entity), .text(name.lowercased()), .text(name), .int(name == "Patient" ? 500 : documents.count)])
            for d in documents { try db.run("INSERT INTO graph_edges (chunk_id, document_id, entity_id) VALUES (?, ?, ?)", [.text("k-\(d)"), .text(d), .int(entity)]) }
        }
        let graph = try CrossReferenceRadar.references(db: db, documentID: "a", page: 3)
        #expect(Set(graph.map(\.anchor.documentID)) == ["b", "e"])
        #expect(graph.first { $0.anchor.documentID == "e" }?.sharedTerms == ["Hämolyse", "Thrombozytopenie"], "Rare terms first, everyday words never")
    }
}

@Suite("Reading aloud", .timeLimit(.minutes(1)))
struct ReadingAloudTests {
    @Test("Read-ahead policy per energy mode")
    func policies() {
        for battery in [false, true] {
            #expect(TTSReadAheadPolicy.forMode(.saver, onBattery: battery)
                == TTSReadAheadPolicy(prefetchAhead: 1, retainBehind: 0, prefetchTriggerRatio: 0.70, unloadImmediatelyOnStop: true))
            #expect(TTSReadAheadPolicy.forMode(.balanced, onBattery: battery)
                == TTSReadAheadPolicy(prefetchAhead: 3, retainBehind: 2, prefetchTriggerRatio: 0.25, unloadImmediatelyOnStop: battery))
            #expect(TTSReadAheadPolicy.forMode(.maximum, onBattery: battery)
                == TTSReadAheadPolicy(prefetchAhead: 8, retainBehind: 6, prefetchTriggerRatio: 0, unloadImmediatelyOnStop: false))
        }
        #expect(TTSReadAheadPolicy.forMode(.auto, onBattery: true) == .forMode(.saver, onBattery: true))
        #expect(TTSReadAheadPolicy.forMode(.auto, onBattery: false) == .forMode(.maximum, onBattery: false))
    }

    @Test("Window and order of the sentences that are computed")
    func windows() {
        let saver = TTSReadAheadPolicy.forMode(.saver, onBattery: true)
        #expect(saver.window(around: 4, count: 20) == 4..<6)
        #expect(saver.missing(around: 4, count: 20, buffered: [4]) == [5])
        let maximum = TTSReadAheadPolicy.forMode(.maximum, onBattery: false)
        #expect(maximum.window(around: 10, count: 100) == 4..<19)
        #expect(maximum.window(around: 1, count: 5) == 0..<5)
        #expect(maximum.missing(around: 3, count: 6, buffered: [3, 5]) == [4])
        #expect(maximum.missing(around: 9, count: 5, buffered: []).isEmpty)
        #expect(maximum.window(around: 0, count: 0).isEmpty)
    }

    @MainActor private final class SilentOutput: ReaderSpeechOutput {
        var played: [Int] = []
        var secondsPerSentence = 0.03
        private var stopped = false
        func play(_ audio: SynthesizedAudio, rate: Double) async {
            stopped = false
            played.append(Int(audio.samples[0]))
            let end = ContinuousClock.now + .seconds(secondsPerSentence)
            while !stopped, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(3)) }
        }
        func pause() {}
        func resume() {}
        func setRate(_ rate: Double) {}
        func setVolume(_ volume: Float) {}
        func stop() { stopped = true }
    }

    private actor Counter {
        var computed: [Int] = []
        var unloads = 0
        func add(_ n: Int) { computed.append(n) }
        func unload() { unloads += 1 }
    }

    @MainActor
    private func player(_ output: SilentOutput, _ counter: Counter) -> ReaderTTSPlayer {
        ReaderTTSPlayer(output: output, synthesis: { text, _, _ in
            let n = Int(text)!
            await counter.add(n)
            return SynthesizedAudio(samples: [Float(n)] + Array(repeating: 0, count: 719), sampleRate: 24_000)
        }, unloadEngine: { await counter.unload() }, isOnBattery: { false })
    }

    private func sentences(_ range: Range<Int>, page: Int = 1) -> [ReaderSentence] {
        range.map { ReaderSentence(text: "\($0)", page: page, range: NSRange(location: $0, length: 1)) }
    }

    private func settings(_ mode: HippoEnergyMode) -> HippoSettings {
        var s = HippoSettings()
        s.energyMode = mode
        s.ttsModelID = "tts-supertonic-3-coreml"
        return s
    }

    @MainActor private func wait(_ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("Saving energy computes at most one sentence ahead and releases the model at the end")
    @MainActor func saverPlayback() async {
        let output = SilentOutput(), counter = Counter()
        output.secondsPerSentence = 0.08
        let player = player(output, counter)
        player.start(sentences(0..<12), language: "de", settings: settings(.saver))
        await wait { output.played.count >= 3 }
        let computed = await counter.computed.count
        #expect(computed <= output.played.count + 1, "\(computed) computed, \(output.played.count) played")
        #expect(player.bufferedIndices.isSubset(of: [player.index, player.index + 1]))
        player.stop()
        #expect(player.state == .stopped && player.bufferedIndices.isEmpty)
        for _ in 0..<100 where await counter.unloads == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await counter.unloads == 1)
    }

    @Test("Maximum fills eight sentences ahead; jumping back computes nothing again")
    @MainActor func maximumPlayback() async {
        let output = SilentOutput(), counter = Counter()
        output.secondsPerSentence = 0.15
        let player = player(output, counter)
        player.start(sentences(0..<30), at: 5, language: "de", settings: settings(.maximum))
        await wait { player.bufferedAhead == 8 }
        #expect(player.bufferedIndices == Set(5...13))
        player.jump(to: 9)
        await wait { output.played.last == 9 }
        player.previous()
        await wait { output.played.last == 8 }
        let computed = await counter.computed
        #expect(computed.filter { $0 == 8 || $0 == 9 }.count == 2, "Buffered sentences are not computed twice: \(computed)")
        player.stop()
        #expect(await counter.unloads == 0, "The model stays ready for a moment")
    }

    @Test("Reading goes on with the next page and ends after the last one")
    @MainActor func nextPage() async {
        let output = SilentOutput(), counter = Counter()
        output.secondsPerSentence = 0.005
        let player = player(output, counter)
        var pages = [sentences(3..<5, page: 2)]
        var shown: [String] = []
        player.onSentence = { shown.append("\($0.page)-\($0.text)") }
        player.nextSentences = { pages.isEmpty ? nil : pages.removeFirst() }
        player.start(sentences(0..<3), language: "de", settings: settings(.balanced))
        await wait { player.state == .stopped }
        #expect(output.played == [0, 1, 2, 3, 4])
        #expect(shown == ["1-0", "1-1", "1-2", "2-3", "2-4"])
    }

    @Test("Pausing before the first sound holds the voice back until reading goes on")
    @MainActor func pauseWhilePreparing() async {
        let output = SilentOutput(), counter = Counter()
        let player = player(output, counter)
        player.start(sentences(0..<4), language: "de", settings: settings(.balanced))
        #expect(player.state == .preparing)
        player.pause()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(player.state == .paused && output.played.isEmpty)
        player.resume()
        await wait { output.played.count >= 2 }
        #expect(output.played.prefix(2) == [0, 1])
        player.pause()
        player.stop()
        #expect(player.state == .stopped)
    }

    @Test("No sentence is computed twice while reading straight on")
    @MainActor func noDoubleWork() async {
        let output = SilentOutput(), counter = Counter()
        output.secondsPerSentence = 0.004
        let player = player(output, counter)
        player.start(sentences(0..<25), language: "de", settings: settings(.maximum))
        await wait { player.state == .stopped }
        #expect(output.played == Array(0..<25))
        #expect(await counter.computed.sorted() == Array(0..<25))
    }

    @Test("Starting again right after a stop waits until the model has been released")
    @MainActor func restartDuringUnload() async {
        actor Engine {
            var isUnloading = false
            var overlaps = 0
            func unload() async {
                isUnloading = true
                try? await Task.sleep(for: .milliseconds(80))
                isUnloading = false
            }
            func speak() { if isUnloading { overlaps += 1 } }
        }
        let engine = Engine(), output = SilentOutput()
        let player = ReaderTTSPlayer(output: output, synthesis: { _, _, _ in
            await engine.speak()
            return SynthesizedAudio(samples: [1, 0], sampleRate: 24_000)
        }, unloadEngine: { await engine.unload() }, isOnBattery: { false })
        player.start(sentences(0..<3), language: "de", settings: settings(.saver))
        await wait { output.played.count == 1 }
        player.stop()
        player.start(sentences(0..<3), language: "de", settings: settings(.saver))
        await wait { output.played.count >= 3 }
        #expect(await engine.overlaps == 0 && output.played.count >= 3)
        player.stop()
    }

    @Test("A failing engine stops with a message instead of hanging")
    @MainActor func failure() async {
        let player = ReaderTTSPlayer(output: SilentOutput(), synthesis: { _, _, _ in throw HippoTTSError.synthesisFailed("kaputt") }, unloadEngine: {})
        player.start(sentences(0..<2), language: "de", settings: settings(.balanced))
        await wait { player.state == .stopped }
        #expect(player.errorText?.contains("kaputt") == true)
    }

    // MARK: Sentences

    @Test("Sentences survive line breaks, abbreviations and ordinals and keep their place")
    func segmentation() {
        let page = """
        Hypertensive Erkrankungen
        Die Präeklampsie tritt z. B. ab der 20. SSW auf und geht mit einer
        Hypertonie einher. Der Blutdruck liegt über 140/90 mmHg (vgl. Abb. 3), oft
        bestehen Ödeme.
        • Kopfschmerzen
        • Augenflimmern
        17
        """
        let result = SentenceSegmenter.sentences(in: page)
        #expect(result.map(\.text) == [
            "Hypertensive Erkrankungen",
            "Die Präeklampsie tritt z. B. ab der 20. SSW auf und geht mit einer Hypertonie einher.",
            "Der Blutdruck liegt über 140/90 mmHg (vgl. Abb. 3), oft bestehen Ödeme.",
            "Kopfschmerzen", "Augenflimmern",
        ])
        for sentence in result {
            let original = (page as NSString).substring(with: sentence.range).replacingOccurrences(of: "\n", with: " ")
            #expect(original == sentence.text)
        }
        let start = (page as NSString).range(of: "Der Blutdruck").location
        #expect(SentenceSegmenter.sentences(in: page, from: start).first?.text.hasPrefix("Der Blutdruck") == true)
        #expect(SentenceSegmenter.sentences(in: "").isEmpty)
    }

    @Test("Very long sentences are read in parts without losing text")
    func longSentences() {
        let text = "Dieser Satz " + String(repeating: "geht immer weiter, ", count: 60) + "bis er endet."
        let parts = SentenceSegmenter.sentences(in: text)
        #expect(parts.count > 2 && parts.allSatisfy { $0.text.count <= SentenceSegmenter.maximumLength })
        #expect(parts.map(\.text).joined(separator: " ") == text)
        #expect(SentenceSegmenter.language(of: "The patient presents with severe abdominal pain and nausea.") == "en")
        #expect(SentenceSegmenter.language(of: "Die Patientin klagt über starke Schmerzen im Oberbauch.") == "de")
    }
}

@Suite("Office files without other software")
struct OfficeFileTests {
    /// Packs text files into a zip archive, as Office does.
    private static func archive(_ files: [String: String], as name: String) throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-office-test-\(UUID().uuidString)", isDirectory: true)
        let content = work.appendingPathComponent("content")
        for (path, text) in files {
            let url = content.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let target = work.appendingPathComponent(name)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", target.path, "."]
        zip.currentDirectoryURL = content
        try zip.run()
        zip.waitUntilExit()
        return target
    }

    private static let relationshipType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private static func relationships(_ items: [(id: String, type: String, target: String)]) -> String {
        "<Relationships>" + items.map { "<Relationship Id=\"\($0.id)\" Type=\"\(relationshipType)/\($0.type)\" Target=\"\($0.target)\"/>" }.joined() + "</Relationships>"
    }

    private static func shape(_ type: String, _ paragraphs: [(Int, String)]) -> String {
        "<p:sp><p:nvSpPr><p:nvPr><p:ph type=\"\(type)\"/></p:nvPr></p:nvSpPr><p:txBody>"
            + paragraphs.map { "<a:p><a:pPr lvl=\"\($0.0)\"/><a:r><a:t>\($0.1)</a:t></a:r></a:p>" }.joined() + "</p:txBody></p:sp>"
    }

    private static func slide(_ body: String, root: String = "sld") -> String {
        "<?xml version=\"1.0\"?><p:\(root) xmlns:a=\"a\" xmlns:p=\"p\" xmlns:r=\"r\"><p:cSld><p:spTree>\(body)</p:spTree></p:cSld></p:\(root)>"
    }

    static func presentation() throws -> URL {
        let table = "<p:graphicFrame><a:tbl><a:tr><a:tc><a:txBody><a:p><a:r><a:t>Parameter</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>Grenzwert</a:t></a:r></a:p></a:txBody></a:tc></a:tr><a:tr><a:tc><a:txBody><a:p><a:r><a:t>Thrombozyten</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>&lt; 100 000/µl</a:t></a:r></a:p></a:txBody></a:tc></a:tr></a:tbl></p:graphicFrame>"
        return try archive([
            "ppt/presentation.xml": "<p:presentation xmlns:p=\"p\" xmlns:r=\"r\"><p:sldIdLst><p:sldId id=\"1\" r:id=\"rId2\"/><p:sldId id=\"2\" r:id=\"rId1\"/></p:sldIdLst></p:presentation>",
            "ppt/_rels/presentation.xml.rels": relationships([("rId1", "slide", "slides/slide1.xml"), ("rId2", "slide", "slides/slide2.xml")]),
            "ppt/slides/slide1.xml": slide(shape("title", [(0, "Laborwerte")]) + table),
            "ppt/slides/slide2.xml": slide(shape("ctrTitle", [(0, "Präeklampsie")]) + shape("body", [(0, "Hypertonie &gt; 140/90"), (1, "ab der 20. SSW")]) + shape("sldNum", [(0, "7")])),
            "ppt/slides/_rels/slide2.xml.rels": relationships([("rId9", "notesSlide", "../notesSlides/notesSlide1.xml")]),
            "ppt/notesSlides/notesSlide1.xml": slide(shape("sldImg", []) + shape("body", [(0, "In der Klausur immer nach Magnesium fragen!")]) + shape("sldNum", [(0, "1")]), root: "notes"),
        ], as: "Vorlesung 4.pptx")
    }

    @Test("PowerPoint: order of the presentation, titles, bullets, tables and speaker notes")
    func pptx() throws {
        let url = try Self.presentation()
        let slides = try NativeOfficeExtractor.slides(of: url)
        #expect(slides.map(\.title) == ["Präeklampsie", "Laborwerte"], "The order is not the one of the file names")
        #expect(slides[0].paragraphs == [.init(text: "Hypertonie > 140/90", level: 0), .init(text: "ab der 20. SSW", level: 1)])
        #expect(slides[0].notes == "In der Klausur immer nach Magnesium fragen!")
        #expect(slides[1].tables == [[["Parameter", "Grenzwert"], ["Thrombozyten", "< 100 000/µl"]]])
        #expect(NativeOfficeExtractor.speakerNotes(of: url) == [1: "In der Klausur immer nach Magnesium fragen!"])

        let pdf = try DocumentConverter.pdfURL(for: url, libreOffice: nil)
        let document = try #require(PDFDocument(url: pdf))
        #expect(document.pageCount == 2, "One page per slide")
        let first = document.page(at: 0)?.string ?? "", second = document.page(at: 1)?.string ?? ""
        #expect(first.contains("Präeklampsie") && first.contains("20. SSW") && first.contains("Magnesium"))
        #expect(second.contains("Thrombozyten") && second.contains("100 000"))
    }

    @Test("A failing LibreOffice falls back to Hippo's own reader")
    func fallback() throws {
        let pdf = try DocumentConverter.pdfURL(for: Self.presentation(), libreOffice: "/usr/bin/false")
        #expect(PDFDocument(url: pdf)?.pageCount == 2)
    }

    @Test("Speaker notes are added below slides that another program has drawn")
    func notesBelowSlides() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString).pdf")
        try OfficePDFRenderer.render(slides: [.init(title: "Original eins"), .init(title: "Original zwei")], to: url)
        let before = try #require(PDFDocument(url: url)?.page(at: 1)?.bounds(for: .mediaBox))
        try OfficePDFRenderer.appendNotes([2: "Notiz zur zweiten Folie"], to: url)
        let document = try #require(PDFDocument(url: url))
        #expect(document.pageCount == 2)
        #expect(document.page(at: 0)?.string?.contains("Notiz") == false)
        let page = try #require(document.page(at: 1))
        #expect(page.string?.contains("Original zwei") == true && page.string?.contains("Notiz zur zweiten Folie") == true)
        #expect(page.bounds(for: .mediaBox).height > before.height && page.bounds(for: .mediaBox).width == before.width)
    }

    @Test("Excel: shared texts, gaps, numbers, dates and several sheets")
    func xlsx() throws {
        let url = try Self.archive([
            "xl/workbook.xml": "<workbook xmlns:r=\"r\"><sheets><sheet name=\"Dosierungen\" sheetId=\"1\" r:id=\"rId1\"/><sheet name=\"Versteckt\" state=\"hidden\" r:id=\"rId2\"/></sheets></workbook>",
            "xl/_rels/workbook.xml.rels": Self.relationships([("rId1", "worksheet", "worksheets/sheet1.xml"), ("rId2", "worksheet", "/xl/worksheets/sheet1.xml")]),
            "xl/sharedStrings.xml": "<sst><si><t>Wirkstoff</t></si><si><r><t>Magne</t></r><r><t>sium</t></r></si></sst>",
            "xl/styles.xml": "<styleSheet><numFmts><numFmt numFmtId=\"164\" formatCode=\"dd\\.mm\\.yyyy\"/></numFmts><cellXfs><xf numFmtId=\"0\"/><xf numFmtId=\"164\"/></cellXfs></styleSheet>",
            "xl/worksheets/sheet1.xml": "<worksheet><sheetData><row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"C1\" t=\"inlineStr\"><is><t>Dosis</t></is></c></row><row r=\"2\"><c r=\"A2\" t=\"s\"><v>1</v></c><c r=\"B2\" s=\"1\"><v>45292</v></c><c r=\"C2\"><v>4.5</v></c></row></sheetData></worksheet>",
        ], as: "Tabelle.xlsx")
        let sheets = try NativeOfficeExtractor.sheets(of: url)
        #expect(sheets.map(\.name) == ["Dosierungen"])
        #expect(sheets[0].rows[0] == ["Wirkstoff", "", "Dosis"])
        #expect(sheets[0].rows[1][0] == "Magnesium" && sheets[0].rows[1][1].contains("2024"))
        let text = PDFDocument(url: try DocumentConverter.pdfURL(for: url, libreOffice: nil))?.string ?? ""
        #expect(text.contains("Dosierungen") && text.contains("Magnesium"))
        #expect(NativeOfficeExtractor.columnIndex("AB12") == 27)
    }

    @Test("CSV: separators, quotes and old encodings", arguments: [
        ("Name;Wert\r\nÜbelkeit;\"1;5\"\r\n", String.Encoding.utf8), ("Name;Wert\nÜbelkeit;\"1;5\"", .windowsCP1252),
        ("Name\tWert\nÜbelkeit\t1;5", .utf16), ("sep=|\nName|Wert\nÜbelkeit|1;5", .utf8),
    ])
    func csv(text: String, encoding: String.Encoding) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID().uuidString).csv")
        try #require(text.data(using: encoding)).write(to: url)
        #expect(NativeOfficeExtractor.delimitedRows(try NativeOfficeExtractor.text(of: url)) == [["Name", "Wert"], ["Übelkeit", "1;5"]])
        #expect(PDFDocument(url: try DocumentConverter.pdfURL(for: url))?.string?.contains("Übelkeit") == true)
    }

    @Test("Long tables run over several pages and repeat their header")
    func longTable() throws {
        let rows = [["Nummer", "Begriff"]] + (1...120).map { ["\($0)", "Eintrag \($0)"] }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("long-\(UUID().uuidString).pdf")
        try OfficePDFRenderer.render(sheets: [.init(name: "Liste", rows: rows)], to: url)
        let document = try #require(PDFDocument(url: url))
        #expect(document.pageCount > 1)
        for i in 0..<document.pageCount { #expect(document.page(at: i)?.string?.contains("Begriff") == true) }
        #expect(document.string?.contains("Eintrag 120") == true)
    }

    @Test("A damaged file gives a clear error and leaves no half-finished PDF")
    func damaged() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kaputt-\(UUID().uuidString).pptx")
        try Data("kein Zip".utf8).write(to: url)
        #expect(throws: (any Error).self) { try DocumentConverter.pdfURL(for: url, libreOffice: nil) }
        #expect(!FileManager.default.fileExists(atPath: DocumentFormats.convertedPDFURL(forOriginal: url.path).path))
    }
}

@Suite("Working with one long document")
struct DocumentExplorerTests {
    private func passage(_ n: Int, _ chapter: String = "", text: String? = nil) -> DocumentExplorer.Passage {
        .init(id: "c\(n)", page: n, breadcrumb: "Skript > \(chapter.isEmpty ? "Seite \(n)" : chapter)", text: text ?? String(repeating: "Wort\(n) steht hier im Text. ", count: 40))
    }

    @Test("The overview covers the text from the beginning to the end and stays within its budget")
    func overview() {
        let long = (1...300).map { passage($0) }
        let chosen = DocumentExplorer.overview(long, vectors: [:], limit: 20, budget: 12_000)
        #expect(chosen.count == 20 && chosen.map(\.page) == chosen.map(\.page).sorted())
        #expect(chosen[0].page <= 15 && chosen[19].page > 285)
        #expect(chosen.reduce(0) { $0 + $1.text.count } <= 12_000)
        let short = (1...3).map { passage($0) }
        #expect(DocumentExplorer.overview(short, vectors: [:]) == short)
        // The passage closest to what its part is about, not the odd one out.
        let vectors: [String: [Float]] = ["c1": [1, 0], "c2": [0.9, 0.1], "c3": [0, 1], "c4": [1, 0.1]]
        #expect(DocumentExplorer.overview((1...4).map { passage($0) }, vectors: vectors, limit: 1, budget: 900).first?.page != 3)
    }

    @Test("A long text about a topic takes the hits and what stands around them")
    func pick() {
        let long = (1...200).map { passage($0) }, one = long[0].text.count
        let chosen = DocumentExplorer.pick(long, around: ["c50", "c120", "unknown"], vectors: [:], budget: one * 6 + 400)
        #expect(chosen.map(\.page).contains(50) && chosen.map(\.page).contains(120) && chosen.count == 6)
        #expect(chosen.allSatisfy { abs($0.page - 50) <= 2 || abs($0.page - 120) <= 2 })
        #expect(DocumentExplorer.pick(long, around: [], vectors: [:], budget: one * 20).last!.page > 180)
    }

    @Test("Questions that lead on and the wish to search the library are separated from the answer")
    func answerExtras() {
        typealias Extras = ReaderAnswerExtras
        #expect(Extras.split("Asthma ist chronisch [1].\n\nFRAGEN: Was löst es aus? | Wie sichert man die Diagnose?") == .init(text: "Asthma ist chronisch [1].", questions: ["Was löst es aus?", "Wie sichert man die Diagnose?"]))
        #expect(Extras.split("Text [1].\n\n---\n**FRAGEN:**\n1. „Was löst es aus?“\n2. Wie behandelt man es [2]?").questions == ["Was löst es aus?", "Wie behandelt man es?"])
        #expect(Extras.split("Text [1].\n\n---\n**FRAGEN:**\n1. „Was löst es aus?“").text == "Text [1].")
        #expect(Extras.split("**BIBLIOTHEK:** Neugeborenengelbsucht Phototherapie") == .init(text: "", librarySearch: "Neugeborenengelbsucht Phototherapie"))
        // While it is being written nothing of the tags is seen.
        #expect(Extras.split("Text [1].\nFRAG").text == "Text [1]." && Extras.split("BIBLIO").text.isEmpty)
        #expect(Extras.split("Fragen klären hilft.\nFRAktur der Rippe").text == "Fragen klären hilft.\nFRAktur der Rippe")
        #expect(Extras.split("Nur eine Antwort.") == .init(text: "Nur eine Antwort."))
        #expect(Extras.turn("Salbutamol", previousQuestion: Extras.quizPrompt) == .quizAnswer && Extras.turn("Was ist das?", previousQuestion: Extras.quizPrompt) == .question)
        #expect(Extras.turn(Extras.quizPrompt, previousQuestion: "x") == .quiz)
        #expect(!Extras.instruction(.question, suggestsQuestions: false, mayAskLibrary: false).contains(":"))
    }

    @Test("Questions about numbers find the places that have some")
    func numbers() {
        for question in ["Welche Zahlen zur Lungenfunktion muss ich kennen?", "Welche Zahlen und Grenzwerte muss ich kennen?", "Dosierung von Salbutamol?", "What are the thresholds?"] {
            #expect(DocumentExplorer.asksForNumbers(question), "\(question)")
        }
        #expect(!DocumentExplorer.asksForNumbers("Wie entsteht Asthma?") && !DocumentExplorer.asksForNumbers("Fasse das Dokument in 10 Punkten zusammen"))
        #expect(DocumentExplorer.measuredValues(in: "Steigerung der FEV1 um ≥ 12 % oder um ≥ 200 ml, Tiffeneau < 70 %, 110/min, 460 nm, 15 mg/dl") == 6)
        #expect(DocumentExplorer.measuredValues(in: "Kapitel 3, Abbildung 12, im Jahr 2024") == 0)
        // Relevant without numbers, relevant with numbers far down, numbers only.
        let ranked = [(1, "Die Lungenfunktion wird gemessen."), (2, "Die Spirometrie ist wichtig."), (3, "Peak-Flow zu Hause."), (13, "FEV1 ≥ 12 % oder 200 ml, Tiffeneau < 70 %, PEF 20 %, 80 %"), (20, "Der Patient hustet.")]
        let chosen = DocumentExplorer.richInNumbers(ranked, limit: 3, text: { $0.1 }, page: { $0.0 })
        #expect(chosen.map(\.0) == [1, 2, 13])
    }

    @Test("Long scripts are split into sections one writer can read, across the whole script")
    func studySections() {
        let chunks = (1...300).map { HippoDatabase.ChunkLocator(id: "c\($0)", pageNumber: $0, chunkIndex: $0, breadcrumb: "Skript > Kapitel \(($0 - 1) / 100 + 1)", content: String(repeating: "x y ", count: 200)) }
        let chosen = StudySectionPlan.chosen(chunks, hits: [], vectors: [:], budget: 72_000)
        let parts = StudySectionPlan.parts(chosen)
        #expect(StudySectionPlan.length(chosen) <= 72_000 && StudySectionPlan.length(chosen) > 60_000)
        #expect(parts.count <= 6 && parts.allSatisfy { StudySectionPlan.length($0) <= StudySectionPlan.sectionLength })
        #expect(Set(parts.map { $0[0].breadcrumb }) == ["Skript > Kapitel 1", "Skript > Kapitel 2", "Skript > Kapitel 3"])
        #expect(parts.flatMap { $0 } == chosen)
    }

    private var outline: [TOCItem] {
        [TOCItem(title: "Thanatologie", pageNumber: 10, level: 1), TOCItem(title: "Livores", pageNumber: 12, level: 2),
         TOCItem(title: "Traumatologie", pageNumber: 20, level: 1)]
    }

    @Test("A chapter reaches to the next one of its level, also when both share a page")
    func chapters() {
        let texts = [passage(9, "Vorwort"), passage(10, "Thanatologie"), passage(15, "Thanatologie > Livores"), passage(20, "Thanatologie"),
                     .init(id: "t", page: 20, breadcrumb: "Skript > Traumatologie", text: "x")]
        #expect(DocumentExplorer.passages(of: outline[0], in: texts, outline: outline).map(\.id) == ["c10", "c15", "c20"])
        #expect(DocumentExplorer.passages(of: outline[2], in: texts, outline: outline).map(\.id) == ["c20", "t"])
        #expect(DocumentExplorer.chapter(namedIn: "Fasse das Kapitel Thanatologie zusammen", outline: outline)?.pageNumber == 10)
        #expect(DocumentExplorer.chapter(namedIn: "Was untersucht die Thanatologie?", outline: outline) == nil)
        #expect(DocumentExplorer.outlineText(outline) == "- Thanatologie (S. 10)\n  - Livores (S. 12)\n- Traumatologie (S. 20)")
    }

    @Test("Questions about the text as a whole are told from questions with a subject", arguments: [
        ("Fasse das Dokument in 10 Punkten zusammen", true), ("Worum geht es hier?", true), ("Welche Zahlen und Grenzwerte muss ich kennen?", true),
        ("Was wird hier am häufigsten verwechselt?", true), ("What are the main points of this document?", true),
        ("Was ist eine Asphyxie?", false), ("Fasse die Livores zusammen", false), ("Welche Grenzwerte gelten für Laktat?", false),
    ])
    func wholeText(question: String, whole: Bool) {
        #expect(DocumentExplorer.asksAboutWhole(question) == whole)
    }

    @Test("The open page counts only when the question points to it")
    func place() {
        #expect(DocumentExplorer.refersToPlace("Was steht dazu in meinen anderen Dokumenten?") && DocumentExplorer.refersToPlace("Widerspricht das meinen anderen Unterlagen?"))
        #expect(!DocumentExplorer.refersToPlace("Wie lange ist die Totenstarre voll ausgeprägt?"))
        let next = "Was steht dazu in meinen anderen Dokumenten?"
        #expect(DocumentExplorer.continuesConversation(next, previousPage: 5, page: 5))
        #expect(!DocumentExplorer.continuesConversation(next, previousPage: nil, page: 5) && !DocumentExplorer.continuesConversation(next, previousPage: 5, page: 6))
        #expect(!DocumentExplorer.continuesConversation("Was steht hier dazu?", previousPage: 5, page: 5))
        #expect(!DocumentExplorer.continuesConversation("Fasse das Skript zusammen", previousPage: 5, page: 5))
        #expect(!DocumentExplorer.continuesConversation("Was ist eine Asphyxie?", previousPage: 5, page: 5))
        #expect(!ReaderContextBuilder.instruction(.library, title: "T", page: 125, hasSelection: false, aboutPlace: false).contains("125"))
    }

    @Test("A file without an index is ordered by words, and by meaning when its vectors are there")
    func ranking() {
        let texts = [passage(1, text: "Die Totenstarre beginnt am Kiefergelenk."), passage(2, text: "Rigor mortis löst sich nach Tagen."), passage(3, text: "Etwas ganz anderes.")]
        #expect(DocumentExplorer.rank(texts, query: "Totenstarre", queryVector: nil, vectors: [], limit: 5).map(\.page) == [1])
        let byMeaning = DocumentExplorer.rank(texts, query: "Totenstarre", queryVector: [1, 0], vectors: [[1, 0], [0.9, 0.1], [0, 1]], limit: 2)
        #expect(byMeaning.map(\.page) == [1, 2])
    }

    @Test("A long conversation keeps getting sources; numbers never change")
    func longConversation() {
        func items(_ range: ClosedRange<Int>) -> [SearchResultItem] {
            ReaderContextBuilder.sources(range.map { passage($0) }, of: .init(documentID: "d", documentTitle: "Skript", documentPath: "", page: 1, pageText: ""))
        }
        let length = items(1...1)[0].matchedContent.count
        let first = ReaderContextBuilder.extend([], firstVisible: 0, with: items(1...20), budget: length * 30)
        #expect(first.added == 20 && first.firstVisible == 0)
        let second = ReaderContextBuilder.extend(first.sources, firstVisible: 0, with: items(15...24), budget: length * 30)
        #expect(second.added == 4 && second.sources.count == 24 && second.firstVisible == 0)
        // Now it gets too long: new texts only, but the first 24 numbers still mean the same places.
        let third = ReaderContextBuilder.extend(second.sources, firstVisible: 0, with: items(20...40), budget: length * 30)
        #expect(third.firstVisible == 24 && third.added == 21 && Array(third.sources.prefix(24)) == second.sources)
        let fourth = ReaderContextBuilder.extend(third.sources, firstVisible: 24, with: items(20...41), budget: length * 40)
        #expect(fourth.added == 1 && fourth.sources.count == 46)
    }

    @Test("The excerpt of a hit begins with the sentence that fits the question")
    func excerpt() {
        let text = String(repeating: "Ein langer Anfang ohne Bezug. ", count: 10) + "Die Körpertemperatur sinkt um etwa ein Grad pro Stunde. Danach folgt mehr."
        let shown = DocumentExplorer.excerpt(text, query: "Wie schnell sinkt die Körpertemperatur?", limit: 80)
        #expect(shown.hasPrefix("…Die Körpertemperatur sinkt") && shown.count <= 82)
        #expect(DocumentExplorer.excerpt(text + " Die Wegdrückbarkeit endet nach Stunden.", query: "wegdrückbare Flecken", limit: 80).hasPrefix("…Die Wegdrückbarkeit"))
    }
}
