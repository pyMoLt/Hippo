import Foundation
import SQLite3
import Testing
@testable import HippoApp
@testable import HippoCore

@Suite("Sources, artifact hub, clean-up & study extras")
struct ArtifactsAndCitationsTests {
    private static func temporaryPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("hippo-d2-\(UUID().uuidString).sqlite").path
    }

    private func database() throws -> HippoDatabase { try HippoDatabase(path: Self.temporaryPath()) }

    static func hit(_ n: Int, document: String = "doc", page: Int? = nil, text: String? = nil, breadcrumb: String? = nil,
                    path: String = "/tmp/a.pdf") -> SearchResultItem {
        SearchResultItem(
            rank: n, score: 0.9, vectorScore: 0.9, keywordScore: 0.5, chunkID: "chunk\(n)", documentID: document,
            documentTitle: "Lehrbuch_\(document)", documentPath: path, collectionID: "col", collectionName: "Gynäkologie",
            moduleID: "", moduleName: "", pageNumber: page ?? n, breadcrumb: breadcrumb ?? "Lehrbuch > Kapitel \(n)", contextBefore: "",
            matchedContent: text ?? "Aussage Nummer \(n) über Präeklampsie mit einem Grenzwert von \(n)40/90 mmHg.", contextAfter: "",
            fullPageImagePath: "", figuresOnPage: []
        )
    }

    // MARK: Source anchors

    @Test("Anchors keep title, page, section, excerpt and check mark; long excerpts end at a word")
    func anchorRoundTrip() throws {
        var anchor = SourceAnchor(hit: Self.hit(3, text: String(repeating: "Übermäßig langer Auszug ", count: 60)), index: 2)
        anchor.bbox = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        anchor.verifiedByUser = true
        #expect(anchor.documentTitle == "Lehrbuch doc")
        #expect(anchor.sectionTitle == "Kapitel 3")
        #expect(anchor.excerpt.count <= SourceAnchor.maxExcerptLength)
        #expect(["Übermäßig…", "langer…", "Auszug…"].contains { anchor.excerpt.hasSuffix($0) }, "Cut inside a word")

        let decoded = SourceAnchor.decodeList(SourceAnchor.encodeList([anchor]))
        #expect(decoded == [anchor])
        #expect(SourceAnchor.decodeList("[]").isEmpty && SourceAnchor.decodeList("").isEmpty && SourceAnchor.decodeList("{kaputt").isEmpty)
        // Fields that a later version adds or an earlier one did not know do not matter.
        #expect(SourceAnchor.decodeList(#"[{"documentID":"d","index":4,"neu":true}]"#).first?.index == 4)
    }

    @Test("A hit in a recording points to its time")
    func recordingAnchor() {
        let anchor = SourceAnchor(hit: Self.hit(1, breadcrumb: "Vorlesung 4 > 24:15 – 25:40", path: "/tmp/vl4.m4a"), index: 1)
        #expect(anchor.timestampSeconds == 1455, "\(String(describing: anchor.timestampSeconds))")
        #expect(anchor.locationLabel == "24:15")
        #expect(SourceAnchor.seconds(fromTimecode: "1:02:03") == 3723)
        #expect(SourceAnchor.timecode(3723) == "1:02:03")
        #expect(SourceAnchor(hit: Self.hit(1, breadcrumb: "Buch > Verhältnis 1:20"), index: 1).timestampSeconds == nil)
    }

    // MARK: Citation numbers

    @Test("Citations are read, renumbered and removed when their source does not exist")
    func renumbering() {
        #expect(CitationIndexing.cited(in: "A [3]. B [1, 3] C [12–14] [ABB:F1] [Link](https://x.y)") == [3, 1, 12, 13, 14])
        #expect(CitationIndexing.cited(in: "X [Bild zu Quelle 5]. Y [Quellen 1, 2]. Z [Source 7]. [Quelle unbekannt]") == [5, 1, 2, 7])
        #expect(CitationIndexing.renumber("A [3], B [9], C [1; 3].", mapping: [3: 1, 1: 2]) == "A [1], B , C [2, 1].")
        let anchors = (1...5).map { SourceAnchor(hit: Self.hit($0), index: $0) }
        let compact = CitationIndexing.compact(text: "X [4]. Y [2, 4]. Z [77].", anchors: anchors)
        #expect(compact.text == "X [1]. Y [2, 1]. Z .")
        #expect(compact.anchors.map(\.index) == [1, 2])
        #expect(compact.anchors.map(\.chunkID) == ["chunk4", "chunk2"])
        // Without any citation the sources stay available as evidence.
        #expect(CitationIndexing.compact(text: "Ohne Belege", anchors: anchors).anchors.count == 5)
    }

    @Test("Parallel quiz batches cite the numbers of one common source list")
    func quizNumbering() async throws {
        let passages = (1...12).map { Self.hit($0) }
        let completer: StudyLLMCompleter = { _, prompt, _ in
            // Answers with the first source of its own window, as a model does.
            let number = CitationIndexing.cited(in: prompt).first ?? 1
            return #"[{"stem":"Frage zu Quelle \#(number) mit genug Text?","options":["a","b","c","d","e"],"correctIndex":1,"explanation":"Weil [\#(number)] und [99].","sourceIndex":\#(number)}]"#
        }
        let questions = try await StudyStudioService.generateMCQuiz(topic: "T", count: 8, passages: passages, settings: HippoSettings(), completer: completer)
        #expect(questions.count == 4)
        for question in questions {
            #expect(question.pageNumber == question.citationIndex, "Number and source must belong together")
            #expect(CitationIndexing.cited(in: question.explanation) == [question.citationIndex], "Invented source [99] must be gone")
        }
        #expect(Set(questions.map(\.citationIndex)).count > 1)
    }

    @Test("Source comparison turns lecture and textbook labels into one numbered list")
    func diffLabels() {
        let separated = StudyStudioService.SeparatedDiffSources(lecture: [Self.hit(1), Self.hit(2)], textbook: [Self.hit(3, document: "buch")])
        let prompt = StudyStudioService.formatSeparatedDiffSources(separated)
        let result = StudySynthesisPipeline.resolveDiffLabels(
            "Beide [V1], [L1]. Nur VL [V2, L1]. | Merkmal | Vorlesung [Vx] | falsch [L7]", separated: separated, prompt: prompt)
        #expect(result.text == "Beide [1], [3]. Nur VL [2, 3]. | Merkmal | Vorlesung  | falsch")
        #expect(result.anchors.map(\.documentID) == ["doc", "doc", "buch"])
    }

    @Test("The multi-document pipeline returns exactly the cited passages as sources")
    func pipelineAnchors() async throws {
        let passages = [Self.hit(1, document: "a", page: 7), Self.hit(2, document: "b", page: 19), Self.hit(3, document: "b", page: 24)]
        let completer: StudyLLMCompleter = { system, prompt, _ in
            if system.contains("atomare Kernfakten") { return "[]" }
            let numbers = CitationIndexing.cited(in: prompt)
            return "### Abschnitt\nEin ausreichend langer Text mit Beleg [\(numbers.last ?? 0)] und einem erfundenen [250]. " + String(repeating: "Inhalt ", count: 40)
        }
        let result = try await StudySynthesisPipeline.synthesize(
            kind: .studySheet, topic: "Präeklampsie", depth: .highYield, passages: passages, settings: HippoSettings(),
            enableCoverageCheck: false, completer: completer
        )
        #expect(!result.anchors.isEmpty)
        #expect(Set(CitationIndexing.cited(in: result.markdown)) == Set(result.anchors.map(\.index)))
        #expect(result.anchors.map(\.index) == Array(1...result.anchors.count))
        #expect(!result.markdown.contains("250"))
    }

    // MARK: Migration and persistence

    @Test("A database of the previous version gets the new columns; its artifacts and chats stay")
    func additiveMigration() throws {
        let path = Self.temporaryPath()
        var handle: OpaquePointer?
        #expect(sqlite3_open(path, &handle) == SQLITE_OK)
        let old = """
            CREATE TABLE study_artifacts (id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL, scope_summary TEXT NOT NULL DEFAULT '',
                collection_id TEXT NOT NULL DEFAULT '', markdown TEXT NOT NULL DEFAULT '', payload_json TEXT NOT NULL DEFAULT '',
                citations_json TEXT NOT NULL DEFAULT '[]', created_at REAL NOT NULL, updated_at REAL NOT NULL);
            INSERT INTO study_artifacts VALUES ('alt', 'study_sheet', 'Altes Blatt', '', '', '# Text', '', '[]', 1, 2);
            CREATE TABLE saved_sessions (id TEXT PRIMARY KEY, title TEXT NOT NULL, scope_summary TEXT NOT NULL DEFAULT '', scope_json TEXT NOT NULL DEFAULT '{}',
                turns_json TEXT NOT NULL DEFAULT '[]', pinned INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL);
            INSERT INTO saved_sessions VALUES ('chat', 'Alter Chat', '', '{}', '[{"id":"t","question":"F","answer":"A","modelUsed":"","sources":[],"timestamp":1}]', 1, 1, 2);
        """
        #expect(sqlite3_exec(handle, old, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        for _ in 0..<2 { // Opening again must not fail or change anything.
            let db = try HippoDatabase(path: path)
            let artifact = try #require(try db.studyArtifact(id: "alt"))
            #expect(artifact.title == "Altes Blatt" && artifact.lifecycleState == .active && !artifact.pinned && artifact.sourceCount == 0)
            let session = try #require(try db.listSessions().first)
            #expect(session.pinned && session.lifecycleState == .active && session.turns.first?.answer == "A" && session.anchors.isEmpty)
        }
    }

    @Test("Every artifact type is stored with content, sources and progress and comes back unchanged")
    func allKindsPersist() throws {
        let db = try database()
        let anchors = [SourceAnchor(hit: Self.hit(1), index: 1), SourceAnchor(hit: Self.hit(2), index: 2)]
        let question = MCQuestion(stem: "Frage?", options: ["a", "b", "c", "d", "e"], correctIndex: 2, explanation: "Weil [1]", citationIndex: 1)
        let quiz = MCQuizPayload(questions: [question], answers: [question.id: 2], isSimulation: true, remainingSeconds: 42, elapsedSeconds: 48)
        let step = ClinicalCaseStep(stageTitle: "S1", prompt: "", question: "Was tun?", idealAnswer: "Das [2]")
        let clinicalCase = ClinicalCasePayload(clinicalCase: ClinicalCase(title: "Fall", vignette: "V", steps: [step], takeHome: ""),
                                               notes: [step.id: "Meine Notiz"], revealedAnswers: [step.id])
        let feynman = FeynmanPayload(topic: "T", explanation: "E", evaluation: FeynmanEvaluation(
            score: 80, correct: ["x"], missing: [], contradictions: [], summary: "", followUpQuestion: ""))
        let map = MindMapGraph(title: "M", nodes: [MindMapNode(id: "r", label: "M", level: 0), MindMapNode(label: "K", level: 1, parentID: "r", documentID: "doc")])
        let report = ExamCoverageReport(sourceLabel: "Altfragen", items: [])
        let entry = ExamFAQEntry(question: "Q?", answer: "A [1]", level: .pitfall)
        let faq = ExamFAQPayload(entries: [entry], known: [entry.id])
        let timeline = TimelinePayload(steps: [TimelineStep(stageLabel: "I", title: "Beginn", keyFindings: ["b"], citationIndices: [1])])
        let podcast = PodcastScript(title: "P", style: .deepDive, turns: [PodcastTurn(speaker: "Host A", text: "Hallo", citationIndices: [1])])
        let payloads: [StudyArtifactKind: String] = [
            .mcQuiz: StudyArtifact.encodePayload(quiz), .clinicalCase: StudyArtifact.encodePayload(clinicalCase),
            .feynmanEval: StudyArtifact.encodePayload(feynman), .mindMap: StudyArtifact.encodePayload(map),
            .pastExamDiff: StudyArtifact.encodePayload(report), .examFAQ: StudyArtifact.encodePayload(faq),
            .timeline: StudyArtifact.encodePayload(timeline), .podcastScript: StudyArtifact.encodePayload(podcast),
        ]
        for kind in StudyArtifactKind.allCases {
            try db.saveStudyArtifact(StudyArtifact(id: kind.rawValue, kind: kind, title: kind.displayName, markdown: "# \(kind.rawValue)",
                                                   payloadJSON: payloads[kind] ?? "", documentID: "doc").withAnchors(anchors))
        }

        let stored = Dictionary(uniqueKeysWithValues: try db.listStudyArtifacts(limit: 100).map { ($0.kind, $0) })
        #expect(stored.count == StudyArtifactKind.allCases.count)
        for artifact in stored.values {
            #expect(artifact.anchors == anchors && artifact.sourceCount == 2 && artifact.verifiedCount == 0 && artifact.documentID == "doc")
        }
        #expect(stored[.mcQuiz]?.payload(MCQuizPayload.self) == quiz)
        #expect(stored[.clinicalCase]?.payload(ClinicalCasePayload.self) == clinicalCase)
        #expect(stored[.feynmanEval]?.payload(FeynmanPayload.self) == feynman)
        #expect(stored[.mindMap]?.payload(MindMapGraph.self) == map)
        #expect(stored[.pastExamDiff]?.payload(ExamCoverageReport.self) == report)
        #expect(stored[.examFAQ]?.payload(ExamFAQPayload.self) == faq)
        #expect(stored[.timeline]?.payload(TimelinePayload.self) == timeline)
        #expect(stored[.podcastScript]?.payload(PodcastScript.self) == podcast)
        #expect(stored[.studySheet]?.payload(MCQuizPayload.self) == nil)
        #expect(stored[.studySheet]?.exportMarkdown.contains("- [2] Lehrbuch doc, S. 2 – Kapitel 2") == true)
    }

    @Test("A check mark is stored, counted and survives progress updates")
    func verifiedToggle() throws {
        let db = try database()
        let artifact = StudyArtifact(id: "a", kind: .mcQuiz, title: "Q").withAnchors([1, 2, 3].map { SourceAnchor(hit: Self.hit($0), index: $0) })
        try db.saveStudyArtifact(artifact)
        #expect(try db.setArtifactSourceVerified(id: "a", anchorIndex: 2, verified: true).map(\.verifiedByUser) == [false, true, false])
        try db.updateArtifactPayload(id: "a", payloadJSON: "{}")
        var stored = try #require(try db.studyArtifact(id: "a"))
        #expect(stored.verifiedCount == 1 && stored.anchors[1].verifiedByUser && stored.payloadJSON == "{}")
        try db.setArtifactSourceVerified(id: "a", anchorIndex: 2, verified: false)
        stored = try #require(try db.studyArtifact(id: "a"))
        #expect(stored.verifiedCount == 0)
        #expect(try db.setArtifactSourceVerified(id: "a", anchorIndex: 9, verified: true).isEmpty)
    }

    @Test("Sources of a chat are stored with their check marks")
    func chatAnchors() throws {
        let db = try database()
        var anchors = [SourceAnchor(hit: Self.hit(1), index: 1), SourceAnchor(hit: Self.hit(2), index: 2)]
        anchors[1].verifiedByUser = true
        let turn = SavedSessionTurn(question: "F", answer: "A [2]", sources: [Self.hit(1), Self.hit(2)], anchors: anchors)
        try db.saveSession(SavedSearchSession(id: "s", title: "Chat", turns: [turn]))
        #expect(try db.listSessions().first?.anchors == anchors)
    }

    // MARK: Clean-up

    private struct CleanupFixture {
        let db: HippoDatabase
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        func age(_ days: Double) -> Double { now.timeIntervalSince1970 - days * 86_400 }

        func add(_ id: String, kind: StudyArtifactKind = .studySheet, days: Double, state: ArtifactLifecycleState = .active, pinned: Bool = false) throws {
            try db.saveStudyArtifact(StudyArtifact(
                id: id, kind: kind, title: id, markdown: String(repeating: "x", count: 1000), createdAt: age(days), updatedAt: age(days),
                lifecycleState: state, pinned: pinned, archivedAt: state == .archived ? age(days) : nil, trashedAt: state == .trashed ? age(days) : nil
            ))
        }

        func state(_ id: String) throws -> ArtifactLifecycleState? { try db.studyArtifact(id: id)?.lifecycleState }
    }

    @Test("Archiving follows the chosen number of days", arguments: [14, 30, 90, 180])
    func archiveLimits(days: Int) throws {
        let f = CleanupFixture(db: try database())
        try f.add("alt", days: Double(days) + 1)
        try f.add("neu", days: Double(days) - 1)
        let result = try f.db.sweepArtifactLifecycle(archiveAfterDays: days, deleteAfterDays: 0, now: f.now)
        #expect(result.archived == 1 && result.deleted == 0)
        #expect(try f.state("alt") == .archived)
        #expect(try f.state("neu") == .active)
    }

    @Test("0 days means never, whatever the age")
    func neverIsNever() throws {
        let f = CleanupFixture(db: try database())
        try f.add("alt", days: 5000)
        try f.add("papierkorb", days: 5000, state: .trashed)
        #expect(try f.db.sweepArtifactLifecycle(archiveAfterDays: 0, deleteAfterDays: 0, now: f.now).isEmpty)
        #expect(try f.state("alt") == .active)
        #expect(try f.state("papierkorb") == .trashed)
        #expect(HippoSettings().artifactAutoArchiveDays == 0 && HippoSettings().artifactAutoDeleteDays == 0)
    }

    @Test("Deleting touches only archive and trash and starts counting when they were moved there")
    func deleteLimits() throws {
        let f = CleanupFixture(db: try database())
        try f.add("archiv-alt", days: 31, state: .archived)
        try f.add("papierkorb-alt", days: 31, state: .trashed)
        try f.add("papierkorb-neu", days: 29, state: .trashed)
        try f.add("aktiv-alt", days: 4000)
        let result = try f.db.sweepArtifactLifecycle(archiveAfterDays: 30, deleteAfterDays: 30, now: f.now)
        #expect(result.deleted == 2 && result.archived == 1 && result.freedBytes >= 2000)
        #expect(try f.state("archiv-alt") == nil)
        #expect(try f.state("papierkorb-alt") == nil)
        #expect(try f.state("papierkorb-neu") == .trashed)
        // Archived in this run: it stays for the full period, although it is old.
        #expect(try f.state("aktiv-alt") == .archived)
        #expect(try f.db.sweepArtifactLifecycle(archiveAfterDays: 30, deleteAfterDays: 30, now: f.now.addingTimeInterval(86_400)).deleted == 0)
    }

    @Test("Pins, active study plans, cards and reader annotations are never cleaned up")
    func protectedItems() throws {
        let f = CleanupFixture(db: try database())
        try f.add("angepinnt", days: 9000, pinned: true)
        try f.add("angepinnt-archiv", days: 9000, state: .archived, pinned: true)
        try f.add("plan", kind: .studyPlan, days: 9000)
        try f.db.saveSession(SavedSearchSession(id: "chat-pin", title: "P", pinned: true, createdAt: 1, updatedAt: 1))
        try f.db.saveSession(SavedSearchSession(id: "chat", title: "C", createdAt: 1, updatedAt: 1))
        try f.db.saveStudyCard(StudyCard(id: "karte", front: "F", back: "B", createdAt: 1))
        try f.db.saveModule(LibraryModule(id: "m", name: "M", iconName: "x"))
        try f.db.saveCollection(LibraryCollection(id: "c", moduleID: "m", name: "C"))
        try f.db.upsertDocument(LibraryDocument(id: "d", collectionID: "c", title: "D", filePath: "/tmp/d-\(UUID().uuidString).pdf"))
        try f.db.saveAnnotation(ReaderAnnotation(id: "note", documentID: "d", pageNumber: 1, createdAt: 1, updatedAt: 1))

        for _ in 0..<3 { try f.db.sweepArtifactLifecycle(archiveAfterDays: 14, deleteAfterDays: 30, now: f.now.addingTimeInterval(400 * 86_400)) }
        #expect(try f.state("angepinnt") == .active)
        #expect(try f.state("angepinnt-archiv") == .archived)
        #expect(try f.state("plan") == .active)
        #expect(try f.db.listSessions(state: nil).first { $0.id == "chat-pin" }?.lifecycleState == .active)
        #expect(try f.db.listSessions(state: nil).first { $0.id == "chat" }?.lifecycleState == .archived)
        #expect(try f.db.listStudyCards().map(\.id) == ["karte"])
        #expect(try f.db.listAnnotations().map(\.id) == ["note"])
    }

    @Test("Trash and restore keep content; a restored artifact is not archived again at once")
    func restore() throws {
        let f = CleanupFixture(db: try database())
        try f.add("a", days: 100)
        try f.db.setArtifactLifecycle(id: "a", state: .trashed, now: f.now)
        #expect(try f.db.listStudyArtifacts(state: .trashed).count == 1)
        try f.db.setArtifactLifecycle(id: "a", state: .active, now: f.now)
        #expect(try f.db.sweepArtifactLifecycle(archiveAfterDays: 14, deleteAfterDays: 30, now: f.now).isEmpty)
        #expect(try f.db.studyArtifact(id: "a")?.trashedAt == nil)
    }

    // MARK: FAQ and timeline

    @Test("Exam FAQ keeps valid references, levels and unique questions")
    func faqGeneration() async throws {
        let passages = (1...8).map { Self.hit($0) }
        let completer: StudyLLMCompleter = { _, prompt, _ in
            let n = CitationIndexing.cited(in: prompt).first ?? 1
            return """
            ```json
            [{"question":"Was ist an Quelle \(n) wichtig?","answer":"Antwort mit Beleg [\(n)] und Erfundenem [88].","level":"pitfall"},
             {"question":"Immer dieselbe Frage?","answer":"Antwort [\(n)].","level":"quatsch"}]
            ```
            """
        }
        let entries = try await StudyStudioService.generateExamFAQ(topic: "T", count: 9, passages: passages, settings: HippoSettings(), completer: completer)
        #expect(entries.filter { $0.question == "Immer dieselbe Frage?" }.count == 1)
        #expect(entries.contains { $0.level == .pitfall } && entries.contains { $0.level == .basic })
        #expect(entries.allSatisfy { !$0.answer.contains("88") && !CitationIndexing.cited(in: $0.answer).isEmpty })
        #expect(ExamFAQPayload(entries: entries).toMarkdown(title: "FAQ").hasPrefix("# FAQ\n\n## 1. "))
    }

    @Test("Timeline moves references out of the text into the list of the stage")
    func timelineParsing() {
        let sources = StudyStudioService.numbered((1...3).map { Self.hit($0) })
        let steps = StudyStudioService.parseTimeline(raw: """
        {"steps":[{"stageLabel":"Stadium I","title":"Beginn [2]","timeframeOrTrigger":"ab 20. SSW","keyFindings":["RR 140/90 [1]"],"clinicalAction":"Kontrolle","citationIndices":["3",9]},
                  {"title":"Folge"},{"keyFindings":["ohne Titel"]}]}
        """, sources: sources)
        #expect(steps.count == 2)
        #expect(steps[0].title == "Beginn" && steps[0].keyFindings == ["RR 140/90"])
        #expect(steps[0].citationIndices == [3, 1, 2])
        #expect(TimelinePayload(steps: steps).toMarkdown(title: "V").contains("## Stadium I: Beginn"))
    }

    @Test("The focus prompt reaches the model")
    func focusPrompt() async throws {
        let completer: StudyLLMCompleter = { _, prompt, _ in
            prompt.contains("Schwerpunkt des Nutzers") && prompt.contains("M2-Fallen")
                ? #"[{"title":"Gefunden","citationIndices":[1]}]"# : "[]"
        }
        let steps = try await StudyStudioService.generateTimeline(
            topic: "T", passages: [Self.hit(1)], settings: HippoSettings(), focus: "  M2-Fallen ", completer: completer)
        #expect(steps.count == 1)
        #expect(StudyStudioService.focusInstruction("   ").isEmpty)
    }

    // MARK: CSV

    @Test("Tables become CSV with byte order mark, umlauts and correct quoting")
    func csvExport() throws {
        let markdown = """
        # Dosierungen
        | Wirkstoff | Dosis | Beleg |
        |:---|---:|---|
        | **Nifedipin** | 10 mg; max. 60 mg | [1] |
        | Magnesium „i. v.“ | 4–6 g<br>über 20 min | sagt "langsam" |
        | Übelkeit \\| Erbrechen | =1+1 |

        ```
        | kein | Table |
        |---|---|
        ```
        Ein Satz mit | Strich.
        """
        let tables = TableCSVExporter.tables(in: markdown)
        #expect(tables.count == 1 && tables[0].title == "Dosierungen")
        #expect(tables[0].rows[2] == ["Übelkeit | Erbrechen", "=1+1", ""])
        let data = try #require(TableCSVExporter.csvData(from: markdown))
        #expect(data.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
        let lines = String(decoding: data.dropFirst(3), as: UTF8.self)
        #expect(lines.hasPrefix("Wirkstoff;Dosis;Beleg\r\nNifedipin;\"10 mg; max. 60 mg\";[1]\r\n"))
        #expect(lines.contains("\"4–6 g\nüber 20 min\";\"sagt \"\"langsam\"\"\""))
        #expect(lines.contains("Übelkeit | Erbrechen;'=1+1;"), "Cells must not run as formulas")
        #expect(try #require(TableCSVExporter.csv(from: markdown, separator: .comma)).contains("10 mg; max. 60 mg,[1]"))
        #expect(TableCSVExporter.csvData(from: "# Ohne Tabelle") == nil)
        #expect(TableCSVExporter.preferredSeparator(for: Locale(identifier: "de_DE")) == .semicolon)
        #expect(TableCSVExporter.preferredSeparator(for: Locale(identifier: "en_US")) == .comma)
    }

    // MARK: Hub

    @Test("Every artifact type belongs to exactly one category of the hub")
    @MainActor func hubCategories() {
        for kind in StudyArtifactKind.allCases {
            let item = ArtifactHubItem(content: .artifact(StudyArtifact(kind: kind, title: "")), id: "1", updatedAt: 0)
            #expect(ArtifactCategory.allCases.filter { $0 != .all && $0.contains(item) }.count == 1)
            #expect(ArtifactCategory.all.contains(item))
        }
    }

    @Test("The hub lists pinned items first and groups the rest by age")
    @MainActor func hubPeriods() {
        let now = Date()
        func item(_ id: String, days: Double, pinned: Bool = false) -> ArtifactHubItem {
            let time = now.timeIntervalSince1970 - days * 86_400
            return ArtifactHubItem(content: .artifact(StudyArtifact(id: id, kind: .studySheet, title: id, updatedAt: time, pinned: pinned)), id: id, updatedAt: time)
        }
        let groups = ArtifactPeriod.group([item("p", days: 400, pinned: true), item("h", days: 0), item("w", days: 3), item("m", days: 20), item("a", days: 90)], now: now)
        #expect(groups.map(\.title) == ["Angepinnt", "Heute", "Letzte 7 Tage", "Letzte 30 Tage", "Älter"])
        #expect(groups.map { $0.items.map(\.id) } == [["p"], ["h"], ["w"], ["m"], ["a"]])
    }
}

