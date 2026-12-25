import Foundation
import Testing
@testable import HippoCore

@Suite("Thorough study sheets read the whole scope")
struct StudySectionPlanTests {
    @Test("A module with many scripts stays within the sections, a small one is read whole")
    func share() {
        let module = Array(repeating: 13_500, count: 37)
        let share = StudySectionPlan.share(lengths: module)
        #expect(share >= 5_500 && StudySectionPlan.sectionCount(module.map { min($0, share) }) <= StudySectionPlan.maxSections)
        #expect(StudySectionPlan.share(lengths: [9_000, 14_000, 3_000]) == 14_000)
        // Short documents stay whole, only the long ones give way.
        #expect(StudySectionPlan.share(lengths: Array(repeating: 4_000, count: 20) + [900_000]) > 4_000)
        #expect(StudySectionPlan.sectionCount([6_000, 6_000, 6_000]) == 2)
        #expect(StudySectionPlan.sectionCount(Array(repeating: StudySectionPlan.minimumShare, count: StudySectionPlan.maxDocuments)) == StudySectionPlan.maxSections)
        #expect(StudySectionPlan.spread(Array(0..<300), limit: 96).count == 96 && StudySectionPlan.spread(Array(0..<300), limit: 96).last! > 290)
    }

    private func library(_ count: Int, chunks: Int) throws -> (HippoDatabase, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-sections-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try HippoDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        try db.seedExampleLibrary()
        for d in 1...count {
            let id = String(format: "d%02d", d)
            let doc = LibraryDocument(id: id, collectionID: "col_systems", title: String(format: "Skript %02d", d), filePath: "/tmp/\(id).pdf", pageCount: chunks)
            var vector = [Float](repeating: 0, count: 768); vector[0] = 1
            let texts = (0..<chunks).map { i in
                DocumentChunk(id: "\(id)-\(i)", documentID: id, pageNumber: i + 1, chunkIndex: i, prevChunkID: nil, nextChunkID: nil, breadcrumb: doc.title,
                              content: "Inhalt \(id) Teil \(i). " + String(repeating: "Befund und Therapie im Text. ", count: 45), embedding: vector)
            }
            try db.saveDocumentIndex(document: doc, chunks: texts, figures: [])
        }
        return (db, dir)
    }

    @Test("Every document takes part, no section is longer than its writer reads")
    func inventory() throws {
        let (db, dir) = try library(37, chunks: 10)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plan = StudySynthesisPipeline.buildInventory(kind: .studySheet, topic: "Fach", depth: .thorough, db: db, scope: ScopeFilter(), passages: [], pictures: [])
        #expect(Set(plan.groups.flatMap(\.documentIDs)).count == 37)
        #expect(plan.groups.count <= StudySectionPlan.maxSections && plan.groups.allSatisfy { $0.text.count <= StudySectionPlan.sectionLength + 500 })
        let reading = try #require(plan.reading)
        #expect(reading.documentsRead == 37 && reading.documentsInScope == 37 && (40...60).contains(reading.textPercent) && !reading.isComplete)
        // From every part of the script, not its first pages.
        #expect(plan.anchors.filter { $0.documentID == "d05" }.map(\.pageNumber).max()! >= 6)

        let (small, smallDir) = try library(3, chunks: 10)
        defer { try? FileManager.default.removeItem(at: smallDir) }
        let whole = StudySynthesisPipeline.buildInventory(kind: .studySheet, topic: "Fach", depth: .thorough, db: small, scope: ScopeFilter(), passages: [], pictures: [])
        #expect(whole.reading?.isComplete == true && whole.anchors.count == 30)
    }

    @Test("A document the writer dropped is written afterwards; with a topic only documents about it take part")
    func droppedDocument() async throws {
        let (db, dir) = try library(4, chunks: 2)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer: StudyLLMCompleter = { system, prompt, _ in
            if system.contains("atomare Kernfakten") { return "[]" }
            if system.contains("minimal-invasiv") { return "" }
            // Cites only the first passage it gets.
            let number = StudySynthesisPipeline.passageNumbers(in: prompt).min() ?? 0
            return "### Befund\n" + String(repeating: "Ein Satz mit genug Text für diesen Abschnitt [\(number)]. ", count: 30)
        }
        let result = try await StudySynthesisPipeline.synthesize(kind: .studySheet, topic: "Fach", depth: .thorough, db: db, passages: [], pictures: [], settings: HippoSettings(), completer: writer)
        #expect(Set(result.anchors.map(\.documentID)) == ["d01", "d02", "d03", "d04"])
        #expect(result.report.reading?.isComplete == true)

        let hit = try #require(try db.materializeSearchResults(rankedChunks: [("d03-1", 1)], contextChunks: 0, includeFigures: false).first)
        let topic = StudySynthesisPipeline.buildInventory(kind: .studySheet, topic: "Teil 1", depth: .thorough, db: db, scope: ScopeFilter(), passages: [hit], pictures: [], coversWholeScope: false)
        #expect(topic.groups.flatMap(\.documentIDs) == ["d03"])
        #expect(topic.reading?.isComplete == true)

        // One hit in a long script: the place and what stands around it. A script on the topic itself: all of it.
        let (long, longDir) = try library(2, chunks: 20)
        defer { try? FileManager.default.removeItem(at: longDir) }
        let place = try #require(try long.materializeSearchResults(rankedChunks: [("d01-10", 1)], contextChunks: 0, includeFigures: false).first)
        func pages(_ topic: String) -> [Int] {
            StudySynthesisPipeline.buildInventory(kind: .studySheet, topic: topic, depth: .thorough, db: long, scope: ScopeFilter(), passages: [place], pictures: [], coversWholeScope: false).anchors.map(\.pageNumber)
        }
        #expect(pages("Ertrinken").contains(11) && pages("Ertrinken").count <= 3)
        #expect(pages("Skript").count == 20)
    }

