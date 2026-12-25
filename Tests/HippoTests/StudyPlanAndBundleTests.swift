import Foundation
import PDFKit
import Testing
@testable import HippoApp
@testable import HippoCore

@Suite("Topic map on a real library", .enabled(if: ProcessInfo.processInfo.environment["HIPPO_TOPICMAP_DB"] != nil))
struct TopicMapRealLibraryTests {
    @Test func printTopicMap() throws {
        let db = try HippoDatabase(path: ProcessInfo.processInfo.environment["HIPPO_TOPICMAP_DB"]!)
        let filter = ProcessInfo.processInfo.environment["HIPPO_TOPICMAP_FOLDER"] ?? ""
        let documents = try db.listDocuments().filter { filter.isEmpty || $0.filePath.localizedCaseInsensitiveContains(filter) }
        _ = try CorpusInventoryBuilder.build(db: db, documents: documents)
        let map = try CorpusInventoryBuilder.build(db: db, documents: documents)
        print("MAP \(documents.count) documents, \(map.clusters.count) topics, \(Int(map.durationMs)) ms, \(map.minutes / 60) h")
        for (i, c) in map.clusters.enumerated() {
            print("MAP \(i + 1). \(c.title) [\(c.folder)] \(c.minutes) min · \(c.keyTerms.joined(separator: ", "))")
            for u in c.units { print("MAP      - \(u.title)\(u.pages.map { " S. \($0.lowerBound)-\($0.upperBound)" } ?? "") · \(u.role.rawValue) \(u.minutes)") }
        }
        #expect(Set(map.clusters.flatMap(\.documentIDs)) == Set(documents.map(\.id)))
    }
}

/// Small library with the shapes of a real one: numbered lectures, modules of another source, a book with chapters.
private enum Course {
    static func database() throws -> HippoDatabase {
        let db = try HippoDatabase(path: FileManager.default.temporaryDirectory.appendingPathComponent("hippo-d4-\(UUID().uuidString).sqlite").path)
        try db.saveModule(LibraryModule(id: "m", name: "M", iconName: "x"))
        try db.saveCollection(LibraryCollection(id: "c", moduleID: "m", name: "Rechtsmedizin"))
        // Topics are directions in the vector space: gunshot, drowning, law.
        let axis = ["schuss": 0, "ertrinken": 1, "recht": 2]
        func add(_ id: String, _ title: String, _ path: String, pages: Int = 6, topics: [(ClosedRange<Int>, String)], toc: [TOCItem] = []) throws {
            var chunks: [DocumentChunk] = []
            for (range, topic) in topics {
                for page in range where page == range.lowerBound || page % 10 == 0 {
                    var vector = [Float](repeating: 0.05, count: 768)
                    vector[axis[topic]!] = 1
                    vector[10] = 0.6 // what all documents of the subject have in common
                    let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
                    chunks.append(DocumentChunk(id: "\(id)-\(page)", documentID: id, pageNumber: page, chunkIndex: chunks.count, prevChunkID: nil, nextChunkID: nil,
                                                breadcrumb: "\(title) > \(topic.capitalized)kunde", content: String(repeating: "Text über \(topic.capitalized)verletzung und Befunde. ", count: 30),
                                                embedding: vector.map { $0 / length }))
                }
            }
            try db.saveDocumentIndex(document: LibraryDocument(id: id, collectionID: "c", title: title, filePath: "/kurs/\(path)", pageCount: pages, toc: toc), chunks: chunks, figures: [])
        }
        try add("vl2", "VL_02_Ertrinken", "Uni/01_Vorlesungen/VL_02_Ertrinken.pdf", topics: [(1...6, "ertrinken")])
        try add("vl1", "VL_01_Schuss", "Uni/01_Vorlesungen/VL_01_Schuss.pdf", topics: [(1...6, "schuss")])
        try add("mod1", "Schussverletzungen", "Module/Traumatologie/Schussverletzungen.pdf", topics: [(1...6, "schuss")])
        try add("mod2", "Ertrinken und Badetod", "Module/Traumatologie/Ertrinken und Badetod.pdf", topics: [(1...6, "ertrinken")])
        try add("mod3", "Schweigepflicht", "Module/Recht/Schweigepflicht.pdf", topics: [(1...6, "recht")])
        try add("alt", "Gedaechtnisprotokolle 2025", "Uni/03_Protokolle/Gedaechtnisprotokolle_2025.pdf", topics: [(1...6, "schuss")])
        try add("buch", "Lehrbuch Rechtsmedizin", "Bücher/Lehrbuch.pdf", pages: 200, topics: [(1...60, "recht"), (61...110, "schuss"), (111...150, "ertrinken"), (151...200, "recht")],
                toc: [TOCItem(title: "Ärztliches Recht", pageNumber: 5, level: 1), TOCItem(title: "Wundballistik", pageNumber: 61, level: 1),
                      TOCItem(title: "Tod im Wasser", pageNumber: 111, level: 1), TOCItem(title: "Gutachten", pageNumber: 151, level: 1)])
        return db
    }
}

