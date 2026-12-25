import Foundation
import Testing
@testable import HippoApp
@testable import FlowUI
import AppKit
@testable import HippoCore
@testable import HippoVision

@Suite("Language, tables, cards and exports in detail")
struct LanguageAndExportRulesTests {
    // MARK: Language of a question

    @Test("Words that exist in both languages do not make a German question English")
    func germanQuestions() {
        for question in ["Icterus neonatorum in Kürze", "Therapie Hyperbilirubinämie", "Was ist HELLP?", "Kernikterus: wann Austauschtransfusion?", "Fasse das in 3 Punkten zusammen",
                         "Phototherapie Indikation bei Frühgeborenen"] {
            #expect(LanguageRules.detectLanguage(question) != .english, "\(question)")
        }
        #expect(LanguageRules.detectLanguage("Wie wird das in der Praxis behandelt?") == .german)
    }

    @Test("English questions stay English; a single term is left open")
    func otherQuestions() {
        #expect(LanguageRules.detectLanguage("How is neonatal jaundice treated?") == .english)
        #expect(LanguageRules.detectLanguage("Summarize the treatment of preeclampsia") == .english)
        #expect(LanguageRules.detectLanguage("Consensus") == nil)
    }

    // MARK: Citations

    @Test("Worded references become numbers")
    func wordedCitations() {
        let seen = CitationIndexing.rewrite("A (Quelle 4) und B (Quellen 1, 5) sowie [Bild 2]. (Quelle: Leitlinie 2020)") { "<" + $0.map(String.init).joined(separator: "+") + ">" }
        #expect(seen == "A <4> und B <1+5> sowie <2>. (Quelle: Leitlinie 2020)")
    }

    // MARK: Tables

    @Test("Only a caption that begins with a table number is a table")
    func tableFigures() {
        #expect(SearchFusion.isTableFigure(label: "Tab. 2.2", caption: "Volumen"))
        #expect(SearchFusion.isTableFigure(label: "Tab.46.3", caption: ""))
        #expect(SearchFusion.isTableFigure(label: "Abb. S.225-1", caption: "Tabelle 9.3.: Gegenüberstellung"))
        #expect(SearchFusion.isTableFigure(label: "Tab. C-1.28.", caption: "Aufgaben"))
        #expect(!SearchFusion.isTableFigure(label: "Abb. S.1-1", caption: "Röntgenbild, siehe Tabelle 3"))
        #expect(!SearchFusion.isTableFigure(label: "Abb. 3", caption: "stuft wurden (Tab. C-1.2)"))
        #expect(!SearchFusion.isTableFigure(label: "Tab. 5.1", caption: "Tab. 5.1 aufgeführten Erreger in Betracht."))
        #expect(SearchFusion.isTableFigure(label: "Tab. 4.2", caption: "Tab. 4.2 Differenzialdiagnose"))
        #expect(!SearchFusion.isTableFigure(label: "tabellen", caption: "tabellen haben der Berufsverband"))
    }

