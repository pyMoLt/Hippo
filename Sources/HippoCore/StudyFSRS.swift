import Foundation

// MARK: - Study Models

public enum StudyCardKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case basic = "basic"
    case cloze = "cloze"
    case occlusion = "occlusion"
    case highlight = "highlight"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .basic: return "Frage & Antwort"
        case .cloze: return "Lückentext"
        case .occlusion: return "Bild-Abdeckung"
        case .highlight: return "Markierung"
        }
    }

    public var symbol: String {
        switch self {
        case .basic: return "rectangle.on.rectangle"
        case .cloze: return "text.insert"
        case .occlusion: return "rectangle.dashed.and.paperclip"
        case .highlight: return "highlighter"
        }
    }
}

/// One rectangular occlusion mask over a figure or table (normalized 0...1 coordinates).
public struct OcclusionMask: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var label: String

    public init(
        id: String = UUID().uuidString,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        label: String = ""
    ) {
        self.id = id
        self.x = max(0, min(1, x))
        self.y = max(0, min(1, y))
        self.width = max(0.02, min(1 - self.x, width))
        self.height = max(0.02, min(1 - self.y, height))
        self.label = label
    }
}

public enum FSRSState: Int, Codable, Sendable {
    case new = 0
    case learning = 1
    case review = 2
    case relearning = 3

    public var displayName: String {
        switch self {
        case .new: return "Neu"
        case .learning: return "Im Lernen"
        case .review: return "Wiederholung"
        case .relearning: return "Erneut lernen"
        }
    }
}

public enum FSRSRating: Int, CaseIterable, Identifiable, Codable, Sendable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .again: return "Nochmal"
        case .hard: return "Schwer"
        case .good: return "Gut"
        case .easy: return "Leicht"
        }
    }

    public var shortcutKey: String { "\(rawValue)" }
}

public struct StudyCard: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var documentID: String
    public var collectionID: String
    public var chunkID: String
    public var figureID: String
    public var figureImagePath: String
    public var pageNumber: Int
    public var sourceTitle: String
    public var kind: StudyCardKind
    public var front: String
    public var back: String
    public var occlusions: [OcclusionMask]
    public var tags: [String]

    // FSRS-5 memory state
    public var stability: Double
    public var difficulty: Double
    public var elapsedDays: Double
    public var scheduledDays: Double
    public var reps: Int
    public var lapses: Int
    public var state: FSRSState
    public var dueAt: Double
    public var lastReviewedAt: Double?
    public var createdAt: Double

    public init(
        id: String = UUID().uuidString,
        documentID: String = "",
        collectionID: String = "",
        chunkID: String = "",
        figureID: String = "",
        figureImagePath: String = "",
        pageNumber: Int = 1,
        sourceTitle: String = "",
        kind: StudyCardKind = .basic,
        front: String,
        back: String,
        occlusions: [OcclusionMask] = [],
        tags: [String] = [],
        stability: Double = 0,
        difficulty: Double = 0,
        elapsedDays: Double = 0,
        scheduledDays: Double = 0,
        reps: Int = 0,
        lapses: Int = 0,
        state: FSRSState = .new,
        dueAt: Double = Date().timeIntervalSince1970,
        lastReviewedAt: Double? = nil,
        createdAt: Double = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.documentID = documentID
        self.collectionID = collectionID
        self.chunkID = chunkID
        self.figureID = figureID
        self.figureImagePath = figureImagePath
        self.pageNumber = pageNumber
        self.sourceTitle = sourceTitle
        self.kind = kind
        self.front = front
        self.back = back
        self.occlusions = occlusions
        self.tags = tags
        self.stability = stability
        self.difficulty = difficulty
        self.elapsedDays = elapsedDays
        self.scheduledDays = scheduledDays
        self.reps = reps
        self.lapses = lapses
        self.state = state
        self.dueAt = dueAt
        self.lastReviewedAt = lastReviewedAt
        self.createdAt = createdAt
    }

    public func isDue(at now: Date = Date()) -> Bool {
        dueAt <= now.timeIntervalSince1970
    }
}

