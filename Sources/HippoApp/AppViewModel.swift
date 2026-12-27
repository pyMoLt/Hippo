import Foundation
import FlowUI
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HippoCore
import HippoEmbedders
import HippoVision
import HippoIPC
import CoreAILanguageVendored

public enum WorkspaceTab: String, CaseIterable, Identifiable {
    case ask = "Suche"
    case reader = "Lesen"
    case create = "Lernen"
    case library = "Bibliothek"
    case agents = "Agenten"

    public var id: String { rawValue }
    public var icon: String {
        switch self {
        case .ask: return "sparkle.magnifyingglass"
        case .reader: return "book.pages"
        case .create: return "graduationcap"
        case .library: return "books.vertical"
        case .agents: return "terminal"
        }
    }
}

public enum CreateSubtab: String, CaseIterable, Identifiable {
    case studio = "studio"
    case plan = "plan"
    case artifacts = "artifacts"
    case cards = "cards"
    case exam = "exam"
    case knowledge = "knowledge"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .studio: return "Studio"
        case .plan: return "Lernplan"
        case .artifacts: return "Artefakte"
        case .cards: return "Karten"
        case .exam: return "Prüfung"
        case .knowledge: return "Wissen & Audio"
        }
    }

    var shortTitle: String { self == .knowledge ? "Wissen" : title }

    public var symbol: String {
        switch self {
        case .studio: return "sparkles.rectangle.stack"
        case .plan: return "map"
        case .artifacts: return "archivebox"
        case .cards: return "rectangle.stack"
        case .exam: return "checklist"
        case .knowledge: return "book.and.wrench"
        }
    }
}

/// A finished question/answer round of the follow-up conversation in the answer card.
public struct ConversationTurn: Identifiable, Equatable {
    public let id = UUID()
    public var question: String
    public var state: AISynthesisStreamState
    public var fullPrompt: String?
    /// New sources this follow-up added (nil for the first question).
    public var addedSources: Int?
    public var strategyNote: String?

    public init(
        question: String,
        state: AISynthesisStreamState,
        fullPrompt: String? = nil,
        addedSources: Int? = nil,
        strategyNote: String? = nil
    ) {
        self.question = question
        self.state = state
        self.fullPrompt = fullPrompt ?? state.fullPrompt
        self.addedSources = addedSources
        self.strategyNote = strategyNote
    }
}

public enum FollowUpSearchMode: String, CaseIterable, Sendable {
    case auto, always, never
    var label: String {
        switch self {
        case .auto: return "Automatisch suchen"
        case .always: return "Immer neu suchen"
        case .never: return "Nur bisherige Quellen"
        }
    }
    var icon: String {
        switch self {
        case .auto: return "sparkle.magnifyingglass"
        case .always: return "magnifyingglass"
        case .never: return "text.magnifyingglass"
        }
    }
}

/// Thread-safe holder for the last streamed state (decides whether the fallback is needed).
final class StreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: AISynthesisStreamState?
    func set(_ v: AISynthesisStreamState) { lock.withLock { value = v } }
    func get() -> AISynthesisStreamState? { lock.withLock { value } }
}

/// What the reader window should show.
public struct ReaderTarget: Equatable {
    public var documentID: String?
    public var documentPath: String
    public var title: String
    public var pageNumber: Int
    public var chunkText: String?
    public var figureBBox: NormalizedRect?
    /// Position in a recording.
    public var timestampSeconds: Double?
    /// false: no particular place was asked for, so reading goes on where it stopped.
    public var isExplicitPlace = true
    /// Changes on every request so that re-opening the same location re-triggers the jump.
    public var token = UUID()
}

@MainActor
@Observable
public final class AppViewModel {
    public static weak var shared: AppViewModel?

    public let service: HippoService
    private var daemon: HippoSocketDaemon?
    /// Models page state (downloads, favourites, re-indexing); created on first use.
    @ObservationIgnored lazy var models = ModelCenter(vm: self, service: service)

    // MARK: Settings (single source of truth, persisted on every change)

    public var settings: HippoSettings = HippoSettingsManager.shared.settings {
        didSet {
            guard settings != oldValue else { return }
            // Keep the active server profile and the effective llm* fields in sync (both directions).
            var synced = settings
            let fieldsChanged = (synced.llmEndpointURL, synced.llmApiKey, synced.llmSelectedModel, synced.llmProviderPreset)
                != (oldValue.llmEndpointURL, oldValue.llmApiKey, oldValue.llmSelectedModel, oldValue.llmProviderPreset)
            if synced.activeLLMProfileID != oldValue.activeLLMProfileID || synced.llmProfiles != oldValue.llmProfiles && !fieldsChanged {
                synced.applyActiveProfile()
            } else if fieldsChanged {
                synced.storeFieldsIntoActiveProfile()
            }
            if synced != settings { settings = synced }
            HippoSettingsManager.shared.settings = settings
            applySystemSettings(old: oldValue)
        }
    }

    // MARK: Library

    public var modules: [LibraryModule] = []
    public var collections: [LibraryCollection] = []
    public var watchedFolders: [WatchedFolder] = []
    public var documents: [LibraryDocument] = []
    public var agentEvents: [AgentActivityEvent] = []

    // Checkbox multi-selection across all levels (combined with OR)
    public var selectedModuleIDs: Set<String> = []
    public var selectedCollectionIDs: Set<String> = []
    public var selectedFolderIDs: Set<String> = []
    public var selectedDocumentIDs: Set<String> = []
    /// Subfolders of imported folders (absolute paths); selects everything below them.
    public var selectedSubfolderPaths: Set<String> = []
    /// Sidebar expansion state across all levels (Area -> Topic -> Root folder -> Subfolders at any depth).
    public var collapsedAreaIDs: Set<String> = []
    public var collapsedTopicIDs: Set<String> = []
    public var expandedFolderPaths: Set<String> = []
    public var collapsedFolderPaths: Set<String> = []
    /// Whether the floating glass sidebar is expanded (toggleable via button or ⌥⌘S).
    public var sidebarVisible: Bool = true

    public func toggleSidebar() {
        sidebarVisible.toggle()
    }

    public func isAreaExpanded(_ areaID: String) -> Bool {
        !collapsedAreaIDs.contains(areaID)
    }

    public func toggleAreaExpansion(_ areaID: String) {
        if collapsedAreaIDs.contains(areaID) { collapsedAreaIDs.remove(areaID) } else { collapsedAreaIDs.insert(areaID) }
    }

    public func isTopicExpanded(_ topicID: String) -> Bool {
        !collapsedTopicIDs.contains(topicID)
    }

    public func toggleTopicExpansion(_ topicID: String) {
        if collapsedTopicIDs.contains(topicID) { collapsedTopicIDs.remove(topicID) } else { collapsedTopicIDs.insert(topicID) }
    }

    public func isFolderExpanded(_ path: String, defaultExpanded: Bool) -> Bool {
        if expandedFolderPaths.contains(path) { return true }
        if collapsedFolderPaths.contains(path) { return false }
        return defaultExpanded
    }

    public func toggleFolderExpansion(_ path: String, defaultExpanded: Bool) {
        let current = isFolderExpanded(path, defaultExpanded: defaultExpanded)
        if current {
            expandedFolderPaths.remove(path)
            collapsedFolderPaths.insert(path)
        } else {
            collapsedFolderPaths.remove(path)
            expandedFolderPaths.insert(path)
        }
    }