    @Test("A converted table keeps its rows together")
    func tableRows() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rows = [["Medikament", "Dosis"], ["Vitamin D", "500 IE\ntäglich"], ["Eisen", "2 mg/kg"]]
        let texts = try OfficePDFRenderer.render(sheets: [.init(name: "Prophylaxe", rows: rows)], to: dir.appendingPathComponent("t.pdf"))
        #expect(texts == ["Prophylaxe\n\n| Medikament | Dosis |\n| Vitamin D | 500 IE täglich |\n| Eisen | 2 mg/kg |"])
    }

    // MARK: Cards

    @Test("A cloze shows a gap, then the answer, never the raw marks")
    func cloze() {
        let card = StudyCard(documentID: "d", collectionID: "c", pageNumber: 1, sourceTitle: "", front: "Ab {{c1::20 mg/dl}} droht ein {{c2::Kernikterus::Folge}}.", back: "")
        #expect(card.shownFront(revealed: false) == "Ab [ … ] droht ein [ … ].")
        #expect(card.shownFront(revealed: true) == "Ab [20 mg/dl] droht ein [Kernikterus].")
    }

    @Test("Number cards keep a value whole and ask for a fact once")
    func numberCards() {
        let texts = ["Die Proteinurie beträgt bei der Präeklampsie mehr als 0,3 g/l in 24 Stunden.", "Junge Erstgebärende haben im zweiten Trimenon Blutdruckwerte um 100–110/60–70 mmHg.",
                     "In ca. 20 % der Fälle kommt es nicht zur Proteinurie; diese Patientinnen haben trotzdem eine Präeklampsie.", "In ca. 20 % der Fälle besteht keine Proteinurie; trotzdem liegt eine Präeklampsie vor."]
        let cards = StudyStudioService.generateNumericClozeCards(from: sources(texts).map(\.hit), collectionID: "c")
        #expect(cards.map(\.back) == ["0,3 g/l", "100–110/60–70 mmHg", "20 %"])
    }

    // MARK: Reading aloud

    @Test("A running header is not read, and nothing on the page moves")
    func runningLines() {
        let page = "12 Neonatologie\nDer Ikterus beginnt am Kopf.\nEr endet an den Füßen.\nKlinikum 2024"
        let neighbours = ["11 Neonatologie\nAnderer Text.\nKlinikum 2024", "13 Neonatologie\nNoch ein Text.\nKlinikum 2024"]
        let blanked = RunningLines.blanked(page, neighbours: neighbours)
        #expect((blanked as NSString).length == (page as NSString).length)
        #expect(!blanked.contains("Neonatologie") && !blanked.contains("Klinikum"))
        #expect((blanked as NSString).range(of: "Der Ikterus") == (page as NSString).range(of: "Der Ikterus"))
        #expect(RunningLines.blanked(page, neighbours: ["Ganz anders\nText"]) == page)
        let path = "9. SEMESTER - FEW- BLOCK › PÄDIATRIE/ERKRANKUNGEN VON\nNEUGEBORENEN/ERKRANKUNGEN DES BLUTES\nIcterus neonatorum\nText."
        #expect(RunningLines.blanked(path, neighbours: []).trimmingCharacters(in: .newlines) == "Icterus neonatorum\nText.")
    }

    // MARK: Names and lexicon

    @Test("Topic names from file names are spelled as in the documents")
    func spelling() {
        let texts = ["Gedeihstörungen im ersten Lebensjahr. GEDEIHSTÖRUNGEN. Erkrankungen des ZNS und CED.", "Bei Gedeihstörungen zuerst die Ernährung prüfen."]
        #expect(CorpusInventoryBuilder.respelled("Gedeihstoerungen", texts: texts) == "Gedeihstörungen")
        #expect(CorpusInventoryBuilder.respelled("Zns", texts: texts) == "ZNS")
        #expect(CorpusInventoryBuilder.respelled("The Heart as a Pump", texts: ["The heart is a pump. A heart beats, the pump works."]) == "The Heart as a Pump")
        #expect(CorpusInventoryBuilder.respelled("Ikterus", texts: texts) == "Ikterus")
        #expect(CorpusInventoryBuilder.respelled("Infektionen Beim Kind Und Säugling", texts: texts) == "Infektionen beim Kind und Säugling")
    }

    @Test("Labels of figures without reading errors")
    func figureLabels() {
        #expect("Figure l..".shownFigureLabel == "Figure 1")
        #expect("Table I".shownFigureLabel == "Table I", "a Roman one")
        #expect(ChunkDisplayCleaner.clean("Figure l.. Frank-Starling curves.") == "Figure 1: Frank-Starling curves.")
        #expect(ChunkDisplayCleaner.clean("Table I. Results of the trial") == "Table I. Results of the trial")
        #expect("Tab. E-82".shownFigureLabel == "Tab. E-82")
        #expect("Abb. 10.4.".shownFigureLabel == "Abb. 10.4")
        #expect("Abb. S.7-1".shownFigureLabel == "Abb. S.7-1")
        #expect("Leitlinie".shownFigureLabel == "Leitlinie")
    }

    @Test("Accent text can be read on light and dark ground, in every colour")
    func accentContrast() {
        for choice in AppearanceAccent.allCases where choice != .system {
            let accent = NSColor(FlowTheme.colors(for: choice).accent)
            for isDark in [true, false] {
                let ground = (isDark ? NSColor(srgbRed: 0.145, green: 0.149, blue: 0.169, alpha: 1) : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)).blended(withFraction: 0.14, of: accent)!
                #expect(FlowTheme.contrast(FlowTheme.readable(accent, onDark: isDark), ground) >= 4.5, "\(choice) \(isDark)")
            }
        }
        // Equal settings have to give equal themes, or every view would be drawn anew.
        let one = FlowTheme(settings: AppearanceSettings(), reduceTransparency: false, reduceMotion: false)
        #expect(one == FlowTheme(settings: AppearanceSettings(), reduceTransparency: false, reduceMotion: false))
        #expect(SearchFusion.isTableFigure(label: "Table l..", caption: "") && !SearchFusion.isTableFigure(label: "Tablet", caption: ""))
    }

    @Test("Only the user can read the settings file with the keys")
    func settingsFileIsPrivate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hippo_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        for text in ["{}", "{\"a\":1}"] {
            try HippoSettingsManager.writePrivately(Data(text.utf8), to: url)
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
            #expect(try String(contentsOf: url, encoding: .utf8) == text)
        }
    }

    @Test("Two sources in a row cannot be read as one number", arguments: ["Licht hilft [1][2][5].", "Licht hilft [1, 2, 5].", "Licht hilft [1], [2], [5]."])
    func neighbouringCitations(text: String) {
        let shown = MarkdownParser.inlineAttributed(text, citationTint: .red)
        #expect(String(shown.characters) == "Licht hilft 1,\u{2009}2,\u{2009}5.")
        #expect(shown.runs.compactMap { $0.link?.host } == ["1", "2", "5"])
    }

    @Test("The sample of a term shows the term")
    func lexiconExcerpt() {
        let text = String(repeating: "Vorspann ohne Bezug steht hier. ", count: 20) + "Die Konjunktivitis ist eine Entzündung der Bindehaut. " + String(repeating: "Weiterer Text folgt. ", count: 30)
        let excerpt = StudyStudioService.excerpt(of: text, around: "Konjunktivitis")
        #expect(excerpt.hasPrefix("… Die Konjunktivitis ist eine Entzündung"))
        #expect(excerpt.count <= 246)
        #expect(StudyStudioService.excerpt(of: "Kurz.", around: "fehlt") == "Kurz.")
    }

    @Test("Long words in capitals are page headers, short ones are terms")
    func headers() {
        #expect(StudyStudioService.isRunningHeader("SEMESTER"))
        #expect(!StudyStudioService.isRunningHeader("HELLP"))
        #expect(!StudyStudioService.isRunningHeader("Kernikterus"))
    }

    // MARK: Exports

    @Test("Formulas and symbols arrive in every export as something that can be printed")
    func exportedSymbols() {
        let text = MathNotation.renderDocument("Die $\\beta$-Glukuronidase, $\\alpha_1$-Antitrypsin, Hb $\\geq$ 12 → normal")
        #expect(text == "Die β-Glukuronidase, α₁-Antitrypsin, Hb ≥ 12 → normal")
        let latex = StudyDocumentExporter.escapeLaTeX(text)
        #expect(latex.contains("\\ensuremath{\\beta}") && latex.contains("\\ensuremath{_{1}}") && latex.contains("\\ensuremath{\\rightarrow}"))
        #expect(!latex.contains("β") && !latex.contains("≥") && latex.contains("ü") == text.contains("ü"))
    }

    @Test("The list of sources names a page once")
    func sourceList() {
        func anchor(_ n: Int, _ section: String) -> SourceAnchor {
            SourceAnchor(index: n, documentID: "d", documentTitle: "Icterus", collectionID: "", pageNumber: 2, sectionTitle: section, excerpt: "")
        }
        var artifact = StudyArtifact(kind: .studySheet, title: "T", scopeSummary: "", markdown: "Text")
        artifact.anchors = [anchor(1, "Seite 2"), anchor(2, "Therapie")]
        #expect(artifact.exportMarkdown.contains("- [1] Icterus, S. 2\n") && artifact.exportMarkdown.contains("- [2] Icterus, S. 2 – Therapie"))
    }

    // MARK: Watt cap of language models

    @Test("The cap for language models is off by default and can follow the power saver")
    func llmCapModes() throws {
        var settings = HippoSettings()
        #expect(settings.llmWattCapMode == .off)
        #expect(PowerBudgetController.llmWattCap(settings: settings, tier: .saver) == 0)
        settings.llmWattCap = 15
        settings.llmWattCapMode = .energySaver
        #expect(PowerBudgetController.llmWattCap(settings: settings, tier: .saver) == 15)
        #expect(PowerBudgetController.llmWattCap(settings: settings, tier: .balanced) == 0)
        settings.llmWattCapMode = .always
        #expect(PowerBudgetController.llmWattCap(settings: settings, tier: .maximum) == 15)
        let copy = try JSONDecoder().decode(HippoSettings.self, from: JSONEncoder().encode(settings))
        #expect(copy.llmWattCapMode == .always && copy.llmWattCap == 15)
        // Settings of an earlier version know nothing of it.
        #expect(try JSONDecoder().decode(HippoSettings.self, from: Data("{}".utf8)).llmWattCapMode == .off)
    }

    @Test("With a cap local requests run one at a time; servers elsewhere are not touched")
    func llmConcurrency() {
        var settings = HippoSettings()
        settings.batteryWattCap = 15
        settings.llmWattCapMode = .always
        let battery = SystemPowerTelemetry(systemLoadWatts: 40, batteryPowerWatts: 40, thermalState: .nominal, vmPressureLevel: 1, isOnBattery: true)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: .defaultLocal(), energyTier: .maximum, telemetry: battery) == 1)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: .defaultRemote(), energyTier: .maximum, telemetry: battery) == 6)
        // The limit for indexing on battery does not slow down language models.
        settings.llmWattCapMode = .off
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: .defaultLocal(), energyTier: .maximum, telemetry: battery) == 4)
    }

    @Test("The next request waits for the pause; a cancelled one gives up")
    func pacer() async throws {
        // 40 W of full power and a cap of 10 W: three times the length of the answer.
        let pacer = LLMPowerPacer { _ in 40 }
        #expect(try await pacer.begin(capWatts: 0) == nil)
        let first = try #require(try await pacer.begin(capWatts: 10))
        try await Task.sleep(for: .milliseconds(200))
        first.finish()
        first.finish()
        let started = Date()
        let second = try #require(try await pacer.begin(capWatts: 10))
        #expect(Date().timeIntervalSince(started) > 0.5)
        let waiting = Task { try await pacer.begin(capWatts: 10) }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        second.finish()
        #expect(LLMPowerPacer.pause(afterSeconds: 60, watts: 60, capWatts: 10) == LLMPowerPacer.longestPause)
        // Readings of a real run: the first one covers only part of an answer.
        #expect(PowerBudgetController.estimatedAnswerPower([44, 89, 65, 79, 79, 90, 79, 114]) == 79)
        // One absurd reading at the start must not switch the cap off.
        for few: [Double] in [[], [3], [3, 58], [3, 58, 60]] { #expect(PowerBudgetController.estimatedAnswerPower(few) == PowerBudgetController.assumedFullPowerWatts) }
        #expect(PowerBudgetController.estimatedAnswerPower([3, 58, 60, 67]) == 58)
        #expect(LLMPowerPacer.pause(afterSeconds: 60, watts: 9, capWatts: 10) == 0)
    }

    // MARK: Infographic and mind map

    private func sources(_ texts: [String]) -> [StudyStudioService.NumberedSource] {
        texts.enumerated().map { i, text in
            let anchor = SourceAnchor(index: i + 1, documentID: "d\(i)", documentTitle: "Skript \(i + 1)", collectionID: "c", pageNumber: 10 + i, sectionTitle: "", excerpt: text)
            return .init(number: i + 1, hit: SearchResultItem(anchor: anchor))
        }
    }

    @Test("Numbers that do not stand in the sources never reach the picture")
    func infographic() throws {
        let raw = """
        ```json
        {"summary":"Gelbfärbung der Haut [1].","keyFigures":[{"value":"> 15 mg/dl","label":"Phototherapie","citationIndices":[1]},{"value":"99 %","label":"erfunden","citationIndices":[1]},{"value":"viel","label":"ohne Zahl"}],
        "panels":[{"icon":"cause","heading":"Ursachen","points":["Unreife Leber [1]","Hämolyse [7]"]},{"icon":"drug","heading":"Therapie","points":["Blaulicht [2]"]}],
        "comparison":{"title":"Grenzwerte","unit":"mg/dl","bars":[{"label":"Reif","value":15,"citationIndices":[1]},{"label":"Früh","value":"7,5","citationIndices":["2"]},{"label":"Erfunden","value":33}]},
        "steps":[{"title":"Messen","detail":"transkutan","citationIndices":[2,9]}],"takeaway":"Früh messen [2]."}
        ```
        """
        let content = try #require(StudyStudioService.parseInfographic(raw: raw, sources: sources(["Phototherapie ab 15 mg/dl", "Frühgeborene ab 7,5 mg/dl; Blaulicht"])))
        #expect(content.keyFigures.map(\.value) == ["> 15 mg/dl"])
        #expect(content.comparison?.bars.map(\.value) == [15, 7.5])
        #expect(content.comparison?.bars.last?.citationIndices == [2])
        #expect(content.panels[0].points == ["Unreife Leber [1]", "Hämolyse"])
        #expect(content.steps[0].citationIndices == [2])
        let markdown = content.toMarkdown(title: "Ikterus")
        #expect(markdown.contains("| Früh | 7.5 mg/dl | [2] |") || markdown.contains("| Früh | 7,5 mg/dl | [2] |"))
        #expect(StudyStudioService.parseInfographic(raw: "Das kann ich nicht.", sources: []) == nil)
    }

    @Test("Every node of an AI mind map leads to a page; repeated nodes are dropped")
    func mindMap() throws {
        let raw = """
        {"branches":[{"label":"Ursachen","source":1,"children":[{"label":"Unreife Leber","source":2},{"label":"Ursachen"}]},
        {"label":"Klinik","children":[{"label":"Gelbe Skleren","source":"[2]"}]},{"label":"Therapie","source":9,"children":[]},{"label":"Diagnostik","source":1}]}
        """
        let graph = try #require(StudyStudioService.parseMindMap(raw: raw, topic: "Ikterus", sources: sources(["a", "b"])))
        #expect(graph.nodes.filter { $0.level == 1 }.map(\.label) == ["Ursachen", "Klinik", "Diagnostik"])
        #expect(graph.nodes.filter { $0.level == 2 }.map(\.label) == ["Unreife Leber", "Gelbe Skleren"])
        #expect(graph.nodes.filter { $0.level > 0 }.allSatisfy { !$0.documentID.isEmpty && $0.pageNumber >= 10 })
        #expect(graph.nodes.first { $0.label == "Klinik" }?.pageNumber == 11)
    }

    @Test("An answer with a forgotten bracket or a missing end is still read")
    func repairedAnswers() throws {
        func object(_ raw: String) -> NSDictionary? { StudyStudioService.extractJSONObjectData(from: raw).flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary } }
        #expect(object(#"{"p":[{"h":"A","points":["x [3]"}],"s":{"t":"u"}}"#) == ["p": [["h": "A", "points": ["x [3]"]]], "s": ["t": "u"]])
        #expect(object(#"Gern: {"a":[1,2,],} Viel Erfolg {b}"#) == ["a": [1, 2]])
        #expect(object(#"{"a":"offene Klammer } im Text","b":[{"c":"abgeschni"#) == ["a": "offene Klammer } im Text", "b": [["c": "abgeschni"]]])
        #expect(object(#"{"a":1,"b":"#) == ["a": 1, "b": NSNull()])
        // Real answers of a quantised model.
        #expect(object(#"{"k":[{"value"> 5 mg/dl","label":"Haut","n":[4]},{"value":"3","label":"x"}]}"#) == ["k": [["value": "> 5 mg/dl", "label": "Haut", "n": [4]], ["value": "3", "label": "x"]]])
        #expect(object(#"{"s":[{"t":"Verlauf","d":"Kontrolle bis Abfall [1]}],"m":"Gut"}"#) == ["s": [["t": "Verlauf", "d": "Kontrolle bis Abfall [1]"]], "m": "Gut"])
        #expect(object(#"{"a":"Das "Bronzebaby"-Syndrom ist selten","b":["ein "Wort" zu zweit"],"c":[1,2]"#) == ["a": #"Das "Bronzebaby"-Syndrom ist selten"#, "b": [#"ein "Wort" zu zweit"#], "c": [1, 2]])
        let cards = StudyStudioService.extractJSONArrayData(from: #"[{"front":"F1","back":"B [1]"},{"front":"F2","back":"B [2]"#).flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSArray }
        #expect(cards?.count == 2)
    }

    @Test("A numbered list with dots in between stays one list in every export")
    func nestedLists() {
        let text = "1.  **Blutdruck:**\n    *   Senken\n    *   Prüfen\n\n2. Anfall:\n- Magnesium\n- Diazepam\n3. Entbindung\n\n- Eigene Liste\n  weiter\n- Zwei\n\nEnde"
        let blocks = StudyDocumentExporter.parseBlocks(from: text)
        #expect(blocks == [
            .list([.init(text: "**Blutdruck:**", number: 1, children: [.init(text: "Senken"), .init(text: "Prüfen")]),
                   .init(text: "Anfall:", number: 2, children: [.init(text: "Magnesium"), .init(text: "Diazepam")]), .init(text: "Entbindung", number: 3)]),
            .list([.init(text: "Eigene Liste weiter"), .init(text: "Zwei")]), .paragraph("Ende"),
        ])
        let html = StudyDocumentExporter.renderHTMLDocument(title: "T", markdown: text)
        #expect(html.contains("<li value=\"2\">Anfall:<ul><li>Magnesium</li>") && html.contains("<li value=\"3\">Entbindung</li></ol><ul><li>Eigene Liste weiter</li>"))
        let latex = StudyDocumentExporter.renderLaTeX(title: "T", markdown: text)
        #expect(latex.components(separatedBy: "\\begin{enumerate}").count == 2 && latex.components(separatedBy: "\\begin{itemize}").count == 4)
        #expect(StudyDocumentExporter.renderTypstSource(title: "T", markdown: text).contains("2. Anfall:\n  - Magnesium"))
    }

    @Test("Joined sections name a document once")
    func joinedTitles() {
        #expect(StudySynthesisPipeline.joinedTitle(["Sterben, S. 3–6", "Sterben, S. 6–9"]) == "Sterben, S. 3–9")
        #expect(StudySynthesisPipeline.joinedTitle(["Hospiz – Grundlagen & Teil 1", "Hospiz – Vertiefung & Teil 2"]) == "Hospiz")
        #expect(StudySynthesisPipeline.joinedTitle(["A, S. 1", "B", "C", "D"]) == "A · B · C …")
    }

    @Test("Headings and dots of the page do not stick to a number card")
    func headingsBeforeClozes() {
        let page = "• Prüfungsrelevanz Lesezeit: 15 min\n•\n•\nSteckbrief\nGastrointestinale Symptome\nÜbelkeit und Erbrechen\nEtwa 40–70% aller Patient*innen mit fortgeschrittenen Tumorerkrankungen leiden unter Übelkeit.\n"
            + "Diarrhö\nMaligne intestinale Obstruktion\nBetroffen sind über 30% der Patient*innen mit fortgeschrittenen Tumoren im Bauchraum und im Becken, oft\nFrauen mit einem Ovarialkarzinom."
        let cards = StudyStudioService.generateNumericClozeCards(from: sources([page]).map(\.hit), collectionID: "c")
        #expect(cards.map(\.front) == ["Etwa {{c1::40–70%}} aller Patient*innen mit fortgeschrittenen Tumorerkrankungen leiden unter Übelkeit.",
                                       "Betroffen sind über {{c1::30%}} der Patient*innen mit fortgeschrittenen Tumoren im Bauchraum und im Becken, oft Frauen mit einem Ovarialkarzinom."])
    }

    @Test("Every wording of a picture citation leads to its source", arguments: ["[Bild 4]", "[Bild Quelle 4]", "[Bild zu Quelle 4]", "[Abbildung aus Quelle 4]", "[Image source 4]".replacingOccurrences(of: "source", with: "Source"), "[Quelle 4]", "[4]"])
    func pictureCitations(text: String) { #expect(CitationIndexing.cited(in: "Wert \(text).") == [4]) }

    @Test("Letters in front of answers go, the name of an artery stays")
    func answerLetters() {
        #expect(StudyStudioService.withoutLetters(["A Eins", "D Zwei", "C Drei", "B Vier", "E Fünf"]) == ["Eins", "Zwei", "Drei", "Vier", "Fünf"])
        #expect(StudyStudioService.withoutLetters(["A. A. carotis", "B. Aorta", "C. Vene", "D. Milz"]) == ["A. carotis", "Aorta", "Vene", "Milz"])
        #expect(StudyStudioService.withoutLetters(["(a) Eins", "b) Zwei", "Drei", "Vier"]) == ["Eins", "Zwei", "Drei", "Vier"])
        let arteries = ["A. carotis interna", "A. basilaris", "Vitamin D", "D-Dimere"]
        #expect(StudyStudioService.withoutLetters(arteries) == arteries)
    }

    @Test("A question without a clear right answer is left out")
    func rightAnswer() {
        func parsed(_ answer: String) -> [MCQuestion] {
            StudyStudioService.parseMCQuestions(raw: #"[{"stem":"Welche Aussage trifft zu?","options":["Eins","Zwei","Drei","Vier","Fünf"],"explanation":"Weil."\#(answer)}]"#, passages: [])
        }
        #expect(parsed(#","correctIndex":2"#).first?.correctIndex == 2)
        #expect(parsed(#","correctIndex":"C""#).first?.correctIndex == 2)
        #expect(parsed("").isEmpty)
        #expect(parsed(#","correctIndex":7"#).isEmpty)
    }

    @Test("Mistakes and cards name answers by their wording")
    func standaloneExplanation() {
        let question = MCQuestion(stem: "Was hilft?", options: ["ASS allein.", "Immunglobuline", "Vitamin D", "Abwarten", "Kortison"], correctIndex: 1,
                                  explanation: "Laut Leitlinie früh beginnen [6]. Option A ist falsch, da zu schwach [1, 6]. Optionen C und D helfen nicht; Vitamin C auch nicht.")
        #expect(question.standaloneExplanation == "Laut Leitlinie früh beginnen. Option „ASS allein“ ist falsch, da zu schwach. Optionen „Vitamin D“ und „Abwarten“ helfen nicht; Vitamin C auch nicht.")
    }
}