@Suite("Mind map layout")
struct MindMapLayoutTests {
    @Test("Nodes never overlap and stay inside the card", arguments: [560.0, 880.0, 1400.0])
    func noOverlaps(width: Double) {
        var nodes = [MindMapNode(id: "root", label: "Thema", level: 0)]
        for b in 0..<6 {
            nodes.append(MindMapNode(id: "b\(b)", label: String(repeating: "Sehr langer Zweig ", count: 4), level: 1, parentID: "root"))
            for l in 0..<(b % 4) { nodes.append(MindMapNode(id: "l\(b)-\(l)", label: "Detail", level: 2, parentID: "b\(b)")) }
        }
        let layout = InteractiveMindMapView.layout(MindMapGraph(title: "T", nodes: nodes), width: width)
        #expect(layout.frames.count == nodes.count)
        let card = CGRect(x: 0, y: 0, width: width, height: layout.height)
        let frames = Array(layout.frames.values)
        for (i, a) in frames.enumerated() {
            #expect(card.contains(a))
            for b in frames.dropFirst(i + 1) { #expect(!a.intersects(b), "\(a) overlaps \(b)") }
        }
    }

    @Test("Passages without a chapter are named by their text instead of \"Seite 16\"")
    func labels() {
        let slide = ArtifactsAndCitationsTests.hit(1, page: 16, text: "• Definition des HELLP-Syndroms als schwere Verlaufsform der Präeklampsie", breadcrumb: "Titel > Seite 16")
        #expect(StudyStudioService.mindMapLabel(for: slide) == "Definition des HELLP-Syndroms als schwere…")
        #expect(StudyStudioService.mindMapLabel(for: ArtifactsAndCitationsTests.hit(2)) == "Kapitel 2")
    }
}

@Suite("Quiz answers are spread over all positions")
struct QuizAnswerPositionTests {
    private func question(_ explanation: String, correct: Int = 1) -> MCQuestion {
        MCQuestion(stem: "Frage", options: ["a", "b", "c", "d", "e"], correctIndex: correct, explanation: explanation)
    }

