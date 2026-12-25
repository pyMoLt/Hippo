import Foundation
import Testing
@testable import HippoCore

@Suite("Create / Lernen, Keyfact Cards, Parallel MC & Typst/LaTeX Exporter")
struct StudySynthesisTests {

    private func samplePassages() -> [SearchResultItem] {
        [
            SearchResultItem(
                rank: 1,
                score: 0.94,
                vectorScore: 0.94,
                keywordScore: 0.85,
                chunkID: "c1",
                documentID: "doc_vl",
                documentTitle: "VL_04_Praeklampsie_Folien.pdf",
                documentPath: "/tmp/VL_04_Praeklampsie_Folien.pdf",
                collectionID: "col_gyn",
                collectionName: "Gynäkologie",
                moduleID: "mod_med",
                moduleName: "Medizin",
                pageNumber: 7,
                breadcrumb: "Diagnostik > Kriterien",
                contextBefore: "",
                matchedContent: "Eine Präeklampsie besteht bei Blutdruck ≥ 140/90 mmHg ab der 20. SSW in Kombination mit Proteinurie > 300 mg/24h oder Organmanifestation. Die Erstlinientherapie bei schwerer Hypertonie umfasst Nifedipin 10 mg oral oder Urapidil i.v. (vgl. Müller et al., S. 42).",
                contextAfter: "",
                fullPageImagePath: "",
                figuresOnPage: []
            ),
            SearchResultItem(
                rank: 2,
                score: 0.91,
                vectorScore: 0.91,
                keywordScore: 0.80,
                chunkID: "c2",
                documentID: "doc_book",
                documentTitle: "AWMF_S2k_Leitlinie_Hypertensive_Schwangerschaftserkrankungen.pdf",
                documentPath: "/tmp/AWMF_S2k_Leitlinie.pdf",
                collectionID: "col_gyn",
                collectionName: "Gynäkologie",
                moduleID: "mod_med",
                moduleName: "Medizin",
                pageNumber: 19,
                breadcrumb: "Therapie > Eklampsieprophylaxe",
                contextBefore: "",
                matchedContent: "Zur Anfallsprophylaxe bei schwerer Präeklampsie wird Magnesiumsulfat mit einer Aufsättigungsdosis von 4 g i.v. über 15 Min. gefolgt von 1 g/h empfohlen. Der Zielblutdruck liegt unter 150/100 mmHg. Ein HELLP-Syndrom zeigt Thrombozyten < 100.000/µl und erhöhte Transaminasen.",
                contextAfter: "",
                fullPageImagePath: "",
                figuresOnPage: []
            ),
            SearchResultItem(
                rank: 3,
                score: 0.87,
                vectorScore: 0.87,
                keywordScore: 0.72,
                chunkID: "c3",
                documentID: "doc_book",
                documentTitle: "AWMF_S2k_Leitlinie_Hypertensive_Schwangerschaftserkrankungen.pdf",
                documentPath: "/tmp/AWMF_S2k_Leitlinie.pdf",
                collectionID: "col_gyn",
                collectionName: "Gynäkologie",
                moduleID: "mod_med",
                moduleName: "Medizin",
                pageNumber: 24,
                breadcrumb: "Komplikationen > Entbindung",
                contextBefore: "",
                matchedContent: "Bei unkontrollierbarer Hypertonie oder progredientem HELLP-Syndrom ist die Entbindung die einzige kausale Therapie. Vor der 34. SSW wird Betamethason 12 mg i.m. zur Lungenreifung verabreicht (ISBN 978-3-13-000000-0).",
                contextAfter: "",
                fullPageImagePath: "",
                figuresOnPage: []
            ),
        ]
    }

