import Foundation

// What the user has read and learned, per document and chapter.

/// Two steps on purpose: "read" is recognised while reading, "learned" is only ever set by the user.
public enum DocumentProgressStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case unread
    case inProgress = "in_progress"
    case read
    case learned
    case reviewAgain = "review_again"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .unread: return "Ungelesen"
        case .inProgress: return "In Arbeit"
        case .read: return "Gelesen"
        case .learned: return "Gelernt"
        case .reviewAgain: return "Wiederholen"
        }
    }

    public var symbol: String {
        switch self {
        case .unread: return "circle"
        case .inProgress: return "circle.lefthalf.filled"
        case .read: return "eye.circle"
        case .learned: return "checkmark.circle.fill"
        case .reviewAgain: return "arrow.counterclockwise.circle.fill"
        }
    }

    /// Set by the user; automatic tracking never changes it.
    public var isManual: Bool { self == .learned || self == .reviewAgain }
}

/// Page colours of the reader.
public enum ReaderPaperMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case normal
    case sepia
    case softDark = "dark_soft"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .normal: return "Original"
        case .sepia: return "Warmes Sepia"
        case .softDark: return "Sanftes Dunkel"
        }
    }

    public var symbol: String {
        switch self {
        case .normal: return "doc"
        case .sepia: return "sun.haze"
        case .softDark: return "moon"
        }
    }
}

/// Reading state of one document. In recordings one "page" is one minute.
public struct DocumentProgress: Codable, Equatable, Identifiable, Sendable {
    public var id: String { documentID }
    public var documentID: String
    public var status: DocumentProgressStatus
    public var lastPage: Int
    public var lastTimestamp: Double
    /// Sorted, 1-based.
    public var pagesRead: [Int]
    public var totalPages: Int
    public var readSeconds: Double
    /// 0 = fit automatically.
    public var zoomScale: Double
    public var twoPages: Bool
    public var paperMode: ReaderPaperMode
    public var updatedAt: Double
    public var learnedAt: Double?

    /// Part of the pages that makes a document "read".
    public static let readThreshold = 0.9

    public init(
        documentID: String, status: DocumentProgressStatus = .unread, lastPage: Int = 1, lastTimestamp: Double = 0, pagesRead: [Int] = [],
        totalPages: Int = 0, readSeconds: Double = 0, zoomScale: Double = 0, twoPages: Bool = false, paperMode: ReaderPaperMode = .normal,
        updatedAt: Double = Date().timeIntervalSince1970, learnedAt: Double? = nil
    ) {
        self.documentID = documentID
        self.status = status
        self.lastPage = max(1, lastPage)
        self.lastTimestamp = max(0, lastTimestamp)
        self.pagesRead = Array(Set(pagesRead.filter { $0 > 0 })).sorted()
        self.totalPages = max(0, totalPages)
        self.readSeconds = max(0, readSeconds)
        self.zoomScale = max(0, zoomScale)
        self.twoPages = twoPages
        self.paperMode = paperMode
        self.updatedAt = updatedAt
        self.learnedAt = learnedAt
    }

    /// 0…1; a learned document counts as complete.
    public var fraction: Double {
        if status == .learned { return 1 }
        guard totalPages > 0 else { return 0 }
        return min(1, Double(pagesRead.filter { $0 <= totalPages }.count) / Double(totalPages))
    }

    public var isLearned: Bool { status == .learned }

    /// A page was open long enough. Returns true when it was new.
    @discardableResult
    public mutating func markRead(page: Int, seconds: Double, now: Date = Date()) -> Bool {
        guard page > 0 else { return false }
        readSeconds += max(0, seconds)
        lastPage = page
        updatedAt = now.timeIntervalSince1970
        var isNew = false
        if let i = pagesRead.firstIndex(where: { $0 >= page }) {
            if pagesRead[i] != page { pagesRead.insert(page, at: i); isNew = true }
        } else {
            pagesRead.append(page)
            isNew = true
        }
        guard !status.isManual else { return isNew }
        status = fraction >= Self.readThreshold ? .read : (status == .read ? .read : .inProgress)
        return isNew
    }

    public mutating func setStatus(_ new: DocumentProgressStatus, now: Date = Date()) {
        status = new
        updatedAt = now.timeIntervalSince1970
        learnedAt = new == .learned ? now.timeIntervalSince1970 : (new == .unread ? nil : learnedAt)
        if new == .unread {
            pagesRead = []
            lastPage = 1
            lastTimestamp = 0
            readSeconds = 0
        }
    }

