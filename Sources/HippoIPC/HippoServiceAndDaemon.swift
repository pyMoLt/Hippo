import Foundation
import Darwin
import PDFKit
import HippoCore
import HippoEmbedders
import HippoVision
import HippoAudio

// MARK: - IPC Protocol Payloads

public enum IPCRequestAction: String, Codable, Sendable {
    case status
    case search
    case figures
    case pageFigures
    case expand
    case documentOverview
    case indexPDF
    case indexFolder
    case switchEngine
    case setScope
    case benchmark
    case readPages
}

public struct PageTextPayload: Codable, Sendable {
    public var documentID: String
    public var documentTitle: String
    public var documentPath: String
    public var pageCount: Int
    public var pages: [PageText]

    public struct PageText: Codable, Sendable {
        public var page: Int
        public var text: String
        public init(page: Int, text: String) {
            self.page = page
            self.text = text
        }
    }

    public init(documentID: String, documentTitle: String, documentPath: String, pageCount: Int, pages: [PageText]) {
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.documentPath = documentPath
        self.pageCount = pageCount
        self.pages = pages
    }
}

public struct IPCRequest: Codable, Sendable {
    /// More hits would keep the search busy for minutes, and other callers with it.
    public static let maximumHits = 100

    /// What the caller typed, with values that can be searched for.
    var withinLimits: IPCRequest {
        var request = self
        request.topK = topK.map { max(1, min(Self.maximumHits, $0)) }
        request.scope = scope?.withOrderedPages
        return request
    }

    public var action: IPCRequestAction
    public var source: String // "cli" or "mcp"
    public var query: String?
    public var scope: ScopeFilter?
    public var contextChunks: Int?
    public var includeFigures: Bool?
    public var content: SearchContentMode?
    public var topK: Int?
    public var chunkID: String?
    public var beforeChunks: Int?
    public var afterChunks: Int?
    public var documentQuery: String?
    public var pageNumber: Int?
    public var cropIfMissing: Bool?
    public var path: String?
    public var collectionID: String?
    public var collectionName: String?
    public var engine: EngineKind?
    public var force: Bool?

    public var chunkGranularity: String?
    public var maxCharsPerChunk: Int?
    public var minScore: Double?
    /// "de" or "en": the language of the tool that asks. Nil: that of the app.
    public var language: String?

    public init(
        action: IPCRequestAction,
        source: String = "cli",
        query: String? = nil,
        scope: ScopeFilter? = nil,
        contextChunks: Int? = nil,
        includeFigures: Bool? = nil,
        content: SearchContentMode? = nil,
        topK: Int? = nil,
        chunkID: String? = nil,
        beforeChunks: Int? = nil,
        afterChunks: Int? = nil,
        documentQuery: String? = nil,
        pageNumber: Int? = nil,
        cropIfMissing: Bool? = nil,
        path: String? = nil,
        collectionID: String? = nil,
        collectionName: String? = nil,
        engine: EngineKind? = nil,
        force: Bool? = nil,
        chunkGranularity: String? = nil,
        maxCharsPerChunk: Int? = nil,
        minScore: Double? = nil
    ) {
        self.force = force
        self.action = action
        self.source = source
        self.query = query
        self.scope = scope
        self.contextChunks = contextChunks
        self.includeFigures = includeFigures
        self.content = content
        self.topK = topK
        self.chunkID = chunkID
        self.beforeChunks = beforeChunks
        self.afterChunks = afterChunks
        self.documentQuery = documentQuery
        self.pageNumber = pageNumber
        self.cropIfMissing = cropIfMissing
        self.path = path
        self.collectionID = collectionID
        self.collectionName = collectionName
        self.engine = engine
        self.chunkGranularity = chunkGranularity
        self.maxCharsPerChunk = maxCharsPerChunk
        self.minScore = minScore
    }
}

public struct DaemonStatusPayload: Codable, Sendable {
    public var daemonActive: Bool
    public var socketPath: String
    public var activeEngine: String
    public var activeEngineKind: EngineKind
    public var isTextTowerLoaded: Bool
    public var isVisionTowerLoaded: Bool
    public var memoryMB: Double
    public var activeUIScope: ScopeFilter
    public var enforceUIScopeForAgents: Bool
    public var agentGuidance: String
    public var hierarchy: [LibraryHierarchyModuleNode]
    public var modules: [LibraryModule]
    public var collections: [LibraryCollection]
    public var watchedFolders: [WatchedFolder]
    public var documents: [LibraryDocument]

    public init(
        daemonActive: Bool,
        socketPath: String,
        activeEngine: String,
        activeEngineKind: EngineKind,
        isTextTowerLoaded: Bool,
        isVisionTowerLoaded: Bool,
        memoryMB: Double,
        activeUIScope: ScopeFilter,
        enforceUIScopeForAgents: Bool,
        agentGuidance: String,
        hierarchy: [LibraryHierarchyModuleNode],
        modules: [LibraryModule],
        collections: [LibraryCollection],
        watchedFolders: [WatchedFolder],
        documents: [LibraryDocument]
    ) {
        self.daemonActive = daemonActive
        self.socketPath = socketPath
        self.activeEngine = activeEngine
        self.activeEngineKind = activeEngineKind
        self.isTextTowerLoaded = isTextTowerLoaded
        self.isVisionTowerLoaded = isVisionTowerLoaded
        self.memoryMB = memoryMB
        self.activeUIScope = activeUIScope
        self.enforceUIScopeForAgents = enforceUIScopeForAgents
        self.agentGuidance = agentGuidance
        self.hierarchy = hierarchy
        self.modules = modules
        self.collections = collections
        self.watchedFolders = watchedFolders
        self.documents = documents
    }
}

public struct IPCResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var status: DaemonStatusPayload?
    public var searchResponse: SearchResponsePayload?
    public var figureResponse: FigureSearchResponsePayload?
    public var expandedItem: SearchResultItem?
    public var documentOverview: DocumentOverviewPayload?
    public var indexedDocument: LibraryDocument?
    public var benchmarkReport: EngineBenchmarkReport?
    public var pageText: PageTextPayload?

    public init(
        ok: Bool,
        error: String? = nil,
        status: DaemonStatusPayload? = nil,
        searchResponse: SearchResponsePayload? = nil,
        figureResponse: FigureSearchResponsePayload? = nil,
        expandedItem: SearchResultItem? = nil,
        documentOverview: DocumentOverviewPayload? = nil,
        indexedDocument: LibraryDocument? = nil,
        benchmarkReport: EngineBenchmarkReport? = nil,
        pageText: PageTextPayload? = nil
    ) {
        self.ok = ok
        self.error = error
        self.status = status
        self.searchResponse = searchResponse
        self.figureResponse = figureResponse
        self.expandedItem = expandedItem
        self.documentOverview = documentOverview
        self.indexedDocument = indexedDocument
        self.benchmarkReport = benchmarkReport
        self.pageText = pageText
    }
}

// MARK: - Core Orchestration Service