@Suite("Topic map")
struct TopicMapTests {
    @Test("Study material without a topic comes from the whole scope, not from title pages")
    func passagesWithoutTopic() throws {
        let db = try Course.database()
        let ids = try db.listDocuments().map(\.id)
        let spread = DocumentExplorer.overview(db: db, documentIDs: ids, limit: 12)
        #expect(spread.count <= 12 && Set(spread.map(\.documentID)) == Set(ids) && Set(spread.map(\.chunkID)).count == spread.count)
        #expect(DocumentExplorer.overview(db: db, documentIDs: ids, limit: 2).count == 2)
        let longest = try #require(try ids.max { try db.listChunks(documentID: $0).count < db.listChunks(documentID: $1).count })
        let chunks = try db.listChunks(documentID: longest), part = DocumentExplorer.overview(db: db, documentIDs: [longest], limit: 3)
        #expect(part.count == min(3, chunks.count) && part.map(\.pageNumber) == part.map(\.pageNumber).sorted())
        #expect(part.last?.pageNumber ?? 0 > (chunks.last?.pageNumber ?? 0) / 2)
        #expect(DocumentExplorer.overview(db: db, documentIDs: [], limit: 5).isEmpty)
    }

    @Test("Documents of one topic meet, whatever folder they are in; a book takes part by chapters")
    func clusters() throws {
        let db = try Course.database()
        let map = try CorpusInventoryBuilder.build(db: db, documents: try db.listDocuments())
        func cluster(_ id: String) -> CorpusTopicCluster? { map.clusters.first { $0.units.contains { $0.id == id } } }
        #expect(Set(cluster("vl1")?.units.map(\.id) ?? []) == ["vl1", "mod1", "buch|61"], "\(map.clusters.map { $0.units.map(\.id) })")
        #expect(Set(cluster("vl2")?.units.map(\.id) ?? []) == ["vl2", "mod2", "buch|111"])
        #expect(cluster("mod3")?.units.contains { $0.id == "buch|1" } == true, "The preface belongs to the first chapter")
        // Lecture first, book last; exam material alone at the end.
        #expect(cluster("vl1")?.units.map(\.role) == [.overview, .core, .deepening])
        #expect(map.clusters.last?.units.map(\.id) == ["alt"] && map.clusters.first?.units.first?.id == "vl1")
        #expect(Set(map.clusters.flatMap(\.documentIDs)) == Set(map.documentIDs) && map.documentIDs.count == 7)
        // No page of the book is lost.
        let pages = map.clusters.flatMap(\.units).filter { $0.documentID == "buch" }.compactMap(\.pages).sorted { $0.lowerBound < $1.lowerBound }
        #expect(pages == [1...60, 61...110, 111...150, 151...200])
        #expect(map.durationMs < 2000)
    }