    @Test("Multi-document 5-stage synthesis pipeline runs Map-Reduce, Coverage-Gate & emits live previews")
    func multiDocMapReduceAndCoverageGate() async throws {
        var settings = HippoSettings()
        settings.llmBatchingMode = .enabled
        settings.energyMode = .maximum

        let callCounter = LockedCounter()
        let previewCount = LockedCounter()

        let stubCompleter: StudyLLMCompleter = { system, prompt, _ in
            callCounter.increment()
            // Stage 1: Keyfact Inventory
            if system.contains("atomare Kernfakten") {
                if prompt.contains("Proteinurie") {
                    return """
                    [
                      {"text":"Präeklampsie-Grenzwert liegt bei Blutdruck >= 140/90 mmHg ab der 20. SSW","category":"value","importance":3,"quote":"Blutdruck ≥ 140/90 mmHg ab der 20. SSW"},
                      {"text":"Proteinurie-Schwelle beträgt > 300 mg/24h","category":"value","importance":3,"quote":"Proteinurie > 300 mg/24h"}
                    ]
                    """
                }
                return """
                [
                  {"text":"Magnesiumsulfat-Aufsättigung zur Eklampsieprophylaxe beträgt 4 g i.v. über 15 Min.","category":"therapy","importance":3,"quote":"Magnesiumsulfat mit einer Aufsättigungsdosis von 4 g i.v."},
                  {"text":"Lungenreifung vor 34. SSW erfolgt mit Betamethason 12 mg i.m.","category":"therapy","importance":3,"quote":"Betamethason 12 mg i.m. zur Lungenreifung"}
                ]
                """
            }
            // Stage 4: Coverage-Gate targeted patch
            if system.contains("minimal-invasiv") {
                return "- **Lungenreifung:** Vor der 34. SSW wird Betamethason 12 mg i.m. verabreicht (Leitlinie, S. 24)."
            }
            // Stage 3: Section Writer (intentionally omit Betamethason so Coverage-Gate triggers!)
            if prompt.contains("Proteinurie") {
                return """
                ### Diagnostik & Kriterien
                Die Präeklampsie wird definiert durch einen Blutdruck ≥ 140/90 mmHg ab der 20. SSW sowie eine Proteinurie > 300 mg/24h (VL_04, S. 7).

                > **Merke:** Blutdruck ≥ 140/90 mmHg ab 20. SSW + Proteinurie > 300 mg/24h.

                [ABB:F1]
                """
            }
            return """
            ### Akuttherapie & Eklampsieprophylaxe
            Zur Eklampsieprophylaxe wird Magnesiumsulfat mit einer Aufsättigungsdosis von 4 g i.v. über 15 Min. gegeben (AWMF, S. 19).

            > **Prüfungsfalle:** Kein ACE-Hemmer in der Schwangerschaft!
            """
        }

        let result = try await StudySynthesisPipeline.synthesize(
            kind: .studySheet,
            topic: "Präeklampsie",
            depth: .thorough,
            db: nil,
            passages: samplePassages(),
            settings: settings,
            enableCoverageCheck: true,
            completer: stubCompleter,
            onProgress: { prog in
                if prog.partialMarkdown != nil {
                    previewCount.increment()
                }
            }
        )

        #expect(callCounter.value >= 4) // Stage 1 + Stage 3 + Stage 4 patch
        #expect(previewCount.value >= 2)
        #expect(result.report.depth == .thorough)
        #expect(result.report.totalSourceDocuments == 2)
        #expect(result.report.totalKeyFacts >= 3)
        #expect(result.report.verifiedQuoteCount >= 3)
        #expect(result.markdown.contains("Ergänzte Prüfungsfakten"))
        #expect(result.markdown.contains("Betamethason 12 mg"))
        #expect(result.report.coveragePercent >= 95)

        // JSON round-trip of StudyQualityReport inside StudyArtifact.payloadJSON
        let encoded = result.report.encodeJSON()
        let decoded = StudyQualityReport.decode(from: encoded)
        #expect(decoded == result.report)
    }

    @Test("Type-separated sourceDiff strictly splits lecture/slides [V] vs textbook/guideline [L]")
    func typeSeparatedSourceDiff() {
        let passages = samplePassages()
        let separated = StudyStudioService.separateSourcesForDiff(passages: passages)
        #expect(!separated.fellBackToDocSplit)
        #expect(separated.lecture.count == 1)
        #expect(separated.lecture.first?.documentID == "doc_vl")
        #expect(separated.textbook.count == 2)
        #expect(separated.textbook.allSatisfy { $0.documentID == "doc_book" })

        let formatted = StudyStudioService.formatSeparatedDiffSources(separated)
        #expect(formatted.contains("[V1]"))
        #expect(formatted.contains("[L1]"))
        #expect(formatted.contains("[L2]"))
    }