public struct StudyReviewLog: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var cardID: String
    public var rating: FSRSRating
    public var reviewedAt: Double
    public var elapsedMs: Int
    public var stabilityAfter: Double
    public var difficultyAfter: Double

    public init(
        id: String = UUID().uuidString,
        cardID: String,
        rating: FSRSRating,
        reviewedAt: Double = Date().timeIntervalSince1970,
        elapsedMs: Int = 0,
        stabilityAfter: Double,
        difficultyAfter: Double
    ) {
        self.id = id
        self.cardID = cardID
        self.rating = rating
        self.reviewedAt = reviewedAt
        self.elapsedMs = elapsedMs
        self.stabilityAfter = stabilityAfter
        self.difficultyAfter = difficultyAfter
    }
}

public struct StudyExamGoal: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var collectionID: String
    public var title: String
    public var examDate: Double
    public var targetMastery: Double
    public var createdAt: Double

    public init(
        id: String = UUID().uuidString,
        collectionID: String = "",
        title: String,
        examDate: Double,
        targetMastery: Double = 0.85,
        createdAt: Double = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.collectionID = collectionID
        self.title = title
        self.examDate = examDate
        self.targetMastery = targetMastery
        self.createdAt = createdAt
    }

    public func daysRemaining(from now: Date = Date()) -> Int {
        Int(ceil((examDate - now.timeIntervalSince1970) / 86_400.0))
    }
}

public enum StudyArtifactKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case studySheet = "study_sheet"
    case highYield = "high_yield"
    case comparisonTable = "comparison_table"
    case dosageCheatSheet = "dosage_cheat_sheet"
    case sourceDiff = "source_diff"
    case mcQuiz = "mc_quiz"
    case clinicalCase = "clinical_case"
    case feynmanEval = "feynman_eval"
    case podcastScript = "podcast_script"
    case mindMap = "mind_map"
    case examFAQ = "exam_faq"
    case timeline = "timeline"
    case infographic = "infographic"
    case slideDeck = "slide_deck"
    case pastExamDiff = "past_exam_diff"
    case studyPlan = "study_plan"
    /// Explanation pinned from a conversation in the reader.
    case readerNote = "reader_note"

    /// Whether "Fokus", "High-Yield" and "Gründlich" make a difference.
    public var hasDepth: Bool { self != .timeline && self != .infographic }

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .studySheet: return "Lernblatt"
        case .highYield: return "High-Yield-Steckbrief"
        case .comparisonTable: return "Vergleichstabelle"
        case .dosageCheatSheet: return "Dosierungs-Spickzettel"
        case .sourceDiff: return "Quellen-Abgleich"
        case .mcQuiz: return "IMPP-MC-Quiz"
        case .clinicalCase: return "Klinischer Fall"
        case .feynmanEval: return "Feynman-Check"
        case .podcastScript: return "Podcast-Skript"
        case .mindMap: return "Mindmap"
        case .examFAQ: return "Prüfungs-FAQ"
        case .timeline: return "Verlauf & Stadien"
        case .infographic: return "Infografik"
        case .slideDeck: return "Foliensatz"
        case .pastExamDiff: return "Altfragen-Abgleich"
        case .studyPlan: return "Lernplan"
        case .readerNote: return "Reader-Erklärung"
        }
    }

    public var symbol: String {
        switch self {
        case .studySheet: return "doc.text.fill"
        case .highYield: return "bolt.badge.checkmark"
        case .comparisonTable: return "tablecells"
        case .dosageCheatSheet: return "pills.fill"
        case .sourceDiff: return "arrow.left.arrow.right"
        case .mcQuiz: return "checklist"
        case .clinicalCase: return "stethoscope"
        case .feynmanEval: return "waveform.badge.magnifyingglass"
        case .podcastScript: return "headphones"
        case .mindMap: return "point.3.connected.trianglepath.dotted"
        case .examFAQ: return "questionmark.bubble"
        case .timeline: return "timeline.selection"
        case .infographic: return "chart.bar.doc.horizontal"
        case .slideDeck: return "play.rectangle"
        case .pastExamDiff: return "doc.badge.gearshape"
        case .studyPlan: return "map"
        case .readerNote: return "text.bubble"
        }
    }
}