    /// After re-indexing the document may have more or fewer pages; what was read and learned stays.
    public mutating func adopt(totalPages new: Int) {
        guard new > 0, new != totalPages else { return }
        totalPages = new
        lastPage = min(lastPage, new)
    }
}

public enum SectionProgressStatus: String, Codable, Sendable {
    case unread, read, learned
}

/// Progress of a group of documents (collection, folder, step of a study plan).
public struct GroupProgress: Equatable, Sendable {
    public var total: Int
    public var learned: Int
    /// Mean progress over all documents, learned ones counting as complete.
    public var fraction: Double

    public init(total: Int = 0, learned: Int = 0, fraction: Double = 0) {
        self.total = total
        self.learned = learned
        self.fraction = fraction
    }

    public init(documentIDs: [String], progress: [String: DocumentProgress]) {
        let entries = documentIDs.map { progress[$0] }
        self.init(
            total: documentIDs.count,
            learned: entries.filter { $0?.isLearned == true }.count,
            fraction: documentIDs.isEmpty ? 0 : entries.reduce(0) { $0 + ($1?.fraction ?? 0) } / Double(documentIDs.count)
        )
    }

    public var learnedPercent: Int { total == 0 ? 0 : Int((Double(learned) / Double(total) * 100).rounded()) }
}

// MARK: - Study queue

public enum StudyQueueOrdering: String, Codable, CaseIterable, Identifiable, Sendable {
    case planOrder, folderOrder, unreadFirst, reviewFirst

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .planOrder: return "Vorgegebene Reihenfolge"
        case .folderOrder: return "Nach Ordner & Titel"
        case .unreadFirst: return "Ungelesene zuerst"
        case .reviewFirst: return "Wiederholungen zuerst"
        }
    }
}

/// Documents that are worked through one after the other in the reader.
public struct StudyQueueState: Codable, Equatable, Sendable {
    public var title: String
    public private(set) var documentIDs: [String]
    public private(set) var currentIndex: Int
    public private(set) var ordering: StudyQueueOrdering
    /// Step of a study plan the queue belongs to.
    public var planStepID: String?
    private let original: [String]
    /// Chapters: of these documents only the pages [from, to] belong to the round.
    private var chapters: [String: [[Int]]]?

    public init(title: String, documentIDs: [String], startAt documentID: String? = nil, ordering: StudyQueueOrdering = .planOrder, planStepID: String? = nil,
                chapters: [String: [ClosedRange<Int>]] = [:]) {
        self.chapters = chapters.isEmpty ? nil : chapters.mapValues { $0.map { [$0.lowerBound, $0.upperBound] } }
        var seen = Set<String>()
        let unique = documentIDs.filter { seen.insert($0).inserted }
        self.title = title
        self.documentIDs = unique
        self.original = unique
        self.currentIndex = documentID.flatMap { unique.firstIndex(of: $0) } ?? 0
        self.ordering = ordering
        self.planStepID = planStepID
    }