    @Test("Without vectors the titles and folders still find related documents")
    func withoutVectors() {
        func unit(_ id: String, _ title: String, _ folder: String) -> CorpusUnit {
            CorpusUnit(id: id, documentID: id, title: title, pages: nil, kind: .script, role: .core, folders: [folder], pageCount: 5, minutes: 10, headings: [], terms: [], number: nil, examGaps: 0, cards: 0)
        }
        let units = [unit("a", "VL 07 Schuss", "Vorlesungen"), unit("b", "Schussverletzungen", "Module"), unit("c", "Schweigepflicht", "Module"), unit("d", "Kälte", "X"), unit("e", "VL 5 Kaelte", "Y")]
        let groups = CorpusInventoryBuilder.cluster(units, vectors: nil).map { Set($0.map { units[$0].id }) }
        #expect(groups.contains(["a", "b"]) && groups.contains { $0.isSuperset(of: ["d", "e"]) }, "\(groups)")
    }

    @Test("Numbers, titles, roles and reading time")
    func details() {
        #expect(CorpusInventoryBuilder.number(in: "VL_07_Schuss") == 7 || CorpusInventoryBuilder.number(in: "VL 07 Schuss") == 7)
        #expect(CorpusInventoryBuilder.number(in: "S 03 Verkehrsmedizin") == 103)
        #expect(CorpusInventoryBuilder.number(in: "Anämien 2024") == nil)
        #expect(CorpusInventoryBuilder.topicTitle("vl-3-immundefekte-ws2122") == "Immundefekte")
        #expect(CorpusInventoryBuilder.topicTitle("VL 10 Todeszeitschaetzung v2") == "Todeszeitschaetzung")
        #expect(CorpusInventoryBuilder.readableFolder("01_Vorlesungen") == "Vorlesungen" && CorpusInventoryBuilder.readableFolder("9. Semester - Rechtsmedizin") == "9. Semester - Rechtsmedizin")
        // Two minutes per full page, one per slide, less when there is little text, speech by its length.
        #expect(CorpusInventoryBuilder.minutes(kind: .script, pages: 10, characters: 40_000, isRecording: false) == 20)
        #expect(CorpusInventoryBuilder.minutes(kind: .slides, pages: 10, characters: 40_000, isRecording: false) == 10)
        #expect(CorpusInventoryBuilder.minutes(kind: .script, pages: 10, characters: 2_000, isRecording: false) == 5)
        #expect(CorpusInventoryBuilder.minutes(kind: .recording, pages: 1, characters: 45_000, isRecording: true) == 50)
        #expect(CorpusInventoryBuilder.commonFolder([["a", "b", "c"], ["a", "b", "d"], ["a", "b"], ["a", "b", "e"], ["x"]]) == 2)
    }

    @Test("Past exam questions with poor answers are counted at the chapter they point to")
    func examGaps() throws {
        let db = try Course.database()
        func item(_ status: ExamCoverageStatus, _ document: String?, _ page: Int) -> ExamQuestionCoverageItem {
            ExamQuestionCoverageItem(question: ImportedExamQuestion(number: 1, question: "Frage zu \(document ?? "nichts")"), status: status, termOverlap: 0, topScore: 0,
                                     evidence: document.map { [ExamEvidenceHit(documentID: $0, documentTitle: "", pageNumber: page, breadcrumb: "", excerpt: "", score: 1)] } ?? [])
        }
        let report = ExamCoverageReport(sourceLabel: "Altklausur", items: [item(.gap, "buch", 120), item(.partial, "vl2", 1), item(.covered, "vl1", 1), item(.gap, nil, 0)])
        try db.saveStudyArtifact(StudyArtifact(kind: .pastExamDiff, title: "Alt", payloadJSON: StudyArtifact.encodePayload(report)))
        let map = try CorpusInventoryBuilder.build(db: db, documents: try db.listDocuments())
        #expect(map.clusters.first { $0.units.contains { $0.id == "vl2" } }?.examGaps == 2)
        #expect(map.clusters.first { $0.units.contains { $0.id == "vl1" } }?.examGaps == 0 && map.openExamGaps == ["Frage zu nichts"])
        let plan = try StudyPlanService.instantPlan(title: "P", inventory: map, options: .init())
        #expect(plan.steps.first?.documents.contains { $0.documentID == "vl2" } == true, "Gaps first")
    }
}