    @Test("A text cut off by the length limit ends with a whole sentence", arguments: [
        ("### A\nDer erste Satz ist vollständig und trägt einen Beleg [3]. Beim Neugeborenen gelangt Luft in den Darm. Spe", "### A\nDer erste Satz ist vollständig und trägt einen Beleg [3]. Beim Neugeborenen gelangt Luft in den Darm."),
        ("Ein Satz.\n\n### Therapie", "Ein Satz."),
        ("Ein Satz.\n\n| A | B |\n|---|---|\n| 1 | 2 |\n| 3 | zw", "Ein Satz.\n\n| A | B |\n|---|---|\n| 1 | 2 |"),
        ("Ein Satz [4].", "Ein Satz [4]."),
        ("Ursachen:\n- Hämolyse\n- Frühgeburt", "Ursachen:\n- Hämolyse\n- Frühgeburt"),
        ("> **Merke:** Immer prüfen [2].", "> **Merke:** Immer prüfen [2]."),
        ("Ein Satz.\n---", "Ein Satz.")
    ])
    func brokenEnd(raw: String, expected: String) { #expect(StudySynthesisPipeline.withoutBrokenEnd(raw) == expected) }

    @Test("A bold label on its own line does not run into the text below; lists and tables stay")
    func labels() {
        #expect(StudyTextFinisher.separatingLabels("**Definition & Klinik**\nDie Kompression ist ein Notfall.") == "**Definition & Klinik**\n\nDie Kompression ist ein Notfall.")
        #expect(StudyTextFinisher.separatingLabels("**Ursachen:**\n- Tumor\n- Blutung") == "**Ursachen:**\n- Tumor\n- Blutung")
        #expect(StudyTextFinisher.separatingLabels("**Ablauf**\n1. Erst\n2. Dann") == "**Ablauf**\n1. Erst\n2. Dann")
        #expect(StudyTextFinisher.separatingLabels("**Fett** im Satz\ngeht weiter") == "**Fett** im Satz\ngeht weiter")
    }

    @Test("Pictures of several sheets keep their own names in a study bundle")
    func bundlePictures() {
        func sheet(_ figure: String) -> StudyArtifact {
            let entry = StudyFigureManifestEntry(id: "F1", figureID: figure, documentID: "d", documentTitle: "Skript", pageNumber: 3, label: "Abb. 1", caption: "Herz", imagePath: "/tmp/\(figure).png")
            return StudyArtifact(kind: .studySheet, title: "Blatt \(figure)", scopeSummary: "", markdown: "# Blatt\n\nText.\n\n[ABB:F1]", payloadJSON: StudyQualityReport(figures: [entry]).encodeJSON())
        }
        let bundle = StudyBundleExporter.Bundle(title: "Paket", documents: [], artifacts: [sheet("bild-a"), sheet("bild-b")])
        let printed = StudyBundleExporter.markdown(bundle, withPictures: true)
        #expect(printed.contains("[ABB:bild-a]") && printed.contains("[ABB:bild-b]") && !printed.contains("[ABB:F1]"))
        #expect(!StudyBundleExporter.markdown(bundle).contains("[ABB:"))
    }

    @Test("Exports survive what models write: bold inside a word, <br> in cells, single brackets, rare characters")
    func exportedText() {
        let sheet = "# T\n\n| Schritt | Inhalt |\n|---|---|\n| **S**ituation | • Zeit<br>• Raum |\n\nEin Drittel ⅓ 🚨 der Fälle [ offen, geprüft ✓."
        let typst = StudyDocumentExporter.renderTypstSource(title: "T", markdown: sheet)
        #expect(typst.contains("#strong[S];ituation") && typst.contains("Zeit#linebreak();• Raum") && typst.contains("Fälle \\[ offen"))
        let latex = StudyDocumentExporter.renderLaTeX(title: "T", markdown: sheet)
        #expect(latex.contains("\\textbf{S}ituation") && latex.contains("Zeit\\newline • Raum"))
        #expect(latex.contains("1/3") && !latex.contains("⅓") && !latex.contains("🚨") && latex.contains("\\checkmark"))
        let html = StudyDocumentExporter.renderHTMLDocument(title: "T", markdown: sheet)
        #expect(html.contains("<strong>S</strong>ituation") && html.contains("Zeit<br>• Raum"))
    }

    @Test("Pictures of several sheets stay apart in one Typst document")
    func typstPictureNames() throws {
        let entries = ["a", "b"].map { StudyFigureManifestEntry(id: "F1", figureID: "bild-\($0)", documentID: "d", documentTitle: "Skript", pageNumber: 1, label: "Abb.", caption: $0, imagePath: "/tmp/\($0).png") }
        #expect(Set(entries.map(StudyDocumentExporter.imageName)).count == 2)
    }

    @Test("Two gender stars in a paragraph are no emphasis")
    func genderStars() {
        let text = "Das betrifft Patient*innen und jede*n Ärzt*in, *wirklich* alle Ärzt*innen. **S**ituation"
        #expect(StudyTextFinisher.replacingGenderStars(in: text, with: "#") == "Das betrifft Patient#innen und jede#n Ärzt#in, *wirklich* alle Ärzt#innen. **S**ituation")
        let html = StudyDocumentExporter.renderHTMLDocument(title: "T", markdown: "# T\n\n" + text)
        #expect(html.contains("Patient*innen und jede*n Ärzt*in, <em>wirklich</em> alle Ärzt*innen."))
    }

    @Test("Columns with long texts are wider, short ones keep room for their longest word")
    func columnShares() {
        let shares = StudyDocumentExporter.columnShares(["Schritt", "Inhalt", "Quelle"], [["Wahrnehmung erfassen", String(repeating: "Klärung des Wissensstands durch offene Fragen. ", count: 5), "[82]"]])
        #expect(abs(shares.reduce(0, +) - 1) < 0.001 && shares[1] > 0.5 && shares[2] > 0.09 && shares[2] < 0.2 && shares[0] > 0.15)
        #expect(StudyDocumentExporter.columnShares(["A"], []) == [1])
    }

    @Test("The look of the follow-up field is kept; settings of earlier versions start with the button")
    func followUpLook() throws {
        let old = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"accent":"sage","motion":"off"}"#.utf8))
        #expect(old.followUp == .button && old.accent == .sage && old.motion == .off)
        var new = old
        new.followUp = .pill
        #expect(try JSONDecoder().decode(AppearanceSettings.self, from: JSONEncoder().encode(new)) == new)
    }
}

