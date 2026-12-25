import AppKit
import Foundation
import HippoCore
import SwiftUI
import UniformTypeIdentifiers

/// An artifact that is open in one of the study views, with its decoded content. Changes to the content are stored, so
/// a quiz or case continues after switching tabs or restarting the app.
public struct OpenArtifact<Payload: Codable & Equatable & Sendable>: Identifiable, Equatable, Sendable {
    public var artifact: StudyArtifact
    public var payload: Payload
    public var id: String { artifact.id }

    public init(artifact: StudyArtifact, payload: Payload) {
        self.artifact = artifact
        self.payload = payload
    }

    init?(_ artifact: StudyArtifact) {
        guard let payload = artifact.payload(Payload.self) else { return nil }
        self.init(artifact: artifact, payload: payload)
    }
}

public enum ExamWorkspaceMode: String, CaseIterable, Identifiable, Sendable {
    case mcQuiz, clinicalCase, feynman, pastExams, mistakes

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mcQuiz: return "IMPP-MC-Quiz"
        case .clinicalCase: return "Klinischer Fall"
        case .feynman: return "Feynman-Prüfer"
        case .pastExams: return "Altfragen"
        case .mistakes: return "Fehlerprotokoll"
        }
    }
}

public enum KnowledgeWorkspaceMode: String, CaseIterable, Identifiable, Sendable {
    case sheets, lexicon, mindmap, podcast

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sheets: return "Lernblätter & Diff"
        case .lexicon: return "Lexikon"
        case .mindmap: return "Mindmap"
        case .podcast: return "Podcast"
        }
    }
}

@MainActor
extension AppViewModel {

    // MARK: Store new artifacts

    /// Saves a new artifact for the current scope. A scope of exactly one document links the artifact to it.
    @discardableResult
    func storeArtifact(
        kind: StudyArtifactKind,
        title: String,
        markdown: String,
        payload: some Encodable,
        anchors: [SourceAnchor],
        scope: StudyScope? = nil
    ) -> StudyArtifact {
        let scope = scope ?? currentStudyScope
        let artifact = StudyArtifact(
            kind: kind,
            title: title,
            scopeSummary: scope.summary,
            collectionID: scope.collectionID,
            markdown: markdown,
            payloadJSON: StudyArtifact.encodePayload(payload),
            documentID: scope.documentIDs?.count == 1 ? scope.documentIDs![0] : ""
        ).withAnchors(readableExcerpts(anchors))
        saveStudyArtifact(artifact)
        return artifact
    }

    /// "Lernblatt: Präeklampsie", or the scope when no topic was typed.
    func artifactTitle(_ kind: StudyArtifactKind, topic: String, scope: StudyScope) -> String {
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(kind.displayName.flowLocalized): \(trimmed.isEmpty ? scope.summary.flowLocalized : trimmed)"
    }

    // MARK: Continue working

    public func updateQuiz(_ change: (inout MCQuizPayload) -> Void) {
        guard var open = openQuiz else { return }
        change(&open.payload)
        openQuiz = open
        persistPayload(open.payload, artifactID: open.id)
    }

    /// One second of a running simulation. The clock is stored every ten seconds and when the exam is left.
    func tickQuiz() {
        guard var open = openQuiz else { return }
        open.payload.remainingSeconds -= 1
        open.payload.elapsedSeconds += 1
        openQuiz = open
        pendingArtifactPayloads[open.id] = StudyArtifact.encodePayload(open.payload)
        if open.payload.elapsedSeconds % 10 == 0 { flushArtifactPayloads() }
    }

    public func updateCase(_ change: (inout ClinicalCasePayload) -> Void) {
        guard var open = openCase else { return }
        change(&open.payload)
        openCase = open
        persistPayload(open.payload, artifactID: open.id)
    }

    public func updateFAQ(_ change: (inout ExamFAQPayload) -> Void) {
        guard let open = openSheet, open.kind == .examFAQ, var payload = open.payload(ExamFAQPayload.self) else { return }
        change(&payload)
        openSheet?.payloadJSON = StudyArtifact.encodePayload(payload)
        persistPayload(payload, artifactID: open.id)
    }

