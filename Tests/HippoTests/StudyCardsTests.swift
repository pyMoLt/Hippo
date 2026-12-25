import Foundation
import XCTest
@testable import HippoCore

final class StudyCardsTests: XCTestCase {

    private func makeTempDB() throws -> (HippoDatabase, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-study-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("test.sqlite")
        let db = try HippoDatabase(path: dbURL.path)
        return (db, dir)
    }

    func testFSRS5SchedulingProgressionAndLapseRecovery() {
        let scheduler = FSRSScheduler()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var card = StudyCard(front: "Mittel der Wahl bei Eklampsie?", back: "Magnesiumsulfat i.v.", dueAt: t0.timeIntervalSince1970)

        // New -> Easy moves straight to review with positive interval
        let (afterEasy, log1) = scheduler.schedule(card: card, rating: .easy, now: t0, elapsedMs: 1200)
        XCTAssertEqual(afterEasy.state, .review)
        XCTAssertGreaterThan(afterEasy.stability, 5.0)
        XCTAssertGreaterThanOrEqual(afterEasy.scheduledDays, 1.0)
        XCTAssertEqual(afterEasy.reps, 1)
        XCTAssertEqual(log1.rating, .easy)

        // Review on time -> Good increases stability & interval
        let t1 = Date(timeIntervalSince1970: afterEasy.dueAt)
        let (afterGood, _) = scheduler.schedule(card: afterEasy, rating: .good, now: t1)
        XCTAssertEqual(afterGood.state, .review)
        XCTAssertGreaterThan(afterGood.stability, afterEasy.stability)
        XCTAssertGreaterThan(afterGood.scheduledDays, afterEasy.scheduledDays)

        // Review -> Again triggers lapse & relearning
        let t2 = Date(timeIntervalSince1970: afterGood.dueAt)
        let (afterAgain, _) = scheduler.schedule(card: afterGood, rating: .again, now: t2)
        XCTAssertEqual(afterAgain.state, .relearning)
        XCTAssertEqual(afterAgain.lapses, 1)
        XCTAssertLessThan(afterAgain.stability, afterGood.stability)

        // Previews exist for all 4 ratings
        let previews = scheduler.previewIntervals(card: card, now: t0)
        XCTAssertEqual(previews.count, 4)
        for r in FSRSRating.allCases {
            XCTAssertFalse((previews[r] ?? "").isEmpty)
        }

        // Mastery score rises after review
        let m0 = scheduler.masteryScore(cards: [card], now: t0)
        let m1 = scheduler.masteryScore(cards: [afterGood], now: t1)
        XCTAssertEqual(m0, 0.0, accuracy: 0.001)
        XCTAssertGreaterThan(m1, 0.5)
    }

