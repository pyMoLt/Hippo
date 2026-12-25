import Foundation
import Testing
@testable import HippoAudio
@testable import HippoCore
@testable import HippoIPC

/// Opt-in real End-to-End Search & Create Output Quality Audit.
/// Runs ONLY when `HIPPO_LIVE_QUALITY_AUDIT=1` is set in the environment and `HIPPO_HOME`
/// points to an isolated read-only copy of the library (NEVER mutates ~/Library/Application Support/Hippo).
@Suite("Live End-to-End Search & Create Output Quality Audit")
struct LiveQualityAuditTests {

    @Test("Executes real Search & all Create outputs against isolated library copy and local oMLX")
    func runFullQualityAudit() async throws {
        guard ProcessInfo.processInfo.environment["HIPPO_LIVE_QUALITY_AUDIT"] == "1" else {
            return
        }
        guard let hippoHome = ProcessInfo.processInfo.environment["HIPPO_HOME"],
              hippoHome.contains("/tmp/") || hippoHome.contains("scratch") else {
            Issue.record("HIPPO_HOME must point to an isolated /tmp or scratch copy!")
            return
        }

        let outPath = ProcessInfo.processInfo.environment["HIPPO_QA_REPORT"]
            ?? "/tmp/hippo_live_quality_audit.md"

        let db = try HippoDatabase()
        let service = try HippoService(database: db)
        let settings = HippoSettingsManager.shared.settings

        // Ensure we target the local oMLX profile for live LLM evaluation
        var evalSettings = settings
        let overrideModel = ProcessInfo.processInfo.environment["HIPPO_QA_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let overrideKey = ProcessInfo.processInfo.environment["HIPPO_QA_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let idx = evalSettings.llmProfiles.firstIndex(where: {
            $0.endpointURL.contains("127.0.0.1") || $0.endpointURL.contains("localhost")
        }) {
            if !overrideModel.isEmpty {
                evalSettings.llmProfiles[idx].model = overrideModel
            }
            if !overrideKey.isEmpty {
                evalSettings.llmProfiles[idx].apiKey = overrideKey
            }
            evalSettings.llmProfiles[idx].maxParallelRequests = min(2, evalSettings.llmProfiles[idx].maxParallelRequests)
            let localProfile = evalSettings.llmProfiles[idx]
            evalSettings.activeLLMProfileID = localProfile.id
            evalSettings.llmEndpointURL = localProfile.endpointURL
            evalSettings.llmApiKey = localProfile.apiKey
            evalSettings.llmSelectedModel = localProfile.model
            evalSettings.llmProviderPreset = localProfile.preset
            evalSettings.taskProviders = [:]
            evalSettings.enableThinking = false
            evalSettings.enableAISynthesis = true
        }

        let collections = try db.listCollections()
        let documents = try db.listDocuments()
        let activeModel = evalSettings.activeLLMProfile?.model ?? "(default)"
        let activeEndpoint = evalSettings.activeLLMProfile?.endpointURL ?? "(none)"

        var report: [String] = [
            "# Hippo — Realer E2E Qualitäts-Audit (Suche & Create / Lernen)",
            "",
            "- **Isolierte Bibliothek:** \(documents.count) Dokumente · \(collections.count) Sammlungen (100 % lesende Kopie in `/tmp`)",
            "- **LLM-Endpunkt:** `\(activeEndpoint)` · Modell: `\(activeModel)`",
            "",
            "---",
            "",
            "## 1. Suchmodus-Qualität (Hybrid-Suche, Filter & KI-Antwort mit Quellen)",
            "",
        ]

        // 1A. Real Search queries across modes
        let searchQueries: [(String, SearchContentMode)] = [
            ("Präeklampsie Blutdruck Grenzwert Magnesiumsulfat", .all),
            ("Spitze Gewalt vs stumpfe Gewalt Rechtsmedizin", .all),
            ("Todeszeitschätzung Totenflecke Leichenstarre", .text),
            ("Abnorme Nierenfunktion beim Kind", .all),
            ("Präeklampsie Therapie Tabelle Dosierung", .tables),
            ("Hautverletzung Abbildung Befund", .figures),
        ]

        var primaryPassages: [SearchResultItem] = []
        var forensicsPassages: [SearchResultItem] = []

        for (q, mode) in searchQueries {
            let resp = try await service.search(query: q, topK: 6, source: "qa", content: mode)
            let topTitles = resp.results.prefix(3).map {
                "`\(HippoTextSanitizer.displayTitle($0.documentTitle))` (S. \($0.pageNumber), Score \(String(format: "%.3f", $0.score)))"
            }.joined(separator: "; ")
            report.append("- **Suche (`\(mode.rawValue)`):** *„\(q)“* → **\(resp.results.count) Treffer** in **\(resp.latencyMs) ms** · Top-3: \(topTitles)")
            if q.hasPrefix("Präeklampsie Blutdruck") {
                primaryPassages = resp.results
            } else if q.hasPrefix("Spitze Gewalt") {
                forensicsPassages = resp.results
            }
            #expect(!resp.results.isEmpty, "Search should return hits for '\(q)'")
        }

        // 1B. Grounded AI Search Answer (streamRAGSynthesis)
        let ragPassages = primaryPassages.isEmpty ? forensicsPassages : primaryPassages
        let ragQuery = primaryPassages.isEmpty
            ? "Wie unterscheidet sich spitze Gewalt von stumpfer Gewalt in der Rechtsmedizin?"
            : "Welche Blutdruckgrenzwerte gelten bei Präeklampsie und wie erfolgt die Eklampsieprophylaxe mit Magnesiumsulfat?"

        final class StateBox: @unchecked Sendable {
            var last = AISynthesisStreamState()
        }
        let box = StateBox()
        await HippoLLMService.shared.streamRAGSynthesis(
            query: ragQuery,
            chunks: ragPassages,
            settings: evalSettings,
            allowImages: false
        ) { state in
            box.last = state
        }
        let ragAnswer = box.last.answerText
        let citationMatches = (try? NSRegularExpression(pattern: #"\[(\d+)\]"#))?
            .matches(in: ragAnswer, range: NSRange(ragAnswer.startIndex..., in: ragAnswer)) ?? []
        report += [
            "",
            "### 1B. Grounded KI-Suchantwort (Live oMLX)",
            "- **Frage:** \(ragQuery)",
            "- **Modell:** `\(box.last.modelUsed)` · **Latenz:** \(String(format: "%.1f", box.last.latencyMs / 1000.0)) s · **First Token:** \(String(format: "%.0f", box.last.firstTokenMs ?? 0)) ms · **Zitate gefunden:** \(citationMatches.count) · **Fehler:** `\(box.last.errorMessage ?? "keiner")`",
            "",
            "```markdown",
            ragAnswer,
            "```",
            "",
            "---",
            "",
            "## 2. Create / Lernen-Tab — Echte Output-Qualitätstests",
            "",
        ]
        #expect(!ragAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "RAG AI answer must not be empty")
        #expect(!citationMatches.isEmpty, "RAG AI answer should include inline [n] citations")

        // Gather rich passages for Create tests (~10 passages on Präeklampsie / Gynäkologie or Rechtsmedizin)
        let studyTopic = primaryPassages.count >= 4 ? "Präeklampsie und HELLP-Syndrom" : "Spitze und stumpfe Gewalt"
        let richSearch = try await service.search(query: studyTopic, topK: 10, source: "qa", content: .all)
        let studyPassages = richSearch.results

        // 2A. 5-Stage Map-Reduce Lernblatt (StudySynthesisPipeline .thorough + Coverage-Gate + Typst/HTML/LaTeX)
        // Scope to the top 2 matched documents so the live thorough Map-Reduce pass exercises multi-doc + duplicate-doc passages cleanly.
        let topTwoDocIDs = Array(NSOrderedSet(array: studyPassages.map(\.documentID)).compactMap { $0 as? String }.prefix(2))
        let thoroughScope = ScopeFilter(documentIDs: topTwoDocIDs)
        let synthResult = try await StudySynthesisPipeline.synthesize(
            kind: .studySheet,
            topic: studyTopic,
            depth: .thorough,
            db: db,
            scope: thoroughScope,
            passages: studyPassages,
            settings: evalSettings,
            enableCoverageCheck: true
        )
        let qr = synthResult.report
        let typstSrc = StudyDocumentExporter.renderTypstSource(
            title: studyTopic,
            subtitle: "Lernblatt · \(studyTopic)",
            markdown: synthResult.markdown,
            figures: synthResult.figures,
            qualityReport: qr
        )
        let htmlSrc = StudyDocumentExporter.renderHTMLDocument(
            title: studyTopic,
            subtitle: "Lernblatt",
            markdown: synthResult.markdown,
            figures: synthResult.figures,
            qualityReport: qr
        )
        let latexSrc = StudyDocumentExporter.renderLaTeX(
            title: studyTopic,
            subtitle: "Lernblatt",
            markdown: synthResult.markdown,
            figures: synthResult.figures,
            qualityReport: qr
        )
        report += [
            "### 2A. Lernblatt (5-Stufen-Map-Reduce + Coverage-Gate + Typst/HTML/LaTeX)",
            "- **Thema:** \(studyTopic)",
            "- **Qualitätsbericht:** Abdeckung **\(qr.coveragePercent) %** (\(qr.coveredKeyFacts)/\(qr.totalKeyFacts) Kernfakten) · Abschnitte: \(qr.sectionsGenerated) · Kompressionswarnungen: \(qr.compressionWarnings) · Dauer: \(String(format: "%.1f", qr.durationSeconds)) s",
            "- **Exporte:** Markdown \(synthResult.markdown.count) Zeichen · Typst \(typstSrc.count) Zeichen · HTML A4 \(htmlSrc.count) Zeichen · LaTeX 2.0 \(latexSrc.count) Zeichen",
            "",
            "```markdown",
            String(synthResult.markdown.prefix(3200)),
            "```",
            "",
        ]
        #expect(synthResult.markdown.count > 400)
        #expect(typstSrc.contains("#outline"))
        #expect(htmlSrc.contains("<!DOCTYPE html>"))
        #expect(latexSrc.contains("\\begin{document}"))

        // 2B. Vergleichstabelle, Dosierungsspickzettel & typ-getrenntes Quellen-Diff
        let compTable = try await StudyStudioService.generateStudyDocument(
            kind: .comparisonTable, topic: studyTopic, passages: studyPassages, settings: evalSettings
        )
        let dosageSheet = try await StudyStudioService.generateStudyDocument(
            kind: .dosageCheatSheet, topic: studyTopic, passages: studyPassages, settings: evalSettings
        )
        let sourceDiff = try await StudyStudioService.generateStudyDocument(
            kind: .sourceDiff, topic: studyTopic, passages: studyPassages, settings: evalSettings
        )
        report += [
            "### 2B. Vergleichstabelle, Dosierungen & Quellen-Diff",
            "- **Vergleichstabelle:** \(compTable.count) Zeichen · enthält Markdown-Tabelle: `\(compTable.contains("|"))`",
            "```markdown",
            String(compTable.prefix(1400)),
            "```",
            "- **Dosierungsspickzettel:** \(dosageSheet.count) Zeichen",
            "```markdown",
            String(dosageSheet.prefix(1200)),
            "```",
            "- **Quellen-Diff (Vorlesung vs. Lehrbuch):** \(sourceDiff.count) Zeichen",
            "```markdown",
            String(sourceDiff.prefix(1200)),
            "```",
            "",
        ]
        #expect(compTable.contains("|"))
        #expect(dosageSheet.count > 120)
        #expect(sourceDiff.count > 120)

        // 2C. Karteikarten (Zahlen-Cloze ohne Sprachmodell + KI-Karten + Anki .apkg)
        let numericCards = StudyStudioService.generateNumericClozeCards(
            from: studyPassages, collectionID: collections.first?.id ?? "", topic: studyTopic, limit: 8
        )
        let aiCards = try await StudyStudioService.generateFlashcards(
            topic: studyTopic, count: 4, passages: studyPassages, collectionID: collections.first?.id ?? "", settings: evalSettings
        )
        let apkgURL = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-qa-\(UUID().uuidString).apkg")
        defer { try? FileManager.default.removeItem(at: apkgURL) }
        var apkgBytes = 0
        if !(numericCards + aiCards).isEmpty {
            try AnkiExporter.exportAPKG(cards: numericCards + aiCards, deckName: "Hippo QA Deck", to: apkgURL)
            apkgBytes = (try? FileManager.default.attributesOfItem(atPath: apkgURL.path)[.size] as? Int) ?? 0
        }
        report += [
            "### 2C. Karteikarten 2.0 (0-KI Zahlen-Cloze + KI-Karten + Anki `.apkg`)",
            "- **0-KI Zahlen-Cloze:** \(numericCards.count) Karten erzeugt",
        ]
        for c in numericCards.prefix(4) {
            report.append("  - `[Cloze]` **Vorderseite:** \(c.front) → **Rückseite:** \(c.back)")
        }
        report.append("- **KI-Karten:** \(aiCards.count) Karten erzeugt · **Anki `.apkg` Export:** \(apkgBytes) Bytes")
        for c in aiCards.prefix(4) {
            report.append("  - `[\(c.kind.rawValue)]` **Q:** \(c.front) → **A:** \(c.back)")
        }
        report.append("")
        #expect(!aiCards.isEmpty)
        #expect(apkgBytes > 1000)

        // 2D. IMPP-MC-Quiz (4 Fragen, 5 Optionen), Klinischer Fall & Feynman-Prüfer
        let mcQuestions = try await StudyStudioService.generateMCQuiz(
            topic: studyTopic, count: 4, passages: studyPassages, settings: evalSettings
        )
        let clinicalCase = try await StudyStudioService.generateClinicalCase(
            topic: studyTopic, passages: studyPassages, settings: evalSettings
        )
        let feynmanEval = try await StudyStudioService.evaluateFeynman(
            topic: "Präeklampsie",
            userExplanation: "Präeklampsie tritt ab der 20. SSW auf mit Blutdruck ab 140/90 mmHg und Proteinurie. Als Therapie der Wahl gegen Krampfanfälle gibt man Aspirin 500 mg intravenös.",
            passages: studyPassages,
            settings: evalSettings
        )
        report += [
            "### 2D. Prüfung (IMPP-MC-Quiz, Klinischer Fall & Feynman-Prüfer)",
            "- **IMPP-MC-Quiz:** \(mcQuestions.count) Fragen (alle 5 Optionen A–E: `\(mcQuestions.allSatisfy { $0.options.count == 5 })`)",
        ]
        for (i, q) in mcQuestions.prefix(3).enumerated() {
            let letter = ["A", "B", "C", "D", "E"][min(max(0, q.correctIndex), 4)]
            report.append("  - **Frage \(i+1):** \(q.stem)")
            report.append("    - Korrekt: **\(letter)** (\(q.options.indices.contains(q.correctIndex) ? q.options[q.correctIndex] : "?")) · Begründung: \(q.explanation)")
        }
        report += [
            "- **Klinischer Fall:** **\(clinicalCase.title)** · \(clinicalCase.steps.count) Schritte · Vignette: \(String(clinicalCase.vignette.prefix(240)))",
            "  - Take-Home: \(clinicalCase.takeHome)",
            "- **Feynman-Prüfer (mit eingebautem Fehler „Aspirin statt Magnesiumsulfat“):** Score **\(feynmanEval.score)/100**",
            "  - Richtig (\(feynmanEval.correct.count)): \(feynmanEval.correct.joined(separator: " | "))",
            "  - Fehlt (\(feynmanEval.missing.count)): \(feynmanEval.missing.joined(separator: " | "))",
            "  - Widerspruch (\(feynmanEval.contradictions.count)): \(feynmanEval.contradictions.joined(separator: " | "))",
            "",
        ]
        #expect(!mcQuestions.isEmpty)
        #expect(!clinicalCase.steps.isEmpty)

        // 2E. Altfragen-Abgleich (0 KI) & Abdeckungs-Heatmap auf echter DB-Kopie
        let sampleExamText = """
        1. Ab welcher Schwangerschaftswoche und welchem Blutdruckgrenzwert wird eine Präeklampsie definiert?
        2. Welches Medikament ist Mittel der Wahl zur Eklampsieprophylaxe bei schwerer Präeklampsie?
        3. Welche charakteristischen Befunde unterscheiden spitze Gewalt von stumpfer Gewalt in der Rechtsmedizin?
        4. Welche Kriterien umfasst die Todeszeitschätzung anhand von Totenflecken und Leichenstarre?
        5. Wie lautet die Yang-Mills-Lagrangedichte der Quantenchromodynamik in SU(3)?
        6. Welche Steuerprivilegien regelte die Goldene Bulle von 1356 im Heiligen Römischen Reich?
        """
        let parsedExamQs = ExamQuestionImportService.parsePlainText(sampleExamText, sourceFileName: "QA-Altfragen.txt")
        let examReport = await ExamQuestionImportService.analyzeCoverage(
            questions: parsedExamQs,
            sourceLabel: "QA-Altfragen.txt"
        ) { q in
            (try? await service.search(query: q, topK: 4, source: "qa", content: .text).results) ?? []
        }
        let heatmap = ExamQuestionImportService.buildCoverageHeatmap(
            collections: collections, documents: documents, cards: numericCards + aiCards, highlights: [], mistakes: []
        )
        report += [
            "### 2E. Altfragen-Abgleich (0 KI) & Abdeckungs-Heatmap",
            "- **Altfragen:** \(examReport.items.count) Fragen in **\(String(format: "%.0f", examReport.durationMs)) ms** → Abgedeckt: **\(examReport.coveredCount)** · Teilweise: **\(examReport.partialCount)** · Lücken: **\(examReport.gapCount)**",
        ]
        for item in examReport.items {
            let topHit = item.evidence.first.map { "\($0.documentTitle) S.\($0.pageNumber) (\(String(format: "%.2f", $0.score)))" } ?? "kein Treffer"
            report.append("  - `#\(item.question.number)` **[\(item.status.rawValue)]** \(item.question.question) → \(topHit)")
        }
        report.append("- **Heatmap-Sammlungen:** \(heatmap.map { "\($0.collection.name): \($0.touchedDocuments)/\($0.totalDocuments) Dok." }.joined(separator: " · "))")
        report.append("")

        // 2F. Wissen & Audio: Podcast-Skript + SpeechTextNormalizer + Lexikon + Mindmap
        let podcast = try await StudyStudioService.generatePodcastScript(
            style: .deepDive, topic: studyTopic, passages: studyPassages, settings: evalSettings
        )
        let normalizedTurns = podcast.turns.map { SpeechTextNormalizer.normalize($0.text, language: "de") }
        let noStrayMarkdown = normalizedTurns.allSatisfy { !$0.contains("**") && !$0.contains("[1]") }
        let mindMap = StudyStudioService.buildMindMap(topic: studyTopic, db: db, documentIDs: nil, passages: studyPassages)
        report += [
            "### 2F. Podcast-Studio, SpeechTextNormalizer & Mindmap",
            "- **Podcast-Skript:** **\(podcast.title)** · \(podcast.turns.count) Redebeiträge · Normalisierung sauber (kein Markdown/Zitat-Rest): `\(noStrayMarkdown)`",
        ]
        for turn in podcast.turns.prefix(4) {
            report.append("  - **\(turn.speaker):** \(turn.text)")
        }
        report.append("- **Mindmap:** \(mindMap.nodes.count) Knoten")
        report.append("")

        #expect(!podcast.turns.isEmpty)
        #expect(noStrayMarkdown)

        try report.joined(separator: "\n").write(toFile: outPath, atomically: true, encoding: .utf8)
        print("✅ Wrote full E2E quality audit report to \(outPath)")
    }
}