    @Test("Numeric cloze generator filters footnotes, repairs leaks, and creates stable Anki GUIDs")
    func numericClozeAndStableAnkiGUIDs() throws {
        let cards = StudyStudioService.generateNumericClozeCards(
            from: samplePassages(),
            collectionID: "col_gyn",
            topic: "Präeklampsie",
            limit: 10
        )

        #expect(cards.count >= 2)
        #expect(cards.allSatisfy { $0.kind == .cloze })
        #expect(cards.allSatisfy { $0.front.contains("{{c1::") })
        // Footnote/ISBN sentences must be skipped
        #expect(!cards.contains { $0.front.contains("ISBN") || $0.front.contains("et al.") })

        // Re-running on identical passages yields byte-identical IDs and Anki GUIDs
        let cardsSecondRun = StudyStudioService.generateNumericClozeCards(
            from: samplePassages(),
            collectionID: "col_gyn",
            topic: "Präeklampsie",
            limit: 10
        )
        #expect(cards.map(\.id) == cardsSecondRun.map(\.id))
        #expect(cards.map { AnkiExporter.stableNoteGUID(for: $0) } == cardsSecondRun.map { AnkiExporter.stableNoteGUID(for: $0) })

        // repairCloze unit checks
        #expect(StudyStudioService.repairCloze("Der Grenzwert liegt bei {{c1::140/90 mmHg}}.") != nil)
        #expect(StudyStudioService.repairCloze("Blutdruck 140/90 mmHg ist definiert als {{c1::140/90 mmHg}}.") == nil) // front leak rejected
        let repairedOrphan = StudyStudioService.repairCloze("Zielblutdruck bei schwerer Präeklampsie. {{c1::< 150/100 mmHg}}")
        #expect(repairedOrphan == "Zielblutdruck bei schwerer Präeklampsie: {{c1::< 150/100 mmHg}}")

        // Regression: German thousands separator with space ("100 000/μl") & Greek mu must capture full number, not "000/μl"
        let thousandsPassage = SearchResultItem(
            rank: 1, score: 0.9, vectorScore: 0.9, keywordScore: 0.9,
            chunkID: "ch_plt", documentID: "doc_gyn", documentTitle: "Duale Reihe Gynäkologie",
            documentPath: "/tmp/gyn.pdf", collectionID: "col_gyn", collectionName: "Gynäkologie",
            moduleID: "mod_med", moduleName: "Medizin", pageNumber: 505, breadcrumb: "HELLP",
            contextBefore: "",
            matchedContent: "Eine Thrombozytopenie (< 100 000/μl) ist auch bei milder Präeklampsie ein Alarmzeichen.",
            contextAfter: "", fullPageImagePath: "", figuresOnPage: []
        )
        let pltCards = StudyStudioService.generateNumericClozeCards(from: [thousandsPassage], collectionID: "col_gyn", limit: 4)
        #expect(pltCards.count == 1)
        #expect(pltCards[0].back.contains("100 000/μl"))
        #expect(!pltCards[0].front.contains("100 {{c1::000"))

        // Export Cloze + Basic cards to .apkg succeeds cleanly
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-c3-test-\(UUID().uuidString).apkg")
        defer { try? FileManager.default.removeItem(at: outURL) }
        try AnkiExporter.exportAPKG(cards: cards, deckName: "Hippo C3 Test", to: outURL)
        #expect(FileManager.default.fileExists(atPath: outURL.path))
    }

    @Test("Parallel IMPP-MC micro-batches generate deduplicated 5-option questions")
    func parallelMCQuizMicroBatches() async throws {
        var settings = HippoSettings()
        settings.llmBatchingMode = .enabled
        settings.energyMode = .maximum

        let batchCalls = LockedCounter()
        let stub: StudyLLMCompleter = { _, prompt, _ in
            let n = batchCalls.increment()
            return """
            [
              {
                "stem":"Klinische Prüfungsfrage Nr. \(n) zur Präeklampsie-Therapie?",
                "options":["A Nifedipin","B ACE-Hemmer","C Sartane","D Statine","E Metformin"],
                "correctIndex":0,
                "explanation":"Nifedipin ist Mittel der Wahl [1]; ACE-Hemmer und Sartane sind teratogen.",
                "sourceIndex":1
              },
              {
                "stem":"Klinische Zweitfrage Nr. \(n) zur Eklampsieprophylaxe?",
                "options":["A Magnesiumsulfat","B Diazepam","C Phenytoin","D Valproat","E Haloperidol"],
                "correctIndex":0,
                "explanation":"Magnesiumsulfat 4 g i.v. ist Standard [1].",
                "sourceIndex":1
              }
            ]
            """
        }

        let qs = try await StudyStudioService.generateMCQuiz(
            topic: "Präeklampsie",
            count: 5,
            passages: samplePassages(),
            settings: settings,
            completer: stub
        )
        #expect(batchCalls.value == 3) // 5 questions -> 3 micro-batches (2 + 2 + 1)
        #expect(qs.count == 5)
        #expect(qs.allSatisfy { $0.options.count == 5 })

        // Regression: strip duplicate "A) " / "B. " option prefixes & unwrap wrapped JSON {"cards":[...]}
        let parsed = StudyStudioService.parseMCQuestions(
            raw: """
            Hier die Fragen [1]:
            ```json
            {"questions":[{"stem":"Welche Aussage trifft zu?","options":["A) Option eins","B. Option zwei","C: Option drei","D) Option vier","E) Option fünf"],"correctIndex":1,"explanation":"Begründung [1].","sourceIndex":1}]}
            ```
            """,
            passages: samplePassages()
        )
        #expect(parsed.count == 1)
        #expect(parsed[0].options[0] == "Option eins")
        #expect(parsed[0].options[1] == "Option zwei")
        #expect(parsed[0].options[2] == "Option drei")
    }