    @Test("Ten questions with the answer at B use every position twice")
    func evenSpread() {
        let result = StudyStudioService.balanced((0..<10).map { _ in question("Weil.") })
        #expect(Dictionary(grouping: result, by: \.correctIndex).mapValues(\.count) == [0: 2, 1: 2, 2: 2, 3: 2, 4: 2])
        #expect(result.allSatisfy { $0.options[$0.correctIndex] == "b" && Set($0.options) == ["a", "b", "c", "d", "e"] })
        let few = StudyStudioService.balanced([MCQuestion(stem: "", options: ["x", "y"], correctIndex: 1, explanation: "")])
        #expect(few[0].options[few[0].correctIndex] == "y")
    }

    @Test("Letters in the explanation follow their answer, other letters stay", arguments: [
        ("Distraktor A beschreibt X. C, D und E sind falsch.", "Distraktor A beschreibt X. C, B und E sind falsch."),
        ("Antwort B ist richtig (B), Option D nicht.", "Antwort D ist richtig (D), Option B nicht."),
        ("Vitamin C und Hepatitis B sind gemeint [3].", "Vitamin C und Hepatitis B sind gemeint [3]."),
        ("D ist falsch. B: Kern der Sache.", "B ist falsch. D: Kern der Sache."),
        ("Die A. carotis und Typ B bleiben.", "Die A. carotis und Typ B bleiben."),
    ])
    func letters(before: String, after: String) {
        let moved = StudyStudioService.moved(question(before), to: 3)
        #expect(moved.explanation == after && moved.correctIndex == 3 && moved.options == ["a", "d", "c", "b", "e"])
    }