/// Where a saved artifact (or chat) is in its life: in use, put away, or waiting for deletion.
public enum ArtifactLifecycleState: String, Codable, CaseIterable, Identifiable, Sendable {
    case active
    case archived
    case trashed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .active: return "Aktiv"
        case .archived: return "Archiviert"
        case .trashed: return "Papierkorb"
        }
    }
}

/// What an automatic or manual clean-up did.
public struct ArtifactSweepResult: Equatable, Sendable {
    public var archived: Int
    public var deleted: Int
    public var freedBytes: Int64

    public init(archived: Int = 0, deleted: Int = 0, freedBytes: Int64 = 0) {
        self.archived = archived
        self.deleted = deleted
        self.freedBytes = freedBytes
    }

    public var isEmpty: Bool { archived == 0 && deleted == 0 }
}

public struct StudyArtifact: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: StudyArtifactKind
    public var title: String
    public var scopeSummary: String
    public var collectionID: String
    public var markdown: String
    public var payloadJSON: String
    /// `[SourceAnchor]`; use `anchors` to read it.
    public var citationsJSON: String
    public var createdAt: Double
    public var updatedAt: Double
    public var lifecycleState: ArtifactLifecycleState
    public var pinned: Bool
    /// Set when the artifact belongs to a single document.
    public var documentID: String
    public var archivedAt: Double?
    public var trashedAt: Double?
    public var sourceCount: Int
    public var verifiedCount: Int

    public init(
        id: String = UUID().uuidString,
        kind: StudyArtifactKind,
        title: String,
        scopeSummary: String = "",
        collectionID: String = "",
        markdown: String = "",
        payloadJSON: String = "",
        citationsJSON: String = "[]",
        createdAt: Double = Date().timeIntervalSince1970,
        updatedAt: Double = Date().timeIntervalSince1970,
        lifecycleState: ArtifactLifecycleState = .active,
        pinned: Bool = false,
        documentID: String = "",
        archivedAt: Double? = nil,
        trashedAt: Double? = nil,
        sourceCount: Int = 0,
        verifiedCount: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.scopeSummary = scopeSummary
        self.collectionID = collectionID
        self.markdown = markdown
        self.payloadJSON = payloadJSON
        self.citationsJSON = citationsJSON
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lifecycleState = lifecycleState
        self.pinned = pinned
        self.documentID = documentID
        self.archivedAt = archivedAt
        self.trashedAt = trashedAt
        self.sourceCount = sourceCount
        self.verifiedCount = verifiedCount
    }

    /// Numbered sources of the artifact. Setting them keeps the counters in step.
    public var anchors: [SourceAnchor] {
        get { SourceAnchor.decodeList(citationsJSON) }
        set {
            citationsJSON = SourceAnchor.encodeList(newValue)
            sourceCount = newValue.count
            verifiedCount = newValue.filter(\.verifiedByUser).count
        }
    }

    public func withAnchors(_ anchors: [SourceAnchor]) -> StudyArtifact {
        var copy = self
        copy.anchors = anchors
        return copy
    }

    /// Text for exports: the content followed by its numbered sources.
    public var exportMarkdown: String {
        let sources = anchors
        guard !sources.isEmpty else { return markdown }
        let lines = sources.map { anchor in
            // "S. 2 – Seite 2" says the same twice.
            let isPage = anchor.sectionTitle.range(of: #"^(Seite|Page|Folie|S\.)\s*\d+$"#, options: .regularExpression) != nil
            let section = anchor.sectionTitle.isEmpty || isPage ? "" : " – \(anchor.sectionTitle)"
            return "- [\(anchor.index)] \(anchor.documentTitle), \(anchor.locationLabel)\(section)\(anchor.verifiedByUser ? " ✓" : "")"
        }
        return markdown + "\n\n## " + "Quellen".localizedText() + "\n\n" + lines.joined(separator: "\n") + "\n"
    }

    /// Decodes the structured content; nil when the artifact holds something else.
    public func payload<T: Decodable>(_ type: T.Type) -> T? {
        guard !payloadJSON.isEmpty else { return nil }
        return try? JSONDecoder().decode(type, from: Data(payloadJSON.utf8))
    }

    public static func encodePayload(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

public struct StudyMistakeEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var collectionID: String
    public var documentID: String
    public var pageNumber: Int
    public var sourceTitle: String
    public var question: String
    public var chosenAnswer: String
    public var correctAnswer: String
    public var explanation: String
    public var convertedToCardID: String?
    public var createdAt: Double

    public init(
        id: String = UUID().uuidString,
        collectionID: String = "",
        documentID: String = "",
        pageNumber: Int = 1,
        sourceTitle: String = "",
        question: String,
        chosenAnswer: String,
        correctAnswer: String,
        explanation: String,
        convertedToCardID: String? = nil,
        createdAt: Double = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.collectionID = collectionID
        self.documentID = documentID
        self.pageNumber = pageNumber
        self.sourceTitle = sourceTitle
        self.question = question
        self.chosenAnswer = chosenAnswer
        self.correctAnswer = correctAnswer
        self.explanation = explanation
        self.convertedToCardID = convertedToCardID
        self.createdAt = createdAt
    }
}

public struct StudyDeckStats: Equatable, Sendable {
    public var totalCards: Int = 0
    public var dueCards: Int = 0
    public var newCards: Int = 0
    public var matureCards: Int = 0
    public var reviewsToday: Int = 0
    public var averageMastery: Double = 0

    public init(
        totalCards: Int = 0,
        dueCards: Int = 0,
        newCards: Int = 0,
        matureCards: Int = 0,
        reviewsToday: Int = 0,
        averageMastery: Double = 0
    ) {
        self.totalCards = totalCards
        self.dueCards = dueCards
        self.newCards = newCards
        self.matureCards = matureCards
        self.reviewsToday = reviewsToday
        self.averageMastery = averageMastery
    }
}

// MARK: - FSRS-5 Scheduler (Pure Swift, Zero Dependencies)

/// Free Spaced Repetition Scheduler v5 (default 19-parameter model, 90 % target retention).
public struct FSRSScheduler: Sendable {
    /// Official FSRS-5 default weights (`w[0...18]`).
    public static let defaultWeights: [Double] = [
        0.40255, 1.18385, 3.173, 15.69105,
        7.1949, 0.5345, 1.4604, 0.0046,
        1.54575, 0.1192, 1.01925, 1.9395,
        0.11, 0.29605, 2.2698, 0.2315,
        2.9898, 0.51655, 0.6621,
    ]

    public static let factor: Double = 19.0 / 81.0
    public static let decay: Double = -0.5

    public let w: [Double]
    public let requestRetention: Double
    public let maximumIntervalDays: Double

    public init(
        weights: [Double] = FSRSScheduler.defaultWeights,
        requestRetention: Double = 0.90,
        maximumIntervalDays: Double = 36500
    ) {
        self.w = weights.count == 19 ? weights : Self.defaultWeights
        self.requestRetention = max(0.70, min(0.98, requestRetention))
        self.maximumIntervalDays = max(1, maximumIntervalDays)
    }

    /// Current probability of recall R(t, S) in [0, 1].
    public func retrievability(elapsedDays: Double, stability: Double) -> Double {
        guard stability > 0 else { return 0 }
        let t = max(0, elapsedDays)
        return pow(1.0 + Self.factor * t / stability, Self.decay)
    }

    /// Optimal review interval in days for target retention.
    public func nextIntervalDays(stability: Double) -> Double {
        let raw = (stability / Self.factor) * (pow(requestRetention, 1.0 / Self.decay) - 1.0)
        return max(1.0, min(maximumIntervalDays, raw.rounded()))
    }

    /// Initial stability S_0(G) for first review rating G in 1...4.
    private func initialStability(_ rating: FSRSRating) -> Double {
        max(0.1, w[rating.rawValue - 1])
    }

    /// Initial difficulty D_0(G) clamped to [1, 10].
    private func initialDifficulty(_ rating: FSRSRating) -> Double {
        let g = Double(rating.rawValue)
        let d = w[4] - exp(w[5] * (g - 1.0)) + 1.0
        return clampDifficulty(d)
    }

    /// Next difficulty with mean reversion towards D_0(Easy).
    private func nextDifficulty(_ d: Double, rating: FSRSRating) -> Double {
        let g = Double(rating.rawValue)
        let delta = -w[6] * (g - 3.0)
        let nextD = d + delta * (10.0 - d) / 9.0
        let d0Easy = initialDifficulty(.easy)
        return clampDifficulty(w[7] * d0Easy + (1.0 - w[7]) * nextD)
    }

    /// Same-day stability update (FSRS-5 short-term formula).
    private func shortTermStability(_ s: Double, rating: FSRSRating) -> Double {
        let g = Double(rating.rawValue)
        return max(0.1, s * exp(w[17] * (g - 3.0 + w[18])))
    }

    /// Recall stability after successful review (Hard / Good / Easy).
    private func nextRecallStability(d: Double, s: Double, r: Double, rating: FSRSRating) -> Double {
        let hardPenalty = (rating == .hard) ? w[15] : 1.0
        let easyBonus = (rating == .easy) ? w[16] : 1.0
        let gain = exp(w[8]) * (11.0 - d) * pow(s, -w[9]) * (exp((1.0 - r) * w[10]) - 1.0) * hardPenalty * easyBonus
        return max(0.1, s * (1.0 + gain))
    }

    /// Post-lapse stability after Again (rating = 1).
    private func nextForgetStability(d: Double, s: Double, r: Double) -> Double {
        let sf = w[11] * pow(d, -w[12]) * (pow(s + 1.0, w[13]) - 1.0) * exp((1.0 - r) * w[14])
        return max(0.1, min(sf, s))
    }

    private func clampDifficulty(_ d: Double) -> Double {
        max(1.0, min(10.0, d))
    }

    /// Computes the updated FSRS-5 card state and an immutable review log entry.
    public func schedule(
        card: StudyCard,
        rating: FSRSRating,
        now: Date = Date(),
        elapsedMs: Int = 0
    ) -> (updated: StudyCard, log: StudyReviewLog) {
        var next = card
        let nowSec = now.timeIntervalSince1970
        let elapsedDays: Double = {
            guard let last = card.lastReviewedAt, card.state != .new else { return 0 }
            return max(0, (nowSec - last) / 86_400.0)
        }()

        next.elapsedDays = elapsedDays
        next.lastReviewedAt = nowSec
        next.reps += 1

        var intervalSeconds: Double = 600 // default 10 min for learning steps

        switch card.state {
        case .new:
            let s0 = initialStability(rating)
            let d0 = initialDifficulty(rating)
            next.stability = s0
            next.difficulty = d0
            switch rating {
            case .again:
                next.state = .learning
                next.scheduledDays = 0
                intervalSeconds = 60 // 1 min
            case .hard:
                next.state = .learning
                next.scheduledDays = 0
                intervalSeconds = 300 // 5 min
            case .good:
                next.state = .learning
                next.scheduledDays = 0
                intervalSeconds = 600 // 10 min
            case .easy:
                next.state = .review
                let days = nextIntervalDays(stability: s0)
                next.scheduledDays = days
                intervalSeconds = days * 86_400.0
            }

        case .learning, .relearning:
            let sNext = shortTermStability(max(0.1, card.stability), rating: rating)
            let dNext = nextDifficulty(card.difficulty > 0 ? card.difficulty : initialDifficulty(.good), rating: rating)
            next.stability = sNext
            next.difficulty = dNext
            switch rating {
            case .again:
                next.state = (card.state == .relearning) ? .relearning : .learning
                next.scheduledDays = 0
                intervalSeconds = 300 // 5 min
            case .hard:
                next.state = card.state
                next.scheduledDays = 0
                intervalSeconds = 600 // 10 min
            case .good:
                next.state = .review
                let days = nextIntervalDays(stability: sNext)
                next.scheduledDays = days
                intervalSeconds = days * 86_400.0
            case .easy:
                next.state = .review
                let goodDays = nextIntervalDays(stability: sNext)
                let easyDays = max(goodDays + 1.0, nextIntervalDays(stability: sNext * w[16]))
                next.scheduledDays = easyDays
                intervalSeconds = easyDays * 86_400.0
            }

        case .review:
            let r = retrievability(elapsedDays: elapsedDays, stability: max(0.1, card.stability))
            let dNext = nextDifficulty(card.difficulty, rating: rating)
            next.difficulty = dNext

            if rating == .again {
                next.lapses += 1
                next.stability = nextForgetStability(d: card.difficulty, s: max(0.1, card.stability), r: r)
                next.state = .relearning
                next.scheduledDays = 0
                intervalSeconds = 600 // 10 min
            } else {
                let sNext: Double = (elapsedDays < 1.0)
                    ? shortTermStability(max(0.1, card.stability), rating: rating)
                    : nextRecallStability(d: card.difficulty, s: max(0.1, card.stability), r: r, rating: rating)
                next.stability = sNext
                next.state = .review

                var days = nextIntervalDays(stability: sNext)
                if rating == .hard {
                    days = max(1.0, min(days, max(1.0, (card.scheduledDays * 1.2).rounded())))
                } else if rating == .easy {
                    days = max(days, nextIntervalDays(stability: nextRecallStability(d: card.difficulty, s: max(0.1, card.stability), r: r, rating: .good)) + 1.0)
                }
                next.scheduledDays = days
                intervalSeconds = days * 86_400.0
            }
        }

        next.dueAt = nowSec + intervalSeconds

        let log = StudyReviewLog(
            cardID: card.id,
            rating: rating,
            reviewedAt: nowSec,
            elapsedMs: elapsedMs,
            stabilityAfter: next.stability,
            difficultyAfter: next.difficulty
        )
        return (next, log)
    }

    /// Compact interval labels shown on the 4 review buttons (e.g. "1 Min", "4 T", "2 Mon").
    public func previewIntervals(card: StudyCard, now: Date = Date()) -> [FSRSRating: String] {
        var result: [FSRSRating: String] = [:]
        for rating in FSRSRating.allCases {
            let (next, _) = schedule(card: card, rating: rating, now: now)
            let secs = max(60, next.dueAt - now.timeIntervalSince1970)
            result[rating] = Self.formatInterval(seconds: secs)
        }
        return result
    }

    public static func formatInterval(seconds: Double) -> String {
        if seconds < 3600 {
            let mins = max(1, Int((seconds / 60.0).rounded()))
            return "\(mins) Min"
        }
        if seconds < 86_400 {
            let hours = max(1, Int((seconds / 3600.0).rounded()))
            return "\(hours) Std"
        }
        let days = seconds / 86_400.0
        if days < 30 {
            return "\(max(1, Int(days.rounded()))) T"
        }
        if days < 365 {
            let months = max(1, Int((days / 30.0).rounded()))
            return "\(months) Mon"
        }
        let years = (days / 365.0)
        return String(format: "%.1f J", years)
    }

    /// Overall mastery [0, 1] across a set of cards using current FSRS-5 retrievability.
    public func masteryScore(cards: [StudyCard], now: Date = Date()) -> Double {
        guard !cards.isEmpty else { return 0 }
        let nowSec = now.timeIntervalSince1970
        var sum = 0.0
        for c in cards {
            guard c.state != .new, c.stability > 0 else { continue }
            let elapsed = c.lastReviewedAt.map { max(0, (nowSec - $0) / 86_400.0) } ?? 0
            let r = retrievability(elapsedDays: elapsed, stability: c.stability)
            // Blend current retrievability with maturity (stability >= 21 days = full maturity)
            let maturity = min(1.0, c.stability / 21.0)
            sum += 0.65 * r + 0.35 * maturity
        }
        return sum / Double(cards.count)
    }
}

extension StudyCard {
    /// Front as it is shown: "{{c1::20 mg/dl}}" becomes a gap, or the answer in brackets once it may be seen.
    public func shownFront(revealed: Bool) -> String {
        guard front.contains("{{c") else { return front }
        return front.replacingOccurrences(of: #"\{\{c\d+::(.+?)(?:::[^}]*)?\}\}"#, with: revealed ? "[$1]" : "[ … ]", options: .regularExpression)
    }
}