    /// Typing in a note field changes the content with every key; it is written once the user pauses.
    private func persistPayload(_ payload: some Encodable, artifactID: String) {
        let json = StudyArtifact.encodePayload(payload)
        pendingArtifactPayloads[artifactID] = json
        artifactSaveTask?.cancel()
        artifactSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushArtifactPayloads()
        }
    }

    /// Writes what is still waiting (also called when the app quits).
    public func flushArtifactPayloads() {
        artifactSaveTask?.cancel()
        let pending = pendingArtifactPayloads
        pendingArtifactPayloads = [:]
        let now = Date()
        for (id, json) in pending {
            try? service.db.updateArtifactPayload(id: id, payloadJSON: json, now: now)
            if let i = studyArtifacts.firstIndex(where: { $0.id == id }) {
                studyArtifacts[i].payloadJSON = json
                studyArtifacts[i].updatedAt = now.timeIntervalSince1970
            }
        }
    }

    // MARK: Open

    /// Opens an artifact where it can be continued: quiz in the exam view, episode in the player, sheet with its sources.
    public func openArtifact(_ artifact: StudyArtifact) {
        flushArtifactPayloads()
        // The list may hold an older copy than the database.
        let current = (try? service.db.studyArtifact(id: artifact.id)) ?? artifact
        settingsPage = nil
        activeTab = .create
        switch current.kind {
        case .mcQuiz:
            guard let open = OpenArtifact<MCQuizPayload>(current) else { return showAsSheet(current) }
            openQuiz = open
            show(exam: .mcQuiz)
        case .clinicalCase:
            guard let open = OpenArtifact<ClinicalCasePayload>(current) else { return showAsSheet(current) }
            openCase = open
            show(exam: .clinicalCase)
        case .feynmanEval:
            guard let open = OpenArtifact<FeynmanPayload>(current) else { return showAsSheet(current) }
            openFeynman = open
            show(exam: .feynman)
        case .pastExamDiff:
            guard let report = current.payload(ExamCoverageReport.self) else { return showAsSheet(current) }
            examCoverageReport = report
            openExamDiff = current
            show(exam: .pastExams)
        case .mindMap:
            guard let open = OpenArtifact<MindMapGraph>(current) else { return showAsSheet(current) }
            openMindMap = open
            show(knowledge: .mindmap)
        case .podcastScript:
            guard current.payload(PodcastScript.self) != nil else { return showAsSheet(current) }
            openPodcast = current
            show(knowledge: .podcast)
        case .studySheet, .highYield, .comparisonTable, .dosageCheatSheet, .sourceDiff, .examFAQ, .timeline, .infographic, .slideDeck, .readerNote:
            showAsSheet(current)
        case .studyPlan:
            loadStudyPlans()
            openPlanID = current.id
            activeCreateSubtab = .plan
        }
    }

    private func showAsSheet(_ artifact: StudyArtifact) {
        openSheet = artifact
        show(knowledge: .sheets)
    }

    private func show(exam mode: ExamWorkspaceMode) {
        examMode = mode
        activeCreateSubtab = .exam
    }

    private func show(knowledge mode: KnowledgeWorkspaceMode) {
        knowledgeMode = mode
        activeCreateSubtab = .knowledge
    }

    // MARK: Pins, archive, trash

    public func setArtifactPinned(_ artifact: StudyArtifact, _ pinned: Bool) {
        try? service.db.setArtifactPinned(id: artifact.id, pinned: pinned)
        reloadArtifacts()
    }

    public func setArtifactState(_ artifact: StudyArtifact, _ state: ArtifactLifecycleState) {
        flushArtifactPayloads()
        try? service.db.setArtifactLifecycle(id: artifact.id, state: state)
        reloadArtifacts()
    }

    public func setSessionState(_ session: SavedSearchSession, _ state: ArtifactLifecycleState) {
        try? service.db.setSessionLifecycle(id: session.id, state: state)
        loadSavedSessions()
    }

    /// Removes an artifact for good and closes views that show it.
    public func deleteArtifactPermanently(_ artifact: StudyArtifact) {
        pendingArtifactPayloads[artifact.id] = nil
        try? service.db.deleteStudyArtifact(id: artifact.id)
        if openQuiz?.id == artifact.id { openQuiz = nil }
        if openCase?.id == artifact.id { openCase = nil }
        if openFeynman?.id == artifact.id { openFeynman = nil }
        if openMindMap?.id == artifact.id { openMindMap = nil }
        if openSheet?.id == artifact.id { openSheet = nil }
        if openPodcast?.id == artifact.id { openPodcast = nil }
        if openExamDiff?.id == artifact.id { openExamDiff = nil; examCoverageReport = nil }
        if artifact.kind == .studyPlan {
            if openPlanID == artifact.id { openPlanID = nil }
            loadStudyPlans()
        }
        reloadArtifacts()
    }

    public func reloadArtifacts() {
        studyArtifacts = (try? service.db.listStudyArtifacts(limit: 5000)) ?? []
    }

    /// Automatic clean-up as set under General → Storage & history. Pins, active study plans, cards and annotations stay.
    @discardableResult
    public func sweepArtifacts() -> ArtifactSweepResult {
        flushArtifactPayloads()
        let result = (try? service.db.sweepArtifactLifecycle(
            archiveAfterDays: settings.artifactAutoArchiveDays, deleteAfterDays: settings.artifactAutoDeleteDays
        )) ?? ArtifactSweepResult()
        if !result.isEmpty {
            reloadArtifacts()
            loadSavedSessions()
        }
        return result
    }

    // MARK: Sources

    /// Stores the user's check mark for one source and updates every view that shows the artifact.
    public func setSourceVerified(artifactID: String, index: Int, _ verified: Bool) {
        guard let anchors = try? service.db.setArtifactSourceVerified(id: artifactID, anchorIndex: index, verified: verified),
              !anchors.isEmpty else { return }
        func update(_ artifact: inout StudyArtifact) { if artifact.id == artifactID { artifact.anchors = anchors } }
        if let i = studyArtifacts.firstIndex(where: { $0.id == artifactID }) { update(&studyArtifacts[i]) }
        if openQuiz != nil { update(&openQuiz!.artifact) }
        if openCase != nil { update(&openCase!.artifact) }
        if openFeynman != nil { update(&openFeynman!.artifact) }
        if openMindMap != nil { update(&openMindMap!.artifact) }
        if openSheet != nil { update(&openSheet!) }
        if openPodcast != nil { update(&openPodcast!) }
        if openExamDiff != nil { update(&openExamDiff!) }
    }

    /// Check mark for a source of the current conversation; stored with the saved chat.
    public func setConversationSourceVerified(index: Int, _ verified: Bool) {
        guard let i = conversationAnchors.firstIndex(where: { $0.index == index }) else { return }
        conversationAnchors[i].verifiedByUser = verified
        guard let id = activeSessionID, var session = savedSessions.first(where: { $0.id == id }), !session.turns.isEmpty else { return }
        session.turns[session.turns.count - 1].anchors = conversationAnchors
        try? service.db.saveSession(session)
        loadSavedSessions()
    }

    /// Keeps the numbered sources in step with the conversation; check marks stay with their passage.
    func rebuildConversationAnchors() {
        let verified = Set(conversationAnchors.filter(\.verifiedByUser).map(\.id))
        conversationAnchors = readableExcerpts(conversationSources.enumerated().map { offset, hit in
            var anchor = SourceAnchor(hit: hit, index: offset + 1)
            anchor.verifiedByUser = verified.contains(anchor.id)
            return anchor
        })
    }

    /// Excerpts without running headers, footers and page numbers, as the hits show them.
    private func readableExcerpts(_ anchors: [SourceAnchor]) -> [SourceAnchor] {
        ensureTextProfiles(for: anchors.map(\.documentID))
        return anchors.map { anchor in
            guard let id = anchor.chunkID, let raw = service.db.chunkContent(id: id) else { return anchor }
            let text = displayText(raw, documentID: anchor.documentID, page: anchor.pageNumber)
            guard text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 else { return anchor }
            return anchor.withExcerpt(HippoTextSanitizer.cleanText(text))
        }
    }

    var mistakeCountLabel: String {
        studyMistakes.count == 1 ? "1 Fehler".flowLocalized : "\(studyMistakes.count) " + "Fehler".flowLocalized
    }

    public func hasDocument(_ anchor: SourceAnchor) -> Bool { documents.contains { $0.id == anchor.documentID } }

    /// Figure of a source, for the small preview.
    func figure(of anchor: SourceAnchor) -> FigureResultItem? {
        guard let figureID = anchor.figureID, let document = document(id: anchor.documentID) else { return nil }
        return try? service.db.fetchFiguresOnPage(
            documentID: document.id, documentTitle: document.title, documentPath: document.filePath,
            collectionName: collectionName(document.collectionID), moduleName: "", pageNumber: anchor.pageNumber
        ).first { $0.figureID == figureID }
    }

    /// Opens the exact place of a source. When its document is gone, says so instead of doing nothing: the stored
    /// excerpt stays readable where the reference was clicked.
    @discardableResult
    public func openInReader(anchor: SourceAnchor) -> Bool {
        guard let document = document(id: anchor.documentID) else {
            showToast("Quelldokument wurde entfernt – gespeicherter Originalauszug wird angezeigt")
            return false
        }
        // The indexed passage finds its place more reliably than the shortened excerpt.
        let passage = anchor.chunkID.flatMap { service.db.chunkContent(id: $0) }
            ?? anchor.excerpt.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        openReader(
            documentID: document.id, path: document.filePath, title: document.title, page: anchor.pageNumber,
            chunkText: anchor.bbox == nil && !passage.isEmpty ? passage : nil,
            figureBBox: anchor.bbox, timestampSeconds: anchor.timestampSeconds
        )
        return true
    }

    // MARK: Table export

    public func exportTablesAsCSV(title: String, markdown: String) {
        guard let data = TableCSVExporter.csvData(from: markdown, separator: TableCSVExporter.preferredSeparator()) else {
            showToast("Keine Tabelle in diesem Dokument")
            return
        }
        guard let url = ExportPanel.destination("\(safeFileStem(title)).csv", types: [.commaSeparatedText]) else { return }
        do {
            try data.write(to: url, options: .atomic)
            showToast("CSV für Excel & Numbers exportiert")
        } catch {
            studyError = error.localizedDescription
        }
    }
}