    @Test("A range of letters cannot be translated: such a question stays as it is")
    func ranges() {
        let original = question("A bis D sind falsch.", correct: 4)
        #expect(StudyStudioService.moved(original, to: 0) == original)
    }
}

@Suite("Finished study texts: figures and source lists")
struct StudyTextFinisherTests {
    private func entry(_ id: String) -> StudyFigureManifestEntry {
        StudyFigureManifestEntry(id: id, figureID: "fig-\(id)", documentID: "d", documentTitle: "VL 04", pageNumber: 7, label: "Abb. 1", caption: "", imagePath: "")
    }

    @Test("A tag inside a quote, list or table moves behind it; unknown and repeated ones disappear")
    func placement() {
        let text = """
        > **[ABB:F1]** *Hinweis:* Text dazu [ABB:F1].
        > Zweite Zeile

        - Punkt (siehe [ABB:F2]) [3]
        - Noch einer [ABB:F9]

        [ABB:F1]

        Ende
        """
        let result = StudyTextFinisher.placeFigures(in: text, figures: [entry("F1"), entry("F2")])
        #expect(result == """
        > *Hinweis:* Text dazu.
        > Zweite Zeile

        [ABB:F1]

        - Punkt [3]
        - Noch einer

        [ABB:F2]

        Ende
        """)
        #expect(StudyTextFinisher.placeFigures(in: result, figures: [entry("F1"), entry("F2")]) == result)
        let parts = StudyTextFinisher.parts(of: result, figures: [entry("F1"), entry("F2")])
        #expect(parts.count == 5 && parts[1] == .figure(entry("F1")) && parts[3] == .figure(entry("F2")) && parts[4] == .text("Ende"))
        #expect(StudyTextFinisher.readable("A\n\n[ABB:F1]\n\nB", figures: [entry("F1")]) == "A\n\n*Abb. 1 · VL 04, S. 7*\n\nB")
        #expect(StudyTextFinisher.withoutTags("Text [ABB:F1] weiter [2].") == "Text weiter [2].")
    }

    @Test("The model's own source list goes, also when it was cut off; real chapters stay")
    func sourceLists() {
        let body = "## 1. Text\n\nFakt [1]."
        #expect(StudyTextFinisher.finish(body + "\n\n---\n\n**Quellenverzeichnis:**\n[1] Skript, S. 117\n[2] VL 04, S. 1\n[", figures: []) == body)
        #expect(StudyTextFinisher.finish(body + "\n\n## Quellen\n\n- [1] Skript\n\n## 2. Weiter\n\nMehr", figures: []) == body + "\n\n## 2. Weiter\n\nMehr")
        let chapter = "## Literatur\n\nDie Literatur beschreibt drei Formen [1]."
        #expect(StudyTextFinisher.finish(chapter, figures: []) == chapter)
        let numbered = "## Quellen\n\n1. Blutung aus der Vene\n2. Blutung aus der Arterie\n\nBeide sind wichtig."
        #expect(StudyTextFinisher.finish(numbered, figures: []) == numbered)
    }

    @Test("Figures come from the pages the text is written from, not from the first documents of the alphabet")
    func figureChoice() {
        func figure(_ id: String, _ document: String, _ page: Int, _ caption: String) -> FigureResultItem {
            FigureResultItem(figureID: id, documentID: document, documentTitle: document, documentPath: "", collectionName: "", moduleName: "",
                             pageNumber: page, breadcrumb: "", label: "Abb.", caption: caption, surroundingContext: "", croppedImagePath: "",
                             fullPageImagePath: "", bbox: NormalizedRect(x: 0, y: 0, width: 1, height: 1), score: 0)
        }
        let passages = [ArtifactsAndCitationsTests.hit(1, page: 9), ArtifactsAndCitationsTests.hit(2, page: 4)]
        let own = passages[0].documentID, second = passages[1].documentID
        let figures = [figure("a", "Altfragen", 1, "Schnittwunde"), figure("b", "Altfragen", 2, "Strangulation am Hals"),
                       figure("c", second, 4, ""), figure("d", own, 9, "")]
        let focus = StudySynthesisPipeline.fittingFigures(figures, topic: "Strangulation", passages: passages, onlyFromPassages: true)
        #expect(focus.map(\.figureID) == ["d", "c"])
        let whole = StudySynthesisPipeline.fittingFigures(figures, topic: "Strangulation", passages: passages, onlyFromPassages: false)
        #expect(whole.map(\.figureID) == ["d", "c", "b"])
    }

    @Test("Without a graph store the mind map shows chapters with their terms, each term once")
    func mindMap() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-mindmap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try HippoDatabase(path: folder.appendingPathComponent("t.sqlite").path)
        let passages = [
            ArtifactsAndCitationsTests.hit(1, page: 3, text: "Simonblutungen und Amussatfalten beweisen Vitalreaktion beim Strangulation.", breadcrumb: "Skript > Vitalzeichen"),
            ArtifactsAndCitationsTests.hit(2, page: 5, text: "Kehlkopffraktur und Simonblutungen nach Halskompression", breadcrumb: "Skript > Halsbefunde"),
        ]
        let map = StudyStudioService.buildMindMap(topic: "Strangulation", db: db, documentIDs: nil, passages: passages)
        #expect(map.nodes.filter { $0.level == 1 }.map(\.label) == ["Vitalzeichen", "Halsbefunde"])
        let details = map.nodes.filter { $0.level == 2 }
        #expect(Set(details.map(\.label)).isSuperset(of: ["Simonblutungen", "Amussatfalten", "Kehlkopffraktur", "Halskompression"]))
        #expect(Set(details.map(\.label)).count == details.count && !details.contains { $0.label == "Strangulation" })
        #expect(details.first { $0.label == "Kehlkopffraktur" }?.pageNumber == 5)
    }

    @Test("Arrows survive the removal of size commands", arguments: [
        (#"CO₂-Anstieg $\rightarrow$ Atemnot"#, "CO₂-Anstieg → Atemnot"),
        (#"$A \leftarrow B$"#, "A ← B"),
        (#"$\left( a \right) \Rightarrow b$"#, "( a ) ⇒ b"),
    ])
    func arrows(raw: String, shown: String) {
        #expect(MathNotation.render(raw) == shown)
    }

    @Test("Characteristic terms are nouns, not adjectives at the beginning of a heading")
    func nouns() {
        let text = "Didaktische Gegenüberstellung: Die Schnappatmung beginnt nach der Atempause. Asphyktisch: betrifft die Atemmechanik. Burking nach William Burke."
        let result = CrossReferenceRadar.nouns(among: ["Didaktische", "William", "Atempause", "Asphyktisch", "Schnappatmung", "Atemmechanik"], in: [text], limit: 3)
        #expect(result == ["Atempause", "Schnappatmung", "Atemmechanik"])
    }
}