public actor HippoService {
    nonisolated public let db: HippoDatabase
    private let llamaBackend: LlamaCppMetalBackend
    private let mlxBackend: MLXSwiftBackend
    private let coreMLBackend: CoreMLEmbeddingGemmaBackend
    /// First load of a Core ML model in this process, see `coreMLEngineForQuery`.
    private var coreMLFirstLoads: [String: Task<(any EmbeddingBackend)?, any Error>] = [:]
    private var coreMLReadyFamilies: Set<String> = []
    private var lastIdleUnload = Date.distantPast
    public private(set) var activeEngineKind: EngineKind
    public private(set) var activeUIScope: ScopeFilter = ScopeFilter()
    public private(set) var enforceUIScopeForAgents: Bool = true
    private var lastActivityDate: Date = Date()
    private var lastVisionActivityDate: Date = .distantPast
    private var lastRerankerActivityDate: Date = .distantPast
    private var lastAudioActivityDate: Date = .distantPast
    private var neuralReranker: (any CrossEncoderReranking)?
    /// Model id and energy profile the loaded reranker was built for (a change reloads it).
    private var neuralRerankerKey: String?
    /// Engine of a catalogue text model (llama.cpp GGUF); one at a time.
    private var catalogEngine: LlamaCppMetalBackend?
    private var lastSearchEngine: String?
    /// Engine of a catalogue Core ML text model (Jina nano, Granite 311M/97M, etc.); one at a time.
    private var catalogCoreMLEngine: CoreMLTextEmbeddingBackend?
    /// Native MLX vision+text specialist engine for Mistral Multimodal Embed 1B (Clipstral).
    private var clipstralEngine: ClipstralMLXBackend?
    /// Turbo mode overlaps documents: while the GPU embeds document N, the next document is already analysed
    /// (rendering + Vision OCR, which run on CPU and Neural Engine). Keyed by standardized path.
    private var prefetched: [String: (id: String, task: Task<ExtractedDocumentPackage, Error>)] = [:]

    public init(
        database: HippoDatabase? = nil,
        defaultEngine: EngineKind = .llamaMetal
    ) throws {
        FluidAudioASRBridge.register()
        HippoTTSBridge.register()
        self.db = try database ?? HippoDatabase()
        self.llamaBackend = LlamaCppMetalBackend()
        self.mlxBackend = MLXSwiftBackend()
        self.coreMLBackend = CoreMLEmbeddingGemmaBackend()
        self.activeEngineKind = defaultEngine
    }

    public func updateUIScope(_ scope: ScopeFilter, enforceForAgents: Bool? = nil) {
        self.activeUIScope = scope
        if let enforceForAgents {
            self.enforceUIScopeForAgents = enforceForAgents
        }
    }

    /// Resolves which part of the library a CLI/MCP request searches:
    /// explicit filters win; `use_ui_selection=true` uses the app's checkbox selection (optionally with a page range);
    /// without filters the app selection is used when "sync with CLI & MCP" is enabled; otherwise everything.
    public func resolveEffectiveScope(_ requested: ScopeFilter?) -> ScopeFilter {
        scopeToSearch(requested).withOrderedPages
    }

    private func scopeToSearch(_ requested: ScopeFilter?) -> ScopeFilter {
        if let req = requested {
            if req.useUISelection == true {
                var ui = activeUIScope
                ui.pageStart = req.pageStart ?? ui.pageStart
                ui.pageEnd = req.pageEnd ?? ui.pageEnd
                ui.useUISelection = true
                return ui
            }
            if !req.isEmpty {
                return req
            }
            if req.useUISelection == false {
                return ScopeFilter()
            }
        }
        if enforceUIScopeForAgents && !activeUIScope.isEmpty {
            return activeUIScope
        }
        return ScopeFilter()
    }

    public func setEngine(_ kind: EngineKind) async throws {
        _ = try await ensureExclusiveEngine(kind)
    }

    private enum ResidentSlot: Equatable {
        case llamaEG2
        case mlxEG2
        case coreMLEG2
        case catalogLlama(String)
        case catalogCoreML(String)
        case clipstral
        case dual(llamaID: String, coreMLID: String)
    }

    private func unloadIfLoaded(_ backend: any EmbeddingBackend) async {
        let textLoaded = await backend.isTextLoaded
        let visionLoaded = await backend.isVisionLoaded
        if textLoaded || visionLoaded {
            await backend.unloadAll()
        }
    }

    /// Unloads all previously resident embedding engines except `keeping` when `unloadBeforeSwitchingModel` is enabled,
    /// preventing multiple models from stacking in Unified Memory.
    private func unloadOtherEmbeddingEngines(keeping: ResidentSlot) async {
        guard HippoSettingsManager.shared.settings.unloadBeforeSwitchingModel else { return }
        switch keeping {
        case .llamaEG2:
            await unloadIfLoaded(mlxBackend)
            await unloadIfLoaded(coreMLBackend)
            if catalogEngine != nil { await catalogEngine?.unloadAll(); catalogEngine = nil }
            if catalogCoreMLEngine != nil { await catalogCoreMLEngine?.unloadAll(); catalogCoreMLEngine = nil }
        case .mlxEG2:
            await unloadIfLoaded(llamaBackend)
            await unloadIfLoaded(coreMLBackend)
            if catalogEngine != nil { await catalogEngine?.unloadAll(); catalogEngine = nil }
            if catalogCoreMLEngine != nil { await catalogCoreMLEngine?.unloadAll(); catalogCoreMLEngine = nil }
        case .coreMLEG2:
            await unloadIfLoaded(llamaBackend)
            await unloadIfLoaded(mlxBackend)
            if catalogEngine != nil { await catalogEngine?.unloadAll(); catalogEngine = nil }
            if catalogCoreMLEngine != nil { await catalogCoreMLEngine?.unloadAll(); catalogCoreMLEngine = nil }
        case .catalogLlama(let id):
            await unloadIfLoaded(llamaBackend)
            await unloadIfLoaded(mlxBackend)
            await unloadIfLoaded(coreMLBackend)
            if catalogCoreMLEngine != nil { await catalogCoreMLEngine?.unloadAll(); catalogCoreMLEngine = nil }
            if let existing = catalogEngine, existing.profile.modelID != id {
                await existing.unloadAll()
                catalogEngine = nil
            }
        case .catalogCoreML(let id):
            await unloadIfLoaded(llamaBackend)
            await unloadIfLoaded(mlxBackend)
            await unloadIfLoaded(coreMLBackend)
            if catalogEngine != nil { await catalogEngine?.unloadAll(); catalogEngine = nil }
            if clipstralEngine != nil { await clipstralEngine?.unloadAll(); clipstralEngine = nil }
            if let existing = catalogCoreMLEngine, existing.spec.modelID != id {
                await existing.unloadAll()
                catalogCoreMLEngine = nil
            }
        case .clipstral:
            await unloadIfLoaded(llamaBackend)
            await unloadIfLoaded(mlxBackend)
            await unloadIfLoaded(coreMLBackend)
            if catalogEngine != nil { await catalogEngine?.unloadAll(); catalogEngine = nil }
            if catalogCoreMLEngine != nil { await catalogCoreMLEngine?.unloadAll(); catalogCoreMLEngine = nil }
        case .dual(let llamaID, let coreMLID):
            await unloadIfLoaded(mlxBackend)
            if llamaID != VectorSpace.legacyModelID {
                await unloadIfLoaded(llamaBackend)
            }
            if coreMLID != "embeddinggemma-2-coreml" {
                await unloadIfLoaded(coreMLBackend)
            }
            if let existing = catalogEngine, existing.profile.modelID != llamaID {
                await existing.unloadAll()
                catalogEngine = nil
            }
            if let existing = catalogCoreMLEngine, existing.spec.modelID != coreMLID {
                await existing.unloadAll()
                catalogCoreMLEngine = nil
            }
        }
    }

    @discardableResult
    private func ensureExclusiveEngine(_ kind: EngineKind) async throws -> any EmbeddingBackend {
        if activeEngineKind != kind {
            activeEngineKind = kind
        }
        switch kind {
        case .llamaMetal:
            await unloadOtherEmbeddingEngines(keeping: .llamaEG2)
            try await llamaBackend.loadTextTowerOnly()
            return llamaBackend
        case .mlxSwift:
            await unloadOtherEmbeddingEngines(keeping: .mlxEG2)
            try await mlxBackend.loadTextTowerOnly()
            return mlxBackend
        case .coreML:
            await unloadOtherEmbeddingEngines(keeping: .coreMLEG2)
            try await coreMLBackend.loadTextTowerOnly()
            return coreMLBackend
        }
    }

    public var currentBackend: any EmbeddingBackend {
        switch activeEngineKind {
        case .llamaMetal: return llamaBackend
        case .mlxSwift: return mlxBackend
        case .coreML: return coreMLBackend
        }
    }

    /// Loads the Core ML / ANE backend for a vector space family (EmbeddingGemma 2 or generic multi-function Core ML catalog models).
    private func loadCoreMLEngine(forFamilyID familyID: String, exclusive: Bool = true) async throws -> (any EmbeddingBackend)? {
        if familyID == VectorSpace.legacyModelID {
            guard CoreMLEmbeddingGemmaBackend.isAvailable() else { return nil }
            if exclusive { await unloadOtherEmbeddingEngines(keeping: .coreMLEG2) }
            try await coreMLBackend.loadTextTowerOnly()
            return coreMLBackend
        }
        guard let coreDesc = ModelCatalog.coreMLCounterpart(for: familyID),
              ModelStore.isInstalled(coreDesc),
              let spec = CoreMLTextEmbeddingSpec.forDescriptor(coreDesc) else {
            return nil
        }
        if exclusive { await unloadOtherEmbeddingEngines(keeping: .catalogCoreML(coreDesc.id)) }
        if let existing = catalogCoreMLEngine, existing.spec.modelID == coreDesc.id {
            try await existing.loadTextTowerOnly()
            return existing
        }
        await catalogCoreMLEngine?.unloadAll()
        let engine = CoreMLTextEmbeddingBackend(spec: spec)
        try await engine.loadTextTowerOnly()
        catalogCoreMLEngine = engine
        return engine
    }

    /// After an update of the app or of macOS, the Neural Engine compiles the model once more, which takes about a minute.
    /// The first question does not wait for that: llama.cpp answers it (same model, same vectors) while Core ML goes on.
    private func coreMLEngineForQuery(familyID: String, maySubstitute: Bool) async throws -> (any EmbeddingBackend)? {
        guard maySubstitute, !coreMLReadyFamilies.contains(familyID), ggufIsInstalled(forFamilyID: familyID) else {
            return try await loadCoreMLEngine(forFamilyID: familyID)
        }
        let load = coreMLFirstLoads[familyID] ?? Task { try await self.finishFirstCoreMLLoad(familyID: familyID) }
        coreMLFirstLoads[familyID] = load
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline, coreMLFirstLoads[familyID] != nil { try await Task.sleep(for: .milliseconds(20)) }
        guard coreMLFirstLoads[familyID] == nil else {
            return try await loadGGUFEngine(forFamilyID: familyID, override: .llamaMetal, exclusive: false)
        }
        return try await load.value
    }

    private func finishFirstCoreMLLoad(familyID: String) async throws -> (any EmbeddingBackend)? {
        defer { coreMLFirstLoads[familyID] = nil }
        let engine = try await loadCoreMLEngine(forFamilyID: familyID, exclusive: false)
        coreMLReadyFamilies.insert(familyID)
        // Loading may take longer than the idle time; it counts as activity, or the model would never be unloaded.
        lastActivityDate = Date()
        return engine
    }

    private func ggufIsInstalled(forFamilyID familyID: String) -> Bool {
        if familyID == VectorSpace.legacyModelID { return HippoModelDownloader.checkEmbeddingGemmaStatus().isReady }
        return (ModelCatalog.ggufCounterpart(for: familyID) ?? ModelCatalog.model(id: familyID)).map { $0.runtime == .llamaGGUF && ModelStore.isInstalled($0) } ?? false
    }

    /// Loads the llama.cpp Metal GGUF backend for a vector space family.
    private func loadGGUFEngine(forFamilyID familyID: String, override: EngineKind? = nil, exclusive: Bool = true) async throws -> any EmbeddingBackend {
        if familyID == VectorSpace.legacyModelID {
            let kind = (override == .mlxSwift || (override == nil && activeEngineKind == .mlxSwift)) ? EngineKind.mlxSwift : .llamaMetal
            if exclusive {
                return try await ensureExclusiveEngine(kind)
            }
            if kind == .mlxSwift {
                try await mlxBackend.loadTextTowerOnly()
                return mlxBackend
            }
            try await llamaBackend.loadTextTowerOnly()
            return llamaBackend
        }
        let descriptor = ModelCatalog.ggufCounterpart(for: familyID) ?? ModelCatalog.model(id: familyID)
        guard let descriptor, descriptor.runtime == .llamaGGUF else {
            throw EmbedderError.modelNotFound("Kein GGUF-Modell für \(familyID) im Katalog.")
        }
        guard ModelStore.isInstalled(descriptor) else {
            throw EmbedderError.modelNotFound("\(descriptor.name) ist nicht geladen – bitte unter Modelle herunterladen.")
        }
        if exclusive { await unloadOtherEmbeddingEngines(keeping: .catalogLlama(descriptor.id)) }
        if let engine = catalogEngine, engine.profile.modelID == descriptor.id {
            try await engine.loadTextTowerOnly()
            return engine
        }
        await catalogEngine?.unloadAll()
        let engine = LlamaCppMetalBackend(profile: LlamaEmbeddingProfile(descriptor: descriptor))
        try await engine.loadTextTowerOnly()
        catalogEngine = engine
        return engine
    }

    private func loadClipstralEngine(exclusive: Bool = true) async throws -> ClipstralMLXBackend {
        if exclusive { await unloadOtherEmbeddingEngines(keeping: .clipstral) }
        if let existing = clipstralEngine {
            try await existing.loadVisionTower()
            return existing
        }
        let engine = ClipstralMLXBackend()
        try await engine.loadVisionTower()
        clipstralEngine = engine
        return engine
    }

    /// Text engine of a vector space: respects GGUF, MLX, and Core ML variants (unloading previous models first when enabled).
    public func textEngine(for space: VectorSpace, override: EngineKind? = nil) async throws -> any EmbeddingBackend {
        let familyID = ModelCatalog.model(id: space.modelID)?.effectiveVectorModelID ?? space.modelID
        if familyID == "mistral-multimodal-embed-1b" {
            return try await loadClipstralEngine()
        }
        if override == .coreML {
            if let core = try await loadCoreMLEngine(forFamilyID: familyID) { return core }
            if !HippoSettingsManager.shared.settings.allowCoreMLFallbackToLlama {
                throw EmbedderError.modelNotFound("Core ML Modell für \(familyID) ist nicht installiert.")
            }
        }
        // If only the Core ML variant of this family is installed, run it directly.
        if let desc = ModelCatalog.model(id: space.modelID), desc.runtime == .coreML,
           let core = try await loadCoreMLEngine(forFamilyID: familyID) {
            return core
        }
        do {
            return try await loadGGUFEngine(forFamilyID: familyID, override: override)
        } catch {
            if let core = try? await loadCoreMLEngine(forFamilyID: familyID) {
                return core
            }
            throw error
        }
    }

    /// Text engine for search queries: honors per-energy-mode engine preference, preferring Core ML / Apple Neural Engine
    /// (~2.2–2.5 ms, 0% GPU) in Standard mode when installed, with clean fallback to llama.cpp/MLX.
    public func queryEngine(for space: VectorSpace, override: EngineKind? = nil) async throws -> any EmbeddingBackend {
        lastActivityDate = Date()
        let settings = HippoSettingsManager.shared.settings
        let energy = PowerManager.shared.effectiveProfile(settings: settings)
        let familyID = ModelCatalog.model(id: space.modelID)?.effectiveVectorModelID ?? space.modelID
        let pref = settings.preferredEngine(for: energy.tier)

        if let override {
            return try await textEngine(for: space, override: override)
        }

        let wantCoreML: Bool = {
            switch pref {
            case .coreML: return true
            case .llamaMetal, .mlxSwift: return false
            case .automatic, .dualGPUAndANE: return settings.preferNeuralEngine
            }
        }()

        if wantCoreML {
            do {
                if let core = try await coreMLEngineForQuery(familyID: familyID, maySubstitute: settings.allowCoreMLFallbackToLlama) {
                    return core
                }
            } catch {
                if !settings.allowCoreMLFallbackToLlama { throw error }
            }
        }
        if pref == .mlxSwift, familyID == VectorSpace.legacyModelID {
            return try await ensureExclusiveEngine(.mlxSwift)
        }
        return try await textEngine(for: space, override: pref == .llamaMetal ? .llamaMetal : nil)
    }

    /// Text engine for document indexing: respects per-energy-mode engine preference (`Standard`: ANE in Saver mode,
    /// llama.cpp Metal in Balanced/Maximum, or Core ML if only Core ML is installed).
    public func indexingTextEngine(for space: VectorSpace, override: EngineKind? = nil) async throws -> any EmbeddingBackend {
        lastActivityDate = Date()
        let settings = HippoSettingsManager.shared.settings
        let energy = PowerManager.shared.effectiveProfile(settings: settings)
        let familyID = ModelCatalog.model(id: space.modelID)?.effectiveVectorModelID ?? space.modelID
        let pref = settings.preferredEngine(for: energy.tier)

        if let override {
            return try await textEngine(for: space, override: override)
        }

        let wantCoreML: Bool = {
            switch pref {
            case .coreML: return true
            case .llamaMetal, .mlxSwift, .dualGPUAndANE: return false
            case .automatic: return settings.preferNeuralEngine && energy.preferANEForIndexing
            }
        }()

        if wantCoreML {
            do {
                if let core = try await loadCoreMLEngine(forFamilyID: familyID) {
                    return core
                }
            } catch {
                if !settings.allowCoreMLFallbackToLlama { throw error }
            }
        }
        if pref == .mlxSwift, familyID == VectorSpace.legacyModelID {
            return try await ensureExclusiveEngine(.mlxSwift)
        }
        return try await textEngine(for: space, override: pref == .llamaMetal ? .llamaMetal : nil)
    }

    /// Resolves simultaneous GPU (llama.cpp Metal) + ANE (Core ML) engines for Maximum-mode dual-accelerator bulk indexing
    /// when both variants of the same vector family are installed.
    private func dualIndexingEngines(for space: VectorSpace) async -> (gpu: any EmbeddingBackend, ane: any EmbeddingBackend)? {
        let settings = HippoSettingsManager.shared.settings
        let energy = PowerManager.shared.effectiveProfile(settings: settings)
        let pref = settings.preferredEngine(for: energy.tier)
        let allowDual = (pref == .dualGPUAndANE) || (pref == .automatic && energy.enableDualGPUAndANE && settings.preferNeuralEngine)
        guard allowDual else { return nil }

        let familyID = ModelCatalog.model(id: space.modelID)?.effectiveVectorModelID ?? space.modelID
        let coreID = ModelCatalog.coreMLCounterpart(for: familyID)?.id ?? (familyID == VectorSpace.legacyModelID ? "embeddinggemma-2-coreml" : nil)
        guard let coreID else { return nil }

        // Check both GGUF and Core ML are actually present before loading both accelerators.
        let hasCoreML: Bool
        if familyID == VectorSpace.legacyModelID {
            hasCoreML = CoreMLEmbeddingGemmaBackend.isAvailable()
        } else if let coreDesc = ModelCatalog.model(id: coreID) {
            hasCoreML = ModelStore.isInstalled(coreDesc)
        } else {
            hasCoreML = false
        }
        let hasGGUF: Bool
        if familyID == VectorSpace.legacyModelID {
            hasGGUF = HippoModelDownloader.checkEmbeddingGemmaStatus().isReady
        } else if let ggufDesc = ModelCatalog.ggufCounterpart(for: familyID) {
            hasGGUF = ModelStore.isInstalled(ggufDesc)
        } else {
            hasGGUF = false
        }
        guard hasCoreML && hasGGUF else { return nil }

        await unloadOtherEmbeddingEngines(keeping: .dual(llamaID: familyID, coreMLID: coreID))
        guard let gpu = try? await loadGGUFEngine(forFamilyID: familyID, override: .llamaMetal, exclusive: false),
              let ane = try? await loadCoreMLEngine(forFamilyID: familyID, exclusive: false) else {
            return nil
        }
        return (gpu, ane)
    }

    /// Resolves the vision engine for figures and image search: prefers an explicit image model setting (including
    /// Clipstral MLX or Nemotron 1B + mmproj), then the active text space's vision tower, falling back to EmbeddingGemma 2.
    private func resolveImageEngine(for space: VectorSpace, override: EngineKind? = nil) async throws -> (engine: any EmbeddingBackend, modelID: String) {
        lastVisionActivityDate = Date()
        let settings = HippoSettingsManager.shared.settings
        let preferredID = settings.imageEmbeddingModelID ?? space.modelID
        if preferredID == "mistral-multimodal-embed-1b",
           let desc = ModelCatalog.model(id: preferredID),
           ModelStore.isInstalled(desc) {
            let eng = try await loadClipstralEngine(exclusive: false)
            return (eng, desc.id)
        }
        if preferredID != VectorSpace.legacyModelID,
           let desc = ModelCatalog.model(id: preferredID),
           desc.hasGGUFVision,
           ModelStore.isInstalled(desc),
           ModelStore.mmprojURL(of: desc) != nil {
            let eng = try await textEngine(for: VectorSpace(id: VectorSpace.makeID(model: desc.id, dimension: desc.dimension),
                                                            modelID: desc.id, dimension: desc.dimension, inline: false, status: .active),
                                           override: override)
            return (eng, desc.id)
        }
        let eg2 = try await ensureExclusiveEngine(override ?? activeEngineKind)
        return (eg2, VectorSpace.legacyModelID)
    }

    /// Query vector in the image model's space when image vectors come from a partner model (e.g. Clipstral or EG2).
    private func imageQueryVector(_ query: String, space: VectorSpace) async -> [Float]? {
        let settings = HippoSettingsManager.shared.settings
        let preferredID = settings.imageEmbeddingModelID ?? space.modelID
        if preferredID == "mistral-multimodal-embed-1b",
           let desc = ModelCatalog.model(id: preferredID),
           ModelStore.isInstalled(desc),
           let eng = try? await loadClipstralEngine(exclusive: false) {
            return try? await eng.embedQuery(query, dimension: settings.embeddingDimension)
        }
        // When the active text space itself provides the image vectors (e.g. Nemotron 1B + mmproj or EG2),
        // the text query vector is already in the same multimodal space.
        if preferredID == space.modelID,
           let desc = ModelCatalog.model(id: space.modelID),
           desc.hasGGUFVision,
           ModelStore.mmprojURL(of: desc) != nil {
            return nil
        }
        guard space.modelID != VectorSpace.legacyModelID, HippoModelDownloader.checkEmbeddingGemmaStatus().isReady else { return nil }
        guard let engine = try? await ensureExclusiveEngine(activeEngineKind) else { return nil }
        return try? await engine.embedQuery(query, dimension: HippoSettingsManager.shared.settings.embeddingDimension)
    }

    // MARK: - Vector spaces (model switch)

    public func vectorSpaces() throws -> [VectorSpace] { try db.vectorSpaces() }
    public func activeVectorSpace() throws -> VectorSpace { try db.activeVectorSpace() }
    public func vectorProgress(spaceID: String) throws -> VectorSpaceProgress { try db.vectorProgress(spaceID: spaceID) }
    /// Looks once at the pages of PDFs that were indexed before slides were recognised by their shape.
    /// Nothing is indexed again. Returns the number of slide decks found.
    public nonisolated func completeDocumentShapes() async -> Int {
        var found = 0
        for document in (try? db.documentsWithoutShape()) ?? [] {
            guard !Task.isCancelled else { break }
            guard let isSlideDeck = SlideDeckDetector.isSlideDeck(at: document.path) else { continue }
            try? db.setSlideDeck(isSlideDeck, documentID: document.id)
            if isSlideDeck { found += 1 }
        }
        return found
    }

    @discardableResult public func deleteVectorSpace(id: String) throws -> Bool { try db.deleteVectorSpace(id: id) }

    /// Builds (or completes) the space of `modelID` from the stored texts – no PDF is read again – and makes it the
    /// search space when every chunk and figure has its vector. Searches keep using the old space until then.
    /// Resumable: only missing vectors are computed, so a cancelled run continues where it stopped.
    @discardableResult
    public func buildVectorSpace(modelID: String, progress: (@Sendable (VectorSpaceProgress) -> Void)? = nil) async throws -> VectorSpace {
        let settings = HippoSettingsManager.shared.settings
        let canonicalID = ModelCatalog.model(id: modelID)?.effectiveVectorModelID ?? modelID
        let dimension: Int
        if canonicalID == VectorSpace.legacyModelID {
            dimension = settings.embeddingDimension.rawValue
        } else {
            guard let descriptor = ModelCatalog.model(id: canonicalID) ?? ModelCatalog.model(id: modelID) else {
                throw EmbedderError.modelNotFound(modelID)
            }
            dimension = descriptor.dimension
        }
        let space = try db.ensureVectorSpace(modelID: canonicalID, dimension: dimension)
        let dual = await dualIndexingEngines(for: space)
        let singleEngine: (any EmbeddingBackend)? = dual == nil ? try await indexingTextEngine(for: space) : nil
        progress?(try db.vectorProgress(spaceID: space.id))
        while true {
            try Task.checkCancellation()
            let energy = PowerManager.shared.effectiveProfile()
            let batchSize = dual != nil ? max(energy.embedBatchChunks, 128) : energy.embedBatchChunks
            let pending = try db.chunksMissingVectors(spaceID: space.id, inline: space.inline, limit: batchSize)
            guard !pending.isEmpty else { break }
            let started = Date()
            let inputs = pending.map { (title: Optional($0.title), body: $0.body) }
            let vectors: [[Float]]
            if let dual, inputs.count >= 12 {
                // Dynamic Work-Stealing Dual-Accelerator Indexing: GPU (llama.cpp) and ANE (Core ML) pull slices
                // from a shared queue concurrently so neither accelerator waits on the other on any Mac/model.
                actor WorkQueue {
                    private var cursor = 0
                    private let total: Int
                    init(total: Int) { self.total = total }
                    func nextSlice(maxCount: Int) -> Range<Int>? {
                        guard cursor < total else { return nil }
                        let start = cursor
                        let end = min(total, start + maxCount)
                        cursor = end
                        return start..<end
                    }
                }
                let queue = WorkQueue(total: inputs.count)
                let dim = settings.embeddingDimension
                let gpu = dual.gpu
                let ane = dual.ane
                var merged = [[Float]](repeating: [], count: inputs.count)
                try await withThrowingTaskGroup(of: [(Int, [Float])].self) { group in
                    group.addTask(priority: .userInitiated) {
                        var out: [(Int, [Float])] = []
                        while let range = await queue.nextSlice(maxCount: 32) {
                            let vecs = try await gpu.embedDocuments(Array(inputs[range]), dimension: dim)
                            for (offset, v) in vecs.enumerated() { out.append((range.lowerBound + offset, v)) }
                        }
                        return out
                    }
                    group.addTask(priority: .userInitiated) {
                        var out: [(Int, [Float])] = []
                        while let range = await queue.nextSlice(maxCount: 16) {
                            let vecs = try await ane.embedDocuments(Array(inputs[range]), dimension: dim)
                            for (offset, v) in vecs.enumerated() { out.append((range.lowerBound + offset, v)) }
                        }
                        return out
                    }
                    for try await shard in group {
                        for (idx, vec) in shard { merged[idx] = vec }
                    }
                }
                vectors = merged
            } else if let engine = dual?.gpu ?? singleEngine {
                vectors = try await engine.embedDocuments(inputs, dimension: settings.embeddingDimension)
            } else {
                throw EmbedderError.initializationFailed("Keine Embedding-Engine verfügbar")
            }
            try db.storeChunkVectors(zip(pending, vectors).map { ($0.0.id, $0.1) }, space: space)
            progress?(try db.vectorProgress(spaceID: space.id))
            lastActivityDate = Date()
            await PowerManager.shared.applyDutyCycle(afterWork: Date().timeIntervalSince(started))
        }
        let figEngine = dual?.gpu ?? singleEngine
        while let engine = figEngine {
            try Task.checkCancellation()
            let batchSize = PowerManager.shared.effectiveProfile().embedBatchChunks
            let pending = try db.figuresMissingVectors(spaceID: space.id, inline: space.inline, limit: batchSize)
            guard !pending.isEmpty else { break }
            let vectors = try await engine.embedDocuments(pending.map { (title: Optional($0.title), body: $0.body) },
                                                          dimension: settings.embeddingDimension)
            try db.storeFigureVectors(zip(pending, vectors).map { ($0.0.id, $0.1) }, space: space)
            progress?(try db.vectorProgress(spaceID: space.id))
            lastActivityDate = Date()
        }
        if try db.activeVectorSpace().id != space.id {
            try db.activateVectorSpace(id: space.id)
        }
        return try db.vectorSpace(id: space.id) ?? space
    }

    public func warmUpTextDaemon() async throws {
        lastActivityDate = Date()
        _ = try await ensureExclusiveEngine(activeEngineKind)
        // The first search would otherwise load all vectors (~1 s for 30 000 passages).
        let db = self.db
        Task.detached(priority: .utility) {
            if let space = try? db.activeVectorSpace() { _ = try? db.vectorIndex(for: space) }
        }
    }

    /// Unloads vision, reranker, audio transcription, and text models on separate idle schedules per energy tier,
    /// freeing GPU memory promptly while keeping fast queries warm when appropriate.
    /// True when everything has just been unloaded: the moment to give back what the views have cached.
    @discardableResult
    public func checkAndPerformIdleCleanup() async -> Bool {
        let settings = HippoSettingsManager.shared.settings
        let energy = PowerManager.shared.effectiveProfile(settings: settings)
        let now = Date()

        // 1. Vision / mmproj tower unloads first (saves ~800 MB immediately after import / image search).
        if now.timeIntervalSince(lastVisionActivityDate) >= energy.visionIdleTimeoutSeconds {
            let llamaVis = await llamaBackend.isVisionLoaded
            let mlxVis = await mlxBackend.isVisionLoaded
            let catVis: Bool
            if let cat = catalogEngine { catVis = await cat.isVisionLoaded } else { catVis = false }
            if llamaVis || mlxVis || catVis {
                await unloadVisionTowerIfLoaded()
            }
        }

        // 2. Reranker unloads independently (saves 560 MB–2.5 GB while leaving fast search ready).
        if neuralReranker != nil, now.timeIntervalSince(lastRerankerActivityDate) >= energy.rerankerIdleTimeoutSeconds {
            await unloadNeuralReranker()
        }

        // 3. Audio transcription model unloads quickly after lecture import finishes.
        if now.timeIntervalSince(lastAudioActivityDate) >= energy.audioIdleTimeoutSeconds {
            await AudioTranscriptionService.shared.unload()
        }

        // 4. Text / Core ML embedding engines unload according to idleMemoryMode & timeout.
        guard settings.idleMemoryMode == .aggressiveUnloadOnIdle else { return false }
        let lastUse = max(lastActivityDate, db.lastVectorIndexUse)
        // Once for every idle phase, not every 30 seconds.
        if now.timeIntervalSince(lastUse) >= Double(settings.idleTimeoutMinutes * 60), lastIdleUnload < lastUse {
            lastIdleUnload = now
            let llamaText = await llamaBackend.isTextLoaded
            let llamaVis = await llamaBackend.isVisionLoaded
            let mlxText = await mlxBackend.isTextLoaded
            let mlxVis = await mlxBackend.isVisionLoaded
            if llamaText || llamaVis || mlxText || mlxVis {
                await llamaBackend.unloadAll()
                await mlxBackend.unloadAll()
            }
            if await coreMLBackend.isTextLoaded {
                await coreMLBackend.unloadAll()
            }
            await unloadNeuralReranker()
            await catalogEngine?.unloadAll()
            await catalogCoreMLEngine?.unloadAll()
            await clipstralEngine?.unloadAll()
            await AudioTranscriptionService.shared.unload()
            await HippoLLMService.shared.unloadCoreAIModel()
            db.clearVectorIndexCache()
            GraphRAGStore.shared.clearCache()
            TreeRAGStore.shared.clearCache()
            Self.returnFreedMemory()
            return true
        }
        return false
    }

    /// Unloading frees memory inside the app; malloc keeps the empty pages until it is asked to hand them back.
    /// Metal and Core ML let go of their buffers a moment later, so it is asked twice.
    static func returnFreedMemory() {
        malloc_zone_pressure_relief(nil, 0)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { malloc_zone_pressure_relief(nil, 0) }
    }

    /// Unloads all models from Unified Memory / GPU, resets runtime state, and checkpoints SQLite WAL.
    public func shutdown() async {
        await unloadNeuralReranker()
        await llamaBackend.unloadAll()
        await mlxBackend.unloadAll()
        await coreMLBackend.unloadAll()
        await catalogEngine?.unloadAll()
        await catalogCoreMLEngine?.unloadAll()
        await clipstralEngine?.unloadAll()
        await AudioTranscriptionService.shared.unload()
        await HippoLLMService.shared.unloadCoreAIModel()
        db.clearVectorIndexCache()
        GraphRAGStore.shared.clearCache()
        TreeRAGStore.shared.clearCache()
        activeUIScope = ScopeFilter()
        db.checkpointWAL()
    }

    /// Unloads the Vision/mmproj tower after a batch import finishes while keeping the fast text tower ready.
    public func unloadVisionTowerIfLoaded() async {
        await llamaBackend.unloadVisionTower()
        await mlxBackend.unloadVisionTower()
        await catalogEngine?.unloadVisionTower()
    }

    /// Unloads resident local speech recognition models when an import batch finishes (respects `unloadTranscriberImmediately`).
    public func finishAudioImportBatch() async {
        await AudioTranscriptionService.shared.finishSession()
    }

    // MARK: - Indexing Pipeline (PDF + Vision Figure Cropping + Dual Embeddings)

    public func indexPDF(
        at fileURL: URL,
        collectionID: String,
        folderID: String? = nil,
        engineKind: EngineKind? = nil,
        force: Bool = false,
        keepVisionLoaded: Bool = false,
        prefetchNext: (url: URL, collectionID: String, folderID: String?)? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> LibraryDocument {
        let stdPath = (fileURL.path as NSString).standardizingPath
        // Analysis prepared while the previous document was being embedded (Turbo). Discarded if this call returns
        // early (unchanged, duplicate, moved) or fails before using it.
        let pre = prefetched.removeValue(forKey: stdPath)
        var usedPrefetch = false
        defer { if let pre, !usedPrefetch { Self.discard(pre, ownedByIndexedDocument: isIndexedDocument(pre.id)) } }
        let cancelGen = PowerManager.shared.currentCancelGeneration
        PowerManager.shared.clearCancelledDocument(path: stdPath)
        try await PowerManager.shared.waitUntilIndexingAllowedAsync(generation: cancelGen, path: stdPath, progress: progress)

        let fileHash = (try? PDFVisionPipeline.computeSHA256(of: fileURL)) ?? ""
        let docs = try db.listDocuments()
        var existingID = UUID().uuidString
        var wasAlreadyIndexed = false

        // 1. Check same path
        if let pre { existingID = pre.id }
        if let found = docs.first(where: { ($0.filePath as NSString).standardizingPath == stdPath }) {
            existingID = found.id
            wasAlreadyIndexed = (found.indexStatus == "indexed")
            if !force, found.indexStatus == "indexed", !found.fileHash.isEmpty, !fileHash.isEmpty, fileHash == found.fileHash {
                if found.collectionID != collectionID || found.folderID != folderID {
                    try db.moveDocument(id: found.id, collectionID: collectionID, folderID: folderID)
                    progress?("Verschoben: \(HippoTextSanitizer.displayTitle(found.title))")
                    return try db.listDocuments().first(where: { $0.id == found.id }) ?? found
                }
                progress?("Unverändert, übersprungen: \(HippoTextSanitizer.displayTitle(found.title))")
                return found
            }
        } else if !force {
            // 2. Check duplicate content by SHA-256 hash across the library
            if !fileHash.isEmpty,
               let dup = docs.first(where: { $0.indexStatus == "indexed" && $0.fileHash == fileHash }) {
                let dupStd = (dup.filePath as NSString).standardizingPath
                let dupExists = FileManager.default.fileExists(atPath: dup.filePath)
                let newDepth = stdPath.components(separatedBy: "/").count
                let oldDepth = dupStd.components(separatedBy: "/").count
                if !dupExists || (dup.collectionID == collectionID && newDepth > oldDepth) {
                    try db.updateDocumentFileLocation(
                        id: dup.id, filePath: fileURL.path, fileHash: fileHash,
                        collectionID: collectionID, folderID: folderID
                    )
                    progress?("Duplikat aktualisiert: \(HippoTextSanitizer.displayTitle(dup.title))")
                    return try db.listDocuments().first(where: { $0.id == dup.id }) ?? dup
                }
                progress?("Duplikat übersprungen: \(HippoTextSanitizer.displayTitle(dup.title))")
                return dup
            }

            // 3. Check duplicate article within the same topic (same normalized title + same PDF page count)
            if !DocumentFormats.isAudioOrVideo(fileURL.path) {
                let candidateNormTitle = HippoTextSanitizer.displayTitle(fileURL.deletingPathExtension().lastPathComponent)
                    .precomposedStringWithCanonicalMapping
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let readablePath = DocumentFormats.readablePDFPath(for: fileURL.path)
                let candidatePages = PDFDocument(url: URL(fileURLWithPath: readablePath))?.pageCount ?? 0
                if candidatePages > 0,
                   let dup = docs.first(where: {
                       $0.collectionID == collectionID
                           && $0.indexStatus == "indexed"
                           && $0.pageCount == candidatePages
                           && HippoTextSanitizer.displayTitle($0.title)
                               .precomposedStringWithCanonicalMapping
                               .trimmingCharacters(in: .whitespacesAndNewlines)
                               .lowercased() == candidateNormTitle
                   }) {
                    let dupStd = (dup.filePath as NSString).standardizingPath
                    let newDepth = stdPath.components(separatedBy: "/").count
                    let oldDepth = dupStd.components(separatedBy: "/").count
                    if !FileManager.default.fileExists(atPath: dup.filePath) || newDepth > oldDepth {
                        try db.updateDocumentFileLocation(
                            id: dup.id, filePath: fileURL.path, fileHash: fileHash,
                            collectionID: collectionID, folderID: folderID
                        )
                        progress?("Duplikat aktualisiert: \(HippoTextSanitizer.displayTitle(dup.title))")
                        return try db.listDocuments().first(where: { $0.id == dup.id }) ?? dup
                    }
                    progress?("Duplikat übersprungen: \(HippoTextSanitizer.displayTitle(dup.title))")
                    return dup
                }
            }
        }

        // Audio / Video recordings go through local transcription -> timestamped transcript + text embeddings.
        if DocumentFormats.isAudioOrVideo(fileURL.path) {
            return try await indexAudioOrVideo(
                at: fileURL, documentID: existingID, collectionID: collectionID, folderID: folderID,
                fileHash: fileHash, engineKind: engineKind, cancelGen: cancelGen, keepTranscriberLoaded: keepVisionLoaded, progress: progress
            )
        }

        let docPagesDir = HippoPaths.pagesAssetsDir.appendingPathComponent(existingID, isDirectory: true)
        let docFiguresDir = HippoPaths.figuresAssetsDir.appendingPathComponent(existingID, isDirectory: true)

        do {
            let space = try db.activeVectorSpace()
            let chosenEngine = try await indexingTextEngine(for: space, override: engineKind)
            let resolvedImg = try await resolveImageEngine(for: space, override: engineKind)
            let imageEngine = resolvedImg.engine
            let sameImageSpace = (resolvedImg.modelID == space.modelID)
            // A caption vector of another model must not stand in for a missing image vector.
            let captionAsVisual: ([Float]) -> [Float] = { sameImageSpace ? $0 : [] }
            let eName = space.modelID == VectorSpace.legacyModelID ? await chosenEngine.engineKind.rawValue : space.modelID

            progress?("Starte PDF- & Apple-Vision-Analyse für \(fileURL.lastPathComponent)...")
            // Word, PowerPoint & co. are analysed through their cached PDF rendition; the document keeps the original path.
            var pkg: ExtractedDocumentPackage
            if let pre, pre.id == existingID, let ready = try? await pre.task.value {
                usedPrefetch = true
                pkg = ready
                pkg.document.collectionID = collectionID
                pkg.document.folderID = folderID
                progress?("Vorab analysiert: \(fileURL.lastPathComponent)")
                if ProcessInfo.processInfo.environment["HIPPO_DEBUG_DIR"] != nil {
                    fputs("prefetch-used: \(fileURL.lastPathComponent)\n", stderr)
                }
            } else {
                pkg = try await Self.analyse(fileURL: fileURL, documentID: existingID, collectionID: collectionID,
                                             folderID: folderID, progress: progress)
            }
            // Turbo: the GPU is busy with this document's vectors from here on; analyse the next one meanwhile.
            if let next = prefetchNext, PowerManager.shared.activeThrottlingMode() == .turbo {
                startPrefetch(next.url, collectionID: next.collectionID, folderID: next.folderID)
            }
            pkg.document.engineUsed = eName

            let settings = HippoSettingsManager.shared.settings
            let dim = settings.embeddingDimension

            // 1. Embed Text Chunks in batches so Pause / Cancel / Throttling react immediately
            progress?("Berechne Text-Embeddings (\(pkg.chunks.count) Abschnitte, \(dim.rawValue)D) mit \(await chosenEngine.engineName)...")
            try await chosenEngine.loadTextTowerOnly()
            if !pkg.chunks.isEmpty {
                let batchSize = 16
                var start = 0
                while start < pkg.chunks.count {
                    try await PowerManager.shared.waitUntilIndexingAllowedAsync(generation: cancelGen, path: stdPath, progress: progress)
                    let end = min(pkg.chunks.count, start + batchSize)
                    let sliceInputs = pkg.chunks[start..<end].map {
                        (title: Optional(pkg.document.title), body: "\($0.breadcrumb)\n\($0.content)")
                    }
                    let workStart = Date()
                    let vectors = try await chosenEngine.embedDocuments(sliceInputs, dimension: dim)
                    for i in 0..<min(end - start, vectors.count) {
                        pkg.chunks[start + i].embedding = vectors[i]
                    }
                    start = end
                    if start < pkg.chunks.count {
                        await PowerManager.shared.applyDutyCycle(afterWork: Date().timeIntervalSince(workStart))
                    }
                }
            }

            // 2. Embed cropped figures according to settings.imageVectorMode:
            //    - .adaptive (default): embed full slide/page image for lecture slides/sparse pages (< 900 chars),
            //      and contextual figure crop (bbox + immediate surroundings/caption) for inline figures in scripts/textbooks.
            //    - .fullPage: embed full slide/page image once per page with figures.
            //    - .cropsOnly: embed each cropped figure with its immediate surroundings individually.
            //    - .disabled: caption vector only (Vision tower stays unloaded).
            var finalFigures: [DocumentFigure] = []
            if !pkg.figureCandidates.isEmpty {
                try await PowerManager.shared.waitUntilIndexingAllowedAsync(generation: cancelGen, path: stdPath, progress: progress)
                // Optional AI image descriptions while indexing (task `.imageDescription`).
                if settings.enableAIImageDescriptions {
                    for i in pkg.figureCandidates.indices {
                        try await PowerManager.shared.waitUntilIndexingAllowedAsync(generation: cancelGen, path: stdPath, progress: progress)
                        let cand = pkg.figureCandidates[i]
                        let imgPath = FileManager.default.fileExists(atPath: cand.croppedImagePath) ? cand.croppedImagePath : cand.fullPageImagePath
                        guard FileManager.default.fileExists(atPath: imgPath) else { continue }
                        progress?("KI-Bildbeschreibung \(i + 1)/\(pkg.figureCandidates.count) (\(cand.figureLabel)) …")
                        if let desc = try? await HippoLLMService.shared.describeImage(
                            imagePath: imgPath, documentTitle: pkg.document.title,
                            figureLabel: cand.figureLabel, existingCaption: cand.captionText, settings: settings
                        ), !desc.isEmpty {
                            let existing = cand.captionText.trimmingCharacters(in: .whitespacesAndNewlines)
                            pkg.figureCandidates[i].captionText = existing.isEmpty ? desc : "\(existing)\n\(desc)"
                        }
                    }
                }
                let captionInputs = pkg.figureCandidates.map {
                    (title: Optional(pkg.document.title), body: "\($0.figureLabel): \($0.captionText). \($0.surroundingContext)")
                }
                let captionVectors = try await chosenEngine.embedDocuments(captionInputs, dimension: dim)
                let vectorMode = settings.imageVectorsEnabled ? settings.imageVectorMode : .disabled

                switch vectorMode {
                case .disabled:
                    progress?("Berechne Caption-Embeddings (Text-Only-Modus, \(dim.rawValue)D) für \(pkg.figureCandidates.count) Abbildungen...")
                    for (i, cand) in pkg.figureCandidates.enumerated() {
                        let capVec = i < captionVectors.count ? captionVectors[i] : []
                        finalFigures.append(DocumentFigure(
                            id: cand.id,
                            documentID: cand.documentID,
                            pageNumber: cand.pageNumber,
                            breadcrumb: cand.breadcrumb,
                            figureLabel: cand.figureLabel,
                            captionText: cand.captionText,
                            surroundingContext: cand.surroundingContext,
                            croppedImagePath: cand.croppedImagePath,
                            fullPageImagePath: cand.fullPageImagePath,
                            bbox: cand.bbox,
                            visualEmbedding: captionAsVisual(capVec),
                            captionEmbedding: capVec
                        ))
                    }

                case .adaptive, .fullPage:
                    let modeLabel = vectorMode == .adaptive ? "Adaptiv (Folie komplett · Skript-Bild mit Umfeld)" : "Ganzseiten-Modus"
                    progress?("Berechne Bild- & Caption-Embeddings (\(modeLabel)) für \(pkg.figureCandidates.count) Abbildungen...")
                    try await imageEngine.loadVisionTower()
                    var pageVisualVectors: [Int: [Float]] = [:]

                    for (i, cand) in pkg.figureCandidates.enumerated() {
                        try await PowerManager.shared.waitUntilIndexingAllowedAsync(generation: cancelGen, path: stdPath, progress: progress)
                        let capVec = i < captionVectors.count ? captionVectors[i] : []
                        let useFullPage = (vectorMode == .fullPage) || cand.isSlideOrSparsePage
                        let visVec: [Float]
                        if useFullPage {
                            if let cached = pageVisualVectors[cand.pageNumber] {
                                visVec = cached
                            } else {
                                progress?("Vision-Embedding (Folie/Seite S. \(cand.pageNumber)) für Abbildung \(i + 1)/\(pkg.figureCandidates.count)...")
                                let workStart = Date()
                                if let pageImg = cand.loadFullPageImage() ?? cand.loadImage(),
                                   let v = try? await imageEngine.embedCGImage(pageImg, softTokens: 280, dimension: dim) {
                                    pageVisualVectors[cand.pageNumber] = v
                                    visVec = v
                                } else {
                                    visVec = captionAsVisual(capVec)
                                }
                                await PowerManager.shared.applyDutyCycle(afterWork: Date().timeIntervalSince(workStart))
                            }
                        } else {
                            progress?("Vision-Embedding (Inline-Bild + Umfeld S. \(cand.pageNumber)) für Abbildung \(i + 1)/\(pkg.figureCandidates.count) (\(cand.figureLabel))...")
                            let workStart = Date()
                            if let cropImg = cand.loadContextualCropImage(),
                               let v = try? await imageEngine.embedCGImage(cropImg, softTokens: 280, dimension: dim) {
                                visVec = v
                            } else {
                                visVec = captionAsVisual(capVec)
                            }
                            await PowerManager.shared.applyDutyCycle(afterWork: Date().timeIntervalSince(workStart))
                        }

                        finalFigures.append(DocumentFigure(
                            id: cand.id,
                            documentID: cand.documentID,
                            pageNumber: cand.pageNumber,
                            breadcrumb: cand.breadcrumb,
                            figureLabel: cand.figureLabel,
                            captionText: cand.captionText,
                            surroundingContext: cand.surroundingContext,
                            croppedImagePath: cand.croppedImagePath,
                            fullPageImagePath: cand.fullPageImagePath,
                            bbox: cand.bbox,
                            visualEmbedding: visVec,
                            captionEmbedding: capVec.isEmpty ? captionAsVisual(visVec) : capVec
                        ))
                    }

                    if !keepVisionLoaded {
                        await imageEngine.unloadVisionTower()
                    }

                case .cropsOnly:
                    progress?("Berechne Ausschnitt-Bild- & Caption-Embeddings für \(pkg.figureCandidates.count) freigestellte Abbildungen...")
                    try await imageEngine.loadVisionTower()

                    for (i, cand) in pkg.figureCandidates.enumerated() {
                        try await PowerManager.shared.waitUntilIndexingAllowedAsync(generation: cancelGen, path: stdPath, progress: progress)
                        progress?("Vision-Embedding für Abbildung \(i + 1)/\(pkg.figureCandidates.count) (\(cand.figureLabel))...")
                        var visVec = captionAsVisual(i < captionVectors.count ? captionVectors[i] : [])
                        let workStart = Date()
                        if let img = cand.loadContextualCropImage(),
                           let v = try? await imageEngine.embedCGImage(img, softTokens: 280, dimension: dim) {
                            visVec = v
                        }
                        await PowerManager.shared.applyDutyCycle(afterWork: Date().timeIntervalSince(workStart))
                        let capVec = i < captionVectors.count ? captionVectors[i] : captionAsVisual(visVec)

                        finalFigures.append(DocumentFigure(
                            id: cand.id,
                            documentID: cand.documentID,
                            pageNumber: cand.pageNumber,
                            breadcrumb: cand.breadcrumb,
                            figureLabel: cand.figureLabel,
                            captionText: cand.captionText,
                            surroundingContext: cand.surroundingContext,
                            croppedImagePath: cand.croppedImagePath,
                            fullPageImagePath: cand.fullPageImagePath,
                            bbox: cand.bbox,
                            visualEmbedding: visVec,
                            captionEmbedding: capVec
                        ))
                    }

                    if !keepVisionLoaded {
                        await imageEngine.unloadVisionTower()
                    }
                }
            }

            if PowerManager.shared.isCancelled(generation: cancelGen, path: stdPath) {
                throw CancellationError()
            }

            // Remove temporary full-page and figure PNGs after embedding so Assets uses 0 MB on disk until figures are requested on the fly.
            if ProcessInfo.processInfo.environment["HIPPO_KEEP_PAGE_PNGS"] != "1" {
                try? FileManager.default.removeItem(at: docPagesDir)
                try? FileManager.default.removeItem(at: docFiguresDir)
            }

            progress?("Speichere Vektoren & FTS5-Index in SQLite...")
            try db.saveDocumentIndex(document: pkg.document, chunks: pkg.chunks, figures: finalFigures, space: space)
            progress?("Fertig: \(pkg.document.title) (\(pkg.chunks.count) Chunks, \(finalFigures.count) Abbildungen).")

            let stored = try db.listDocuments().first(where: { ($0.filePath as NSString).standardizingPath == stdPath }) ?? pkg.document
            // Keep an already-built Graph-Store incrementally up to date on new document imports.
            // With a language model this takes longer than reading the document, so the queue says what is going on.
            if settings.graphBuildMode == .llmOpenIE, (try? db.graphStoreStats().isBuilt) == true { progress?("Verbinde Begriffe mit KI …") }
            await GraphRAGStore.shared.indexDocumentIfBuilt(
                db: db,
                documentID: stored.id,
                mode: settings.graphBuildMode,
                settings: settings
            )
            return stored
        } catch {
            try? FileManager.default.removeItem(at: docPagesDir)
            if !wasAlreadyIndexed {
                try? FileManager.default.removeItem(at: docFiguresDir)
            }
            PowerManager.shared.clearCancelledDocument(path: stdPath)
            if error is CancellationError || PowerManager.shared.isCancelled(generation: cancelGen, path: stdPath) {
                throw CancellationError()
            }
            throw error
        }
    }

    /// Conversion, rendering and OCR run off the service actor: they take seconds to minutes (or wait while indexing is
    /// paused on battery) and must not block searches. Cancellation of the calling task still reaches the pipeline.
    /// Re-derives the captions of uncaptioned figures from the PDF text layer and refreshes their search data
    /// (caption, keyword index, caption vector) – the effect of the improved caption extraction without re-indexing.
    /// Figures on pages without a usable text layer keep their caption. Returns (checked, updated).
    public func refreshFigureCaptions(progress: (@Sendable (String) -> Void)? = nil) async throws -> (checked: Int, updated: Int) {
        let figures = try db.listUncaptionedFigures()
        progress?("Lese Bildunterschriften aus \(Set(figures.map(\.documentPath)).count) Dokumenten …")
        let changes = await Self.captionsFromPDFText(figures)
        guard !changes.isEmpty else { return (figures.count, 0) }

        let settings = HippoSettingsManager.shared.settings
        let space = try db.activeVectorSpace()
        let engine = try await textEngine(for: space)
        var updated = 0
        for start in stride(from: 0, to: changes.count, by: 32) {
            let batch = Array(changes[start..<min(changes.count, start + 32)])
            let vectors = try await engine.embedDocuments(
                batch.map { (title: Optional($0.figure.documentTitle), body: "\($0.figure.label): \($0.caption). \($0.figure.context)") },
                dimension: settings.embeddingDimension
            )
            for (change, vector) in zip(batch, vectors) {
                try db.updateFigureCaption(id: change.figure.id, caption: change.caption, captionVector: vector,
                                           visualIsCaption: change.figure.visualIsCaption, space: space)
                updated += 1
            }
            progress?("Bildunterschriften aktualisiert: \(updated)/\(changes.count)")
            await PowerManager.shared.applyDutyCycle(afterWork: 0.05)
        }
        lastActivityDate = Date()
        return (figures.count, updated)
    }

    /// PDF reading runs off the actor (searches stay responsive); one document is opened at a time.
    nonisolated private static func captionsFromPDFText(_ figures: [HippoDatabase.UncaptionedFigure]) async
        -> [(figure: HippoDatabase.UncaptionedFigure, caption: String)] {
        var out: [(HippoDatabase.UncaptionedFigure, String)] = []
        for (path, group) in Dictionary(grouping: figures, by: \.documentPath) {
            autoreleasepool {
                guard let pdf = PDFDocument(url: URL(fileURLWithPath: DocumentFormats.readablePDFPath(for: path))) else { return }
                for fig in group {
                    guard let page = pdf.page(at: fig.pageNumber - 1),
                          let caption = PDFVisionPipeline.pdfCaption(for: fig.bbox, on: page, pageNumber: fig.pageNumber),
                          caption != fig.caption else { continue }
                    out.append((fig, caption))
                }
            }
        }
        return out
    }

    /// Transcribes an audio or video recording locally, saves Markdown + JSON under `HippoPaths.transcriptsDir`,
    /// embeds the timestamped segments (plus optional direct audio embeddings on EmbeddingGemma 2), and indexes them.
    private func indexAudioOrVideo(
        at fileURL: URL,
        documentID: String,
        collectionID: String,
        folderID: String?,
        fileHash: String,
        engineKind: EngineKind?,
        cancelGen: UInt64,
        keepTranscriberLoaded: Bool = false,
        progress: (@Sendable (String) -> Void)?
    ) async throws -> LibraryDocument {
        lastAudioActivityDate = Date()
        let stdPath = (fileURL.path as NSString).standardizingPath
        let settings = HippoSettingsManager.shared.settings
        let isMaxMode = PowerManager.shared.activeThrottlingMode() == .turbo
        // Transcribe only on AC power or in Max mode, otherwise wait in the queue.
        if settings.transcribeOnlyOnACPower && !isMaxMode && PowerManager.shared.isOnBattery() {
            progress?("Wartet auf Netzteil für Transkription (\(fileURL.lastPathComponent)) …")
            while PowerManager.shared.isOnBattery()
                    && PowerManager.shared.activeThrottlingMode() != .turbo
                    && HippoSettingsManager.shared.settings.transcribeOnlyOnACPower {
                if PowerManager.shared.isCancelled(generation: cancelGen, path: stdPath) || Task.isCancelled {
                    throw CancellationError()
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        try await PowerManager.shared.waitUntilIndexingAllowedAsync(generation: cancelGen, path: stdPath, progress: progress)

        let title = fileURL.deletingPathExtension().lastPathComponent
        let output = try await AudioTranscriptionService.shared.transcribe(
            fileURL: fileURL,
            documentID: documentID,
            title: title,
            modelID: settings.transcriptionModelID,
            maxPerformance: isMaxMode,
            autoUnloadAfter: keepTranscriberLoaded ? false : nil,
            progress: progress
        )
        let transcript = output.transcript
        try TranscriptStore.save(transcript)

        let space = try db.activeVectorSpace()
        let chosenEngine = try await textEngine(for: space, override: engineKind)
        let dim = settings.embeddingDimension
        let eName = space.modelID == VectorSpace.legacyModelID ? await chosenEngine.engineKind.rawValue : space.modelID

        var chunks: [DocumentChunk] = transcript.segments.enumerated().map { idx, seg in
            DocumentChunk(
                id: "aud_\(documentID)_\(idx)",
                documentID: documentID,
                pageNumber: seg.id,
                chunkIndex: idx,
                prevChunkID: idx > 0 ? "aud_\(documentID)_\(idx - 1)" : nil,
                nextChunkID: idx + 1 < transcript.segments.count ? "aud_\(documentID)_\(idx + 1)" : nil,
                breadcrumb: "\(HippoTextSanitizer.displayTitle(title)) > \(seg.timeRangeLabel)",
                content: seg.text,
                embedding: []
            )
        }
        if !chunks.isEmpty {
            progress?("Berechne Text-Embeddings für \(chunks.count) Transkript-Abschnitte …")
            try await chosenEngine.loadTextTowerOnly()
            let inputs = chunks.map { (title: Optional(title), body: "\($0.breadcrumb)\n\($0.content)") }
            let vectors = try await chosenEngine.embedDocuments(inputs, dimension: dim)
            for i in 0..<min(chunks.count, vectors.count) {
                chunks[i].embedding = vectors[i]
            }
        }

        // Optional direct audio embeddings when EmbeddingGemma 2 is active (blended 80% text + 20% audio).
        if settings.directAudioEmbeddingsEnabled && space.modelID == VectorSpace.legacyModelID && !output.samples.isEmpty {
            progress?("Berechne direkte Audio-Embeddings (EmbeddingGemma 2) …")
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-audio-seg-\(documentID)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }
            for (idx, seg) in transcript.segments.enumerated() where idx < chunks.count {
                let startSample = max(0, min(output.samples.count, Int(seg.startSeconds * AudioFileDecoder.sampleRate)))
                let maxWindow = Int(30.0 * AudioFileDecoder.sampleRate)
                let endSample = min(output.samples.count, min(Int(seg.endSeconds * AudioFileDecoder.sampleRate), startSample + maxWindow))
                guard endSample - startSample >= Int(AudioFileDecoder.sampleRate) else { continue }
                let wavURL = tmpDir.appendingPathComponent("seg_\(idx).wav")
                if (try? AudioFileDecoder.writeWAV(samples: output.samples[startSample..<endSample], to: wavURL)) != nil,
                   let audioVec = try? await llamaBackend.embedAudio(wavURL: wavURL, dimension: dim),
                   audioVec.count == chunks[idx].embedding.count {
                    var blended = zip(chunks[idx].embedding, audioVec).map { 0.80 * $0 + 0.20 * $1 }
                    let norm = sqrt(blended.reduce(0) { $0 + $1 * $1 })
                    if norm > 1e-6 { blended = blended.map { $0 / norm } }
                    chunks[idx].embedding = blended
                }
            }
            await llamaBackend.unloadVisionTower()
        }

        let summary = chunks.first.map { String($0.content.prefix(240)) } ?? ""
        let toc = transcript.segments.map { TOCItem(title: $0.timeRangeLabel, pageNumber: $0.id, level: 1) }
        let doc = LibraryDocument(
            id: documentID,
            collectionID: collectionID,
            folderID: folderID,
            title: title,
            filePath: fileURL.path,
            fileHash: fileHash,
            pageCount: max(1, transcript.segments.count),
            abstractSummary: summary,
            toc: toc,
            indexStatus: "indexed",
            engineUsed: "\(eName) · \(transcript.engineUsed)",
            indexedAt: Date().timeIntervalSince1970,
            chunkCount: chunks.count,
            figureCount: 0
        )
        progress?("Speichere Transkript & Vektoren …")
        try db.saveDocumentIndex(document: doc, chunks: chunks, figures: [], space: space)
        progress?("Fertig: \(HippoTextSanitizer.displayTitle(title)) (\(chunks.count) Abschnitte, \(TranscriptFormatting.timestamp(transcript.durationSeconds))).")
        return try db.listDocuments().first(where: { $0.id == documentID }) ?? doc
    }

    /// Starts the analysis of `url` in the background unless it would be skipped anyway (unchanged file).
    private func startPrefetch(_ url: URL, collectionID: String, folderID: String?) {
        guard !DocumentFormats.isAudioOrVideo(url.path) else { return }
        let std = (url.path as NSString).standardizingPath
        guard prefetched[std] == nil else { return }
        let docs = (try? db.listDocuments()) ?? []
        let hash = (try? PDFVisionPipeline.computeSHA256(of: url)) ?? ""
        // Unchanged or duplicate content: indexPDF returns without analysing, prefetching would be wasted work.
        if !hash.isEmpty, docs.contains(where: { $0.indexStatus == "indexed" && $0.fileHash == hash }) { return }
        let id = docs.first(where: { ($0.filePath as NSString).standardizingPath == std })?.id ?? UUID().uuidString
        let task = Task.detached(priority: .utility) {
            try await Self.analyse(fileURL: url, documentID: id, collectionID: collectionID, folderID: folderID, progress: nil)
        }
        prefetched[std] = (id, task)
    }

    /// Drops prepared analyses (queue cancelled or finished); their page images and crops are removed.
    public func discardPrefetches() {
        for (_, pre) in prefetched { Self.discard(pre, ownedByIndexedDocument: isIndexedDocument(pre.id)) }
        prefetched.removeAll()
    }

    private func isIndexedDocument(_ id: String) -> Bool {
        ((try? db.listDocuments()) ?? []).contains { $0.id == id }
    }

    /// Cancels a prepared analysis. Its page images and crops are removed unless an indexed document owns that ID
    /// (a re-index keeps the document's ID and asset folders).
    nonisolated private static func discard(_ pre: (id: String, task: Task<ExtractedDocumentPackage, Error>),
                                            ownedByIndexedDocument: Bool) {
        pre.task.cancel()
        guard !ownedByIndexedDocument else { return }
        Task.detached(priority: .utility) {
            _ = try? await pre.task.value
            try? FileManager.default.removeItem(at: HippoPaths.pagesAssetsDir.appendingPathComponent(pre.id, isDirectory: true))
            try? FileManager.default.removeItem(at: HippoPaths.figuresAssetsDir.appendingPathComponent(pre.id, isDirectory: true))
        }
    }

    nonisolated private static func analyse(fileURL: URL, documentID: String, collectionID: String, folderID: String?,
                                            progress: (@Sendable (String) -> Void)?) async throws -> ExtractedDocumentPackage {
        let readable = try DocumentConverter.pdfURL(for: fileURL)
        return try PDFVisionPipeline.processPDF(at: readable, sourceURL: fileURL, documentID: documentID,
                                                collectionID: collectionID, folderID: folderID, progress: progress)
    }

    public func indexFolder(
        at folderURL: URL,
        collectionID: String,
        engineKind: EngineKind? = nil,
        force: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> [LibraryDocument] {
        var folderRecord = WatchedFolder(
            collectionID: collectionID,
            name: folderURL.lastPathComponent,
            path: folderURL.path,
            lastIndexedAt: Date().timeIntervalSince1970
        )
        if let existing = try db.listWatchedFolders(collectionID: collectionID).first(where: { $0.path == folderURL.path }) {
            folderRecord.id = existing.id
        }
        try db.saveWatchedFolder(folderRecord)

        let pdfURLs = Self.collectPDFURLs(in: folderURL)

        var indexedDocs: [LibraryDocument] = []
        do {
            for (idx, pdfURL) in pdfURLs.enumerated() {
                progress?("[\(idx + 1)/\(pdfURLs.count)] Indiziere \(pdfURL.lastPathComponent)...")
                let doc = try await indexPDF(
                    at: pdfURL,
                    collectionID: collectionID,
                    folderID: folderRecord.id,
                    engineKind: engineKind,
                    force: force,
                    keepVisionLoaded: true,
                    progress: progress
                )
                indexedDocs.append(doc)
            }
            await unloadVisionTowerIfLoaded()
            return indexedDocs
        } catch {
            await unloadVisionTowerIfLoaded()
            throw error
        }
    }

    nonisolated private static func collectPDFURLs(in folderURL: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var urls: [URL] = []
        while let item = enumerator.nextObject() as? URL {
            if DocumentFormats.isSupported(item), !item.lastPathComponent.hasPrefix("~$") {
                urls.append(item)
            }
        }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Search & Retrieval Operations

    public func search(
        query: String,
        scope: ScopeFilter? = nil,
        contextChunks: Int = 1,
        includeFigures: Bool = true,
        topK: Int = 8,
        source: String = "ui",
        engineOverride: EngineKind? = nil,
        content: SearchContentMode = .text,
        chunkGranularity: String? = nil,
        maxCharsPerChunk: Int? = nil,
        minScore: Double? = nil
    ) async throws -> SearchResponsePayload {
        let start = DispatchTime.now()
        let settings = HippoSettingsManager.shared.settings
        let effectiveScope = resolveEffectiveScope(scope)
        let space = try db.activeVectorSpace()
        let eng = try await queryEngine(for: space, override: engineOverride)
        let qVec = try await eng.embedQuery(query, dimension: settings.embeddingDimension)
        let fetchTopK = content == .tables ? max(topK * 4, 32) : topK
        let wantGraph = settings.ragStoreEngine == .graph || settings.ragStoreEngine == .connected || settings.searchDepthMode == .connected
        let wantTree = settings.ragStoreEngine == .tree || settings.ragStoreEngine == .connected || settings.searchDepthMode == .connected
        let poolSize = max(fetchTopK, settings.activeReranker != nil ? Self.rerankPoolSize(settings) : fetchTopK)

        var results = try db.hybridSearch(
            queryText: query,
            queryVector: qVec,
            scope: effectiveScope,
            contextChunks: contextChunks,
            includeFigures: includeFigures,
            topK: poolSize,
            lexicalRerank: (settings.activeReranker != nil || wantGraph || wantTree) ? false : nil,
            space: space
        )

        // Fuse Graph-Store (HippoRAG 2 PPR + PathRAG) and/or Tree-Store (PageIndex + RAPTOR).
        if content != .figures && (wantGraph || wantTree) {
            let allowedDocs = try? db.resolveScopedDocumentIDs(effectiveScope)
            let pageRange = effectiveScope.pageRange

            var graphHits: [GraphSearchHit] = []
            if wantGraph {
                let denseSeeds = results.prefix(16).map { ($0.chunkID, $0.vectorScore) }
                graphHits = (try? GraphRAGStore.shared.search(
                    db: db,
                    query: query,
                    denseSeeds: denseSeeds,
                    allowedDocumentIDs: allowedDocs,
                    pageRange: pageRange,
                    topK: max(poolSize, 20)
                )) ?? []
            }

            var treeHits: [TreeSearchHit] = []
            if wantTree {
                treeHits = (try? TreeRAGStore.shared.search(
                    db: db,
                    query: query,
                    queryVector: qVec,
                    scope: effectiveScope,
                    topK: max(poolSize, 16)
                )) ?? []
            }

            if !graphHits.isEmpty || !treeHits.isEmpty {
                let k = 60.0
                // Lab-calibrated RRF weights (`lab/results/rag_v2_accuracy.md`): preserve top-1 dense precision
                // across Nemotron 8B/1B, Jina v5 & EmbeddingGemma 2 while lifting nDCG, multi-hop recall & context.
                let graphWeight = settings.ragStoreEngine == .graph ? 0.35 : 0.30
                let treeWeight = settings.ragStoreEngine == .tree ? 0.30 : 0.20

                var rrfScore: [String: Double] = [:]
                var itemByID: [String: SearchResultItem] = [:]
                var graphPathsByID: [String: [String]] = [:]
                var treeCtxByID: [String: String] = [:]

                for (r, hit) in results.enumerated() {
                    rrfScore[hit.chunkID, default: 0] += 1.0 / (k + Double(r + 1))
                    itemByID[hit.chunkID] = hit
                }
                for (r, gh) in graphHits.enumerated() {
                    rrfScore[gh.chunkID, default: 0] += graphWeight / (k + Double(r + 1))
                    if !gh.paths.isEmpty { graphPathsByID[gh.chunkID] = gh.paths }
                }
                for (r, th) in treeHits.enumerated() {
                    rrfScore[th.chunkID, default: 0] += treeWeight / (k + Double(r + 1))
                    if !th.treeContext.isEmpty { treeCtxByID[th.chunkID] = th.treeContext }
                }

                // Whatever a store returns: nothing outside the chosen documents and pages.
                let inScope = try db.chunksInScope(Array(rrfScore.keys), scope: effectiveScope)
                let orderedIDs = rrfScore.filter { inScope?.contains($0.key) ?? true }.sorted { $0.value > $1.value }.prefix(poolSize).map(\.key)
                let missingIDs = orderedIDs.filter { itemByID[$0] == nil }
                if !missingIDs.isEmpty {
                    let missingPairs: [(String, Double)] = missingIDs.map { cid in
                        let sc = graphHits.first(where: { $0.chunkID == cid })?.score
                            ?? treeHits.first(where: { $0.chunkID == cid })?.score ?? 0.5
                        return (cid, sc)
                    }
                    if let materialized = try? db.materializeSearchResults(
                        rankedChunks: missingPairs,
                        contextChunks: contextChunks,
                        includeFigures: includeFigures
                    ) {
                        for m in materialized { itemByID[m.chunkID] = m }
                    }
                }

                results = orderedIDs.enumerated().compactMap { idx, cid -> SearchResultItem? in
                    guard var item = itemByID[cid] else { return nil }
                    item.rank = idx + 1
                    if let paths = graphPathsByID[cid] { item.graphPaths = paths }
                    if let tCtx = treeCtxByID[cid] { item.treeContext = tCtx }
                    return item
                }
            }
        }

        if let reranker = settings.activeReranker {
            results = try await neuralRerank(query: query, pool: results, topK: fetchTopK, model: reranker)
        } else if results.count > fetchTopK {
            results = Array(results.prefix(fetchTopK))
        }
        // Text and images share one vector space: figures join the list by rank (see SearchFusion).
        if content != .text && includeFigures {
            let imageVec = await imageQueryVector(query, space: space)
            var figs = try db.searchFigures(queryText: query, queryVector: qVec, scope: effectiveScope,
                                            topK: content == .tables ? max(topK * 4, 40) : max(topK, 12),
                                            space: space, imageQueryVector: imageVec, tablesOnly: content == .tables)
            // "Gründlich": figures are re-sorted as text too (label, caption, surroundings), so they compete with the
            // re-sorted passages on equal terms. Their own score (and with it the minimum fit) stays.
            if let reranker = settings.activeReranker, figs.count > 1 {
                figs = try await rerankFigures(query: query, figures: figs, model: reranker)
            }
            var allFiguresByPage: [String: [FigureResultItem]] = [:]
            for f in figs {
                let key = "\(f.documentID)#\(f.pageNumber)"
                if allFiguresByPage[key] == nil {
                    let pageFigs = (try? db.fetchFiguresOnPage(
                        documentID: f.documentID,
                        documentTitle: f.documentTitle,
                        documentPath: f.documentPath,
                        collectionName: f.collectionName,
                        moduleName: f.moduleName,
                        pageNumber: f.pageNumber
                    )) ?? [f]
                    allFiguresByPage[key] = pageFigs.isEmpty ? [f] : pageFigs
                }
            }
            results = SearchFusion.fuse(
                text: content == .figures ? [] : results,
                figures: figs,
                mode: content,
                topK: topK,
                minFigureScore: settings.minFigureScore,
                allFiguresByPage: allFiguresByPage
            )
        } else if content == .tables {
            results = SearchFusion.fuse(text: results, figures: [], mode: .tables, topK: topK, minFigureScore: settings.minFigureScore)
        }
        // Parent-Document Auto-Merging combines hits from the same section into one coherent passage block.
        if settings.enableAutoMerging && results.count > 1 && content != .figures {
            let dbRef = db
            results = ParentSectionMerger.merge(results) { docID, chunkIdx in
                dbRef.chunkContent(documentID: docID, chunkIndex: chunkIdx)
            }
        }
        if settings.enableContextualEnrichment && !results.isEmpty {
            let ids = results.filter { !$0.isFigure }.map(\.chunkID)
            if let enrichments = try? db.loadChunkEnrichments(chunkIDs: ids), !enrichments.isEmpty {
                for i in results.indices {
                    if let rec = enrichments[results[i].chunkID], !rec.contextHeader.isEmpty {
                        results[i].contextHeader = rec.contextHeader
                    }
                }
            }
        }
        if includeFigures {
            for i in results.indices {
                if var fig = results[i].figure {
                    fig.croppedImagePath = PDFVisionPipeline.ensureCroppedFigureExists(fig)
                    results[i].figure = fig
                }
                for j in results[i].figuresOnPage.indices {
                    results[i].figuresOnPage[j].croppedImagePath = PDFVisionPipeline.ensureCroppedFigureExists(results[i].figuresOnPage[j])
                }
            }
        } else {
            for i in results.indices {
                results[i].figuresOnPage = []
            }
        }
        if let minScore {
            results = results.filter { $0.score >= minScore }
        }
        if let maxChars = maxCharsPerChunk, maxChars > 50 {
            for i in results.indices {
                if results[i].matchedContent.count > maxChars {
                    let text = results[i].matchedContent
                    let idx = text.index(text.startIndex, offsetBy: min(maxChars, text.count))
                    let prefix = String(text[..<idx])
                    if let lastSpace = prefix.lastIndex(of: " ") {
                        results[i].matchedContent = String(prefix[..<lastSpace]) + " …"
                    } else {
                        results[i].matchedContent = prefix + " …"
                    }
                }
            }
        }
        if let granularity = chunkGranularity?.lowercased() {
            switch granularity {
            case "compact":
                for i in results.indices {
                    results[i].contextBefore = ""
                    results[i].contextAfter = ""
                    if results[i].matchedContent.count > 380 {
                        let text = results[i].matchedContent
                        let idx = text.index(text.startIndex, offsetBy: 380)
                        let prefix = String(text[..<idx])
                        if let lastDot = prefix.lastIndex(of: ".") {
                            results[i].matchedContent = String(prefix[...lastDot])
                        } else if let lastSpace = prefix.lastIndex(of: " ") {
                            results[i].matchedContent = String(prefix[..<lastSpace]) + " …"
                        }
                    }
                }
            case "expanded":
                break
            default:
                break
            }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
        let roundedMs = (ms * 100).rounded() / 100
        let engineLabel = await eng.engineName
        lastSearchEngine = engineLabel
        let figTotal = results.reduce(0) { $0 + $1.figuresOnPage.count }

        try? db.logAgentEvent(AgentActivityEvent(
            source: source,
            operation: "search",
            query: query,
            scopeSummary: effectiveScope.summaryDescription,
            resultCount: results.count,
            figureCount: figTotal,
            latencyMs: roundedMs,
            engineUsed: engineLabel
        ))

        return SearchResponsePayload(
            query: query,
            scope: effectiveScope,
            latencyMs: roundedMs,
            engine: engineLabel,
            results: results
        )
    }

    // MARK: - Multi-Engine RAG-Store Management & Agentic Tool Provider

    @discardableResult
    public func rebuildGraphStore(
        scope: ScopeFilter = ScopeFilter(),
        mode: GraphBuildMode? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> HippoDatabase.GraphStoreStats {
        let settings = HippoSettingsManager.shared.settings
        return try await GraphRAGStore.shared.rebuild(
            db: db,
            scope: scope,
            mode: mode ?? settings.graphBuildMode,
            settings: settings,
            progress: progress
        )
    }

    @discardableResult
    public func rebuildTreeStore(
        scope: ScopeFilter = ScopeFilter(),
        includeRAPTOR: Bool? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> HippoDatabase.TreeStoreStats {
        let settings = HippoSettingsManager.shared.settings
        return try await TreeRAGStore.shared.rebuild(
            db: db,
            scope: scope,
            includeRAPTOR: includeRAPTOR ?? settings.enableTreeRAPTORSummaries,
            settings: settings,
            progress: progress
        )
    }

    @discardableResult
    public func enrichScopeContext(
        scope: ScopeFilter = ScopeFilter(),
        force: Bool = false,
        maxChunks: Int = 250,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> ContextualEnricher.EnrichmentSummary {
        let settings = HippoSettingsManager.shared.settings
        return try await ContextualEnricher.enrich(
            db: db,
            scope: scope,
            settings: settings,
            force: force,
            maxChunks: maxChunks,
            progress: progress
        )
    }

    /// Creates a closure-backed `AgenticToolProvider` so `HippoLLMService.streamAgenticRAGSynthesis` can execute
    /// multi-step searches across Hybrid, Graph, Tree, TOC, Pages, Context Expansion, and Figures inside `scope`.
    public func makeAgenticToolProvider(scope: ScopeFilter) -> AgenticToolProvider {
        let svc = self
        let database = db
        return AgenticToolProvider(
            searchHybrid: { q in
                let res = try await svc.search(query: q, scope: scope, contextChunks: 1, includeFigures: true, topK: 5, source: "deep_research", content: .text)
                return res.results
            },
            searchGraph: { q in
                let allowedDocs = try? database.resolveScopedDocumentIDs(scope)
                let pageRange = scope.pageRange
                let base = try? await svc.search(query: q, scope: scope, contextChunks: 1, includeFigures: false, topK: 8, source: "deep_research", content: .text)
                let seeds = (base?.results ?? []).map { ($0.chunkID, $0.vectorScore) }
                let hits = try GraphRAGStore.shared.search(
                    db: database, query: q, denseSeeds: seeds, allowedDocumentIDs: allowedDocs, pageRange: pageRange, topK: 6
                )
                if hits.isEmpty { return base?.results ?? [] }
                var materialized = try database.materializeSearchResults(rankedChunks: hits.map { ($0.chunkID, $0.score) }, contextChunks: 1, includeFigures: true)
                let pathMap = Dictionary(uniqueKeysWithValues: hits.map { ($0.chunkID, $0.paths) })
                for i in materialized.indices {
                    if let p = pathMap[materialized[i].chunkID], !p.isEmpty { materialized[i].graphPaths = p }
                }
                return materialized
            },
            browseTree: { q in
                let settings = HippoSettingsManager.shared.settings
                let space = try database.activeVectorSpace()
                let eng = try await svc.queryEngine(for: space)
                let qVec = (try? await eng.embedQuery(q, dimension: settings.embeddingDimension)) ?? []
                return try TreeRAGStore.shared.browseTree(db: database, query: q, queryVector: qVec, scope: scope, limit: 6)
            },
            getTOC: { docQuery in
                guard let overview = try database.getDocumentOverview(titleOrID: docQuery) else { return "" }
                let tocLines = overview.document.toc.prefix(24).map { "S. \($0.pageNumber): \($0.title)" }
                if !tocLines.isEmpty { return tocLines.joined(separator: "\n") }
                return overview.document.abstractSummary
            },
            readPages: { docQuery, startPage, endPage in
                guard let overview = try database.getDocumentOverview(titleOrID: docQuery) else { return [] }
                let doc = overview.document
                let pages = try database.readPages(documentID: doc.id, from: max(1, startPage), to: min(doc.pageCount, max(startPage, endPage)))
                return pages.enumerated().map { idx, pair in
                    SearchResultItem(
                        rank: idx + 1,
                        score: 0.9,
                        vectorScore: 0.9,
                        keywordScore: 0,
                        chunkID: "page_\(doc.id)_\(pair.page)",
                        documentID: doc.id,
                        documentTitle: doc.title,
                        documentPath: doc.filePath,
                        collectionID: doc.collectionID,
                        collectionName: overview.collectionName,
                        moduleID: "",
                        moduleName: overview.moduleName,
                        pageNumber: pair.page,
                        breadcrumb: "\(HippoTextSanitizer.displayTitle(doc.title)) > S. \(pair.page)",
                        contextBefore: "",
                        matchedContent: String(pair.text.prefix(1800)),
                        contextAfter: "",
                        fullPageImagePath: HippoPaths.pagesAssetsDir.appendingPathComponent(doc.id).appendingPathComponent("page_\(pair.page).png").path,
                        figuresOnPage: []
                    )
                }
            },
            expandContext: { chunkID in
                try database.expandChunkContext(chunkID: chunkID, before: 2, after: 2)
            },
            searchFigures: { q in
                let res = try await svc.searchFigures(query: q, scope: scope, topK: 4, source: "deep_research")
                return res.figures.enumerated().map { idx, fig in
                    SearchResultItem(figureHit: fig, rank: idx + 1, score: fig.score)
                }
            }
        )
    }

    // MARK: Rephrased queries

    /// Two or three rewordings of a question by the "Umformulieren" provider: technical terms, other words, and the
    /// other language (German ↔ English), so that sources in either language are found.
    public func rephrase(_ question: String) async throws -> [String] {
        let system = """
        Du formulierst Suchanfragen für eine Fachbibliothek (Deutsch und Englisch) um. Gib genau drei Varianten zurück, \
        eine pro Zeile, ohne Nummerierung, Anführungszeichen oder Erklärung: 1. mit Fachbegriffen, 2. mit anderen Worten, \
        3. in der anderen Sprache (Deutsch ↔ Englisch).
        """
        let text = try await HippoLLMService.shared.complete(task: .rephrase, system: system, prompt: question,
                                                             settings: HippoSettingsManager.shared.settings, maxTokens: 220)
        return Self.parseVariants(text, original: question)
    }

    /// One variant per line; numbering, bullets and quotes removed, duplicates of the question dropped.
    static func parseVariants(_ text: String, original: String) -> [String] {
        var seen = Set([original.lowercased()])
        var out: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: #"^(\d+[.)]|[-•*])\s*"#, with: "", options: .regularExpression)
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"„“”'«» ").union(.whitespaces))
            guard line.count >= 3, line.count <= 300, seen.insert(line.lowercased()).inserted else { continue }
            out.append(line)
            if out.count == 3 { break }
        }
        return out
    }

    /// Searches every query and merges the hit lists by reciprocal rank (k = 60): a passage that several wordings
    /// find ranks first.
    public func searchVariants(_ queries: [String], scope: ScopeFilter? = nil, contextChunks: Int = 1, topK: Int = 8,
                               content: SearchContentMode = .text, engineOverride: EngineKind? = nil) async throws -> SearchResponsePayload {
        let start = DispatchTime.now()
        var lists: [[SearchResultItem]] = []
        var first: SearchResponsePayload?
        for q in queries {
            let resp = try await search(query: q, scope: scope, contextChunks: contextChunks, includeFigures: true, topK: topK,
                                        source: "ui", engineOverride: engineOverride, content: content)
            if first == nil { first = resp }
            lists.append(resp.results)
        }
        var score: [String: Double] = [:]
        var item: [String: SearchResultItem] = [:]
        var order: [String] = []
        for list in lists {
            for (r, hit) in list.enumerated() {
                score[hit.id, default: 0] += 1 / (60 + Double(r + 1))
                if item[hit.id] == nil { item[hit.id] = hit; order.append(hit.id) }
            }
        }
        let merged = order.enumerated()
            .sorted { a, b in score[a.element]! != score[b.element]! ? score[a.element]! > score[b.element]! : a.offset < b.offset }
            .prefix(topK)
            .enumerated()
            .map { i, pair -> SearchResultItem in
                var hit = item[pair.element]!
                hit.rank = i + 1
                return hit
            }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        return SearchResponsePayload(query: queries.first ?? "", scope: first?.scope ?? ScopeFilter(),
                                     latencyMs: (ms * 10).rounded() / 10, engine: first?.engine ?? "", results: merged)
    }

    /// Searches the library using an image (slide, diagram, photo). Embeds the image with the multimodal vision tower,
    /// matches figure visual vectors (and cross-modal text passages when the active space shares the same model), and
    /// optionally fuses with a text query via RRF.
    public func searchByImage(
        imageURL: URL,
        query: String = "",
        scope: ScopeFilter? = nil,
        contextChunks: Int = 1,
        topK: Int = 8,
        content: SearchContentMode = .all,
        source: String = "ui",
        engineOverride: EngineKind? = nil
    ) async throws -> SearchResponsePayload {
        guard HippoModelDownloader.checkEmbeddingGemmaStatus().isReady else {
            throw NSError(domain: "Hippo", code: 412, userInfo: [
                NSLocalizedDescriptionKey: "Bildsuche braucht ein installiertes multimodales Suchmodell (EmbeddingGemma 2).".localizedText()
            ])
        }
        let start = DispatchTime.now()
        let settings = HippoSettingsManager.shared.settings
        let effectiveScope = resolveEffectiveScope(scope)
        let space = try db.activeVectorSpace()
        let resolvedImg = try await resolveImageEngine(for: space, override: engineOverride)
        let imgEngine = resolvedImg.engine
        let imgVec = try await imgEngine.embedImage(url: imageURL, softTokens: 280, dimension: settings.embeddingDimension)

        let fetchTopK = content == .tables ? max(topK * 4, 32) : max(topK, 12)
        // Visual matches against stored figure visual_embeddings (caption vector disabled via empty queryVector).
        let figs = try db.searchFigures(queryText: "", queryVector: [], scope: effectiveScope, topK: fetchTopK,
                                        space: space, imageQueryVector: imgVec, tablesOnly: content == .tables)
        // Cross-modal passage matches when the active text space is the same multimodal space.
        var textHits: [SearchResultItem] = []
        if content != .figures, resolvedImg.modelID == space.modelID {
            textHits = try db.hybridSearch(queryText: "", queryVector: imgVec, scope: effectiveScope,
                                           contextChunks: contextChunks, includeFigures: true, topK: fetchTopK,
                                           lexicalRerank: false, space: space)
        }
        var allFiguresByPage: [String: [FigureResultItem]] = [:]
        for f in figs {
            let key = "\(f.documentID)#\(f.pageNumber)"
            if allFiguresByPage[key] == nil {
                let pageFigs = (try? db.fetchFiguresOnPage(
                    documentID: f.documentID, documentTitle: f.documentTitle, documentPath: f.documentPath,
                    collectionName: f.collectionName, moduleName: f.moduleName, pageNumber: f.pageNumber
                )) ?? [f]
                allFiguresByPage[key] = pageFigs.isEmpty ? [f] : pageFigs
            }
        }
        // In image-to-image search, figures are primary results (no text-to-image floor).
        var results = SearchFusion.fuse(
            text: content == .figures ? [] : textHits,
            figures: figs,
            mode: content == .text && textHits.isEmpty ? .figures : content,
            topK: topK,
            minFigureScore: 0,
            allFiguresByPage: allFiguresByPage
        )
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty, content != .text {
            // Only a picture was given: the most similar first, not text and pictures in turn.
            results.sort { $0.score > $1.score }
            for i in results.indices { results[i].rank = i + 1 }
        }
        if !trimmedQuery.isEmpty {
            let textResp = try await search(query: trimmedQuery, scope: effectiveScope, contextChunks: contextChunks,
                                            includeFigures: true, topK: topK, source: source, engineOverride: engineOverride,
                                            content: content)
            var score: [String: Double] = [:]
            var item: [String: SearchResultItem] = [:]
            var order: [String] = []
            for list in [results, textResp.results] {
                for (r, hit) in list.enumerated() {
                    score[hit.id, default: 0] += 1 / (60 + Double(r + 1))
                    if item[hit.id] == nil { item[hit.id] = hit; order.append(hit.id) }
                }
            }
            results = order.enumerated()
                .sorted { a, b in score[a.element]! != score[b.element]! ? score[a.element]! > score[b.element]! : a.offset < b.offset }
                .prefix(topK)
                .enumerated()
                .map { i, pair in
                    var hit = item[pair.element]!
                    hit.rank = i + 1
                    return hit
                }
        }
        for i in results.indices {
            if var fig = results[i].figure {
                fig.croppedImagePath = PDFVisionPipeline.ensureCroppedFigureExists(fig)
                results[i].figure = fig
            }
            for j in results[i].figuresOnPage.indices {
                results[i].figuresOnPage[j].croppedImagePath = PDFVisionPipeline.ensureCroppedFigureExists(results[i].figuresOnPage[j])
            }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
        let roundedMs = (ms * 100).rounded() / 100
        let engineLabel = await imgEngine.engineName
        try? db.logAgentEvent(AgentActivityEvent(
            source: source,
            operation: "image_search",
            query: trimmedQuery.isEmpty ? imageURL.lastPathComponent : "\(imageURL.lastPathComponent) · \(trimmedQuery)",
            scopeSummary: effectiveScope.summaryDescription,
            resultCount: results.count,
            figureCount: results.filter(\.isFigure).count,
            latencyMs: roundedMs,
            engineUsed: engineLabel
        ))
        return SearchResponsePayload(query: trimmedQuery, scope: effectiveScope, latencyMs: roundedMs,
                                     engine: engineLabel, results: results)
    }

    /// Passages that say something similar to one passage, found with its stored vector (no model call). The passage
    /// itself and its own and neighbouring pages are left out.
    public func similarPassages(chunkID: String, scope: ScopeFilter? = nil, topK: Int = 8) async throws -> SearchResponsePayload {
        let start = DispatchTime.now()
        let space = try db.activeVectorSpace()
        let index = try db.vectorIndex(for: space)
        guard let row = index.row(ofChunk: chunkID) else {
            throw NSError(domain: "Hippo", code: 404, userInfo: [NSLocalizedDescriptionKey: "Abschnitt nicht im Index".localizedText()])
        }
        let documentID = index.documentID(ofRow: row)
        let page = Int(index.pageNumber[row])
        let effectiveScope = resolveEffectiveScope(scope)
        let results = try db.hybridSearch(queryText: "", queryVector: index.vector(ofRow: row), scope: effectiveScope,
                                          contextChunks: 1, includeFigures: true, topK: topK + 4, lexicalRerank: false,
                                          space: space)
            .filter { $0.chunkID != chunkID && !($0.documentID == documentID && abs($0.pageNumber - page) <= 1) }
            .prefix(topK)
            .enumerated()
            .map { i, item in
                var copy = item
                copy.rank = i + 1
                return copy
            }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        return SearchResponsePayload(query: "", scope: effectiveScope, latencyMs: (ms * 10).rounded() / 10,
                                     engine: space.modelID, results: Array(results))
    }

    /// Candidates the cross-encoder scores: Max ("Turbo") scores more of them, the other modes the configured pool.
    static func rerankPoolSize(_ settings: HippoSettings) -> Int {
        let maxMode = PowerManager.shared.activeThrottlingMode() == .turbo
        return maxMode ? max(settings.rerankCandidatePoolSize, 30) : settings.rerankCandidatePoolSize
    }

    /// The loaded cross-encoder for `model` in the current energy tier (reloaded when either changes).
    /// Supports both GGUF (`LlamaReranker`) and Apple Neural Engine (`CoreMLReranker`), automatically unloading the
    /// previous reranker before loading the new one.
    private func loadedReranker(_ model: ModelDescriptor) async throws -> any CrossEncoderReranking {
        lastRerankerActivityDate = Date()
        let settings = HippoSettingsManager.shared.settings
        let energy = PowerManager.shared.effectiveProfile(settings: settings)
        let maxMode = energy.tier == .maximum
        let pref = settings.preferredEngine(for: energy.tier)

        // Resolve whether to use Core ML ANE for this reranker (direct Core ML card, or ANE counterpart when preferred).
        var resolvedModel = model
        if model.runtime == .llamaGGUF,
           (pref == .coreML || (pref == .automatic && settings.preferNeuralEngine && energy.tier == .saver)),
           let coreCounterpart = ModelCatalog.coreMLCounterpart(for: model.id),
           ModelStore.isInstalled(coreCounterpart) {
            resolvedModel = coreCounterpart
        } else if model.runtime == .coreML,
                  pref == .llamaMetal,
                  let ggufCounterpart = ModelCatalog.ggufCounterpart(for: model.id),
                  ModelStore.isInstalled(ggufCounterpart) {
            resolvedModel = ggufCounterpart
        }

        let key = "\(resolvedModel.id)#\(energy.tier.rawValue)"
        if neuralRerankerKey != key || neuralReranker == nil {
            await neuralReranker?.unload()
            neuralReranker = nil
            if resolvedModel.runtime == .coreML, let core = CoreMLReranker(descriptor: resolvedModel) {
                neuralReranker = core
            } else {
                neuralReranker = try LlamaReranker(descriptor: resolvedModel, maxPerformance: maxMode)
            }
            neuralRerankerKey = key
        }
        return neuralReranker!
    }

    private func rerankFigures(query: String, figures: [FigureResultItem], model: ModelDescriptor) async throws -> [FigureResultItem] {
        let reranker = try await loadedReranker(model)
        let scores = try await reranker.score(query: query, documents: figures.map {
            RerankPrompt.figurePassage(title: $0.documentTitle, label: $0.label, caption: $0.caption, context: $0.surroundingContext)
        })
        return zip(figures, scores).sorted { $0.1 > $1.1 }.map(\.0)
    }

    private func neuralRerank(query: String, pool: [SearchResultItem], topK: Int, model: ModelDescriptor) async throws -> [SearchResultItem] {
        guard pool.count > 1 else { return pool }
        let reranker = try await loadedReranker(model)
        // Passage text: document title, breadcrumb and section text.
        let scores = try await reranker.score(query: query, documents: pool.map {
            RerankPrompt.passage(title: $0.documentTitle, breadcrumb: $0.breadcrumb, content: $0.matchedContent)
        })
        return zip(pool, scores)
            .sorted { $0.1 > $1.1 }
            .prefix(max(1, topK))
            .enumerated()
            .map { idx, pair in
                var item = pair.0
                item.rank = idx + 1
                // Logit → 0…1 so that the relevance meter stays meaningful.
                item.score = (Double(1 / (1 + exp(-pair.1))) * 1000).rounded() / 1000
                return item
            }
    }

    public func unloadNeuralReranker() async {
        await neuralReranker?.unload()
        neuralReranker = nil
        neuralRerankerKey = nil
    }

    public func searchFigures(
        query: String,
        scope: ScopeFilter? = nil,
        topK: Int = 8,
        source: String = "ui",
        engineOverride: EngineKind? = nil
    ) async throws -> FigureSearchResponsePayload {
        let start = DispatchTime.now()
        let settings = HippoSettingsManager.shared.settings
        let effectiveScope = resolveEffectiveScope(scope)
        let space = try db.activeVectorSpace()
        let eng = try await queryEngine(for: space, override: engineOverride)
        let qVec = try await eng.embedQuery(query, dimension: settings.embeddingDimension)
        let imageVec = await imageQueryVector(query, space: space)
        var figs = try db.searchFigures(queryText: query, queryVector: qVec, scope: effectiveScope, topK: topK,
                                        space: space, imageQueryVector: imageVec)
        for i in figs.indices {
            figs[i].croppedImagePath = PDFVisionPipeline.ensureCroppedFigureExists(figs[i])
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
        let roundedMs = (ms * 100).rounded() / 100
        let engineLabel = await eng.engineName

        try? db.logAgentEvent(AgentActivityEvent(
            source: source,
            operation: "figures",
            query: query,
            scopeSummary: effectiveScope.summaryDescription,
            resultCount: figs.count,
            figureCount: figs.count,
            latencyMs: roundedMs,
            engineUsed: engineLabel
        ))

        return FigureSearchResponsePayload(
            query: query,
            scope: effectiveScope,
            latencyMs: roundedMs,
            engine: engineLabel,
            figures: figs
        )
    }

    /// Returns all ready-cropped figures for a specific document page. If no cropped figures are stored yet
    /// (or their PNG files are missing on disk) and `cropIfMissing == true`, runs `PDFVisionPipeline.extractFiguresForPageOnDemand`
    /// so MCP agents can always pull ready-cropped images from any high-scoring page.
    public func getPageFigures(
        documentQuery: String,
        pageNumber: Int,
        cropIfMissing: Bool = true,
        source: String = "mcp"
    ) throws -> FigureSearchResponsePayload {
        let start = DispatchTime.now()
        guard let overview = try db.getDocumentOverview(titleOrID: documentQuery) else {
            throw HippoNotFound("Dokument „%@“ nicht gefunden.", documentQuery)
        }
        let doc = overview.document
        let targetPage = max(1, min(doc.pageCount, pageNumber))
        var figs = try db.fetchFiguresOnPage(
            documentID: doc.id,
            documentTitle: doc.title,
            documentPath: doc.filePath,
            collectionName: overview.collectionName,
            moduleName: overview.moduleName,
            pageNumber: targetPage
        )

        if !figs.isEmpty && cropIfMissing {
            for i in figs.indices {
                figs[i].croppedImagePath = PDFVisionPipeline.ensureCroppedFigureExists(figs[i])
            }
        }
        let filesPresent = !figs.isEmpty && figs.allSatisfy { FileManager.default.fileExists(atPath: $0.croppedImagePath) }
        if !filesPresent && cropIfMissing {
            let candidates = PDFVisionPipeline.extractFiguresForPageOnDemand(document: doc, pageNumber: targetPage)
            if !candidates.isEmpty {
                figs = candidates.map { cand in
                    FigureResultItem(
                        figureID: cand.id,
                        documentID: doc.id,
                        documentTitle: doc.title,
                        documentPath: doc.filePath,
                        collectionName: overview.collectionName,
                        moduleName: overview.moduleName,
                        pageNumber: cand.pageNumber,
                        breadcrumb: cand.breadcrumb,
                        label: cand.figureLabel,
                        caption: cand.captionText,
                        surroundingContext: cand.surroundingContext,
                        croppedImagePath: cand.croppedImagePath,
                        fullPageImagePath: cand.fullPageImagePath,
                        bbox: cand.bbox,
                        score: 1.0
                    )
                }
            }
        }

        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
        let roundedMs = (ms * 100).rounded() / 100
        let scope = ScopeFilter(documentIDs: [doc.id], pageStart: targetPage, pageEnd: targetPage)

        try? db.logAgentEvent(AgentActivityEvent(
            source: source,
            operation: "page_figures",
            query: "\(doc.title) S. \(targetPage)",
            scopeSummary: overview.collectionName,
            resultCount: figs.count,
            figureCount: figs.count,
            latencyMs: roundedMs,
            engineUsed: "Vision Page Cropper"
        ))

        return FigureSearchResponsePayload(
            query: "\(doc.title) – Seite \(targetPage)",
            scope: scope,
            latencyMs: roundedMs,
            engine: "Vision Page Cropper",
            figures: figs
        )
    }

    public func statusPayload(daemonActive: Bool) async throws -> DaemonStatusPayload {
        let eng = currentBackend
        let mem = Double(await eng.currentMemoryBytes()) / (1024.0 * 1024.0)
        let tree = try db.buildLibraryHierarchy(activeUIScope: activeUIScope)
        let chosenModel = ModelCatalog.model(id: (try? db.activeVectorSpace())?.modelID ?? "")?.name, fallbackName = await eng.engineName
        let guidance: String
        if !activeUIScope.isEmpty && enforceUIScopeForAgents {
            guidance = "Hinweis für KI-Agenten: Der Nutzer hat in der Desktop-App bereits einen aktiven Scope ausgewählt (\(activeUIScope.summaryDescription)). Wenn du in hippo_search_knowledge oder hippo_search_figures keine eigenen Filter übergibst (oder use_ui_selection=true setzt), suchst du automatisch in dieser Auswahl. Alternativ kannst du gezielt nach module (Fachrichtung/Projekt), collection (Sammlung), folder (Vorlesungsordner) oder document (Titel oder ID aus hierarchy) filtern."
        } else {
            guidance = "Hinweis für KI-Agenten: Wähle anhand von 'hierarchy' (Module/Fachrichtungen -> Collections/Sammlungen -> Folders/Ordner -> Documents/PDFs) den passenden Suchbereich aus und übergib module, collection, folder oder document (Name oder ID) an hippo_search_knowledge bzw. hippo_search_figures."
        }
        return DaemonStatusPayload(
            daemonActive: daemonActive,
            socketPath: HippoPaths.socketPath,
            // What the last search ran on; before the first one the name of the chosen model.
            activeEngine: lastSearchEngine ?? chosenModel ?? fallbackName,
            activeEngineKind: activeEngineKind,
            isTextTowerLoaded: await eng.isTextLoaded,
            isVisionTowerLoaded: await eng.isVisionLoaded,
            memoryMB: (mem * 10).rounded() / 10,
            activeUIScope: activeUIScope,
            enforceUIScopeForAgents: enforceUIScopeForAgents,
            agentGuidance: guidance,
            hierarchy: tree,
            modules: try db.listModules(),
            collections: try db.listCollections(),
            watchedFolders: try db.listWatchedFolders(),
            documents: try db.listDocuments()
        )
    }

    public func handleIPCRequest(_ request: IPCRequest, daemonActive: Bool = true) async -> IPCResponse {
        lastActivityDate = Date()
        let req = request.withinLimits
        do {
            switch req.action {
            case .status:
                let st = try await statusPayload(daemonActive: daemonActive)
                return IPCResponse(ok: true, status: st)

            case .switchEngine:
                guard let target = req.engine else {
                    return IPCResponse(ok: false, error: "Missing 'engine' parameter ('llama' or 'mlx')")
                }
                try await setEngine(target)
                let st = try await statusPayload(daemonActive: daemonActive)
                return IPCResponse(ok: true, status: st)

            case .setScope:
                if let newScope = req.scope {
                    updateUIScope(newScope)
                }
                let st = try await statusPayload(daemonActive: daemonActive)
                return IPCResponse(ok: true, status: st)

            case .search:
                guard let q = req.query, !q.isEmpty else {
                    return IPCResponse(ok: false, error: "Missing 'query' parameter")
                }
                let res = try await search(
                    query: q,
                    scope: req.scope,
                    contextChunks: req.contextChunks ?? 1,
                    includeFigures: req.includeFigures ?? true,
                    topK: req.topK ?? 6,
                    source: req.source,
                    engineOverride: req.engine,
                    content: req.content ?? .text,
                    chunkGranularity: req.chunkGranularity,
                    maxCharsPerChunk: req.maxCharsPerChunk,
                    minScore: req.minScore
                )
                return IPCResponse(ok: true, searchResponse: res)

            case .figures:
                guard let q = req.query, !q.isEmpty else {
                    return IPCResponse(ok: false, error: "Missing 'query' parameter")
                }
                let res = try await searchFigures(
                    query: q,
                    scope: req.scope,
                    topK: req.topK ?? 6,
                    source: req.source,
                    engineOverride: req.engine
                )
                return IPCResponse(ok: true, figureResponse: res)

            case .pageFigures:
                guard let dq = req.documentQuery, !dq.isEmpty else {
                    return IPCResponse(ok: false, error: "Missing 'documentQuery' parameter")
                }
                let page = req.pageNumber ?? req.scope?.pageStart ?? 1
                let res = try getPageFigures(
                    documentQuery: dq,
                    pageNumber: page,
                    cropIfMissing: req.cropIfMissing ?? true,
                    source: req.source
                )
                return IPCResponse(ok: true, figureResponse: res)

            case .expand:
                guard let cid = req.chunkID, !cid.isEmpty else {
                    return IPCResponse(ok: false, error: "Missing 'chunkID' parameter")
                }
                let start = DispatchTime.now()
                guard let expanded = try db.expandChunkContext(
                    chunkID: cid,
                    before: req.beforeChunks ?? 2,
                    after: req.afterChunks ?? 2
                ) else {
                    throw HippoNotFound("Abschnitt „%@“ nicht gefunden.", cid)
                }
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
                try? db.logAgentEvent(AgentActivityEvent(
                    source: req.source,
                    operation: "expand",
                    query: cid,
                    scopeSummary: expanded.documentTitle,
                    resultCount: 1,
                    figureCount: expanded.figuresOnPage.count,
                    latencyMs: (ms * 100).rounded() / 100,
                    engineUsed: "SQLite Direct"
                ))
                return IPCResponse(ok: true, expandedItem: expanded)

            case .documentOverview:
                guard let dq = req.documentQuery, !dq.isEmpty else {
                    return IPCResponse(ok: false, error: "Missing 'documentQuery' parameter")
                }
                guard let overview = try db.getDocumentOverview(titleOrID: dq) else {
                    throw HippoNotFound("Dokument „%@“ nicht gefunden.", dq)
                }
                try? db.logAgentEvent(AgentActivityEvent(
                    source: req.source,
                    operation: "toc_overview",
                    query: dq,
                    scopeSummary: overview.collectionName,
                    resultCount: overview.document.toc.count,
                    figureCount: overview.figures.count,
                    latencyMs: 1.2,
                    engineUsed: "SQLite Direct"
                ))
                return IPCResponse(ok: true, documentOverview: overview)

            case .indexPDF:
                guard let path = req.path else {
                    return IPCResponse(ok: false, error: "Missing 'path' parameter")
                }
                let colID = try resolveCollectionID(id: req.collectionID, name: req.collectionName)
                let doc = try await indexPDF(
                    at: URL(fileURLWithPath: path),
                    collectionID: colID,
                    engineKind: req.engine,
                    force: req.force ?? false
                )
                return IPCResponse(ok: true, indexedDocument: doc)

            case .indexFolder:
                guard let path = req.path else {
                    return IPCResponse(ok: false, error: "Missing 'path' parameter")
                }
                let colID = try resolveCollectionID(id: req.collectionID, name: req.collectionName)
                let docs = try await indexFolder(
                    at: URL(fileURLWithPath: path),
                    collectionID: colID,
                    engineKind: req.engine,
                    force: req.force ?? false
                )
                return IPCResponse(ok: true, indexedDocument: docs.first)

            case .benchmark:
                let report = await runBenchmarkCleanly()
                return IPCResponse(ok: true, benchmarkReport: report)

            case .readPages:
                guard let dq = req.documentQuery, !dq.isEmpty else {
                    return IPCResponse(ok: false, error: "Missing 'documentQuery' parameter")
                }
                guard let overview = try db.getDocumentOverview(titleOrID: dq) else {
                    throw HippoNotFound("Dokument „%@“ nicht gefunden.", dq)
                }
                let doc = overview.document
                let start = max(1, req.scope?.pageStart ?? 1)
                // Cap the range so an agent cannot accidentally pull a whole textbook into its context.
                let end = min(doc.pageCount, req.scope?.pageEnd ?? start, start + 19)
                let pages = try db.readPages(documentID: doc.id, from: start, to: max(start, end))
                try? db.logAgentEvent(AgentActivityEvent(
                    source: req.source,
                    operation: "read_pages",
                    query: "\(doc.title) S. \(start)-\(max(start, end))",
                    scopeSummary: overview.collectionName,
                    resultCount: pages.count,
                    figureCount: 0,
                    latencyMs: 0,
                    engineUsed: "SQLite Direct"
                ))
                return IPCResponse(ok: true, pageText: PageTextPayload(
                    documentID: doc.id,
                    documentTitle: doc.title,
                    documentPath: doc.filePath,
                    pageCount: doc.pageCount,
                    pages: pages.map { PageTextPayload.PageText(page: $0.page, text: $0.text) }
                ))
            }
        } catch {
            return IPCResponse(ok: false, error: (error as? HippoNotFound)?.text(in: req.language) ?? "\(error)")
        }
    }

    public func runBenchmarkCleanly(progress: (@Sendable (String) -> Void)? = nil) async -> EngineBenchmarkReport {
        let previousEngine = activeEngineKind
        await llamaBackend.unloadAll()
        await mlxBackend.unloadAll()
        let report = await EngineBenchmarkRunner.runFullComparison(progress: progress)
        try? await setEngine(previousEngine)
        return report
    }

    private func resolveCollectionID(id: String?, name: String?) throws -> String {
        let cols = try db.listCollections()
        if let id, let match = cols.first(where: { $0.id == id }) {
            return match.id
        }
        if let name, let match = cols.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
            return match.id
        }
        if id != nil || name != nil {
            let wanted = id ?? name ?? ""
            throw HippoNotFound("Sammlung „%@“ nicht gefunden. Vorhanden: %@", wanted, cols.map(\.name).joined(separator: ", "))
        }
        if let first = cols.first {
            return first.id
        }
        let defaultCol = LibraryCollection(id: "col_default", moduleID: "", name: "Allgemein")
        try db.saveCollection(defaultCol)
        return defaultCol.id
    }
}

// MARK: - UNIX Domain Socket Daemon Server (Runs inside Hippo.app)

public final class HippoSocketDaemon: @unchecked Sendable {
    private let service: HippoService
    public let socketPath: String
    private var serverFD: Int32 = -1
    private var acceptThread: Thread?
    private let stateLock = NSLock()
    public private(set) var isRunning: Bool = false
    public var onActivityLogged: (@Sendable () -> Void)?

    public init(service: HippoService, socketPath: String = HippoPaths.socketPath) {
        self.service = service
        self.socketPath = socketPath
        signal(SIGPIPE, SIG_IGN)
    }

    deinit {
        stop()
    }

    public func start() throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRunning else { return }

        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        Self.disableSigPipe(on: fd)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        _ = socketPath.withCString { cstr in
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                    strncpy(dst, cstr, maxLen - 1)
                }
            }
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        serverFD = fd
        isRunning = true

        let thread = Thread { [weak self] in
            self?.acceptLoop(fd: fd)
        }
        thread.name = "Hippo.SocketDaemon"
        thread.start()
        acceptThread = thread
    }

    public func stop() {
        stateLock.lock()
        let wasRunning = isRunning
        let fd = serverFD
        isRunning = false
        serverFD = -1
        stateLock.unlock()

        if wasRunning && fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            close(fd)
            unlink(socketPath)
        } else if FileManager.default.fileExists(atPath: socketPath) {
            unlink(socketPath)
        }
    }

    private func acceptLoop(fd: Int32) {
        while true {
            stateLock.lock()
            let active = isRunning
            stateLock.unlock()
            if !active { break }

            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(fd, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            Self.disableSigPipe(on: clientFD)

            let svc = self.service
            let callback = self.onActivityLogged
            Task.detached {
                defer { close(clientFD) }
                guard let reqData = Self.readLineData(from: clientFD) else { return }
                let response: IPCResponse
                if let request = try? JSONDecoder().decode(IPCRequest.self, from: reqData) {
                    response = await svc.handleIPCRequest(request, daemonActive: true)
                    callback?()
                } else {
                    response = IPCResponse(ok: false, error: "Invalid IPC JSON request")
                }
                if let respData = try? JSONEncoder().encode(response) {
                    var payload = respData
                    payload.append(0x0A)
                    Self.writeAll(payload, to: clientFD)
                }
            }
        }
    }

    fileprivate static func disableSigPipe(on fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    fileprivate static func readLineData(from fd: Int32) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n > 0 {
                if let nlIndex = chunk[0..<n].firstIndex(of: 0x0A) {
                    buffer.append(contentsOf: chunk[0..<nlIndex])
                    break
                } else {
                    buffer.append(contentsOf: chunk[0..<n])
                }
            } else {
                break
            }
        }
        return buffer.isEmpty ? nil : buffer
    }

    fileprivate static func writeAll(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}

// MARK: - UNIX Domain Socket Client (Used by CLI & MCP)

public enum HippoSocketClient {
    public struct ClientError: Error, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// Probes the UNIX domain socket and automatically unlinks stale socket files if the app is no longer running.
    public static func isDaemonRunning(socketPath: String = HippoPaths.socketPath) -> Bool {
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        HippoSocketDaemon.disableSigPipe(on: fd)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        _ = socketPath.withCString { cstr in
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                    strncpy(dst, cstr, maxLen - 1)
                }
            }
        }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if res == 0 {
            return true
        }
        if errno == ECONNREFUSED || errno == ENOENT {
            unlink(socketPath)
        }
        return false
    }

    public static func send(_ request: IPCRequest, socketPath: String = HippoPaths.socketPath) throws -> IPCResponse {
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ClientError("Socket creation failed (errno \(errno))")
        }
        defer { close(fd) }
        HippoSocketDaemon.disableSigPipe(on: fd)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        _ = socketPath.withCString { cstr in
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                    strncpy(dst, cstr, maxLen - 1)
                }
            }
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            if errno == ECONNREFUSED {
                unlink(socketPath)
            }
            throw ClientError("Hippo is not running or does not accept agents (\(socketPath)).")
        }

        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        HippoSocketDaemon.writeAll(payload, to: fd)

        guard let responseData = HippoSocketDaemon.readLineData(from: fd) else {
            throw ClientError("Empty response from Hippo daemon")
        }
        return try JSONDecoder().decode(IPCResponse.self, from: responseData)
    }
}