@Suite("Study plan")
struct StudyPlanTests {
    private func inventory() throws -> (HippoDatabase, CorpusInventory) {
        let db = try Course.database()
        return (db, try CorpusInventoryBuilder.build(db: db, documents: try db.listDocuments()))
    }

    @Test("Instant plan contains every document and is spread over the days until the exam")
    func instantPlan() throws {
        let (_, map) = try inventory()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var options = StudyPlanService.Options(minutesPerDay: 60, startDate: start)
        let plan = try StudyPlanService.instantPlan(title: "Rechtsmedizin", inventory: map, options: options)
        #expect(StudyPlanService.missingDocuments(plan, scope: map.documentIDs).isEmpty)
        #expect(plan.steps.count == map.clusters.count && plan.minutes == map.minutes)
        let dates = plan.steps.compactMap(\.targetDate)
        #expect(dates.count == plan.steps.count && dates == dates.sorted())
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: start), to: Date(timeIntervalSince1970: dates.last!)).day!
        #expect(days == (plan.minutes - 1) / 60, "\(plan.minutes) minutes need \(days + 1) days")

        // An exam in three days needs more time per day, and no step may lie after it.
        options.examDate = start.addingTimeInterval(3 * 86_400)
        let tight = try StudyPlanService.instantPlan(title: "R", inventory: map, options: options)
        #expect(StudyPlanService.requiredMinutesPerDay(tight, options: options) >= tight.minutes / 3)
        #expect(tight.steps.compactMap(\.targetDate).allSatisfy { $0 <= options.examDate!.timeIntervalSince1970 })
        #expect(throws: StudyPlanService.PlanError.self) { try StudyPlanService.instantPlan(title: "", inventory: CorpusInventory(), options: options) }
    }

    @Test("An incomplete answer of the model is completed: nothing gets lost, additions are marked")
    func completenessGate() async throws {
        let (_, map) = try inventory()
        let prompt = StudyPlanService.PromptMap(map)
        #expect(!prompt.usesClusters)
        func key(_ id: String) -> String { prompt.unitsByKey.first { $0.value.first?.id == id }!.key }
        // Names one document twice and an unknown one; leaves out most of them.
        let answer = """
        Hier ist der Plan:
        ```json
        {"steps":[{"title":"Schusswaffen","goal":"Schusszeichen erklären","topics":["Schmauch"],"items":["\(key("vl1"))","D99"]},
                  {"title":"Schweigepflicht und Recht","goal":"Ausnahmen nennen","topics":["Recht"],"items":["\(key("mod3"))","\(key("vl1"))"]},]}
        ```
        """
        let plan = try await StudyPlanService.aiPlan(title: "R", inventory: map, options: .init(), modelName: "test") { _, _, _ in answer }
        #expect(StudyPlanService.missingDocuments(plan, scope: map.documentIDs).isEmpty)
        let refs = plan.steps.flatMap(\.documents)
        #expect(Set(refs.map(\.id)).count == refs.count && refs.count == map.clusters.flatMap(\.units).count, "Every document and chapter exactly once")
        // The rest of the topic goes to the step that has its beginning.
        #expect(Set(plan.steps[0].documents.map(\.documentID)) == ["vl1", "mod1", "buch"] && plan.steps[0].documents.filter(\.addedByCheck).count == 2)
        #expect(plan.steps[0].summary == "Schusszeichen erklären" && plan.modelUsed == "test")
        #expect(plan.steps.contains { $0.documents.contains { $0.documentID == "alt" } })
        await #expect(throws: StudyPlanService.PlanError.self) {
            try await StudyPlanService.aiPlan(title: "R", inventory: map, options: .init()) { _, _, _ in "Dazu kann ich nichts sagen." }
        }
    }

    @Test("Large scopes are planned by topics, so that prompt and answer stay short")
    func largeScope() async throws {
        let clusters = (0..<150).map { i in
            CorpusTopicCluster(id: "t\(i)", title: "Thema \(i)", folder: "", units: (0..<4).map { j in
                CorpusUnit(id: "d\(i)-\(j)", documentID: "d\(i)-\(j)", title: "Dokument \(i) \(j)", pages: nil, kind: .script, role: .core, folders: [], pageCount: 5, minutes: 10,
                           headings: [], terms: [], number: nil, examGaps: 0, cards: 0)
            }, keyTerms: [])
        }
        let map = CorpusInventory(clusters: clusters, documentIDs: clusters.flatMap(\.documentIDs))
        let prompt = StudyPlanService.PromptMap(map)
        #expect(prompt.usesClusters && prompt.text.count / 4 < 12_000)
        let plan = try await StudyPlanService.aiPlan(title: "G", inventory: map, options: .init()) { _, _, _ in
            #"{"steps":[{"title":"Alles Erste","goal":"","topics":[],"items":["T1–T100"]}]}"#
        }
        #expect(StudyPlanService.missingDocuments(plan, scope: map.documentIDs).isEmpty)
        #expect(plan.steps[0].documents.count >= 400)
    }

    @Test("Checking off in the reader raises the step at once; a chapter counts by its pages")
    func liveProgress() {
        let step = StudyPlanStep(title: "S", documents: [
            StudyPlanDocumentRef(documentID: "a", title: "A"), StudyPlanDocumentRef(documentID: "b", title: "B"),
            StudyPlanDocumentRef(documentID: "buch", title: "Kapitel", pageStart: 11, pageEnd: 20, role: .deepening),
        ])
        var progress = ["a": DocumentProgress(documentID: "a", status: .learned)]
        #expect(step.progress(progress) == StudyPlanProgress(done: 1, total: 3, fraction: 1.0 / 3))
        var book = DocumentProgress(documentID: "buch", totalPages: 300)
        for page in 11...18 { book.markRead(page: page, seconds: 5) }
        progress["buch"] = book
        #expect(step.progress(progress).done == 1)
        book.markRead(page: 19, seconds: 5)
        progress["buch"] = book
        #expect(step.progress(progress).done == 2, "9 of 10 pages")
        // A removed document must not block the step for good.
        #expect(step.progress(progress, existing: ["a", "buch"]).isComplete)
        var manual = step
        manual.manualDone = true
        #expect(manual.progress([:]).isComplete)
        let plan = StudyPlan(title: "P", steps: [StudyPlanStep(title: "kurz", documents: [StudyPlanDocumentRef(documentID: "a", title: "A")], estimatedMinutes: 10),
                                                 StudyPlanStep(title: "lang", documents: [StudyPlanDocumentRef(documentID: "b", title: "B")], estimatedMinutes: 30)])
        #expect(plan.progress(progress).percent == 25 && plan.nextStep(progress)?.title == "lang")
    }

    @Test("Study queue of a step: only the chapter of a book has to be read")
    func chapterQueue() throws {
        var queue = StudyQueueState(title: "S", documentIDs: ["a", "buch"], chapters: ["buch": [31...40, 11...20]])
        var progress = ["a": DocumentProgress(documentID: "a", status: .learned)]
        #expect(queue.advanceToUnlearned(progress: progress) == "buch" && queue.chapters(of: "buch") == [11...20, 31...40] && queue.chapters(of: "a").isEmpty)
        var book = DocumentProgress(documentID: "buch", totalPages: 300)
        for page in 11...20 { book.markRead(page: page, seconds: 0) }
        progress["buch"] = book
        #expect(queue.doneCount(progress) == 1, "The second chapter is still open; the pages between do not belong to it")
        for page in 31...40 { book.markRead(page: page, seconds: 0) }
        progress["buch"] = book
        #expect(queue.doneCount(progress) == 2 && queue.advanceToUnlearned(progress: progress) == nil && book.status == .inProgress)
        #expect(try JSONDecoder().decode(StudyQueueState.self, from: JSONEncoder().encode(queue)) == queue)
    }

    @Test("Plans are stored with their steps, follow duplicates and vanish with their artifact")
    func storage() throws {
        let (db, map) = try inventory()
        var plan = try StudyPlanService.instantPlan(title: "R", inventory: map, options: .init(examDate: Date(timeIntervalSince1970: 1_900_000_000)), collectionID: "c")
        try db.saveStudyPlan(plan)
        #expect(try db.studyPlan(id: plan.id) == plan)
        plan.steps.swapAt(0, 1)
        plan.steps[0].manualDone = true
        plan.steps.removeLast()
        try db.saveStudyPlan(plan)
        #expect(try db.listStudyPlans() == [plan])
        try db.transferPlanReferences(from: "vl1", to: "neu")
        #expect(try db.studyPlan(id: plan.id)?.documentIDs.contains("neu") == true)
        try db.saveStudyArtifact(StudyArtifact(id: plan.id, kind: .studyPlan, title: "R"))
        try db.saveStudyArtifact(StudyArtifact(id: plan.id, kind: .studyPlan, title: "R neu"))
        #expect(try db.listStudyPlans().count == 1, "Saving the list entry again keeps the plan")
        try db.deleteStudyArtifact(id: plan.id)
        #expect(try db.listStudyPlans().isEmpty)
    }
}