    @Test("StudyDocumentExporter renders clean Typst, HTML A4 & LaTeX 2.0 with escaping, boxes, tables & figures")
    func typstHTMLLaTeXExporters() throws {
        let md = """
        # Lernblatt: Präeklampsie & HELLP_Syndrom (100% Fakten)

        ## 1. Kriterien & Werte

        Blutdruck **≥ 140/90 mmHg** ab 20. SSW (Risiko 100% relevant); Sonderzeichen: $100 & #1_test ~ ^ \\.

        > **Merke:** Magnesiumsulfat 4 g i.v. ist Therapie der Wahl zur Eklampsieprophylaxe.

        > **Prüfungsfalle:** ACE-Hemmer sind kontraindiziert!

        | Parameter | Grenzwert | Maßnahme |
        | --- | --- | --- |
        | Blutdruck | ≥ 140/90 mmHg | Antihypertensiva |
        | Proteinurie | > 300 mg/24h | Überwachung |

        [ABB:F1]

        ## 2. Therapie

        - Nifedipin 10 mg oral
        - Urapidil i.v.
        """
        let figures = [
            StudyFigureManifestEntry(
                id: "F1",
                figureID: "fig-1",
                documentID: "doc_vl",
                documentTitle: "VL Präeklampsie",
                pageNumber: 7,
                label: "Abb. 1",
                caption: "Stufenschema Hypertonie",
                imagePath: ""
            )
        ]
        let report = StudyQualityReport(depth: .thorough, totalSourceDocuments: 2, totalKeyFacts: 4, coveredKeyFacts: 4, coveragePercent: 100)

        // 1. Typst source
        let typst = StudyDocumentExporter.renderTypstSource(
            title: "Präeklampsie & HELLP",
            subtitle: "Gynäkologie",
            markdown: md,
            figures: figures,
            qualityReport: report,
            imageFilenameByID: ["F1": "fig_F1.png"]
        )
        #expect(typst.contains("#outline("))
        #expect(typst.contains("counter(page).display"))
        #expect(typst.contains("#callout(\"Merke\""))
        #expect(typst.contains("#callout(\"Prüfungsfalle\""))
        #expect(typst.contains("#table("))
        #expect(typst.contains("#figure("))
        #expect(typst.contains("\\$100"))

        // 2. HTML A4 document
        let html = StudyDocumentExporter.renderHTMLDocument(
            title: "Präeklampsie & HELLP",
            subtitle: "Gynäkologie",
            markdown: md,
            figures: figures,
            qualityReport: report
        )
        #expect(html.contains("@page { size: A4"))
        #expect(html.contains("Inhaltsverzeichnis"))
        #expect(html.contains("callout-merke"))
        #expect(html.contains("callout-trap"))
        #expect(html.contains("<table>"))

        // 3. LaTeX 2.0
        let tex = StudyDocumentExporter.renderLaTeX(
            title: "Präeklampsie & HELLP_Test",
            subtitle: "Gynäkologie",
            markdown: md,
            figures: figures,
            qualityReport: report
        )
        #expect(tex.contains("\\tableofcontents"))
        #expect(tex.contains("\\begin{merkebox}{Merke}"))
        #expect(tex.contains("\\begin{fallebox}{Prüfungsfalle}"))
        #expect(tex.contains("\\begin{longtable}"))
        #expect(tex.contains("\\includegraphics"))
        #expect(tex.contains("\\&"))
        #expect(tex.contains("\\_"))
        #expect(tex.contains("\\%"))
        #expect(tex.contains("\\$100"))

        // 4. Compression guard check
        #expect(!StudySynthesisPipeline.evaluateCompression(sourceChars: 4000, outputChars: 200, depth: .thorough).ok)
        #expect(StudySynthesisPipeline.evaluateCompression(sourceChars: 4000, outputChars: 1200, depth: .thorough).ok)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.withLock { _value }
    }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            _value += 1
            return _value
        }
    }
}