/// Documents an artifact is made from. Captured when generation starts, because the selection in the sidebar can change
/// while the model is still working.
public struct StudyScope: Equatable, Sendable {
    public var documentIDs: [String]?
    public var summary: String
    public var collectionID: String

    public init(documentIDs: [String]?, summary: String, collectionID: String) {
        self.documentIDs = documentIDs
        self.summary = summary
        self.collectionID = collectionID
    }

    public var filter: ScopeFilter? { documentIDs.map { ScopeFilter(documentIDs: $0) } }
    /// Something is selected, but it holds no documents. The search reads an empty list as "no restriction", so nothing
    /// may be searched then: the material would silently come from the whole library.
    public var isEmpty: Bool { documentIDs?.isEmpty == true }

    /// Whether a card or mistake belongs to a selection: by its document, or, when that is gone, by its collection.
    nonisolated static func includes(documentID: String, collectionID: String, documents: Set<String>?, collections: Set<String>, known: Set<String>) -> Bool {
        guard let documents else { return true }
        return known.contains(documentID) ? documents.contains(documentID) : collections.contains(collectionID)
    }
}

extension AppViewModel {
    var currentStudyScope: StudyScope {
        StudyScope(documentIDs: scopedStudyDocumentIDs, summary: scopeSummary, collectionID: primaryScopedCollectionID)
    }

    /// Scope of selected documents (a step of a study plan, the document in the reader).
    func studyScope(documentIDs: [String], summary: String) -> StudyScope {
        let first = documents.first { documentIDs.contains($0.id) }
        return StudyScope(documentIDs: documentIDs, summary: summary, collectionID: first?.collectionID ?? "")
    }
}
