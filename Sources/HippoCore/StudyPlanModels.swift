import Foundation

/// What a document is good for in a plan. The order is the order of studying inside a step.
public enum StudyDocumentRole: String, Codable, CaseIterable, Sendable {
    case overview, core, deepening, recording, exam

    public var displayName: String {
        switch self {
        case .overview: return "Überblick"
        case .core: return "Grundlage"
        case .deepening: return "Vertiefung"
        case .recording: return "Aufnahme"
        case .exam: return "Prüfung"
        }
    }

    public var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// A document of the inventory, or one chapter of a long book.
public struct CorpusUnit: Identifiable, Equatable, Sendable {
    public var id: String
    public var documentID: String
    public var title: String
    /// Chapter of a book; nil = the whole document.
    public var pages: ClosedRange<Int>?
    public var kind: DocumentKind
    public var role: StudyDocumentRole
    /// Folders below the common folder of the scope.
    public var folders: [String]
    public var pageCount: Int
    public var minutes: Int
    public var headings: [String]
    public var terms: [String]
    /// Lecture or chapter number from the title.
    public var number: Int?
    /// Questions of past exams that this material does not answer well yet.
    public var examGaps: Int
    public var cards: Int
}

/// Material about one topic, from all folders and kinds of documents.
public struct CorpusTopicCluster: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var folder: String
    public var units: [CorpusUnit]
    public var keyTerms: [String]

    public var documentIDs: [String] {
        var seen = Set<String>()
        return units.map(\.documentID).filter { seen.insert($0).inserted }
    }
    public var minutes: Int { units.reduce(0) { $0 + $1.minutes } }
    public var examGaps: Int { units.reduce(0) { $0 + $1.examGaps } }
    public var cards: Int { units.reduce(0) { $0 + $1.cards } }
}

/// Topic map of a scope, made without a language model.
public struct CorpusInventory: Equatable, Sendable {
    public var clusters: [CorpusTopicCluster]
    public var documentIDs: [String]
    public var durationMs: Double
    /// Past exam questions without any matching document.
    public var openExamGaps: [String]

    public init(clusters: [CorpusTopicCluster] = [], documentIDs: [String] = [], durationMs: Double = 0, openExamGaps: [String] = []) {
        self.clusters = clusters
        self.documentIDs = documentIDs
        self.durationMs = durationMs
        self.openExamGaps = openExamGaps
    }

    public var minutes: Int { clusters.reduce(0) { $0 + $1.minutes } }
}

// MARK: - Plan

public struct StudyPlanDocumentRef: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { "\(documentID)|\(pageStart ?? 0)" }
    public var documentID: String
    /// Kept, so that the plan stays readable when the document is gone.
    public var title: String
    public var pageStart: Int?
    public var pageEnd: Int?
    public var role: StudyDocumentRole
    /// Added by the completeness check, because the language model had left it out.
    public var addedByCheck: Bool

    public init(documentID: String, title: String, pageStart: Int? = nil, pageEnd: Int? = nil, role: StudyDocumentRole = .core, addedByCheck: Bool = false) {
        self.documentID = documentID
        self.title = title
        self.pageStart = pageStart
        self.pageEnd = pageEnd
        self.role = role
        self.addedByCheck = addedByCheck
    }

    public var pages: ClosedRange<Int>? {
        guard let pageStart, let pageEnd, pageEnd >= pageStart else { return nil }
        return pageStart...pageEnd
    }

    /// Done when the document is checked off, or when the chapter has been read.
    public func isDone(_ progress: DocumentProgress?) -> Bool {
        guard let progress else { return false }
        if progress.isLearned { return true }
        guard let pages else { return false }
        return fraction(progress) >= DocumentProgress.readThreshold && pages.count > 0
    }

    public func fraction(_ progress: DocumentProgress?) -> Double {
        guard let progress else { return 0 }
        guard let pages, !progress.isLearned else { return progress.fraction }
        return Double(progress.pagesRead.filter(pages.contains).count) / Double(pages.count)
    }
}