    /// In the order of the pages; empty = the whole document.
    public func chapters(of documentID: String) -> [ClosedRange<Int>] {
        (chapters?[documentID] ?? []).filter { $0.count == 2 && $0[0] <= $0[1] }.map { $0[0]...$0[1] }.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Checked off, or, for chapters, all of them read.
    public func isDone(_ documentID: String, _ progress: DocumentProgress?) -> Bool {
        let parts = chapters(of: documentID)
        guard !parts.isEmpty else { return progress?.isLearned == true }
        return parts.allSatisfy { StudyPlanDocumentRef(documentID: documentID, title: "", pageStart: $0.lowerBound, pageEnd: $0.upperBound).isDone(progress) }
    }

    public func doneCount(_ progress: [String: DocumentProgress]) -> Int { documentIDs.filter { isDone($0, progress[$0]) }.count }

    public var currentDocumentID: String? { documentIDs.indices.contains(currentIndex) ? documentIDs[currentIndex] : nil }
    public var hasPrevious: Bool { currentIndex > 0 }
    public var hasNext: Bool { currentIndex + 1 < documentIDs.count }

    @discardableResult
    public mutating func select(_ documentID: String) -> Bool {
        guard let i = documentIDs.firstIndex(of: documentID) else { return false }
        currentIndex = i
        return true
    }

    @discardableResult
    public mutating func previous() -> String? {
        guard hasPrevious else { return nil }
        currentIndex -= 1
        return currentDocumentID
    }

    @discardableResult
    public mutating func skip() -> String? {
        guard hasNext else { return nil }
        currentIndex += 1
        return currentDocumentID
    }

    /// Next document that is not learned yet, starting after the current one and wrapping around once; nil = all done.
    @discardableResult
    public mutating func advanceToUnlearned(progress: [String: DocumentProgress]) -> String? {
        let count = documentIDs.count
        for step in 1..<max(1, count) {
            let i = (currentIndex + step) % count
            if !isDone(documentIDs[i], progress[documentIDs[i]]) {
                currentIndex = i
                return documentIDs[i]
            }
        }
        return nil
    }

    /// Documents that no longer exist; the queue goes on at the next one.
    public mutating func remove(_ ids: Set<String>) {
        let next = documentIDs[min(currentIndex, documentIDs.count)...].first { !ids.contains($0) } ?? documentIDs.last { !ids.contains($0) }
        documentIDs.removeAll(where: ids.contains)
        currentIndex = next.flatMap { documentIDs.firstIndex(of: $0) } ?? 0
    }

    /// Moves a document within the queue; the current document stays the current one.
    public mutating func move(from source: Int, to destination: Int) {
        guard documentIDs.indices.contains(source), (0...documentIDs.count).contains(destination) else { return }
        let current = currentDocumentID
        let id = documentIDs.remove(at: source)
        documentIDs.insert(id, at: destination > source ? destination - 1 : destination)
        ordering = .planOrder
        if let current { select(current) }
    }

    public mutating func order(by new: StudyQueueOrdering, documents: [String: LibraryDocument], progress: [String: DocumentProgress]) {
        let current = currentDocumentID
        ordering = new
        func status(_ id: String) -> DocumentProgressStatus { progress[id]?.status ?? .unread }
        /// Keeps the given order inside each group.
        func grouped(_ rank: (DocumentProgressStatus) -> Int) -> [String] {
            original.enumerated().sorted { (rank(status($0.element)), $0.offset) < (rank(status($1.element)), $1.offset) }.map(\.element)
        }
        switch new {
        case .planOrder:
            documentIDs = original
        case .folderOrder:
            documentIDs = original.sorted {
                let a = documents[$0]?.filePath ?? $0, b = documents[$1]?.filePath ?? $1
                return a.localizedStandardCompare(b) == .orderedAscending
            }
        case .unreadFirst:
            documentIDs = grouped { [.unread: 0, .inProgress: 1, .reviewAgain: 2, .read: 3, .learned: 4][$0]! }
        case .reviewFirst:
            documentIDs = grouped { [.reviewAgain: 0, .inProgress: 1, .unread: 2, .read: 3, .learned: 4][$0]! }
        }
        if let current { select(current) }
    }
}

// MARK: - Reader conversations

/// What a question in the reader is answered from.
public enum ReaderContextMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case passage, document, library

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .passage: return "Aktuelle Stelle"
        case .document: return "Dieses Dokument"
        case .library: return "Bibliothek"
        }
    }

    public var symbol: String {
        switch self {
        case .passage: return "text.viewfinder"
        case .document: return "doc.text"
        case .library: return "books.vertical"
        }
    }
}

public struct ReaderChatMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public var id: String
    public var role: Role
    public var text: String
    public var mode: ReaderContextMode
    /// Page that was open when the question was asked.
    public var page: Int
    /// Sources known at this point of the conversation; numbers never change afterwards.
    public var anchors: [SourceAnchor]
    public var modelUsed: String
    public var createdAt: Double
    /// Questions that lead on from an answer; missing in conversations of earlier versions.
    public var suggestions: [String]?

    public init(id: String = UUID().uuidString, role: Role, text: String, mode: ReaderContextMode = .passage, page: Int = 1,
                anchors: [SourceAnchor] = [], modelUsed: String = "", createdAt: Double = Date().timeIntervalSince1970, suggestions: [String]? = nil) {
        self.suggestions = suggestions
        self.id = id
        self.role = role
        self.text = text
        self.mode = mode
        self.page = page
        self.anchors = anchors
        self.modelUsed = modelUsed
        self.createdAt = createdAt
    }
}

public struct ReaderChat: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var documentID: String
    public var mode: ReaderContextMode
    public var messages: [ReaderChatMessage]
    public var updatedAt: Double

    public init(id: String = UUID().uuidString, documentID: String, mode: ReaderContextMode = .passage,
                messages: [ReaderChatMessage] = [], updatedAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.documentID = documentID
        self.mode = mode
        self.messages = messages
        self.updatedAt = updatedAt
    }

    public var anchors: [SourceAnchor] { messages.last(where: { !$0.anchors.isEmpty })?.anchors ?? [] }
}