    public func expandAllSidebarFolders() {
        collapsedAreaIDs.removeAll()
        collapsedTopicIDs.removeAll()
        collapsedFolderPaths.removeAll()
        for doc in documents {
            var dir = ((doc.filePath as NSString).deletingLastPathComponent as NSString).standardizingPath
            while dir.count > 1 && dir != "/" {
                expandedFolderPaths.insert(dir)
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        for folder in watchedFolders {
            expandedFolderPaths.insert((folder.path as NSString).standardizingPath)
        }
    }

    public func collapseAllSidebarFolders() {
        expandedFolderPaths.removeAll()
    }

    /// Text of the sidebar filter field.
    public var sidebarFilter = ""
    /// Import waiting for the target dialog (drop on empty space, import button, menu).
    public var pendingImport: PendingImport?
    /// Optional page range applied to every search (1-based, inclusive).
    /// Values below 1 mean "no limit" (an emptied or zeroed field clears the bound).
    public var pageStart: Int? {
        didSet {
            if let p = pageStart, p < 1 { pageStart = nil; return }
            if pageStart != oldValue { scopeChanged() }
        }
    }
    public var pageEnd: Int? {
        didSet {
            if let p = pageEnd, p < 1 { pageEnd = nil; return }
            if pageEnd != oldValue { scopeChanged() }
        }
    }
    public var hasPageRange: Bool { pageStart != nil || pageEnd != nil }
    public var selectedDocumentKinds: Set<DocumentKind> = []
    public var searchImageURL: URL?
    public var lastSubmittedImageURL: URL?
    public var hasDocumentKindFilter: Bool { !selectedDocumentKinds.isEmpty }
    public var supportsImageSearch: Bool {
        HippoModelDownloader.checkEmbeddingGemmaStatus().isReady
            || ModelCatalog.usableImageModels.contains { ModelStore.isInstalled($0) && ModelStore.mmprojURL(of: $0) != nil }
    }

    // MARK: Navigation & search

    public var activeTab: WorkspaceTab = .ask
    public var searchQuery: String = ""
    public var lastSubmittedQuery: String = "" {
        didSet { if lastSubmittedQuery != oldValue { resultsOffset = 0 } }
    }
    /// How far the results are scrolled. The search page is built anew when it comes back.
    @ObservationIgnored var resultsOffset: CGFloat = 0
    /// The reader leads back to the results: the keys go to them, not to the search field.
    @ObservationIgnored var returnsToResults = false
    public var searchResults: [SearchResultItem] = []
    public var isSearching = false
    public var lastSearchLatencyMs: Double?
    public var highlightedResultID: String?
    public var libraryDocumentID: String?
    /// Persistent Q&A sessions / notebooks and reader annotations refresh counter.
    public var savedSessions: [SavedSearchSession] = []
    /// Chats in every state (artifact hub).
    public var allSessions: [SavedSearchSession] = []
    public var activeSessionID: String? = nil
    public var showSessionsDrawer: Bool = false
    public var annotationsVersion: Int = 0
    /// Create (Lernen) workspace state.
    public var activeCreateSubtab: CreateSubtab = .studio
    public var studyCards: [StudyCard] = []
    public var studyStats: StudyDeckStats = StudyDeckStats()
    public var studyExamGoals: [StudyExamGoal] = []
    public var studyArtifacts: [StudyArtifact] = []
    public var studyMistakes: [StudyMistakeEntry] = []
    /// Ends what is being created; nil when nothing is.
    var stopCreating: (() -> Void)?
    public var studyHighlights: [ScopedHighlightItem] = []
    public var studyLexicon: [LexiconEntry] = []
    public var isGeneratingStudyContent: Bool = false
    public var studyGenerationStatus: String = ""
    public var studyLivePreviewMarkdown: String = ""
    public var studyLiveProgressFraction: Double = 0
    /// The model thinks before it writes; that can take minutes.
    public var studyModelIsThinking = false
    /// The output is one answer: the bar follows its length.
    var studyFollowsModel = false
    public var studyActiveSlotsText: String = ""
    public var studyError: String? = nil
    public var isTypstInstalled: Bool = TypstToolchain.isInstalled
    public var isInstallingTypst: Bool = false
    /// Coverage report of past exam questions, made without a language model.
    public var examCoverageReport: ExamCoverageReport? = nil
    /// Artifacts open in the study views. They live here so that they survive switching tabs.
    public var openQuiz: OpenArtifact<MCQuizPayload>?
    public var openCase: OpenArtifact<ClinicalCasePayload>?
    public var openFeynman: OpenArtifact<FeynmanPayload>?
    public var openMindMap: OpenArtifact<MindMapGraph>?
    public var openSheet: StudyArtifact?
    public var openPodcast: StudyArtifact?
    public var openExamDiff: StudyArtifact?
    public var examMode: ExamWorkspaceMode = .mcQuiz
    public var knowledgeMode: KnowledgeWorkspaceMode = .sheets
    @ObservationIgnored var pendingArtifactPayloads: [String: String] = [:]
    @ObservationIgnored var artifactSaveTask: Task<Void, Never>?
    public var isAnalyzingExamQuestions: Bool = false
    /// Recently opened document IDs shown on the Library "Desk" ("Auf dem Schreibtisch"), newest first.
    public var recentDocumentIDs: [String] = UserDefaults.standard.stringArray(forKey: "hippo.recentDocuments") ?? []

    public var recentDocuments: [LibraryDocument] {
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        let opened = recentDocumentIDs.compactMap { byID[$0] }
        if !opened.isEmpty { return Array(opened.prefix(6)) }
        // Before any document has been opened, feature the most recently indexed items on the desk.
        return Array(documents.sorted { ($0.indexedAt ?? 0) > ($1.indexedAt ?? 0) }.prefix(4))
    }

    public func recordRecentDocument(_ id: String?) {
        guard let id, !id.isEmpty else { return }
        var list = recentDocumentIDs.filter { $0 != id }
        list.insert(id, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        recentDocumentIDs = list
        UserDefaults.standard.set(list, forKey: "hippo.recentDocuments")
    }

    // MARK: Display text cleanup (UI only; indexed text and LLM context stay raw)

    /// Per-document header/footer statistics for `ChunkDisplayCleaner`.
    @ObservationIgnored private var textProfiles: [String: DocumentTextProfile] = [:]

    public func ensureTextProfiles(for documentIDs: some Sequence<String>) {
        for id in Set(documentIDs) where textProfiles[id] == nil {
            let texts = (try? service.db.listChunks(documentID: id).map(\.content)) ?? []
            textProfiles[id] = DocumentTextProfile.build(from: texts)
        }
    }

    /// Text as shown in result cards and the reader: cleaned unless the user chose "Original".
    public func displayText(_ raw: String, documentID: String, page: Int? = nil) -> String {
        guard settings.chunkDisplayMode == .cleaned else { return raw }
        return ChunkDisplayCleaner.clean(raw, page: page, profile: textProfiles[documentID] ?? .empty)
    }

    // MARK: AI answer

    public var synthesisState = AISynthesisStreamState()
    /// Question of the answer currently shown/streaming (first search or latest follow-up).
    public var currentQuestion = ""
    /// Finished earlier rounds; empty unless the user asked a follow-up.
    public var previousTurns: [ConversationTurn] = []
    /// Stable, numbered sources of the conversation: index + 1 = citation number.
    public var conversationSources: [SearchResultItem] = [] {
        didSet { if conversationSources != oldValue { rebuildConversationAnchors() } }
    }
    /// The same sources as references with excerpt and check mark.
    public var conversationAnchors: [SourceAnchor] = []
    public var currentAddedSources: Int?
    public var currentStrategyNote: String?
    public var followUpSearchMode: FollowUpSearchMode = .auto
    public var isFollowUpSearching = false
    public var isConversation: Bool { !previousTurns.isEmpty }
    public var llmPingResult: LLMPingResult?
    /// Last ping per server profile (id → result).
    public var profilePings: [String: LLMPingResult] = [:]
    public var pingingProfiles: Set<String> = []
    public var isPingingLLM = false
    public var llmTestMessage: String?
    public var isTestingLLM = false
    private var synthesisTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?

    // MARK: Reader

    /// Reader of the tab "Lesen".
    var mainReader: ReaderSession!
    /// Readers in their own windows, the one used last at the end.
    var detachedReaders: [ReaderSession] = []
    /// Reading progress of all documents, always up to date; stored with a short delay.
    public var documentProgress: [String: DocumentProgress] = [:]
    /// Derived from `documentProgress`, but changes only when a document is checked off: lists that are always visible
    /// must not be drawn again with every turned page.
    public var learnedDocumentIDs: Set<String> = []
    @ObservationIgnored var unsavedProgress: Set<String> = []
    @ObservationIgnored var progressSaveTask: Task<Void, Never>?
    /// Kept across launches, so that a round can be continued the next day.
    public var studyQueue: StudyQueueState? = UserDefaults.standard.data(forKey: "hippo.studyQueue").flatMap { try? JSONDecoder().decode(StudyQueueState.self, from: $0) } {
        didSet {
            guard studyQueue != oldValue else { return }
            UserDefaults.standard.set(studyQueue.flatMap { try? JSONEncoder().encode($0) }, forKey: "hippo.studyQueue")
        }
    }
    /// Study plans, the open one, and the topic map of the selected scope.
    public var studyPlans: [StudyPlan] = []
    public var openPlanID: String?
    public var corpusInventory: CorpusInventory?
    public var isBuildingInventory = false
    @ObservationIgnored var inventoryKey = ""
    @ObservationIgnored var inventoryTask: Task<Void, Never>?
    /// File that is shown once its import has finished.
    @ObservationIgnored var openAfterImport: String?
    public var openWindowAction: OpenWindowAction?
    /// Settings shown in the main window (the sidebar switches to the settings list).
    /// `nil` = the workspace (`activeTab`) is shown.
    public var settingsPage: SettingsPage?
    /// Shows a settings page in the main window.
    public func openSettings(_ page: SettingsPage = .general) {
        settingsPage = page
        showMainWindow()
    }

    /// Brings the existing main window forward; opens one only when none exists (a WindowGroup's `openWindow`
    /// would otherwise add a second main window every time).
    public func showMainWindow() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindowAction?(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Engine, daemon, jobs

    public var activeEngine: EngineKind = HippoSettingsManager.shared.settings.defaultEngine
    public var isSwitchingEngine = false
    public var isRefreshingCaptions = false
    /// The optional trigram index exists / is being built.
    public var hasTrigramIndex = false
    public var isBuildingTrigramIndex = false
    /// RAG-Store 2.0 index status & live build progress.
    public var graphStats = HippoDatabase.GraphStoreStats()
    public var treeStats = HippoDatabase.TreeStoreStats()
    public var enrichmentStats = HippoDatabase.EnrichmentStats()
    public var isBuildingGraph = false
    public var graphBuildStatus = ""
    public var isBuildingTree = false
    public var treeBuildStatus = ""
    public var isEnrichingContext = false
    public var enrichmentStatus = ""
    /// Timing of the last question (debug measurements): when it was submitted and when the AI request started.
    @ObservationIgnored public var lastSubmitAt: Date?
    @ObservationIgnored public var lastAIRequestAt: Date?
    public var isDaemonActive = false
    public var memoryUsageMB: Double = 0
    public var isOnBattery: Bool = PowerManager.shared.isOnBattery()
    public var isLowPowerMode: Bool = PowerManager.shared.isLowPowerMode()
    public var hasInternalBattery: Bool = PowerManager.hasInternalBattery()
    /// Sequential indexing queue shown at the bottom of the sidebar.
    let importer: ImportQueue
    public var isIndexing: Bool { importer.isRunning }

    public var totalChunkCount: Int {
        documents.reduce(0) { $0 + $1.chunkCount }
    }

    public var activeSearchModelName: String {
        settings.embeddingModelID.flatMap { ModelCatalog.model(id: $0)?.name } ?? "EmbeddingGemma 2"
    }

    public var activeRerankerName: String? {
        guard settings.enableReranker, let id = settings.rerankerModelID else { return nil }
        return ModelCatalog.model(id: id)?.name
    }

    public var activeAnswerProviderID: String {
        let id = settings.provider(for: .answers)
        return AnswerProviderID.isBuiltIn(id) ? id : settings.activeLLMProfileID
    }

    public var activeAnswerProviderLabel: String {
        let id = settings.provider(for: .answers)
        if AnswerProviderID.isBuiltIn(id) { return settings.providerName(id) }
        return settings.activeLLMProfile?.displayTitle ?? "Server"
    }

    public func unloadSearchMemory() {
        Task {
            await service.shutdown()
            await syncEngineAndMemory()
            showToast("Suchspeicher freigegeben")
        }
    }
    public var progressMessage = ""
    public var isBenchmarking = false
    public var benchmarkReport: EngineBenchmarkReport?
    public var errorBanner: String?
    public var toast: LocalizedStringKey?

    // MARK: Onboarding & First-Time Setup

    public var showSetupAssistant: Bool = false
    public var isDownloadingEmbeddingModel: Bool = false
    public var embeddingDownloadProgress: Double = 0.0
    public var embeddingDownloadStatusText: String = ""
    public var embeddingGemmaStatus: EmbeddingGemmaStatus = HippoModelDownloader.checkEmbeddingGemmaStatus()

    public func refreshEmbeddingModelStatus() {
        embeddingGemmaStatus = HippoModelDownloader.checkEmbeddingGemmaStatus()
    }

    public func startEmbeddingModelDownload() {
        guard !isDownloadingEmbeddingModel else { return }
        isDownloadingEmbeddingModel = true
        embeddingDownloadProgress = 0.02
        embeddingDownloadStatusText = "Initialisiere Download ..."
        Task {
            do {
                try await HippoModelDownloader.downloadEmbeddingGemma { [weak self] prog, status in
                    Task { @MainActor in
                        self?.embeddingDownloadProgress = prog
                        self?.embeddingDownloadStatusText = status
                    }
                }
                refreshEmbeddingModelStatus()
                isDownloadingEmbeddingModel = false
                showToast("EmbeddingGemma 2 erfolgreich eingerichtet!")
            } catch {
                isDownloadingEmbeddingModel = false
                embeddingDownloadStatusText = "Fehler: %@".localizedText(error.localizedDescription)
                showToast("Download fehlgeschlagen")
            }
        }
    }

    public func completeOnboarding() {
        settings.hasCompletedOnboarding = true
        showSetupAssistant = false
    }

    private var idleTimer: Timer?
    private var assetPruneTimer: Timer?
    @ObservationIgnored private var folderSyncTimer: Timer?
    @ObservationIgnored private var folderWatcher: FolderWatcher?
    @ObservationIgnored private var folderCheck = FolderCheckMemory(contentsOf: AppViewModel.folderCheckURL)
    private static var folderCheckURL: URL { HippoPaths.appSupport.appendingPathComponent("folder-check.json") }
    public var lastFolderSyncAt: Date?
    @ObservationIgnored private var quickSearchController: QuickSearchController?
    @ObservationIgnored private var menuBarController: MenuBarController?
    @ObservationIgnored private var powerObserver: NSObjectProtocol?
    @ObservationIgnored private var lastHandledURL: (url: String, at: Date)?

    public func startSystemIntegrations() {
        PowerManager.shared.startMonitoring()
        if powerObserver == nil {
            powerObserver = NotificationCenter.default.addObserver(
                forName: .hippoPowerStateChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isOnBattery = PowerManager.shared.isOnBattery()
                    self.isLowPowerMode = PowerManager.shared.isLowPowerMode()
                    self.hasInternalBattery = PowerManager.hasInternalBattery()
                }
            }
        }
        if quickSearchController == nil {
            quickSearchController = QuickSearchController(vm: self)
        } else {
            quickSearchController?.syncHotkey()
        }
        if menuBarController == nil {
            menuBarController = MenuBarController(vm: self)
        } else {
            menuBarController?.syncVisibility()
        }
    }

    public func openQuickSearch(initialQuery: String? = nil, pinForDebug: Bool = false) {
        startSystemIntegrations()
        quickSearchController?.show(initialQuery: initialQuery, pinForDebug: pinForDebug)
    }

    public func closeQuickSearch() {
        quickSearchController?.hide()
    }

    public func openMenuBarPopover(pinForDebug: Bool = false) {
        startSystemIntegrations()
        menuBarController?.openPopover(pinForDebug: pinForDebug)
    }

    public func closeMenuBarPopover() {
        menuBarController?.closePopover()
    }

    public func openSearchFromExternal(
        query: String,
        withAI: Bool,
        kind: DocumentKind? = nil,
        content: SearchContentMode? = nil
    ) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showMainWindow()
            return
        }
        settingsPage = nil
        activeTab = .ask
        searchImageURL = nil
        lastSubmittedImageURL = nil
        if let kind {
            selectedDocumentKinds = [kind]
        }
        if let content {
            settings.searchContentMode = content
        }
        if withAI && !settings.enableAISynthesis {
            settings.enableAISynthesis = true
        }
        searchQuery = trimmed
        showMainWindow()
        performSearch(query: trimmed)
        if withAI && settings.aiSynthesisTrigger == .onDemand {
            // If user set on-demand answers, explicitly honor "Hippo fragen" / "Antwort öffnen".
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                await MainActor.run {
                    guard let self, !self.searchResults.isEmpty, !self.synthesisState.isGenerating else { return }
                    self.triggerAISynthesis()
                }
            }
        }
    }