@Suite("Study bundle")
struct StudyBundleTests {
    private func bundle() throws -> StudyBundleExporter.Bundle {
        let db = try Course.database()
        let documents = try db.listDocuments()
        try db.saveDocumentProgress(DocumentProgress(documentID: "vl1", status: .learned, totalPages: 6, readSeconds: 600))
        try db.saveAnnotation(ReaderAnnotation(documentID: "vl1", pageNumber: 3, kind: .highlight, selectedText: "Schmauch-\nhöhle", noteText: ""))
        try db.saveAnnotation(ReaderAnnotation(documentID: "vl1", pageNumber: 2, kind: .note, noteText: "Unbedingt | merken"))
        let anchor = SourceAnchor(index: 1, documentID: "vl1", documentTitle: "VL 01 Schuss", pageNumber: 3, excerpt: "Wortlaut")
        try db.saveStudyArtifact(StudyArtifact(id: "own", kind: .studySheet, title: "Lernblatt: Schuss", markdown: "# Lernblatt: Schuss\n\n## Zeichen\n\nSchmauch [1]\n\n```\n# kein Titel\n```").withAnchors([anchor]))
        let foreign = SourceAnchor(index: 1, documentID: "anderswo", documentTitle: "X", excerpt: "")
        try db.saveStudyArtifact(StudyArtifact(id: "foreign", kind: .studySheet, title: "Fremdes Blatt", markdown: "x").withAnchors([foreign]))
        try db.saveStudyCard(StudyCard(documentID: "vl1", pageNumber: 4, sourceTitle: "VL 01", kind: .cloze, front: "Kaliber {{c1::9 mm}} | Para", back: ""))
        let map = try CorpusInventoryBuilder.build(db: db, documents: documents)
        try db.saveStudyPlan(try StudyPlanService.instantPlan(title: "Plan R", inventory: map, options: .init()))
        return try StudyBundleExporter.collect(db: db, title: "Rechtsmedizin: Teil 1/2", documents: documents)
    }