    func testStudyDatabaseAdditiveCRUDAndGraphLexicon() throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Study cards + review log
        let card = StudyCard(
            documentID: "doc1",
            collectionID: "col1",
            pageNumber: 42,
            sourceTitle: "Gynäkologie",
            kind: .occlusion,
            front: "Beschriftung erkennen",
            back: "A. uterina",
            occlusions: [OcclusionMask(x: 0.2, y: 0.3, width: 0.25, height: 0.12, label: "A. uterina")],
            tags: ["Anatomie"]
        )
        try db.saveStudyCard(card)
        let fetched = try db.listStudyCards(collectionIDs: ["col1"])
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.occlusions.count, 1)
        XCTAssertEqual(fetched.first?.occlusions.first?.label, "A. uterina")

        let scheduler = FSRSScheduler()
        let (updated, log) = scheduler.schedule(card: card, rating: .good)
        try db.recordStudyReview(card: updated, log: log)
        XCTAssertEqual(try db.reviewsCountSince(Date().addingTimeInterval(-60)), 1)

        // Exam goals
        let goal = StudyExamGoal(collectionID: "col1", title: "M2 Gynäkologie", examDate: Date().addingTimeInterval(86_400 * 14).timeIntervalSince1970)
        try db.saveExamGoal(goal)
        let goals = try db.listExamGoals()
        XCTAssertEqual(goals.count, 1)
        XCTAssertGreaterThanOrEqual(goals[0].daysRemaining(), 13)

        // Artifacts
        let art = StudyArtifact(kind: .comparisonTable, title: "Präeklampsie vs. HELLP", scopeSummary: "Gyn", markdown: "| A | B |\n|---|---|")
        try db.saveStudyArtifact(art)
        XCTAssertEqual(try db.listStudyArtifacts().count, 1)

        // Mistakes
        let mistake = StudyMistakeEntry(collectionID: "col1", documentID: "doc1", pageNumber: 10, sourceTitle: "Skript", question: "Erstlinie?", chosenAnswer: "B", correctAnswer: "A", explanation: "Alpha-Methyldopa")
        try db.saveStudyMistake(mistake)
        XCTAssertEqual(try db.listStudyMistakes().count, 1)

        // The same question answered wrongly again stays one entry and keeps its card.
        var converted = mistake
        converted.convertedToCardID = "card1"
        try db.saveStudyMistake(converted)
        try db.recordStudyMistake(StudyMistakeEntry(collectionID: "col1", documentID: "doc1", pageNumber: 10, sourceTitle: "Skript", question: "Erstlinie?", chosenAnswer: "C", correctAnswer: "A", explanation: "Alpha-Methyldopa"))
        let mistakes = try db.listStudyMistakes()
        XCTAssertEqual(mistakes.map(\.chosenAnswer), ["C"])
        XCTAssertEqual(mistakes.first?.convertedToCardID, "card1")
    }

    func testAnkiAPKGExportCreatesValidArchiveWithOcclusionMedia() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-anki-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Minimal 1x1 PNG file for occlusion media embedding
        let pngBytes: [UInt8] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
            0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00,
            0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
            0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00,
            0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ]
        let imgURL = dir.appendingPathComponent("fig.png")
        try Data(pngBytes).write(to: imgURL)

        let cards = [
            StudyCard(sourceTitle: "Skript", kind: .basic, front: "Was ist Erstlinie?", back: "Alpha-Methyldopa", tags: ["Gyn"]),
            StudyCard(figureImagePath: imgURL.path, pageNumber: 5, sourceTitle: "Atlas", kind: .occlusion,
                      front: "Struktur benennen", back: "Truncus coeliacus",
                      occlusions: [OcclusionMask(x: 0.1, y: 0.1, width: 0.3, height: 0.2, label: "Truncus")]),
        ]
        let outURL = dir.appendingPathComponent("deck.apkg")
        try AnkiExporter.exportAPKG(cards: cards, deckName: "Hippo Test Deck", to: outURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: outURL.path)
        let size = (attrs[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(size, 1000, ".apkg archive must be non-empty")

        // Verify ZIP header magic bytes ("PK")
        let data = try Data(contentsOf: outURL)
        XCTAssertEqual(data[0], 0x50)
        XCTAssertEqual(data[1], 0x4B)
    }

    func testStudyParsersForQuizCaseFeynmanAndPodcast() {
        let mcJSON = """
        ```json
        [{"stem":"Erstlinie bei leichter Präeklampsie?","options":["A Alpha-Methyldopa","B ACE-Hemmer","C AT1-Blocker","D Aliskiren","E Spironolacton"],"correctIndex":0,"explanation":"Alpha-Methyldopa ist sicher in der Schwangerschaft [1].","sourceIndex":1}]
        ```
        """
        let qs = StudyStudioService.parseMCQuestions(raw: mcJSON, passages: [])
        XCTAssertEqual(qs.count, 1)
        XCTAssertEqual(qs[0].correctIndex, 0)
        XCTAssertEqual(qs[0].options.count, 5)

        let feynmanJSON = #"{"score":84,"correct":["Magnesiumsulfat genannt"],"missing":["Therapeutischer Spiegel"],"contradictions":[],"summary":"Sehr gut","followUpQuestion":"Welcher Reflex wird geprüft?"}"#
        let eval = StudyStudioService.parseFeynman(raw: feynmanJSON)
        XCTAssertEqual(eval?.score, 84)
        XCTAssertEqual(eval?.missing.first, "Therapeutischer Spiegel")

        let podcastJSON = #"{"title":"Präeklampsie Kompakt","turns":[{"speaker":"Host A","section":"Intro","text":"Willkommen zum Briefing.","citationIndices":[1]},{"speaker":"Host B","section":"Therapie","text":"Magnesiumsulfat ist Mittel der Wahl.","citationIndices":[1]}]}"#
        let script = StudyStudioService.parsePodcastScript(raw: podcastJSON, style: .briefing, fallbackTitle: "Fallback")
        XCTAssertEqual(script?.turns.count, 2)
        XCTAssertTrue(script?.toMarkdown().contains("**Host B:**") == true)
    }
}
