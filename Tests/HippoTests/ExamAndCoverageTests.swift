import Foundation
import Testing
@testable import HippoCore

@Suite("Past Exam Importer, Coverage Diff & Study Coverage Heatmap")
struct ExamAndCoverageTests {

    @Test("Parses past exam questions cleanly from numbered plain text, CSV and JSON")
    func parseExamFormats() {
        // 1. Numbered plain text with A-E options + duplicate filter
        let txt = """
        1. Welcher Blutdruck-Grenzwert definiert die Präeklampsie ab der 20. SSW?
        A) >= 120/80 mmHg
        B) >= 140/90 mmHg
        C) >= 160/110 mmHg

        Frage 2: Welche Akuttherapie dient der Eklampsieprophylaxe?
        A. Diazepam i.v.
        B. Magnesiumsulfat 4 g i.v.

        2. Welche Akuttherapie dient der Eklampsieprophylaxe?
        """
        let fromTxt = ExamQuestionImportService.parsePlainText(txt, sourceFileName: "altfragen.txt")
        #expect(fromTxt.count == 2)
        #expect(fromTxt[0].options.count == 3)
        #expect(fromTxt[1].options.count == 2)

        // 2. Semicolon CSV with German header
        let csv = """
        Nr;Frage;Fach
        1;"Welche Laborwerte sind typisch für das HELLP-Syndrom?";Gynäkologie
        2;"Wann wird Betamethason 12 mg zur Lungenreifung gegeben?";Gynäkologie
        """
        let fromCSV = ExamQuestionImportService.parseCSV(csv, sourceFileName: "klausur.csv")
        #expect(fromCSV.count == 2)
        #expect(fromCSV[0].question.contains("HELLP-Syndrom"))
        #expect(fromCSV[1].question.contains("Betamethason"))

        // 3. JSON object list
        let json = Data("""
        {"questions":[
          {"stem":"Was ist die Erstlinientherapie bei schwerer Präeklampsie?","options":["A Nifedipin","B ACE-Hemmer"]},
          {"question":"Welche Medikamentengruppe ist in der Schwangerschaft kontraindiziert?"}
        ]}
        """.utf8)
        let fromJSON = ExamQuestionImportService.parseJSON(json, sourceFileName: "impp.json")
        #expect(fromJSON.count == 2)
        #expect(fromJSON[0].options.count == 2)
    }

    @Test("Zero-LLM coverage diff accurately classifies covered, partial, and gap exam questions")
    func zeroLLMCoverageDiff() async {
        let questions = [
            ImportedExamQuestion(number: 1, question: "Welcher Grenzwert für Blutdruck und Proteinurie definiert die Präeklampsie?"),
            ImportedExamQuestion(number: 2, question: "Welche Nebenwirkung hat Magnesiumsulfat bei Überdosierung?"),
            ImportedExamQuestion(number: 3, question: "Welche Mutation verursacht das Marfan-Syndrom im Fibrillin-1-Gen?"),
        ]

        let report = await ExamQuestionImportService.analyzeCoverage(
            questions: questions,
            sourceLabel: "Gynäkologie Altfragen"
        ) { query in
            if query.contains("Präeklampsie") {
                return [SearchResultItem(
                    rank: 1, score: 0.92, vectorScore: 0.92, keywordScore: 0.9,
                    chunkID: "ch1", documentID: "d1", documentTitle: "VL_Praeklampsie.pdf",
                    documentPath: "/tmp/vl.pdf", collectionID: "c1", collectionName: "Gyn",
                    moduleID: "m1", moduleName: "Med", pageNumber: 5, breadcrumb: "Kriterien",
                    contextBefore: "", matchedContent: "Präeklampsie ist definiert durch Blutdruck Grenzwert >= 140/90 mmHg und Proteinurie > 300 mg/24h.",
                    contextAfter: "", fullPageImagePath: "", figuresOnPage: []
                )]
            }
            if query.contains("Magnesiumsulfat") {
                return [SearchResultItem(
                    rank: 1, score: 0.40, vectorScore: 0.40, keywordScore: 0.2,
                    chunkID: "ch2", documentID: "d1", documentTitle: "VL_Praeklampsie.pdf",
                    documentPath: "/tmp/vl.pdf", collectionID: "c1", collectionName: "Gyn",
                    moduleID: "m1", moduleName: "Med", pageNumber: 12, breadcrumb: "Therapie",
                    contextBefore: "", matchedContent: "Zur Prophylaxe wird Magnesiumsulfat intravenös gegeben.",
                    contextAfter: "", fullPageImagePath: "", figuresOnPage: []
                )]
            }
            return []
        }

        #expect(report.totalCount == 3)
        #expect(report.coveredCount == 1)
        #expect(report.partialCount == 1)
        #expect(report.gapCount == 1)
        #expect(report.coveragePercent == 50) // (1 + 0.5) / 3 = 50%
        #expect(report.items[0].status == .covered)
        #expect(report.items[1].status == .partial)
        #expect(report.items[2].status == .gap)
    }

    @Test("Zero-LLM study coverage heatmap identifies touched vs untouched documents per collection")
    func coverageHeatmap() {
        let colA = LibraryCollection(id: "colA", moduleID: "m1", name: "Onkologie")
        let colB = LibraryCollection(id: "colB", moduleID: "m1", name: "Pädiatrie")

        let docs = [
            LibraryDocument(id: "d1", collectionID: "colA", title: "VL 1 Leukämie", filePath: "/tmp/d1.pdf"),
            LibraryDocument(id: "d2", collectionID: "colA", title: "VL 2 Lymphome", filePath: "/tmp/d2.pdf"),
            LibraryDocument(id: "d3", collectionID: "colA", title: "VL 3 Mammakarzinom", filePath: "/tmp/d3.pdf"),
            LibraryDocument(id: "d4", collectionID: "colB", title: "VL 1 Impfungen", filePath: "/tmp/d4.pdf"),
        ]

        let cards = [StudyCard(documentID: "d1", collectionID: "colA", front: "F", back: "A")]
        let highlights: [(documentID: String, collectionID: String)] = [("d4", "colB")]

        let rows = ExamQuestionImportService.buildCoverageHeatmap(
            collections: [colA, colB],
            documents: docs,
            cards: cards,
            highlights: highlights,
            mistakes: []
        )

        #expect(rows.count == 2)
        // colA has 2 untouched docs → sorted first so study gaps surface on top!
        #expect(rows[0].collection.id == "colA")
        #expect(rows[0].touchedDocuments == 1)
        #expect(rows[0].untouchedCount == 2)
        #expect(rows[0].untouchedDocuments.map(\.id).sorted() == ["d2", "d3"])

        #expect(rows[1].collection.id == "colB")
        #expect(rows[1].touchedDocuments == 1)
        #expect(rows[1].untouchedCount == 0)
        #expect(rows[1].coverageRatio == 1.0)
    }
}