    @Test("Markdown has progress, plan, notes, artifacts with sources and cards")
    func markdown() throws {
        let bundle = try bundle()
        #expect(bundle.artifacts.map(\.id) == ["own"], "Artifacts about other documents stay out")
        let text = StudyBundleExporter.markdown(bundle)
        for part in ["| VL 01 Schuss | 6 | Gelernt | 10 min |", "## Lernplan: Plan R", "- [x] VL 01 Schuss", "- **S. 2**\n  - Notiz: Unbedingt | merken", "- **S. 3** – „Schmauch- höhle“",
                     "### Lernblatt: Schuss", "##### Zeichen", "\n# kein Titel\n", "- [1] VL 01 Schuss, S. 3", "| Kaliber […] \\| Para | Kaliber 9 mm \\| Para |"] {
            #expect(text.contains(part), "missing: \(part)")
        }
        #expect(!text.contains("Fremdes Blatt"))
        #expect(text.components(separatedBy: "\n").filter { $0.hasPrefix("# ") && $0 != "# kein Titel" }.count == 1, "One title")
    }

    @Test("Files are written next to each other; an earlier export is kept")
    func files() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let bundle = try bundle()
        let first = try StudyBundleExporter.write(bundle, into: parent), second = try StudyBundleExporter.write(bundle, into: parent)
        #expect(first.folder != second.folder && first.folder.lastPathComponent == "Rechtsmedizin – Teil 1-2 – Lernpaket")
        #expect(FileManager.default.fileExists(atPath: first.folder.appendingPathComponent("Artefakte/Lernblatt – Schuss.md").path))
        if TypstToolchain.isInstalled {
            let pdf = try #require(first.pdf.flatMap { PDFDocument(url: $0) })
            #expect(pdf.string?.contains("Schmauch") == true)
            let size = pdf.page(at: 0)!.bounds(for: .mediaBox).size
            #expect(abs(size.width - 595) < 2 && abs(size.height - 842) < 2, "A4")
        }
    }

    @Test("Without Typst the PDF is printed from the web page: finished quickly, with A4 pages and all of the text", .timeLimit(.minutes(1)))
    @MainActor func webFallback() async throws {
        var bundle = try bundle()
        let sheet = (1...40).map { "## Abschnitt \($0)\n\nText zu Punkt \($0) mit einer Tabelle.\n\n| Befund | Wert |\n|---|---|\n| Zeile \($0) | \($0 * 3) mg |" }.joined(separator: "\n\n")
        bundle.artifacts.append(StudyArtifact(kind: .studySheet, title: "Langes Blatt", markdown: sheet))
        let html = StudyDocumentExporter.renderHTMLDocument(title: "R", subtitle: "Lernpaket", markdown: StudyBundleExporter.markdown(bundle))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-web-\(UUID().uuidString).pdf")
        let rendered = await WebKitA4PDFRenderer.render(html: html, to: target)
        #expect(rendered)
        let pdf = try #require(PDFDocument(url: target))
        #expect((4...40).contains(pdf.pageCount), "\(pdf.pageCount) pages")
        let size = try #require(pdf.page(at: 0)).bounds(for: .mediaBox).size
        #expect(abs(size.width - 595) < 2 && abs(size.height - 842) < 2)
        #expect(pdf.string?.contains("Abschnitt 40") == true && pdf.string?.contains("Schmauch") == true)
    }
}

@Suite("Selected scope")
struct StudyScopeTests {
    @Test("A selection without documents is not the whole library")
    func emptySelection() {
        #expect(StudyScope(documentIDs: [], summary: "Leer", collectionID: "c").isEmpty)
        #expect(!StudyScope(documentIDs: nil, summary: "Ganze Bibliothek", collectionID: "").isEmpty)
        #expect(!StudyScope(documentIDs: ["a"], summary: "", collectionID: "c").isEmpty)
    }

    @Test("Cards and mistakes follow their document; without one, their collection")
    func membership() {
        func isIn(_ document: String, _ collection: String, _ documents: Set<String>?) -> Bool {
            StudyScope.includes(documentID: document, collectionID: collection, documents: documents, collections: ["recht"], known: ["a", "b"])
        }
        #expect(isIn("a", "falsch", ["a"]) && !isIn("b", "recht", ["a"]), "The document decides, not the collection it was filed under")
        #expect(isIn("", "recht", ["a"]) && isIn("geloescht", "recht", ["a"]) && !isIn("", "andere", ["a"]))
        #expect(isIn("b", "andere", nil), "Nothing selected: everything")
    }
}