@Suite("Language and cleanliness of study material")
struct StudyLanguageTests {
    @Test("Material follows the language of the topic, then that of the interface")
    func language() {
        #expect(AnswerLanguage.auto.resolved(for: "How does Raft elect a leader?", interface: .german) == .english)
        #expect(AnswerLanguage.auto.resolved(for: "Therapie der Präeklampsie und Überwachung", interface: .english) == .german)
        #expect(AnswerLanguage.auto.resolved(for: "Raft", interface: .english) == .english)
        #expect(AnswerLanguage.auto.resolved(for: "", interface: .german) == .german)
        #expect(AnswerLanguage.german.resolved(for: "How does it work?", interface: .english) == .german)
    }

    @Test("Questions in which the model thinks aloud are thrown away")
    func selfTalk() {
        #expect(StudyTextFinisher.isSelfTalk("CO = 4.9 l/min [1]. Let's stick to the prompt's request."))
        #expect(StudyTextFinisher.isSelfTalk("Ich werde Option A so formulieren, dass sie falsch ist."))
        #expect(StudyTextFinisher.isSelfTalk("Wenn beide stimmen, ist die Frage schlecht."))
        #expect(!StudyTextFinisher.isSelfTalk("Die Patientin sagt: „Ich muss ständig auf die Toilette.“ Eine prompte Therapie ist nötig [2]."))
        #expect(!StudyTextFinisher.isSelfTalk("The patient says she will need to wait. Prompt treatment lowers mortality [1]."))
        let raw = #"[{"stem":"Which value is normal?","options":["1","2","3","4","5"],"correctIndex":2,"explanation":"Let's try another angle.","sourceIndex":1},{"stem":"Which value is too high?","options":["1","2","3","4","5"],"correctIndex":2,"explanation":"Three is right [1].","sourceIndex":1}]"#
        #expect(StudyStudioService.parseMCQuestions(raw: raw, passages: []).map(\.stem) == ["Which value is too high?"])
    }

    @Test("Fixed German headings and labels become English, the text stays as it is")
    func labels() {
        let text = "# Raft\n## Definition/Konzept\nDie Therapie/Management bleibt.\n### 3. Diagnostik & Werte\n> **Merke:** Terms are a clock.\n**Ergänzungen / Details** only here"
        #expect(StudyTextFinisher.withEnglishLabels(text) == "# Raft\n## Definition\nDie Therapie/Management bleibt.\n### 3. Diagnosis & values\n> **Remember:** Terms are a clock.\n**Additions** only here")
    }
}