    public func handleOpenURL(_ url: URL) {
        let now = Date()
        if let prev = lastHandledURL, prev.url == url.absoluteString, now.timeIntervalSince(prev.at) < 0.5 {
            return
        }
        lastHandledURL = (url.absoluteString, now)

        if url.isFileURL {
            showMainWindow()
            beginImport([url])
            return
        }
        guard let link = HippoDeepLink.parse(url) else { return }
        switch link {
        case let .search(query, kind, content):
            openSearchFromExternal(query: query, withAI: false, kind: kind, content: content)
        case let .ask(query):
            openSearchFromExternal(query: query, withAI: true)
        case let .quickSearch(query):
            openQuickSearch(initialQuery: query)
        case let .openDocument(docQuery, page, highlight):
            if let doc = findDocument(matching: docQuery) {
                showMainWindow()
                openReader(documentID: doc.id, path: doc.filePath, title: doc.title, page: page, chunkText: highlight)
            } else {
                showMainWindow()
                showToast("Dokument nicht gefunden")
            }
        case let .importFile(fileURL):
            showMainWindow()
            beginImport([fileURL])
        }
    }

    private func findDocument(matching query: String) -> LibraryDocument? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        if let byID = documents.first(where: { $0.id == q }) { return byID }
        if let exact = documents.first(where: {
            $0.title.caseInsensitiveCompare(q) == .orderedSame
                || HippoTextSanitizer.displayTitle($0.title).caseInsensitiveCompare(q) == .orderedSame
        }) {
            return exact
        }
        return documents.first(where: {
            $0.title.localizedCaseInsensitiveContains(q)
                || HippoTextSanitizer.displayTitle($0.title).localizedCaseInsensitiveContains(q)
                || URL(fileURLWithPath: $0.filePath).lastPathComponent.localizedCaseInsensitiveContains(q)
        })
    }

    public init() {
        CoreAILLMRegistry.register(HippoCoreAILLMBridge.shared)
        // Network answers (AI servers, model lists, pings) are never needed again: keep them in memory only instead of
        // the default on-disk HTTP cache in ~/Library/Caches, and drop what earlier versions stored there.
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let bundleID = Bundle.main.bundleIdentifier {
            let dir = caches.appendingPathComponent(bundleID, isDirectory: true)
            for name in ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData"] {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        URLCache.shared = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 0)
        let initial = HippoSettingsManager.shared.settings
        let svc = try! HippoService(defaultEngine: initial.defaultEngine)
        self.service = svc
        self.importer = ImportQueue(service: svc)
        let sockDaemon = HippoSocketDaemon(service: svc)
        self.daemon = sockDaemon
        Self.shared = self
        if initial.shouldShowOnboarding {
            self.showSetupAssistant = true
        }

        sockDaemon.onActivityLogged = { [weak self] in
            Task { @MainActor in
                self?.refreshAgentEvents()
                await self?.syncEngineAndMemory()
            }
        }

        importer.engine = { [weak self] in self?.activeEngine ?? initial.defaultEngine }
        importer.onDocumentFinished = { [weak self] in
            self?.refreshLibrary()
            self?.menuBarController?.updateIcon()
        }
        importer.onDocumentReady = { [weak self] url, id in self?.openImportedDocument(url, documentID: id) }
        importer.onFileSettled = { [weak self] url, modified, id in
            self?.folderCheck.settle(url.path, modified: modified, documentID: id)
        }
        importer.onQueueFinished = { [weak self] indexed, failed in
            guard let self else { return }
            self.folderCheck.write(to: Self.folderCheckURL)
            self.menuBarController?.updateIcon()
            if failed > 0 {
                self.showToast("Import beendet – \(failed) Fehler")
            } else if indexed > 0 {
                self.showToast(indexed == 1 ? "1 Dokument indiziert" : "\(indexed) Dokumente indiziert")
            }
            Task { await self.updateMemoryStats() }
        }

        _ = try? svc.db.deduplicateDocuments()
        mainReader = ReaderSession(vm: self)
        refreshLibrary()
        loadProgress()
        if initial.agentAccessEnabled { startDaemon() }
        Task { await service.updateUIScope(currentScopeFilter, enforceForAgents: initial.shareSelectionWithAgents) }

        Task {
            if ProcessInfo.processInfo.environment["HIPPO_KEEP_PAGE_PNGS"] != "1" {
                let pagesDir = HippoPaths.pagesAssetsDir
                if let items = try? FileManager.default.contentsOfDirectory(at: pagesDir, includingPropertiesForKeys: nil) {
                    for url in items { try? FileManager.default.removeItem(at: url) }
                }
            }
            // Pre-warm text model + RAM index eagerly only in Maximum mode; Auto/Balanced/Power Saver stay lean (< 200 MB idle) and load on first search.
            if initial.energyMode == .maximum {
                try? await svc.warmUpTextDaemon()
            }
            await syncEngineAndMemory()
            await pingLLMEndpoint()
            await pingAllProfiles()
        }

        DispatchQueue.main.async { [weak self] in
            if let self { DebugAutomation.startIfRequested(vm: self) }
        }
        // Catch up with changes made while the app was closed (incremental, skipped if nothing changed).
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.syncFolders() }
        HippoSettingsManager.shared.encryptPlainSecrets()
        // Once for a library of an earlier version: which PDFs are slides?
        Task(priority: .utility) { [weak self, service = svc] in
            try? await Task.sleep(for: .seconds(8))
            let found = await Task.detached(priority: .utility) { await service.completeDocumentShapes() }.value
            if found > 0 { self?.refreshLibrary() }
        }

        // Bounded crop/page-image cache: shortly after launch, then every 6 hours (files are regenerated on demand).
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) { AssetCache.prune() }
        // Archive and trash follow the same rhythm (both limits are off by default).
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in _ = self?.sweepArtifacts() }
        assetPruneTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            DispatchQueue.global(qos: .utility).async { AssetCache.prune() }
            Task { @MainActor in _ = self?.sweepArtifacts() }
        }

        idleTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if await self.service.checkAndPerformIdleCleanup() { ThumbnailCache.removeAll() }
                await HippoLLMService.shared.checkAndUnloadIdleLocalEndpoint(settings: self.settings)
                await self.syncEngineAndMemory()
            }
        }
        HippoLLMService.onCreateProgress = { [weak self] progress in Task { @MainActor in self?.show(progress) } }
    }

    // MARK: - System settings side effects

    private func applySystemSettings(old: HippoSettings) {
        // Only the view of the hits changes: the answer (and the conversation) stays.
        if settings.searchContentMode != old.searchContentMode || settings.minFigureScore != old.minFigureScore,
           (!lastSubmittedQuery.isEmpty || lastSubmittedImageURL != nil) {
            performSearch(query: lastSubmittedQuery, keepAnswer: true)
        }
        if settings.showDockIcon != old.showDockIcon {
            NSApp.setActivationPolicy(settings.showDockIcon ? .regular : .accessory)
            if settings.showDockIcon { NSApp.activate(ignoringOtherApps: true) }
        }
        if settings.showMenuBarItem != old.showMenuBarItem {
            menuBarController?.syncVisibility()
        }
        if settings.quickSearchEnabled != old.quickSearchEnabled
            || settings.quickSearchShortcut != old.quickSearchShortcut {
            quickSearchController?.syncHotkey()
        }
        if settings.appearance.accent != old.appearance.accent {
            Theme.flowAccent = settings.appearance.accent
        }
        if settings.interfaceLanguage != old.interfaceLanguage {
            Self.applyInterfaceLanguage(settings.interfaceLanguage)
        }

        if settings.agentAccessEnabled != old.agentAccessEnabled {
            settings.agentAccessEnabled ? startDaemon() : stopDaemon()
        }
        if settings.autoWatchFolders != old.autoWatchFolders
            || settings.watchIntervalMinutes != old.watchIntervalMinutes {
            updateFolderWatching()
            if settings.autoWatchFolders && !old.autoWatchFolders { syncFolders() }
        }
        if settings.shareSelectionWithAgents != old.shareSelectionWithAgents {
            pushScopeToService()
        }
        if settings.defaultEngine != old.defaultEngine, settings.defaultEngine != activeEngine {
            switchEngine(to: settings.defaultEngine)
        }
        if settings.llmEndpointURL != old.llmEndpointURL || settings.llmApiKey != old.llmApiKey {
            Task { await pingLLMEndpoint() }
        }
        if settings.rerankerModelID != old.rerankerModelID {
            Task { await service.unloadNeuralReranker() }
        }
        let searchRelevant = settings.enableReranker != old.enableReranker
            || settings.rerankerModelID != old.rerankerModelID
            || settings.maxDisplayedResults != old.maxDisplayedResults
            || settings.defaultContextRadius != old.defaultContextRadius
            || settings.embeddingDimension != old.embeddingDimension
            || settings.hybridDenseWeight != old.hybridDenseWeight
            || settings.customSearchWeights != old.customSearchWeights
            || settings.searchWeights != old.searchWeights
            || settings.minCosineScore != old.minCosineScore
            || settings.enableAutoMerging != old.enableAutoMerging
            || settings.ragStoreEngine != old.ragStoreEngine
            || settings.searchDepthMode != old.searchDepthMode
        if searchRelevant && (!lastSubmittedQuery.isEmpty || lastSubmittedImageURL != nil) {
            performSearch(query: lastSubmittedQuery)
        }
    }

    /// macOS picks the app's localisation at launch from `AppleLanguages`; the change applies after a restart.
    static func applyInterfaceLanguage(_ lang: InterfaceLanguage) {
        switch lang {
        case .system: UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        case .german: UserDefaults.standard.set(["de"], forKey: "AppleLanguages")
        case .english: UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
    }

    /// Environment keys forwarded when relaunching an isolated instance (ignored during normal app use).
    nonisolated private static let relaunchForwardedEnvKeys = [
        "HIPPO_HOME", "HIPPO_SOCKET", "HIPPO_DEBUG_DIR", "HIPPO_SILENT", "HIPPO_FAKE_DESKTOP", "HIPPO_FAKE_BATTERY"
    ]

    /// Builds the `/bin/sh` argument vector that waits for `pid` to exit completely before reopening `targetPath`.
    /// Reparents to launchd and traps HUP/TERM so terminating the current app process never aborts the relaunch.
    nonisolated public static func relaunchShellArguments(
        pid: Int32,
        targetPath: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        let script = """
        (
          trap "" HUP TERM
          pid="$1"
          target="$2"
          shift 2
          i=0
          while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
            sleep 0.1
            i=$((i + 1))
          done
          sleep 0.2
          if [ -d "$target" ]; then
            /usr/bin/open -n "$@" "$target"
          else
            "$target" >/dev/null 2>&1 &
          fi
        ) </dev/null >/dev/null 2>&1 &
        """
        var args = ["-c", script, "--", String(pid), targetPath]
        for key in relaunchForwardedEnvKeys {
            if let value = environment[key], !value.isEmpty {
                args.append("--env")
                args.append("\(key)=\(value)")
            }
        }
        return args
    }

    /// Starts a fresh instance of the app bundle after this process exits cleanly.
    public func relaunch() {
        Self.applyInterfaceLanguage(settings.interfaceLanguage)
        HippoSettingsManager.shared.save()
        UserDefaults.standard.synchronize()

        let targetPath: String = {
            if Bundle.main.bundleURL.pathExtension.lowercased() == "app" {
                return Bundle.main.bundleURL.path
            }
            return Bundle.main.executablePath ?? Bundle.main.bundleURL.path
        }()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = Self.relaunchShellArguments(pid: getpid(), targetPath: targetPath)
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            // Wait (~5 ms) for the outer shell to finish spawning its detached background subshell before terminating.
            proc.waitUntilExit()
        } catch {
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        }
        NSApp.terminate(nil)
    }

    /// Language the running process actually uses for its interface.
    public var activeInterfaceLanguageCode: String { Bundle.main.preferredLocalizations.first ?? "de" }

    // MARK: - Library

    public func refreshLibrary() {
        do {
            modules = try service.db.listModules()
            collections = try service.db.listCollections()
            watchedFolders = try service.db.listWatchedFolders()
            let before = Set(documents.map(\.id))
            documents = try service.db.listDocuments()
            let removed = before.subtracting(documents.map(\.id))
            if !removed.isEmpty { forgetDocuments(removed) }
            loadSavedSessions()
            refreshAgentEvents()
            updateFolderWatching()
        } catch {
            errorBanner = "Datenbank-Fehler: %@".localizedText("\(error)")
        }
    }

    // MARK: - Folder watching (FSEvents, incremental)

    private func updateFolderWatching() {
        folderSyncTimer?.invalidate()
        folderSyncTimer = nil
        guard settings.autoWatchFolders else {
            folderWatcher?.stop()
            return
        }
        if folderWatcher == nil {
            folderWatcher = FolderWatcher { [weak self] roots in
                Task { @MainActor in self?.syncFolders(paths: roots) }
            }
        }
        folderWatcher?.watch(watchedFolders.map(\.path))
        let minutes = settings.watchIntervalMinutes
        if minutes > 0, !watchedFolders.isEmpty {
            let interval = TimeInterval(max(1, minutes) * 60)
            folderSyncTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isIndexing else { return }
                    self.syncFolders()
                }
            }
        }
    }

    public func stopWatchingFolder(id: String) {
        try? service.db.deleteWatchedFolder(id: id, deleteDocuments: false)
        refreshLibrary()
        showToast("Ordnerüberwachung beendet")
    }

    /// Queues new or modified PDFs of watched folders (new path, or file changed after it was indexed).
    /// Unchanged files are not even hashed, so a check of large folders is cheap.
    public func syncFolders(paths: [String]? = nil) {
        guard settings.autoWatchFolders else { return }
        let targets = watchedFolders.filter { paths == nil || paths!.contains($0.path) }
        guard !targets.isEmpty else { return }
        let power = PowerManager.shared.canRunIndexing(settings: settings)
        guard power.canRun else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.syncFolders(paths: targets.map(\.path)) }
            return
        }
        let known = Dictionary(documents.map { (FolderCheckMemory.key($0.filePath), $0) }, uniquingKeysWith: { a, _ in a })
        let documentIDs = Set(documents.map(\.id))
        var items: [(url: URL, topicID: String, folderID: String?)] = []
        for folder in targets where FileManager.default.fileExists(atPath: folder.path) {
            for pdf in ImportPlan.collectPDFs(in: URL(fileURLWithPath: folder.path)) {
                let modified = FolderCheckMemory.modified(pdf)
                if let doc = known[FolderCheckMemory.key(pdf.path)], modified <= (doc.indexedAt ?? 0) { continue }
                if folderCheck.isSettled(pdf.path, modified: modified, documentIDs: documentIDs) { continue }
                items.append((pdf, folder.collectionID, folder.id))
            }
        }
        lastFolderSyncAt = Date()
        if !items.isEmpty { importer.enqueue(items) }
    }

    public func refreshAgentEvents() {
        agentEvents = (try? service.db.listAgentEvents(limit: 100)) ?? []
    }

    public func clearAgentEvents() {
        try? service.db.run("DELETE FROM agent_events")
        refreshAgentEvents()
    }

    public func document(id: String?) -> LibraryDocument? {
        guard let id else { return nil }
        return documents.first(where: { $0.id == id })
    }

    public func collectionName(_ id: String) -> String {
        collections.first(where: { $0.id == id })?.name ?? ""
    }

    // MARK: - Scope (checkbox multi-selection, OR-combined)

    public var hasSelection: Bool {
        !(selectedModuleIDs.isEmpty && selectedCollectionIDs.isEmpty && selectedFolderIDs.isEmpty && selectedDocumentIDs.isEmpty
          && selectedSubfolderPaths.isEmpty)
    }

    public var currentScopeFilter: ScopeFilter {
        let mods = modules.filter { selectedModuleIDs.contains($0.id) }.map(\.name)
        let cols = collections.filter { selectedCollectionIDs.contains($0.id) }.map(\.name)
        let fols = watchedFolders.filter { selectedFolderIDs.contains($0.id) }.map(\.name)
        let docs = documents.filter { selectedDocumentIDs.contains($0.id) }.map(\.title)
        return ScopeFilter(
            moduleIDs: selectedModuleIDs.isEmpty ? nil : Array(selectedModuleIDs),
            moduleNames: mods.isEmpty ? nil : mods,
            collectionIDs: selectedCollectionIDs.isEmpty ? nil : Array(selectedCollectionIDs),
            collectionNames: cols.isEmpty ? nil : cols,
            folderIDs: selectedFolderIDs.isEmpty ? nil : Array(selectedFolderIDs),
            folderNames: fols.isEmpty ? nil : fols,
            documentIDs: selectedDocumentIDs.isEmpty ? nil : Array(selectedDocumentIDs),
            documentTitles: docs.isEmpty ? nil : docs,
            pathPrefixes: selectedSubfolderPaths.isEmpty ? nil : Array(selectedSubfolderPaths),
            pageStart: pageStart,
            pageEnd: pageEnd,
            documentKinds: selectedDocumentKinds.isEmpty ? nil : Array(selectedDocumentKinds),
            matchAnyLevel: true
        )
    }

    /// Document count per kind inside the current sidebar selection (ignoring the kind filter itself).
    public var documentKindCounts: [DocumentKind: Int] {
        var counts: [DocumentKind: Int] = [:]
        for doc in scopedDocuments {
            counts[doc.documentKind, default: 0] += 1
        }
        return counts
    }

    /// Dynamic search field placeholder grounded in the user's actual library.
    public var searchPlaceholder: String {
        let pool = scopedDocuments.isEmpty ? documents : scopedDocuments
        let sample = pool
            .map { HippoTextSanitizer.displayTitle($0.title) }
            .filter { title in
                let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.count >= 6 && t.count <= 34 && !t.lowercased().hasPrefix("vl-") && !t.contains("_")
            }
            .sorted()
            .first
            ?? pool.first.map { HippoTextSanitizer.displayTitle($0.title) }
        if let sample, !sample.isEmpty {
            let short = sample.count > 32 ? String(sample.prefix(31)) + "…" : sample
            if settings.enableAISynthesis {
                return String(format: "Frage stellen, z. B. zu „%@“ …".flowLocalized, short)
            }
            return String(format: "Suchen, z. B. „%@“ …".flowLocalized, short)
        }
        return (settings.enableAISynthesis ? "Frage zu deinen Dokumenten stellen …" : "Begriff oder Thema suchen …").flowLocalized
    }

    public func toggleDocumentKind(_ kind: DocumentKind) {
        if selectedDocumentKinds.contains(kind) { selectedDocumentKinds.remove(kind) } else { selectedDocumentKinds.insert(kind) }
        scopeChanged()
    }

    public func clearDocumentKinds() {
        guard !selectedDocumentKinds.isEmpty else { return }
        selectedDocumentKinds.removeAll()
        scopeChanged()
    }

    /// Union of all documents covered by the checkbox selection.
    public var scopedDocuments: [LibraryDocument] {
        guard hasSelection else { return documents }
        let colsOfMods = Set(collections.filter { selectedModuleIDs.contains($0.moduleID) }.map(\.id))
        return documents.filter { d in
            selectedDocumentIDs.contains(d.id)
                || selectedCollectionIDs.contains(d.collectionID)
                || colsOfMods.contains(d.collectionID)
                || (d.folderID.map { selectedFolderIDs.contains($0) } ?? false)
                || selectedSubfolderPaths.contains { d.filePath.hasPrefix($0 + "/") }
        }
    }

    public var scopeSummary: String {
        let range: String = {
            switch (pageStart, pageEnd) {
            case let (a?, b?): return " · " + String(format: "S. %ld–%ld".flowLocalized, min(a, b), max(a, b))
            case let (a?, nil): return " · " + String(format: "ab S. %ld".flowLocalized, a)
            case let (nil, b?): return " · " + String(format: "bis S. %ld".flowLocalized, b)
            default: return ""
            }
        }()
        guard hasSelection else { return "Ganze Bibliothek".flowLocalized + range }
        var parts: [String] = []
        parts += modules.filter { selectedModuleIDs.contains($0.id) }.map(\.name)
        parts += collections.filter { selectedCollectionIDs.contains($0.id) }.map(\.name)
        parts += watchedFolders.filter { selectedFolderIDs.contains($0.id) }.map(\.name)
        parts += selectedSubfolderPaths.sorted().map { ImportSuggester.displayName(forFolder: ($0 as NSString).lastPathComponent) }
        parts += documents.filter { selectedDocumentIDs.contains($0.id) }.map { HippoTextSanitizer.displayTitle($0.title) }
        return parts.joined(separator: " · ") + range
    }

    private func pushScopeToService() {
        let scope = currentScopeFilter
        let share = settings.shareSelectionWithAgents
        Task { await service.updateUIScope(hasSelection ? scope : ScopeFilter(), enforceForAgents: share) }
    }

    private func scopeChanged() {
        pushScopeToService()
        if !lastSubmittedQuery.isEmpty || lastSubmittedImageURL != nil {
            performSearch(query: lastSubmittedQuery)
        }
    }

    private func toggle(_ set: inout Set<String>, _ id: String) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }

    public func toggleModule(_ id: String) { toggle(&selectedModuleIDs, id); scopeChanged() }
    public func toggleCollection(_ id: String) { toggle(&selectedCollectionIDs, id); scopeChanged() }
    public func toggleFolder(_ id: String) { toggle(&selectedFolderIDs, id); scopeChanged() }
    public func toggleDocument(_ id: String) { toggle(&selectedDocumentIDs, id); scopeChanged() }
    public func toggleSubfolder(_ path: String) { toggle(&selectedSubfolderPaths, path); scopeChanged() }

    public func selectOnly(moduleID: String? = nil, collectionID: String? = nil, folderID: String? = nil,
                           documentID: String? = nil, subfolderPath: String? = nil) {
        selectedModuleIDs = moduleID.map { [$0] } ?? []
        selectedCollectionIDs = collectionID.map { [$0] } ?? []
        selectedFolderIDs = folderID.map { [$0] } ?? []
        selectedDocumentIDs = documentID.map { [$0] } ?? []
        selectedSubfolderPaths = subfolderPath.map { [$0] } ?? []
        scopeChanged()
    }

    public func clearSelection() { selectOnly() }

    // MARK: - Search

    public func setSearchImage(_ url: URL?) {
        searchImageURL = url
        if url != nil { submitSearch() }
    }

    public func setSearchImageData(_ data: Data) {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-search-drop-\(UUID().uuidString.prefix(8)).png")
        if let img = NSImage(data: data),
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dest)
            setSearchImage(dest)
        } else if (try? data.write(to: dest)) != nil {
            setSearchImage(dest)
        }
    }

    public func clearSearchImage() {
        searchImageURL = nil
        lastSubmittedImageURL = nil
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            performSearch(query: q)
        } else {
            lastSubmittedQuery = ""
            searchResults = []
            synthesisTask?.cancel()
            synthesisState = AISynthesisStreamState()
        }
    }

    public func pickSearchImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Suchen".flowLocalized
        if panel.runModal() == .OK, let url = panel.url {
            setSearchImage(url)
        }
    }

    public func submitSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty || searchImageURL != nil else {
            lastSubmittedQuery = ""
            lastSubmittedImageURL = nil
            searchResults = []
            synthesisTask?.cancel()
            synthesisState = AISynthesisStreamState()
            return
        }
        performSearch(query: q)
    }

    /// The first search for a question runs; its answer has not been asked for yet.
    @ObservationIgnored private var isAnswerPending = false

    /// - Parameter keepAnswer: only the list of hits is refreshed (e.g. All / Text / Images); the AI answer and the
    ///   conversation stay as they are.
    public func performSearch(query q: String, keepAnswer mayKeepAnswer: Bool = false) {
        // A filter changed while the first search for this question was still running: the answer on the screen
        // belongs to the question before, and the one for this question has yet to be written.
        let keepAnswer = mayKeepAnswer && !isAnswerPending
        isAnswerPending = !keepAnswer
        lastSubmitAt = Date()
        similarSource = nil
        errorBanner = nil
        let activeImage = searchImageURL
        // Rewordings belong to one question: a new question drops them.
        if q != variantsQuestion { queryVariants = []; activeVariants = [] }
        let variants = queryVariants.filter { activeVariants.contains($0) }
        if !keepAnswer, q != lastSubmittedQuery || activeImage != lastSubmittedImageURL || !previousTurns.isEmpty {
            activeSessionID = nil
            endConversation()
        }
        lastSubmittedQuery = q
        lastSubmittedImageURL = activeImage
        let scope = currentScopeFilter
        let radius = settings.defaultContextRadius
        let topK = max(1, settings.maxDisplayedResults)
        let engine = activeEngine
        isSearching = true
        searchTask?.cancel()
        searchTask = Task {
            do {
                let searchScope = hasSelection
                    ? scope
                    : ScopeFilter(pageStart: pageStart, pageEnd: pageEnd,
                                  documentKinds: selectedDocumentKinds.isEmpty ? nil : Array(selectedDocumentKinds),
                                  useUISelection: false)
                let resp: SearchResponsePayload
                if let imgURL = activeImage {
                    resp = try await service.searchByImage(
                        imageURL: imgURL, query: q, scope: searchScope, contextChunks: radius, topK: topK,
                        content: settings.searchContentMode, source: "ui", engineOverride: engine
                    )
                } else if variants.isEmpty {
                    resp = try await service.search(
                        query: q, scope: searchScope,
                        contextChunks: radius, includeFigures: true, topK: topK, source: "ui", engineOverride: engine,
                        content: settings.searchContentMode
                    )
                } else {
                    resp = try await service.searchVariants(
                        [q] + variants, scope: searchScope, contextChunks: radius, topK: topK,
                        content: settings.searchContentMode, engineOverride: engine
                    )
                }
                guard !Task.isCancelled else { return }
                ensureTextProfiles(for: resp.results.map(\.documentID))
                withAnimation(Theme.spring) {
                    searchResults = resp.results
                    lastSearchLatencyMs = resp.latencyMs
                    isSearching = false
                }
                isAnswerPending = false
                if keepAnswer {
                    // The answer belongs to the question, not to the view of its hits.
                } else if !q.isEmpty && settings.enableAISynthesis && settings.aiSynthesisTrigger == .automatic && !resp.results.isEmpty {
                    triggerAISynthesis()
                } else {
                    synthesisTask?.cancel()
                    synthesisState = AISynthesisStreamState()
                }
                refreshAgentEvents()
                await updateMemoryStats()
            } catch {
                guard !Task.isCancelled else { return }
                isSearching = false
                isAnswerPending = false
                // Hits of the question before would stand under the new one.
                searchResults = []
                errorBanner = "Suche fehlgeschlagen: %@".localizedText(error.localizedDescription)
            }
        }
    }

    // MARK: - AI answer

    public func setAIEnabled(_ on: Bool) {
        guard settings.enableAISynthesis != on else { return }
        settings.enableAISynthesis = on
        if on, !searchResults.isEmpty {
            triggerAISynthesis()
        } else if !on {
            cancelAISynthesis()
            synthesisState = AISynthesisStreamState()
        }
    }

    /// What the answers do; nil: the server decides.
    public var answerThinking: Bool? { LLMRequestParameters.resolve(settings.routed(for: .answers), task: .answers).thinking }

    public func setThinking(_ on: Bool) {
        let model = settings.routed(for: .answers).llmSelectedModel
        var profile = settings.modelProfile(for: model)
        if profile.enableThinking == nil {
            settings.enableThinking = .own(on)
        } else {
            // The profile of the model has the last word, so the switch in the search changes that.
            profile.enableThinking = .own(on)
            settings.setModelProfile(profile, for: model)
        }
        if settings.enableAISynthesis && !searchResults.isEmpty { triggerAISynthesis() }
    }

    /// Generates (or regenerates) the answer for the current round.
    public func triggerAISynthesis() {
        synthesisTask?.cancel()
        streamCoalescer.cancel()
        if previousTurns.isEmpty {
            let q = lastSubmittedQuery
            guard !q.isEmpty, !searchResults.isEmpty else { return }
            currentQuestion = q
            conversationSources = Array(searchResults.prefix(max(1, settings.maxChunksForLLM)))
            currentAddedSources = nil
        }
        streamCurrentRound()
    }

    private func streamCurrentRound() {
        lastAIRequestAt = Date()
        let question = currentQuestion
        let sources = conversationSources
        let history = previousTurns.map {
            ConversationExchange(
                question: $0.question,
                answer: $0.state.answerText,
                fullPrompt: $0.fullPrompt,
                promptImages: $0.state.promptImages,
                rawAnswer: $0.state.rawText.isEmpty ? nil : $0.state.rawText
            )
        }
        let newSourcesStartIndex = previousTurns.isEmpty ? 0 : max(0, conversationSources.count - (currentAddedSources ?? 0))
        let primary = settings
        // Built-in local models carry their name as the model; a server answer is tagged with the profile name.
        let primaryName: String? = AnswerProviderID.isBuiltIn(settings.provider(for: .answers)) ? nil : settings.activeLLMProfile?.displayTitle
        let fallback = settings.answerFallback
        let useDeepResearch = settings.searchDepthMode == .deepResearch && previousTurns.isEmpty
        let researchScope = hasSelection
            ? currentScopeFilter
            : ScopeFilter(pageStart: pageStart, pageEnd: pageEnd,
                          documentKinds: selectedDocumentKinds.isEmpty ? nil : Array(selectedDocumentKinds),
                          useUISelection: false)
        synthesisTask = Task { [weak self] in
            let last = StreamBox()
            if useDeepResearch, let svc = self?.service {
                let tools = await svc.makeAgenticToolProvider(scope: researchScope)
                await HippoLLMService.shared.streamAgenticRAGSynthesis(
                    query: question,
                    initialChunks: sources,
                    settings: primary,
                    tools: tools,
                    onSourcesUpdated: { updated in
                        Task { @MainActor in
                            guard let self, !Task.isCancelled else { return }
                            self.conversationSources = updated
                            self.ensureTextProfiles(for: updated.map(\.documentID))
                        }
                    }
                ) { newState in
                    last.set(newState)
                    var tagged = newState
                    if let primaryName, !newState.modelUsed.isEmpty { tagged.modelUsed += " · \(primaryName)" }
                    Task { @MainActor in
                        guard let self, !Task.isCancelled else { return }
                        self.applyStreamedState(tagged)
                    }
                }
            } else {
                await HippoLLMService.shared.streamRAGSynthesis(
                    query: question, chunks: sources, settings: primary, history: history,
                    newSourcesStartIndex: newSourcesStartIndex, useAllChunks: true
                ) { newState in
                    last.set(newState)
                    var tagged = newState
                    if let primaryName, !newState.modelUsed.isEmpty { tagged.modelUsed += " · \(primaryName)" }
                    Task { @MainActor in
                        guard let self, !Task.isCancelled else { return }
                        self.applyStreamedState(tagged)
                    }
                }
            }
            // Fallback: the primary provider failed before producing any text → answer once via the fallback.
            guard !Task.isCancelled, let fallback, let final = last.get(),
                  final.errorMessage != nil, final.answerText.isEmpty else { return }
            let fallbackSettings = fallback.settings
            let fallbackIsBuiltIn = AnswerProviderID.isBuiltIn(fallbackSettings.provider(for: .answers))
            await HippoLLMService.shared.streamRAGSynthesis(
                query: question, chunks: sources, settings: fallbackSettings, history: history,
                newSourcesStartIndex: newSourcesStartIndex, useAllChunks: true
            ) { newState in
                var tagged = newState
                tagged.modelUsed = fallbackIsBuiltIn ? "\(fallback.name) · Fallback"
                    : "\(fallbackSettings.llmSelectedModel) · Fallback: \(fallback.name)"
                // Both failed: show why the first one did, too (e.g. "Apple model not ready" + server error).
                if let fallbackError = newState.errorMessage, let primaryError = final.errorMessage {
                    tagged.errorMessage = primaryError + "\n" + "Fallback".flowLocalized + " (\(fallback.name)): " + fallbackError
                }
                Task { @MainActor in
                    guard let self, !Task.isCancelled else { return }
                    self.applyStreamedState(tagged)
                }
            }
        }
    }

    /// How a follow-up is turned into library searches (decided by rules, not by an extra model call).
    public enum FollowUpStrategy: Equatable, Sendable {
        /// Pure instruction ("kürzer", "als Tabelle"): answer from the existing sources.
        case noSearch
        /// Elliptic add-on ("und bei einer Netzwerkpartition?"): searched together with the first question.
        case appended
        /// Self-contained question: searched on its own and combined with the first question; hits are merged.
        case standalone

        var note: String {
            switch self {
            case .noSearch: return "aus bisherigen Quellen"
            case .appended: return "ergänzt die erste Frage"
            case .standalone: return "eigene Suche"
            }
        }
    }

    /// Rules: instruction words only → no search; short or elliptic ("und …", "bei …", ≤ 4 content words) → appended;
    /// a full sentence (≥ 5 content words or ≥ 45 characters with its own question structure) → standalone.
    func followUpStrategy(for text: String) -> FollowUpStrategy {
        Self.classifyFollowUp(text, hasNewTerms: !newTerms(in: text).isEmpty, mode: followUpSearchMode,
                              rules: LanguageRules.for(settings.contentLanguage))
    }

    nonisolated static func classifyFollowUp(_ text: String, hasNewTerms: Bool, mode: FollowUpSearchMode,
                                             rules: LanguageRules = .for(.mixed)) -> FollowUpStrategy {
        if mode == .never { return .noSearch }
        if mode == .auto && !hasNewTerms { return .noSearch }
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        let contentWords = lower.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 4 }
        let elliptic = rules.ellipticStarts.contains { lower.hasPrefix($0) }
        let questionWord = rules.questionStarts.contains { lower.hasPrefix($0) }
        if elliptic && contentWords.count <= 6 { return .appended }
        if contentWords.count >= 5 || (lower.count >= 45 && questionWord) { return .standalone }
        return .appended
    }

    /// Asks a follow-up in the answer card. New hits get the next free citation numbers so earlier
    /// citations stay valid.
    public func submitFollowUp(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !synthesisState.isGenerating, !synthesisState.answerText.isEmpty else { return }
        synthesisTask?.cancel()
        streamCoalescer.cancel()
        previousTurns.append(ConversationTurn(
            question: currentQuestion,
            state: synthesisState,
            fullPrompt: synthesisState.fullPrompt,
            addedSources: currentAddedSources,
            strategyNote: currentStrategyNote
        ))
        currentQuestion = text
        currentAddedSources = 0
        let strategy = followUpStrategy(for: text)
        currentStrategyNote = strategy.note
        synthesisState = AISynthesisStreamState(isGenerating: true, modelUsed: answerModelLabel)

        guard strategy != .noSearch else {
            streamCurrentRound()
            return
        }

        isFollowUpSearching = true
        let firstQuestion = previousTurns.first?.question ?? lastSubmittedQuery
        var queries = ["\(firstQuestion) \(text)"]
        if strategy == .standalone { queries.insert(text, at: 0) }
        let scope = hasSelection ? currentScopeFilter : ScopeFilter(pageStart: pageStart, pageEnd: pageEnd, useUISelection: false)
        let engine = activeEngine
        let maxNew = strategy == .standalone ? 4 : 3
        Task {
            defer { isFollowUpSearching = false }
            // Merge the hit lists of all queries round-robin, so the standalone search and the combined one both count.
            var lists: [[SearchResultItem]] = []
            for q in queries {
                if let resp = try? await service.search(
                    query: q, scope: scope, contextChunks: settings.defaultContextRadius,
                    includeFigures: true, topK: 8, source: "ui", engineOverride: engine,
                    content: settings.searchContentMode
                ) {
                    let best = resp.results.first?.score ?? 0
                    lists.append(resp.results.filter { $0.score >= best * 0.85 })
                }
            }
            var merged: [SearchResultItem] = []
            for i in 0..<(lists.map(\.count).max() ?? 0) {
                for list in lists where i < list.count { merged.append(list[i]) }
            }
            var added: [SearchResultItem] = []
            // Room for new hits in every follow-up, whatever the first question has used.
            let room = max(0, max(24, settings.maxChunksForLLM + 16) - conversationSources.count)
            for r in merged where added.count < min(maxNew, room) {
                let known = (conversationSources + added).contains {
                    $0.chunkID == r.chunkID || ($0.documentID == r.documentID && $0.pageNumber == r.pageNumber)
                }
                if !known { added.append(r) }
            }
            conversationSources += added
            currentAddedSources = added.count
            ensureTextProfiles(for: added.map(\.documentID))
            guard !Task.isCancelled else { return }
            streamCurrentRound()
        }
    }

    /// Words of a follow-up that the conversation has not covered yet (inflection-tolerant prefix match).
    func newTerms(in followUp: String) -> [String] {
        let instruction = LanguageRules.current().followUpInstructionWords
        let corpus = ([lastSubmittedQuery] + previousTurns.flatMap { [$0.question, $0.state.answerText] }
            + conversationSources.map { $0.matchedContent + " " + $0.breadcrumb }).joined(separator: " ").lowercased()
        let words = followUp.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 4 && !instruction.contains($0) }
        // Compare almost the whole word: inflection-tolerant ("Knoten" ~ "Knotens"), but compounds such as
        // "Netzwerkpartition" are not mistaken for "Netzwerkprotokoll".
        return Self.unknownTerms(words, in: corpus)
    }

    nonisolated static func unknownTerms(_ words: [String], in corpus: String) -> [String] {
        words.filter { !corpus.contains(String($0.prefix(max(6, $0.count - 3)))) }
    }

    public func endConversation() {
        guard !previousTurns.isEmpty || !conversationSources.isEmpty else { return }
        synthesisTask?.cancel()
        streamCoalescer.cancel()
        previousTurns = []
        conversationSources = []
        currentAddedSources = nil
        currentStrategyNote = nil
    }

    /// Returns to the first answer without follow-ups.
    public func resetToFirstAnswer() {
        guard let first = previousTurns.first else { return }
        synthesisTask?.cancel()
        streamCoalescer.cancel()
        let firstCount = max(1, settings.maxChunksForLLM)
        conversationSources = Array(conversationSources.prefix(firstCount))
        currentQuestion = first.question
        synthesisState = first.state
        currentAddedSources = nil
        previousTurns = []
    }

    @ObservationIgnored private var streamCoalescer = StreamCoalescer<AISynthesisStreamState>()

    /// Bundles token-level updates to ~28 per second. Finished Markdown blocks are cached, so each update only draws the
    /// block being written. Start and final states are applied immediately.
    private func applyStreamedState(_ newState: AISynthesisStreamState) {
        let isBoundary = !newState.isGenerating || synthesisState.isGenerating == false
        switch streamCoalescer.submit(newState, isBoundary: isBoundary, now: ProcessInfo.processInfo.systemUptime) {
        case .apply:
            let wasGenerating = synthesisState.isGenerating
            showStreamedState(newState)
            if wasGenerating && !newState.isGenerating && newState.errorMessage == nil
                && !newState.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                saveCurrentSession()
            }
        case .schedule(let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let pending = self.streamCoalescer.flush(now: ProcessInfo.processInfo.systemUptime) else { return }
                self.showStreamedState(pending)
            }
        case .merged:
            break
        }
    }

    /// Feeds a simulated stream through the same path as a real answer (debug measurements).
    func debugApplyStreamedState(_ state: AISynthesisStreamState) { applyStreamedState(state) }

    /// Growing text never animates: an implicit animation would run a layout pass per frame for every new token.
    private func showStreamedState(_ state: AISynthesisStreamState) {
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) { synthesisState = state }
    }

    public func cancelAISynthesis() {
        synthesisTask?.cancel()
        streamCoalescer.cancel()
        synthesisState.isGenerating = false
    }

    public func pingLLMEndpoint() async {
        isPingingLLM = true
        let s = settings
        let res = await HippoLLMService.shared.pingAndDiscoverModels(endpointURL: s.llmEndpointURL, apiKey: s.llmApiKey)
        llmPingResult = res
        isPingingLLM = false
        let current = res.models.first { $0.id == settings.llmSelectedModel }
        if res.ok, !res.models.isEmpty, current == nil || current?.isChatModel == false,
           let preferred = DiscoveredLLMModel.preferredChatModel(in: res.models) {
            settings.llmSelectedModel = preferred.id
        }
    }

    // MARK: - Server profiles

    public func pingProfile(_ profile: LLMServerProfile) async {
        pingingProfiles.insert(profile.id)
        let res = await HippoLLMService.shared.pingAndDiscoverModels(endpointURL: profile.endpointURL, apiKey: profile.apiKey)
        profilePings[profile.id] = res
        pingingProfiles.remove(profile.id)
    }

    public func pingAllProfiles() async {
        await withTaskGroup(of: Void.self) { group in
            for p in settings.llmProfiles {
                group.addTask { await self.pingProfile(p) }
            }
        }
    }

    public func activateProfile(_ id: String) {
        // Picking a server also hands the answers back to the servers (from a built-in provider).
        let wasBuiltIn = AnswerProviderID.isBuiltIn(settings.answerProviderID)
        guard settings.activeLLMProfileID != id || wasBuiltIn else { return }
        settings.answerProviderID = AnswerProviderID.server
        settings.activeLLMProfileID = id
        if let p = settings.activeLLMProfile { showToast("KI-Anbieter: \(p.displayTitle)") }
        if settings.enableAISynthesis && !searchResults.isEmpty && !synthesisState.isGenerating { triggerAISynthesis() }
    }

    /// Answers from a built-in provider ("apple", "apple-pcc", or experimental "coreai-ane").
    public func useAppleForAnswers(_ id: String) {
        guard AnswerProviderID.isBuiltIn(id), settings.answerProviderID != id else { return }
        settings.answerProviderID = id
        showToast(LocalizedStringKey(String(format: "KI-Antworten: %@".flowLocalized, settings.providerName(id))))
        if settings.enableAISynthesis && !searchResults.isEmpty && !synthesisState.isGenerating { triggerAISynthesis() }
    }

    public func useCoreAIForAnswers() {
        guard settings.allowCoreAILLM else { return }
        useAppleForAnswers(AnswerProviderID.coreAINeuralEngine)
    }

    public func coreAIStatus() -> CoreAILLMStatus {
        CoreAILLMRegistry.status(modelPath: settings.coreAILLMModelPath)
    }

    /// Label of the provider that writes the answers (Apple, Core AI, or server model).
    public var answerModelLabel: String {
        let id = settings.provider(for: .answers)
        return AnswerProviderID.isBuiltIn(id) ? settings.providerName(id) : settings.llmSelectedModel
    }

    public func appleStatus(privateCloud: Bool = false) -> AppleModelStatus {
        AppleLanguageModels.status(privateCloud: privateCloud)
    }

    public func addProfile(preset: LLMProviderPreset = .omlx, remote: Bool, name: String? = nil) {
        var p = LLMServerProfile.make(preset: preset, isRemote: remote, name: name)
        let baseTitle = p.displayTitle
        var suffix = 2
        while settings.llmProfiles.contains(where: { $0.displayTitle.caseInsensitiveCompare(p.name) == .orderedSame }) {
            p.name = "\(baseTitle) \(suffix)"
            suffix += 1
        }
        settings.llmProfiles.append(p)
        if !remote && !p.endpointURL.isEmpty {
            Task { await pingProfile(p) }
        }
    }

    public func deleteProfile(_ id: String) {
        guard settings.llmProfiles.count > 1 else { return }
        settings.llmProfiles.removeAll { $0.id == id }
        if settings.activeLLMProfileID == id { settings.activeLLMProfileID = settings.llmProfiles[0].id }
        if settings.fallbackLLMProfileID == id { settings.fallbackLLMProfileID = "" }
        profilePings[id] = nil
    }

    public func testLLMGeneration() async {
        isTestingLLM = true
        llmTestMessage = nil
        let s = settings
        let provider = s.provider(for: .answers)
        if AnswerProviderID.isApple(provider) {
            // Same short check as for a server, through the Apple model that writes the answers.
            let start = Date()
            do {
                let text = try await AppleLanguageModels.respond(
                    privateCloud: provider == AnswerProviderID.applePrivateCloud,
                    instructions: "Antworte in einem einzigen kurzen deutschen Satz.",
                    prompt: "Bestätige, dass die Verbindung zu Hippo aktiv ist.", temperature: 0.1, maxTokens: 80)
                llmTestMessage = "Antwort in %@ ms: „%@“".localizedText("\(Int(Date().timeIntervalSince(start) * 1000))", "\(text)")
            } catch {
                llmTestMessage = "\(s.providerName(provider)): \(error.localizedDescription)"
            }
            isTestingLLM = false
            return
        }
        if AnswerProviderID.isCoreAI(provider) {
            let start = Date()
            do {
                let text = try await HippoLLMService.shared.complete(
                    task: .answers,
                    system: "Antworte in einem einzigen kurzen deutschen Satz.",
                    prompt: "Bestätige, dass die Verbindung zu Hippo aktiv ist.",
                    settings: s,
                    maxTokens: 80
                )
                llmTestMessage = "Antwort in %@ ms: „%@“".localizedText("\(Int(Date().timeIntervalSince(start) * 1000))", "\(text)")
            } catch {
                llmTestMessage = "\(s.providerName(provider)): \(error.localizedDescription)"
            }
            isTestingLLM = false
            return
        }
        let res = await HippoLLMService.shared.testGeneration(
            endpointURL: s.llmEndpointURL,
            apiKey: s.llmApiKey,
            model: s.llmSelectedModel,
            preset: s.llmProviderPreset
        )
        isTestingLLM = false
        llmTestMessage = res.ok ? "Antwort in \(Int(res.latencyMs)) ms: „\(res.responseText)“" : res.responseText
    }

    public func selectModel(_ id: String) {
        settings.llmSelectedModel = id
        Task {
            let s = settings
            _ = await HippoLLMService.shared.loadModelInServer(modelID: id, endpointURL: s.llmEndpointURL, apiKey: s.llmApiKey)
            await pingLLMEndpoint()
            if settings.enableAISynthesis && !searchResults.isEmpty { triggerAISynthesis() }
        }
    }

    public func unloadActiveModel() {
        if AnswerProviderID.isCoreAI(settings.provider(for: .answers)) {
            Task {
                await HippoLLMService.shared.unloadCoreAIModel()
                showToast("Core-AI-Sprachmodell aus dem Speicher entladen")
            }
            return
        }
        let target = settings.llmSelectedModel
        guard !target.isEmpty else { return }
        Task {
            let s = settings
            let res = await HippoLLMService.shared.unloadModelInServer(
                modelID: target,
                endpointURL: s.llmEndpointURL,
                apiKey: s.llmApiKey,
                preset: s.llmProviderPreset
            )
            await pingLLMEndpoint()
            if res.ok { showToast("„\(target)“ aus dem Speicher entladen") } else { showToast(LocalizedStringKey(res.message)) }
        }
    }

    public func jumpToCitation(_ index: Int) {
        if index >= 1, index <= conversationSources.count {
            let src = conversationSources[index - 1]
            if searchResults.contains(where: { $0.chunkID == src.chunkID }) { highlightedResultID = src.chunkID }
            openReader(result: src)
            return
        }
        guard let cit = synthesisState.citations.first(where: { $0.index == index }) else { return }
        highlightedResultID = cit.chunkID
        // The full hit knows whether it is a figure (framed in the reader) and has the whole passage, not a snippet.
        if let hit = searchResults.first(where: { $0.chunkID == cit.chunkID }) {
            openReader(result: hit)
            return
        }
        openReader(documentID: cit.documentID, path: cit.documentPath, title: cit.documentTitle,
                   page: cit.pageNumber, chunkText: cit.snippet)
    }

    // MARK: - Reader

    /// Without a page, text or time, reading goes on where it stopped.
    public func openReader(documentID: String?, path: String, title: String, page: Int?, chunkText: String? = nil,
                           figureBBox: NormalizedRect? = nil, timestampSeconds: Double? = nil) {
        show(ReaderTarget(
            documentID: documentID, documentPath: path, title: HippoTextSanitizer.displayTitle(title),
            pageNumber: max(1, page ?? 1), chunkText: chunkText, figureBBox: figureBBox, timestampSeconds: timestampSeconds,
            isExplicitPlace: page != nil || chunkText != nil || figureBBox != nil || timestampSeconds != nil
        ))
    }

    public func openReader(result: SearchResultItem) {
        if let fig = result.figure {
            openReader(figure: fig)
            return
        }
        openReader(documentID: result.documentID, path: result.documentPath, title: result.documentTitle,
                   page: result.pageNumber, chunkText: result.matchedContent)
    }

    public func openReader(document: LibraryDocument, page: Int? = nil, chunkText: String? = nil) {
        openReader(documentID: document.id, path: document.filePath, title: document.title, page: page, chunkText: chunkText)
    }

    // MARK: - Saved Search Sessions & Reader Annotations

    public func loadSavedSessions() {
        allSessions = (try? service.db.listSessions(state: nil, limit: 1000)) ?? []
        savedSessions = Array(allSessions.filter { $0.lifecycleState == .active }.prefix(80))
    }

    public func saveCurrentSession() {
        let q = currentQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = synthesisState.answerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !answer.isEmpty else { return }

        var turns: [SavedSessionTurn] = previousTurns.map { t in
            SavedSessionTurn(
                question: t.question,
                answer: t.state.answerText,
                modelUsed: t.state.modelUsed,
                sources: []
            )
        }
        turns.append(SavedSessionTurn(
            question: q,
            answer: answer,
            modelUsed: synthesisState.modelUsed,
            sources: conversationSources,
            anchors: conversationAnchors
        ))

        let now = Date().timeIntervalSince1970
        let existing = activeSessionID.flatMap { id in allSessions.first { $0.id == id } }
        let rawTitle = (turns.first?.question ?? q).trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.count > 72 ? String(rawTitle.prefix(71)) + "…" : rawTitle
        let session = SavedSearchSession(
            id: existing?.id ?? UUID().uuidString,
            title: existing?.title ?? title,
            scopeSummary: scopeSummary,
            scope: currentScopeFilter,
            turns: turns,
            pinned: existing?.pinned ?? false,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        activeSessionID = session.id
        try? service.db.saveSession(session)
        // Continuing an archived chat brings it back.
        if let existing, existing.lifecycleState != .active { try? service.db.setSessionLifecycle(id: session.id, state: .active) }
        loadSavedSessions()
    }

    public func openSavedSession(_ session: SavedSearchSession) {
        synthesisTask?.cancel()
        streamCoalescer.cancel()
        activeSessionID = session.id
        settingsPage = nil
        activeTab = .ask
        searchImageURL = nil
        lastSubmittedImageURL = nil
        similarSource = nil

        guard let lastTurn = session.turns.last else { return }
        let firstQ = session.turns.first?.question ?? session.title
        searchQuery = firstQ
        lastSubmittedQuery = firstQ
        let restoredSources = lastTurn.sources
        conversationAnchors = lastTurn.anchors ?? []
        conversationSources = restoredSources
        rebuildConversationAnchors()
        searchResults = restoredSources
        ensureTextProfiles(for: restoredSources.map(\.documentID))

        previousTurns = session.turns.dropLast().map { t in
            var st = AISynthesisStreamState()
            st.answerText = t.answer
            st.modelUsed = t.modelUsed
            return ConversationTurn(question: t.question, state: st)
        }
        currentQuestion = lastTurn.question
        var finalState = AISynthesisStreamState()
        finalState.answerText = lastTurn.answer
        finalState.modelUsed = lastTurn.modelUsed
        finalState.citations = restoredSources.enumerated().map { idx, hit in
            AISynthesisCitation(
                index: idx + 1,
                chunkID: hit.chunkID,
                documentID: hit.documentID,
                documentTitle: hit.documentTitle,
                documentPath: hit.documentPath,
                pageNumber: hit.pageNumber,
                breadcrumb: hit.breadcrumb,
                snippet: String(hit.matchedContent.prefix(240))
            )
        }
        synthesisState = finalState
        currentAddedSources = nil
        currentStrategyNote = nil
        lastSearchLatencyMs = nil
    }

    public func togglePinSession(_ session: SavedSearchSession) {
        try? service.db.togglePinSession(id: session.id, pinned: !session.pinned)
        loadSavedSessions()
    }

    public func deleteSavedSession(_ session: SavedSearchSession) {
        try? service.db.deleteSession(id: session.id)
        if activeSessionID == session.id { activeSessionID = nil }
        loadSavedSessions()
    }

    public func startNewSession() {
        synthesisTask?.cancel()
        streamCoalescer.cancel()
        activeSessionID = nil
        searchQuery = ""
        lastSubmittedQuery = ""
        searchImageURL = nil
        lastSubmittedImageURL = nil
        searchResults = []
        similarSource = nil
        endConversation()
        synthesisState = AISynthesisStreamState()
    }

    public func annotations(forDocumentID documentID: String) -> [ReaderAnnotation] {
        _ = annotationsVersion
        return (try? service.db.listAnnotations(documentID: documentID)) ?? []
    }

    public func saveAnnotation(_ annotation: ReaderAnnotation) {
        try? service.db.saveAnnotation(annotation)
        annotationsVersion += 1
    }

    public func deleteAnnotation(id: String) {
        try? service.db.deleteAnnotation(id: id)
        annotationsVersion += 1
    }

    public func openReader(figure: FigureResultItem) {
        openReader(documentID: figure.documentID, path: figure.documentPath, title: figure.documentTitle, page: figure.pageNumber, figureBBox: figure.bbox)
    }

    // MARK: - Engine, memory & daemon

    public func syncEngineAndMemory() async {
        let kind = await service.activeEngineKind
        if activeEngine != kind { activeEngine = kind }
        await updateMemoryStats()
    }

    public func updateMemoryStats() async {
        let bytes = await service.currentBackend.currentMemoryBytes()
        memoryUsageMB = (Double(bytes) / 1_048_576 * 10).rounded() / 10
    }

    public func setAgentAccess(_ on: Bool) {
        guard settings.agentAccessEnabled != on else { return }
        settings.agentAccessEnabled = on
    }

    private func startDaemon() {
        do {
            try daemon?.start()
            isDaemonActive = daemon?.isRunning ?? false
        } catch {
            errorBanner = "Agenten-Zugriff konnte nicht gestartet werden: %@".localizedText("\(error)")
            isDaemonActive = false
        }
        menuBarController?.updateIcon()
    }

    private func stopDaemon() {
        daemon?.stop()
        isDaemonActive = false
        menuBarController?.updateIcon()
    }

    public func switchEngine(to engine: EngineKind) {
        guard !isSwitchingEngine else { return }
        isSwitchingEngine = true
        activeEngine = engine
        if settings.defaultEngine != engine { settings.defaultEngine = engine }
        progressMessage = "Lade %@ …".localizedText(engine.displayName)
        Task {
            do {
                try await service.setEngine(engine)
                await syncEngineAndMemory()
                if !lastSubmittedQuery.isEmpty { performSearch(query: lastSubmittedQuery) }
            } catch {
                errorBanner = "Engine-Wechsel fehlgeschlagen: %@".localizedText("\(error)")
            }
            progressMessage = ""
            isSwitchingEngine = false
        }
    }

    public func shutdownAndResetOnExit() {
        flushArtifactPayloads()
        mainReader.end()
        detachedReaders.forEach { $0.end() }
        flushProgress()
        synthesisTask?.cancel()
        searchTask?.cancel()
        quickSearchController?.shutdown()
        menuBarController?.shutdown()
        stopDaemon()
        let svc = service
        let sema = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await svc.shutdown()
            sema.signal()
        }
        _ = sema.wait(timeout: .now() + 3.0)
    }

    public func showToast(_ text: LocalizedStringKey) {
        withAnimation(Theme.spring) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            guard self?.toast == text else { return }
            withAnimation(Theme.spring) { self?.toast = nil }
        }
    }

    // MARK: - Library management

    @discardableResult
    public func createModule(name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = modules.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) { return existing.id }
        let mod = LibraryModule(name: trimmed, iconName: "square.stack.3d.up.fill")
        try? service.db.saveModule(mod)
        refreshLibrary()
        return mod.id
    }

    /// Creates a topic; `moduleID` empty = topic without area. Returns the existing topic of that name in the same area.
    @discardableResult
    public func createCollection(moduleID: String, name: String, description: String = "") -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = collections.first(where: { $0.moduleID == moduleID && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing.id
        }
        let col = LibraryCollection(moduleID: moduleID, name: trimmed, description: description)
        try? service.db.saveCollection(col)
        refreshLibrary()
        return col.id
    }

    public func renameModule(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var mod = modules.first(where: { $0.id == id }) else { return }
        mod.name = trimmed
        try? service.db.saveModule(mod)
        refreshLibrary()
    }

    public func renameCollection(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var col = collections.first(where: { $0.id == id }) else { return }
        col.name = trimmed
        try? service.db.saveCollection(col)
        refreshLibrary()
    }

    public func moveCollection(_ id: String, toModule moduleID: String) {
        guard var col = collections.first(where: { $0.id == id }) else { return }
        col.moduleID = moduleID
        try? service.db.saveCollection(col)
        refreshLibrary()
    }

    /// Re-files documents under another topic (no re-indexing).
    public func moveDocuments(_ ids: [String], toTopic topicID: String) {
        for doc in documents where ids.contains(doc.id) {
            // A document leaves its imported folder when it changes topic; the folder belongs to the old topic.
            let folder = watchedFolders.first { $0.id == doc.folderID && $0.collectionID == topicID }
            try? service.db.moveDocument(id: doc.id, collectionID: topicID, folderID: folder?.id)
        }
        refreshLibrary()
        scopeChanged()
    }

    public func deleteModule(_ mod: LibraryModule) {
        try? service.db.deleteModule(id: mod.id)
        selectedModuleIDs.remove(mod.id)
        refreshLibrary()
        scopeChanged()
    }

    public func deleteCollection(_ col: LibraryCollection) {
        try? service.db.deleteCollection(id: col.id)
        selectedCollectionIDs.remove(col.id)
        refreshLibrary()
        scopeChanged()
    }

    public func deleteFolder(_ folder: WatchedFolder) {
        try? service.db.deleteWatchedFolder(id: folder.id, deleteDocuments: true)
        selectedFolderIDs.remove(folder.id)
        selectedSubfolderPaths = selectedSubfolderPaths.filter { !$0.hasPrefix(folder.path + "/") }
        refreshLibrary()
        scopeChanged()
    }

    public func deleteDocument(_ doc: LibraryDocument) {
        deleteDocuments([doc])
    }

    public func deleteDocuments(_ docs: [LibraryDocument]) {
        guard !docs.isEmpty else { return }
        let docIDs = Set(docs.map(\.id))
        for doc in docs {
            try? service.db.deleteDocument(id: doc.id)
            TranscriptStore.remove(documentID: doc.id)
            selectedDocumentIDs.remove(doc.id)
        }
        if let current = libraryDocumentID, docIDs.contains(current) {
            libraryDocumentID = nil
        }
        searchResults.removeAll { docIDs.contains($0.documentID) }
        refreshLibrary()
        scopeChanged()
    }

    // MARK: - Import (files are linked, never copied)

    public struct PendingImport: Identifiable {
        public let id = UUID()
        let plan: ImportPlan
        var target: ImportTarget
    }

    public func importViaPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Dokumente, Aufnahmen oder Ordner importieren")
        panel.prompt = String(localized: "Weiter")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.folder] + DocumentFormats.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }
        beginImport(panel.urls)
    }

    /// Opens the target dialog with a suggested area/topic. `preferredModuleID` comes from a drop on an area header.
    public func beginImport(_ urls: [URL], preferredModuleID: String? = nil) {
        let plan = ImportPlan.make(from: urls)
        guard !plan.isEmpty else {
            showToast("Keine unterstützten Dateien gefunden (PDF, Office, EPUB, Audio/Video)")
            return
        }
        var target = ImportSuggester.suggest(plan: plan, modules: modules, collections: collections)
        if let preferredModuleID {
            if case .existing(let tid) = target.topic, collections.first(where: { $0.id == tid })?.moduleID == preferredModuleID {
                // suggestion already lies in that area
            } else {
                target.area = preferredModuleID.isEmpty ? .none : .existing(preferredModuleID)
                if case .existing = target.topic {
                    let base = plan.folders.count == 1 ? plan.folders[0].url.lastPathComponent : (urls.first?.deletingLastPathComponent().lastPathComponent ?? "")
                    target.topic = .new(ImportSuggester.displayName(forFolder: base))
                }
            }
        }
        pendingImport = PendingImport(plan: plan, target: target)
    }

    /// Drop directly onto a topic row: no dialog.
    public func importDirect(_ urls: [URL], topicID: String) {
        let plan = ImportPlan.make(from: urls)
        guard !plan.isEmpty else {
            showToast("Keine unterstützten Dateien gefunden (PDF, Office, EPUB, Audio/Video)")
            return
        }
        enqueue(plan, topicID: topicID)
    }

    func confirmImport(_ pending: PendingImport, target: ImportTarget) {
        pendingImport = nil
        let moduleID: String
        switch target.area {
        case .none: moduleID = ""
        case .existing(let id): moduleID = id
        case .new(let name): moduleID = createModule(name: name) ?? ""
        }
        let topicID: String?
        switch target.topic {
        case .existing(let id):
            topicID = id
            // Picking an existing topic in another area moves the topic there.
            if let col = collections.first(where: { $0.id == id }), col.moduleID != moduleID { moveCollection(id, toModule: moduleID) }
        case .new(let name): topicID = createCollection(moduleID: moduleID, name: name)
        }
        guard let topicID else { return }
        enqueue(pending.plan, topicID: topicID)
    }

    /// Registers imported folders (the tree below them is derived from the file paths) and queues all PDFs.
    private func enqueue(_ plan: ImportPlan, topicID: String) {
        var items: [(url: URL, topicID: String, folderID: String?)] = []
        for folder in plan.folders {
            let folderID = registerFolder(folder.url, topicID: topicID)
            items += folder.pdfs.map { ($0, topicID, folderID) }
        }
        for file in plan.looseFiles {
            // A single PDF from inside an already imported folder stays part of that folder.
            let root = watchedFolders.first { $0.collectionID == topicID && file.path.hasPrefix($0.path + "/") }
            items.append((file, topicID, root?.id))
        }
        importer.enqueue(items)
        refreshLibrary()
    }

    private func registerFolder(_ url: URL, topicID: String) -> String {
        let path = url.standardizedFileURL.path
        // Already covered by an imported parent folder of the same topic.
        if let parent = watchedFolders.first(where: { $0.collectionID == topicID && path.hasPrefix($0.path + "/") }) {
            return parent.id
        }
        var record = watchedFolders.first(where: { $0.path == path })
            ?? WatchedFolder(collectionID: topicID, name: url.lastPathComponent, path: path)
        record.collectionID = topicID
        record.lastIndexedAt = Date().timeIntervalSince1970
        try? service.db.saveWatchedFolder(record)
        // Imported subfolders are absorbed by the new parent; their documents are re-filed by the queue.
        for child in watchedFolders where child.path.hasPrefix(path + "/") {
            try? service.db.deleteWatchedFolder(id: child.id, deleteDocuments: false)
        }
        watchedFolders = (try? service.db.listWatchedFolders()) ?? watchedFolders
        return record.id
    }

    // MARK: Rephrased queries

    /// Rewordings of `variantsQuestion` (✨ in the search field); the checked ones are searched together with it.
    public var queryVariants: [String] = []
    public var activeVariants: Set<String> = []
    public var isRephrasing = false
    private var variantsQuestion = ""

    public func rephraseQuery() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isRephrasing else { return }
        isRephrasing = true
        Task {
            defer { isRephrasing = false }
            do {
                let variants = try await service.rephrase(q)
                guard !variants.isEmpty else {
                    showToast("Keine Umformulierung erhalten")
                    return
                }
                variantsQuestion = q
                queryVariants = variants
                activeVariants = Set(variants)
                performSearch(query: q)
            } catch {
                errorBanner = String(format: "Umformulieren fehlgeschlagen: %@".flowLocalized, error.localizedDescription)
            }
        }
    }

    public func toggleVariant(_ variant: String) {
        if activeVariants.contains(variant) { activeVariants.remove(variant) } else { activeVariants.insert(variant) }
        if !lastSubmittedQuery.isEmpty { performSearch(query: lastSubmittedQuery) }
    }

    // MARK: Similar passages

    /// The passage whose similar passages are listed (the list replaces the search hits until the next search).
    public var similarSource: SearchResultItem?

    public func findSimilar(to item: SearchResultItem) {
        guard item.figure == nil else { return }
        let scope = hasSelection ? currentScopeFilter : nil
        let topK = max(1, settings.maxDisplayedResults)
        isSearching = true
        searchTask?.cancel()
        searchTask = Task {
            do {
                let resp = try await service.similarPassages(chunkID: item.chunkID, scope: scope, topK: topK)
                guard !Task.isCancelled else { return }
                endConversation()
                synthesisTask?.cancel()
                synthesisState = AISynthesisStreamState()
                withAnimation(Theme.spring) {
                    similarSource = item
                    searchResults = resp.results
                    lastSearchLatencyMs = resp.latencyMs
                    isSearching = false
                }
            } catch {
                isSearching = false
                errorBanner = "Ähnliche Stellen nicht gefunden: %@".localizedText(error.localizedDescription)
            }
        }
    }

    /// Back from "similar passages" to the hits of the last search.
    public func leaveSimilar() {
        similarSource = nil
        if !lastSubmittedQuery.isEmpty { performSearch(query: lastSubmittedQuery) }
    }

    /// Brings the main Hippo window to the front on the Ask tab.
    public func bringMainWindowToFront() {
        settingsPage = nil
        activeTab = .ask
        NSApp.activate(ignoringOtherApps: true)
        if let mainWin = NSApp.windows.first(where: { $0.isVisible && !$0.title.isEmpty && $0.identifier?.rawValue != "reader" && !($0 is NSPanel) })
            ?? NSApp.windows.first(where: { !($0 is NSPanel) }) {
            mainWin.makeKeyAndOrderFront(nil)
        }
    }

    /// Finds similar passages using an indexed chunk's stored vector from the Reader.
    public func findSimilarFromReader(chunkID: String, target: ReaderTarget, page: Int, preview: String) {
        let item = SearchResultItem(
            rank: 1, score: 1, vectorScore: 1, keywordScore: 0,
            chunkID: chunkID,
            documentID: target.documentID ?? "",
            documentTitle: target.title,
            documentPath: target.documentPath,
            collectionID: "", collectionName: "", moduleID: "", moduleName: "",
            pageNumber: page, breadcrumb: target.title,
            contextBefore: "", matchedContent: preview, contextAfter: "",
            fullPageImagePath: "", figuresOnPage: []
        )
        bringMainWindowToFront()
        findSimilar(to: item)
    }

    /// Takes a passage selected in the Reader into Hippo's main Ask view (either to search or to explain with AI).
    public func searchFromReader(_ rawText: String, explainWithAI: Bool) {
        let clean = rawText
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let excerpt = String(clean.prefix(280))
        similarSource = nil
        if explainWithAI {
            if !settings.enableAISynthesis { setAIEnabled(true) }
            searchQuery = "Erkläre verständlich: %@".localizedText(excerpt)
        } else {
            searchQuery = excerpt
        }
        bringMainWindowToFront()
        submitSearch()
    }

    // MARK: Trigram index

    public func refreshTrigramState() {
        hasTrigramIndex = service.db.hasTrigramIndex
        refreshRAGStoreStats()
    }

    public func refreshRAGStoreStats() {
        graphStats = (try? service.db.graphStoreStats()) ?? HippoDatabase.GraphStoreStats()
        treeStats = (try? service.db.treeStoreStats()) ?? HippoDatabase.TreeStoreStats()
        enrichmentStats = (try? service.db.enrichmentStats()) ?? HippoDatabase.EnrichmentStats()
    }

    public func buildGraphStore(scopedOnly: Bool = false) {
        guard !isBuildingGraph else { return }
        isBuildingGraph = true
        graphBuildStatus = "Starte Graph-Aufbau …".flowLocalized
        let scope = scopedOnly && hasSelection ? currentScopeFilter : ScopeFilter()
        let mode = settings.graphBuildMode
        Task {
            let started = Date()
            do {
                let stats = try await service.rebuildGraphStore(scope: scope, mode: mode) { msg in
                    Task { @MainActor in self.graphBuildStatus = msg }
                }
                graphStats = stats
                showToast(LocalizedStringKey(String(format: "Graph-Store bereit: %ld Begriffe (%.1f s)".flowLocalized,
                                                    stats.entityCount, Date().timeIntervalSince(started))))
            } catch {
                errorBanner = "Graph-Store konnte nicht aufgebaut werden: %@".localizedText(error.localizedDescription)
            }
            isBuildingGraph = false
            graphBuildStatus = ""
            refreshRAGStoreStats()
            if !lastSubmittedQuery.isEmpty && settings.ragStoreEngine == .graph {
                performSearch(query: lastSubmittedQuery)
            }
        }
    }

    public func removeGraphStore() {
        try? service.db.clearGraphStore()
        GraphRAGStore.shared.clearCache()
        refreshRAGStoreStats()
        showToast("Graph-Store entfernt")
        if !lastSubmittedQuery.isEmpty && settings.ragStoreEngine == .graph {
            performSearch(query: lastSubmittedQuery)
        }
    }

    public func buildTreeStore(scopedOnly: Bool = false) {
        guard !isBuildingTree else { return }
        isBuildingTree = true
        treeBuildStatus = "Starte Strukturbaum …".flowLocalized
        let scope = scopedOnly && hasSelection ? currentScopeFilter : ScopeFilter()
        let includeRAPTOR = settings.enableTreeRAPTORSummaries
        Task {
            let started = Date()
            do {
                let stats = try await service.rebuildTreeStore(scope: scope, includeRAPTOR: includeRAPTOR) { msg in
                    Task { @MainActor in self.treeBuildStatus = msg }
                }
                treeStats = stats
                showToast(LocalizedStringKey(String(format: "Baum-Store bereit: %ld Knoten (%.1f s)".flowLocalized,
                                                    stats.nodeCount, Date().timeIntervalSince(started))))
            } catch {
                errorBanner = "Baum-Store konnte nicht aufgebaut werden: %@".localizedText(error.localizedDescription)
            }
            isBuildingTree = false
            treeBuildStatus = ""
            refreshRAGStoreStats()
            if !lastSubmittedQuery.isEmpty && settings.ragStoreEngine == .tree {
                performSearch(query: lastSubmittedQuery)
            }
        }
    }

    public func removeTreeStore() {
        try? service.db.clearTreeStore()
        TreeRAGStore.shared.clearCache()
        refreshRAGStoreStats()
        showToast("Baum-Store entfernt")
        if !lastSubmittedQuery.isEmpty && settings.ragStoreEngine == .tree {
            performSearch(query: lastSubmittedQuery)
        }
    }

    public func enrichContext(scopedOnly: Bool = true) {
        guard !isEnrichingContext else { return }
        isEnrichingContext = true
        enrichmentStatus = "Veredele Abschnitte …".flowLocalized
        let scope = scopedOnly && hasSelection ? currentScopeFilter : ScopeFilter()
        Task {
            do {
                let res = try await service.enrichScopeContext(scope: scope, force: false, maxChunks: 150) { msg in
                    Task { @MainActor in self.enrichmentStatus = msg }
                }
                showToast(LocalizedStringKey(String(format: "%ld Abschnitte mit Kontext veredelt".flowLocalized, res.enrichedChunks)))
            } catch {
                errorBanner = "Kontext-Veredelung fehlgeschlagen: %@".localizedText("\(error.localizedDescription)")
            }
            isEnrichingContext = false
            enrichmentStatus = ""
            refreshRAGStoreStats()
        }
    }

    public func removeEnrichments() {
        try? service.db.clearEnrichments()
        refreshRAGStoreStats()
        showToast("Kontext-Veredelung entfernt")
    }

    /// Estimated size of the trigram index (lab copy: ~5.7 bytes per character of passage text).
    public func trigramIndexEstimateBytes() -> Int64 {
        Int64(Double((try? service.db.trigramIndexSourceBytes()) ?? 0) * 5.7)
    }

    /// Builds the trigram index on request (adds about a third to the database; a few seconds).
    public func buildTrigramIndex() {
        guard !isBuildingTrigramIndex else { return }
        isBuildingTrigramIndex = true
        let db = service.db
        Task {
            let started = Date()
            do {
                try await Task.detached(priority: .userInitiated) { try db.buildTrigramIndex() }.value
                showToast(LocalizedStringKey(String(format: "Teilwort-Index angelegt (%.0f s)".flowLocalized,
                                                    Date().timeIntervalSince(started))))
            } catch {
                errorBanner = "Teilwort-Index konnte nicht angelegt werden: %@".localizedText("\(error)")
            }
            isBuildingTrigramIndex = false
            refreshTrigramState()
            if !lastSubmittedQuery.isEmpty { performSearch(query: lastSubmittedQuery) }
        }
    }

    public func removeTrigramIndex() {
        try? service.db.removeTrigramIndex()
        refreshTrigramState()
        if !lastSubmittedQuery.isEmpty { performSearch(query: lastSubmittedQuery) }
    }

    /// Re-reads captions of uncaptioned figures from the PDF text layer (no re-indexing).
    public func refreshFigureCaptions() {
        guard !isRefreshingCaptions else { return }
        isRefreshingCaptions = true
        Task {
            defer { isRefreshingCaptions = false; progressMessage = "" }
            do {
                let result = try await service.refreshFigureCaptions { msg in Task { @MainActor in self.progressMessage = msg } }
                showToast("\(result.updated) von \(result.checked) Bildunterschriften verbessert")
            } catch {
                errorBanner = "Bildunterschriften konnten nicht aktualisiert werden: %@".localizedText("\(error)")
            }
        }
    }

    public func reindex(_ docs: [LibraryDocument]) {
        guard !docs.isEmpty else { return }
        importer.enqueue(docs.map { (URL(fileURLWithPath: $0.filePath), $0.collectionID, $0.folderID) }, force: true)
    }

    public func deduplicateLibrary() {
        let removed = (try? service.db.deduplicateDocuments()) ?? 0
        refreshLibrary()
        scopeChanged()
        if removed > 0 {
            showToast(removed == 1 ? "1 doppeltes Dokument entfernt" : "\(removed) doppelte Dokumente entfernt")
        } else {
            showToast("Keine doppelten Dokumente gefunden")
        }
    }

    public func runEngineBenchmark() {
        guard !isBenchmarking else { return }
        isBenchmarking = true
        progressMessage = "Benchmark läuft …"
        Task {
            let report = await service.runBenchmarkCleanly { msg in
                Task { @MainActor in self.progressMessage = msg }
            }
            benchmarkReport = report
            isBenchmarking = false
            progressMessage = ""
            await syncEngineAndMemory()
        }
    }
}