public struct StudyPlanStep: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// Learning goal.
    public var summary: String
    public var keyTopics: [String]
    public var documents: [StudyPlanDocumentRef]
    public var estimatedMinutes: Int
    public var targetDate: Double?
    public var manualDone: Bool

    public init(id: String = UUID().uuidString, title: String, summary: String = "", keyTopics: [String] = [], documents: [StudyPlanDocumentRef] = [],
                estimatedMinutes: Int = 30, targetDate: Double? = nil, manualDone: Bool = false) {
        self.id = id
        self.title = title
        self.summary = summary
        self.keyTopics = keyTopics
        self.documents = documents
        self.estimatedMinutes = estimatedMinutes
        self.targetDate = targetDate
        self.manualDone = manualDone
    }

    /// Live state from the reading progress. Documents that no longer exist do not hold a step back.
    public func progress(_ progress: [String: DocumentProgress], existing: Set<String>? = nil) -> StudyPlanProgress {
        let counted = documents.filter { existing?.contains($0.documentID) ?? true }
        if manualDone { return StudyPlanProgress(done: counted.count, total: counted.count, fraction: 1) }
        guard !counted.isEmpty else { return StudyPlanProgress(done: 0, total: 0, fraction: 0) }
        let done = counted.filter { $0.isDone(progress[$0.documentID]) }.count
        return StudyPlanProgress(done: done, total: counted.count, fraction: Double(done) / Double(counted.count))
    }

    /// Every document once, in the order of studying.
    public var documentIDs: [String] {
        var seen = Set<String>()
        return documents.map(\.documentID).filter { seen.insert($0).inserted }
    }

    /// Chapters by document, for the study queue.
    public var pageRanges: [String: [ClosedRange<Int>]] {
        Dictionary(documents.compactMap { ref in ref.pages.map { (ref.documentID, [$0]) } }, uniquingKeysWith: +)
    }
}

public struct StudyPlanProgress: Equatable, Sendable {
    public var done: Int
    public var total: Int
    public var fraction: Double

    public init(done: Int, total: Int, fraction: Double) {
        self.done = done
        self.total = total
        self.fraction = fraction
    }

    public var isComplete: Bool { fraction >= 0.999 }
    public var percent: Int { Int((fraction * 100).rounded(.down)) }
}

public struct StudyPlan: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var collectionID: String
    public var scopeSummary: String
    public var examGoalID: String?
    public var examDate: Double?
    public var minutesPerDay: Int
    public var createdAt: Double
    public var updatedAt: Double
    /// Name of the model, empty = made without one.
    public var modelUsed: String
    public var steps: [StudyPlanStep]

    public init(id: String = UUID().uuidString, title: String, collectionID: String = "", scopeSummary: String = "", examGoalID: String? = nil, examDate: Double? = nil,
                minutesPerDay: Int = 60, createdAt: Double = Date().timeIntervalSince1970, updatedAt: Double = Date().timeIntervalSince1970,
                modelUsed: String = "", steps: [StudyPlanStep] = []) {
        self.id = id
        self.title = title
        self.collectionID = collectionID
        self.scopeSummary = scopeSummary
        self.examGoalID = examGoalID
        self.examDate = examDate
        self.minutesPerDay = minutesPerDay
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.modelUsed = modelUsed
        self.steps = steps
    }

    public var documentIDs: Set<String> { Set(steps.flatMap(\.documents).map(\.documentID)) }
    public var minutes: Int { steps.reduce(0) { $0 + $1.estimatedMinutes } }

    /// Weighted by time, so that a long step counts more than a short one.
    public func progress(_ progress: [String: DocumentProgress], existing: Set<String>? = nil) -> StudyPlanProgress {
        let states = steps.map { ($0.progress(progress, existing: existing), Double(max(1, $0.estimatedMinutes))) }
        let weight = states.reduce(0) { $0 + $1.1 }
        return StudyPlanProgress(done: states.filter { $0.0.isComplete }.count, total: steps.count,
                                 fraction: weight > 0 ? states.reduce(0) { $0 + $1.0.fraction * $1.1 } / weight : 0)
    }

    public func nextStep(_ progress: [String: DocumentProgress], existing: Set<String>? = nil) -> StudyPlanStep? {
        steps.first { !$0.progress(progress, existing: existing).isComplete }
    }
}
