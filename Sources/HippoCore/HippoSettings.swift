import Foundation

public enum AppAppearanceMode: String, Codable, CaseIterable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var displayName: String {
        switch self {
        case .system: return "Systemstandard (Automatisch)"
        case .light: return "Hell (Light Mode)"
        case .dark: return "Dunkel (Dark Mode)"
        }
    }
}

public enum IndexingThrottleMode: String, Codable, CaseIterable, Sendable {
    case turbo = "turbo"
    case balanced = "balanced"
    case ecoSilent = "ecoSilent"

    public var displayName: String {
        switch self {
        case .turbo: return "Turbo (alle Kerne & volle GPU)"
        case .balanced: return "Ausgewogen (GPU ca. ⅔ ausgelastet, leise)"
        case .ecoSilent: return "Minimal (GPU ca. ⅓ ausgelastet, Akku & Lüfter schonen)"
        }
    }

    public var shortName: String {
        switch self {
        case .turbo: return "Turbo"
        case .balanced: return "Ausgewogen"
        case .ecoSilent: return "Minimal"
        }
    }

    /// Pause after each GPU embedding step relative to its compute time (duty cycle): 0 = none, 0.5 ≈ GPU busy 2/3 of
    /// the time, 2.0 ≈ busy 1/3. A fixed delay alone cannot cap power: one image vector already takes ~0.2 s.
    public var dutyFactor: Double {
        switch self {
        case .turbo: return 0
        case .balanced: return 0.5
        case .ecoSilent: return 2.0
        }
    }

    public var delayNanoseconds: UInt64 {
        switch self {
        case .turbo: return 0
        case .balanced: return 50_000_000
        case .ecoSilent: return 180_000_000
        }
    }
}

public enum IdleMemoryMode: String, Codable, CaseIterable, Sendable {
    case standard = "standard"
    case aggressiveUnloadOnIdle = "aggressiveUnloadOnIdle"

    public var displayName: String {
        switch self {
        case .standard: return "Standard (Text-Encoder bleibt für ~10ms Antwortzeit geladen)"
        case .aggressiveUnloadOnIdle: return "Aggressiv (Nach Inaktivität komplett entladen — 0 Watt & minimaler RAM)"
        }
    }
}

/// How visual embeddings are generated when indexing pages with figures.
public enum ImageVectorMode: String, Codable, CaseIterable, Sendable {
    case adaptive = "adaptive"
    case fullPage = "fullPage"
    case cropsOnly = "cropsOnly"
    case disabled = "disabled"

    public var displayName: String {
        switch self {
        case .adaptive: return "Automatisch (Folie komplett · Skript-Bild mit Umfeld)"
        case .fullPage: return "Immer ganze Seite (1 Vektor pro Seite + Freistellungen)"
        case .cropsOnly: return "Einzelne Bildausschnitte (Crops mit Umfeld einbetten)"
        case .disabled: return "Aus (Nur Bildunterschriften / Text-Only)"
        }
    }
}

public enum EmbeddingTaskMode: String, Codable, CaseIterable, Sendable {
    case auto = "auto"
    case searchResult = "search"
    case questionAnswering = "qa"
    case factChecking = "fact_checking"

    public var displayName: String {
        switch self {
        case .auto: return "Automatisch (QA / Suche)"
        case .searchResult: return "Search Result (Suche)"
        case .questionAnswering: return "Question Answering (Fragen)"
        case .factChecking: return "Fact Checking (Fakten)"
        }
    }

    public func formatQuery(_ rawQuery: String, isAIMode: Bool = false) -> String {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("task:") {
            return trimmed
        }
        switch self {
        case .searchResult:
            return "task: search result | query: \(trimmed)"
        case .questionAnswering:
            return "task: question answering | query: \(trimmed)"
        case .factChecking:
            return "task: fact checking | query: \(trimmed)"
        case .auto:
            let lower = trimmed.lowercased()
            let rules = LanguageRules.current()
            let looksLikeQuestion = isAIMode || lower.contains("?")
                || rules.questionStarts.contains(where: { lower.hasPrefix($0) || lower.contains(" " + $0) })
                || rules.questionCues.contains(where: { lower.contains($0) })
            if looksLikeQuestion {
                return "task: question answering | query: \(trimmed)"
            } else {
                return "task: search result | query: \(trimmed)"
            }
        }
    }

    public static func formatDocument(title: String?, body: String) -> String {
        let cleanTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "none"
        return "title: \(cleanTitle) | text: \(body)"
    }
}

public enum RerankerModelKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case bgeRerankerV2M3 = "bge-reranker-v2-m3"
    case bgeRerankerV2Gemma = "bge-reranker-v2-gemma"
    case jinaRerankerV2Multilingual = "jina-reranker-v2-base-multilingual"
    case lexicalHybrid = "cortex-neural-hybrid"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bgeRerankerV2M3:
            return "BGE Reranker v2-M3 (Multilingual Cross-Encoder)"
        case .bgeRerankerV2Gemma:
            return "BGE Reranker v2-Gemma (Gemma-2B Cross-Encoder)"
        case .jinaRerankerV2Multilingual:
            return "Jina Reranker v2 Base Multilingual"
        case .lexicalHybrid:
            return "Wortregel (integriert, 0 MB RAM)"
        }
    }

    public var subtitle: String {
        switch self {
        case .bgeRerankerV2M3:
            return "Exzellent für Deutsch & Englisch (Informatik, Naturwissenschaften, Recht) • ~560 MB"
        case .bgeRerankerV2Gemma:
            return "Google Gemma-2B Architektur für tiefes semantisches Re-Ranking • ~1.1 GB"
        case .jinaRerankerV2Multilingual:
            return "Schneller multilingualer Cross-Encoder für lange Abschnitte • ~280 MB"
        case .lexicalHybrid:
            return "Sofort einsatzbereit ohne Download (< 2 ms Latenz, 0 MB Zusatz-VRAM)"
        }
    }

    public var huggingFaceRepo: String? {
        switch self {
        case .bgeRerankerV2M3: return "BAAI/bge-reranker-v2-m3"
        case .bgeRerankerV2Gemma: return "BAAI/bge-reranker-v2-gemma"
        case .jinaRerankerV2Multilingual: return "jinaai/jina-reranker-v2-base-multilingual"
        case .lexicalHybrid: return nil
        }
    }

    public var requiresDownload: Bool {
        self != .lexicalHybrid
    }

    public var estimatedSizeMB: Int {
        switch self {
        case .bgeRerankerV2M3: return 565
        case .bgeRerankerV2Gemma: return 1120
        case .jinaRerankerV2Multilingual: return 285
        case .lexicalHybrid: return 0
        }
    }
}

public enum LLMProviderPreset: String, Codable, CaseIterable, Sendable {
    case omlx = "omlx"
    case lmStudio = "lmstudio"
    case ollama = "ollama"
    case customOpenAI = "custom"

    /// Short name for pickers and badges.
    public var shortName: String {
        switch self {
        case .omlx: return "oMLX"
        case .lmStudio: return "LM Studio"
        case .ollama: return "Ollama"
        case .customOpenAI: return "Andere (OpenAI)"
        }
    }

    public var displayName: String {
        switch self {
        case .omlx: return "oMLX (Standard: Port 8000)"
        case .lmStudio: return "LM Studio (Standard: Port 1234)"
        case .ollama: return "Ollama (Standard: Port 11434)"
        case .customOpenAI: return "Anderer OpenAI-Endpunkt"
        }
    }

    /// Local model servers that support unloading models from unified memory.
    public var supportsModelUnload: Bool {
        self != .customOpenAI
    }

    public func defaultProfileName(isRemote: Bool) -> String {
        switch self {
        case .omlx: return isRemote ? "oMLX (Remote)" : "oMLX (Lokal)"
        case .lmStudio: return isRemote ? "LM Studio (Remote)" : "LM Studio (Lokal)"
        case .ollama: return isRemote ? "Ollama (Remote)" : "Ollama (Lokal)"
        case .customOpenAI: return isRemote ? "Eigener OpenAI-Endpunkt" : "Lokaler OpenAI-Endpunkt"
        }
    }

    public var defaultEndpointURL: String {
        switch self {
        case .omlx: return "http://127.0.0.1:8000/v1"
        case .lmStudio: return "http://127.0.0.1:1234/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .customOpenAI: return "http://127.0.0.1:8000/v1"
        }
    }

    public var defaultApiKey: String {
        switch self {
        case .omlx: return "admin"
        case .lmStudio: return "lm-studio"
        case .ollama: return ""
        case .customOpenAI: return ""
        }
    }
}

public enum AISynthesisTriggerMode: String, Codable, CaseIterable, Sendable {
    case automatic = "automatic"
    case onDemand = "onDemand"
    case disabled = "disabled"

    public var displayName: String {
        switch self {
        case .automatic: return "Automatisch bei jeder Suchanfrage (wenn KI-Modus aktiv)"
        case .onDemand: return "Nur auf Klick ('KI-Antwort generieren')"
        case .disabled: return "Deaktiviert (Nur Abschnitte anzeigen)"
        }
    }
}

public enum ChunkDisplayMode: String, Codable, CaseIterable, Sendable {
    case cleaned = "cleaned"
    case raw = "raw"

    public var displayName: String {
        switch self {
        case .cleaned: return "Bereinigter Lesetext (Silbentrennung & Umbrüche gefixt)"
        case .raw: return "Originaler Roh-Extrakt"
        }
    }
}

/// Language of the indexed material: steers the rule-based parts (question detection, stop words,
/// follow-up rules, caption patterns). Embeddings themselves are multilingual.
public enum ContentLanguage: String, Codable, CaseIterable, Sendable {
    case mixed = "mixed"
    case german = "de"
    case english = "en"

    public var displayName: String {
        switch self {
        case .mixed: return "Deutsch & Englisch gemischt"
        case .german: return "Überwiegend Deutsch"
        case .english: return "Überwiegend Englisch"
        }
    }
}

public enum AnswerLanguage: String, Codable, CaseIterable, Sendable {
    case auto = "auto"
    case german = "de"
    case english = "en"

    public var displayName: String {
        switch self {
        case .auto: return "Wie die Frage"
        case .german: return "Immer Deutsch"
        case .english: return "Immer Englisch"
        }
    }

    /// Study material has a topic instead of a question. "As the question" then means the language of the topic,
    /// and that of the interface if the topic could be either ("Raft") or is empty.
    public func resolved(for topic: String, interface: AnswerLanguage = .interface) -> AnswerLanguage {
        guard self == .auto else { return self }
        switch LanguageRules.detectLanguage(topic) {
        case .german: return .german
        case .english: return .english
        default: return interface
        }
    }

    public static var interface: AnswerLanguage {
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? .english : .german
    }

    /// Instruction appended to the system prompt.
    public var instruction: String {
        switch self {
        case .auto: return "Antworte in der Sprache, in der die Frage gestellt wurde (Deutsch oder Englisch), auch wenn die Quellen eine andere Sprache haben. Fachbegriffe aus den Quellen darfst du beibehalten."
        case .german: return "Antworte immer auf Deutsch, auch wenn Frage oder Quellen englisch sind. Englische Fachbegriffe darfst du in Klammern ergänzen."
        case .english: return "Always answer in English, even if the question or the sources are in German. You may add German terms in parentheses."
        }
    }
}

/// Active RAG-Store indexing & retrieval engine (all share the underlying SQLite + VectorIndex foundation).
public enum RAGStoreEngineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case hybrid = "hybrid"
    case graph = "graph"
    case tree = "tree"
    case connected = "connected"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hybrid: return "Hybrid (Standard)"
        case .graph: return "Graph-Store"
        case .tree: return "Baum-Store"
        case .connected: return "Vernetzt"
        }
    }

    public var subtitle: String {
        switch self {
        case .hybrid: return "Vektoren + Exakt + Teilwort + Vision + Auto-Merging – schnellste Allround-Basis"
        case .graph: return "HippoRAG 2 (PPR) + PathRAG – verbindet Fachbegriffe über Dokumente hinweg"
        case .tree: return "PageIndex Smart-TOC + RAPTOR – Kapitelkontext für Lehrbücher & Überblicke"
        case .connected: return "Kombiniert Hybrid, Graph-PPR & Baum-TOC für maximale Tiefe und Breite"
        }
    }

    public var symbol: String {
        switch self {
        case .hybrid: return "square.stack.3d.down.right"
        case .graph: return "point.3.connected.trianglepath.dotted"
        case .tree: return "list.bullet.indent"
        case .connected: return "sparkles.rectangle.stack"
        }
    }

    /// Short recommendation tag shown on the card in Settings → Search.
    public var recommendationBadge: String {
        switch self {
        case .hybrid: return "Empfohlen"
        case .graph: return "Multi-Hop"
        case .tree: return "Kapitel & Überblick"
        case .connected: return "Komplexe Fragen"
        }
    }

    /// Accuracy rating from the reference test (100 medical queries + 25 multi-hop pairs).
    public var accuracyStars: Int {
        switch self {
        case .hybrid, .graph, .tree, .connected: return 3
        }
    }

    public var speedLabel: String {
        switch self {
        case .hybrid: return "Sehr schnell"
        case .graph: return "Schnell"
        case .tree: return "Mittel"
        case .connected: return "Mittel"
        }
    }

    public var speedSymbol: String {
        switch self {
        case .hybrid: return "bolt.fill"
        case .graph: return "hare.fill"
        case .tree: return "gauge.with.dots.needle.50percent"
        case .connected: return "gauge.with.dots.needle.50percent"
        }
    }

    /// Guidance on which answer LLM size class works best with this store's context shape.
    public var modelSuitability: String {
        switch self {
        case .hybrid: return "Ideal für kleine lokale Modelle (4B–14B)"
        case .graph: return "Stark ab 4B lokal · Top für Querverbindungen"
        case .tree: return "Ideal ab 8B lokal & lange Lehrbücher"
        case .connected: return "Ideal für 14B–70B & API-Modelle"
        }
    }

    public var modelSuitabilitySymbol: String {
        switch self {
        case .hybrid: return "laptopcomputer"
        case .graph: return "cpu"
        case .tree: return "book.closed"
        case .connected: return "server.rack"
        }
    }

    /// Lab-verified best local embedding & reranker pairings for this RAG-Store engine (`lab/results/rag_v2_accuracy.md`).
    public var recommendedEngines: String {
        switch self {
        case .hybrid: return "Embed: Alle (Nemotron 1B, Jina, EG2) · Rerank: optional"
        case .graph: return "Embed: Nemotron 1B/8B, EG2, Granite · Rerank: Nemotron 1B"
        case .tree: return "Embed: Nemotron 8B/1B, Qwen3-VL · Rerank: Nemotron 1B"
        case .connected: return "Embed: Nemotron 1B/8B, Qwen3-VL · Rerank: beide"
        }
    }
}

/// How the Graph-Store extracts entities and relations during build.
public enum GraphBuildMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fastNLP = "fast_nlp"
    case llmOpenIE = "llm_openie"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fastNLP: return "Schnell ohne KI (Lazy-HippoRAG)"
        case .llmOpenIE: return "Präzise mit KI (OpenIE-Relationen)"
        }
    }

    public var subtitle: String {
        switch self {
        case .fastNLP: return "Apple NaturalLanguage + medizinische Fachbegriffe · ohne Sprachmodell · Sekunden"
        case .llmOpenIE: return "Das Sprachmodell liest die Beziehungen aus jedem Dokument · beim Import dauert das je Dokument etwa 15 Sekunden länger"
        }
    }
}

/// Retrieval depth per query in the Ask view.
/// When Hippo spaces out its requests to a language model on this Mac.
public enum LLMWattCapMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, energySaver, always
    public var id: String { rawValue }
}

public enum SearchDepthMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fast = "fast"
    case connected = "connected"
    case deepResearch = "deep_research"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fast: return "Schnell"
        case .connected: return "Vernetzt"
        case .deepResearch: return "Tiefenrecherche"
        }
    }

    public var subtitle: String {
        switch self {
        case .fast: return "Direkte Suche im gewählten RAG-Store"
        case .connected: return "Kombiniert Hybrid-Suche mit Graph- & Baum-Kontext"
        case .deepResearch: return "Mehrstufige KI-Recherche mit eigenen Werkzeug-Schritten"
        }
    }

    public var symbol: String {
        switch self {
        case .fast: return "bolt.fill"
        case .connected: return "point.3.connected.trianglepath.dotted"
        case .deepResearch: return "sparkle.magnifyingglass"
        }
    }
}

/// User-selectable accent colour (the only visual customisation besides light/dark).
public enum AccentChoice: String, Codable, CaseIterable, Sendable {
    case indigo, blue, teal, green, orange, pink, purple, graphite

    public var displayName: String {
        switch self {
        case .indigo: return "Indigo"
        case .blue: return "Blau"
        case .teal: return "Petrol"
        case .green: return "Grün"
        case .orange: return "Orange"
        case .pink: return "Rosa"
        case .purple: return "Violett"
        case .graphite: return "Graphit"
        }
    }

    /// Primary and secondary RGB components (0…1) for gradients.
    public var rgb: (primary: (Double, Double, Double), secondary: (Double, Double, Double)) {
        switch self {
        case .indigo: return ((0.38, 0.40, 0.98), (0.20, 0.70, 0.95))
        case .blue: return ((0.10, 0.48, 0.98), (0.25, 0.78, 0.98))
        case .teal: return ((0.05, 0.60, 0.62), (0.20, 0.80, 0.70))
        case .green: return ((0.18, 0.66, 0.36), (0.55, 0.82, 0.30))
        case .orange: return ((0.96, 0.52, 0.12), (0.98, 0.74, 0.20))
        case .pink: return ((0.92, 0.30, 0.55), (0.98, 0.52, 0.48))
        case .purple: return ((0.60, 0.36, 0.94), (0.86, 0.42, 0.90))
        case .graphite: return ((0.40, 0.43, 0.48), (0.58, 0.62, 0.68))
        }
    }
}

/// Language of the app interface (labels, menus). Takes effect after a restart.
public enum InterfaceLanguage: String, Codable, CaseIterable, Sendable {
    case system, german = "de", english = "en"

    public var displayName: String {
        switch self {
        case .system: return "Systemsprache"
        case .german: return "Deutsch"
        case .english: return "English"
        }
    }
}

public enum QuickSearchShortcut: String, Codable, CaseIterable, Sendable {
    case optionCommandSpace = "optionCommandSpace"
    case optionSpace = "optionSpace"
    case controlSpace = "controlSpace"
    case commandShiftH = "commandShiftH"

    public var displayName: String {
        switch self {
        case .optionCommandSpace: return "⌥⌘ Leertaste"
        case .optionSpace: return "⌥ Leertaste"
        case .controlSpace: return "⌃ Leertaste"
        case .commandShiftH: return "⇧⌘H"
        }
    }

    public var shortBadge: String {
        switch self {
        case .optionCommandSpace: return "⌥⌘Space"
        case .optionSpace: return "⌥Space"
        case .controlSpace: return "⌃Space"
        case .commandShiftH: return "⇧⌘H"
        }
    }
}

/// Top-level energy & performance mode shared across Settings, Menu Bar and PowerManager.
public enum HippoEnergyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case saver = "saver"
    case balanced = "balanced"
    case maximum = "maximum"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .saver: return "Energiesparen"
        case .balanced: return "Ausgewogen"
        case .maximum: return "Maximal"
        }
    }

    public var symbol: String {
        switch self {
        case .auto: return "bolt.badge.automatic"
        case .saver: return "leaf.fill"
        case .balanced: return "gauge.with.dots.needle.50percent"
        case .maximum: return "hare.fill"
        }
    }

    public var caption: String {
        caption(hasEfficiencyTier: HippoHardwareProfile.current.hasEfficiencyTier, isDesktop: HippoHardwareProfile.current.isDesktop)
    }

    /// Context-aware description that omits battery claims on Desktops and avoids
    /// claiming efficiency cores on chips without an Efficiency perflevel.
    public func caption(hasEfficiencyTier: Bool, isDesktop: Bool) -> String {
        switch self {
        case .auto:
            return isDesktop
                ? "Passt sich automatisch an den macOS-Stromsparmodus an"
                : "Netzteil: Maximal · Akku: Sparsam · Stromsparmodus: Sparsam"
        case .saver:
            return hasEfficiencyTier
                ? "1 Hintergrund-Worker auf Effizienzkernen, kleine Batches, minimaler Speicher"
                : "1 Hintergrund-Worker, kleine Batches, minimaler Speicher"
        case .balanced:
            return "Mittlere Worker- & Batch-Größe, ausgewogene GPU-Last"
        case .maximum:
            return "Volle Parallelisierung, große Batches, maximale Geschwindigkeit"
        }
    }

    public static func availableCases(hasInternalBattery: Bool) -> [HippoEnergyMode] {
        hasInternalBattery ? [.auto, .saver, .balanced, .maximum] : [.saver, .balanced, .maximum]
    }

    public static func from(_ s: HippoSettings) -> HippoEnergyMode? {
        from(throttling: s.throttlingMode, battery: s.batteryThrottlingMode)
    }

    public static func from(throttling: IndexingThrottleMode, battery: IndexingThrottleMode) -> HippoEnergyMode? {
        switch (throttling, battery) {
        case (.turbo, .balanced), (.turbo, .ecoSilent): return .auto
        case (.ecoSilent, .ecoSilent): return .saver
        case (.balanced, .balanced), (.balanced, .ecoSilent): return .balanced
        case (.turbo, .turbo): return .maximum
        default: return nil
        }
    }

    public func apply(to s: inout HippoSettings) {
        s.energyMode = self
        switch self {
        case .auto:
            s.throttlingMode = .turbo
            s.batteryThrottlingMode = .ecoSilent
            s.idleMemoryMode = .aggressiveUnloadOnIdle
            s.idleTimeoutMinutes = 5
            s.pauseOnLowPowerMode = true
        case .saver:
            s.throttlingMode = .ecoSilent
            s.batteryThrottlingMode = .ecoSilent
            s.idleMemoryMode = .aggressiveUnloadOnIdle
            s.idleTimeoutMinutes = 2
            s.pauseOnLowPowerMode = true
        case .balanced:
            s.throttlingMode = .balanced
            s.batteryThrottlingMode = .balanced
            s.idleMemoryMode = .aggressiveUnloadOnIdle
            s.idleTimeoutMinutes = 5
        case .maximum:
            s.throttlingMode = .turbo
            s.batteryThrottlingMode = .turbo
            s.indexOnlyOnACPower = false
            s.idleMemoryMode = .standard
            s.idleTimeoutMinutes = 15
        }
    }
}

/// One OpenAI-compatible server (local oMLX/LM Studio/Ollama or a remote/custom endpoint).
public struct LLMServerProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var preset: LLMProviderPreset
    public var endpointURL: String
    public var apiKey: String
    public var model: String
    public var isRemote: Bool
    /// Max parallel LLM requests for Create & background indexing (Continuous Batching; Find remains single-stream).
    public var maxParallelRequests: Int

    public init(id: String = UUID().uuidString, name: String, preset: LLMProviderPreset = .omlx, endpointURL: String,
                apiKey: String = "", model: String = "", isRemote: Bool = false, maxParallelRequests: Int? = nil) {
        self.id = id
        self.name = name
        self.preset = preset
        self.endpointURL = endpointURL
        self.apiKey = apiKey
        self.model = model
        self.isRemote = isRemote
        let fallback = isRemote ? 6 : (preset == .ollama ? 2 : 4)
        self.maxParallelRequests = max(1, min(8, maxParallelRequests ?? fallback))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        preset = try c.decodeIfPresent(LLMProviderPreset.self, forKey: .preset) ?? .omlx
        endpointURL = try c.decode(String.self, forKey: .endpointURL)
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        isRemote = try c.decodeIfPresent(Bool.self, forKey: .isRemote) ?? false
        let fallback = isRemote ? 6 : (preset == .ollama ? 2 : 4)
        let decodedParallel = try c.decodeIfPresent(Int.self, forKey: .maxParallelRequests) ?? fallback
        maxParallelRequests = max(1, min(8, decodedParallel))
    }

    /// Always resolves to the user's custom name (e.g. "OpenRouter", "Uni-Cluster"), falling back to a clear preset label.
    public var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? preset.defaultProfileName(isRemote: isRemote) : trimmed
    }

    /// Whether unloading models via the server API is supported for this endpoint.
    public var supportsUnload: Bool {
        preset.supportsModelUnload
    }

    public static func make(
        preset: LLMProviderPreset,
        isRemote: Bool,
        name: String? = nil,
        model: String = ""
    ) -> LLMServerProfile {
        let defaultName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (defaultName?.isEmpty == false) ? defaultName! : preset.defaultProfileName(isRemote: isRemote)
        let url = (!isRemote && preset != .customOpenAI) ? preset.defaultEndpointURL : ""
        let key = (!isRemote && preset != .customOpenAI) ? preset.defaultApiKey : ""
        return LLMServerProfile(
            id: UUID().uuidString,
            name: title,
            preset: preset,
            endpointURL: url,
            apiKey: key,
            model: model,
            isRemote: isRemote
        )
    }

    public static func defaultLocal(model: String = "") -> LLMServerProfile {
        LLMServerProfile(id: "local", name: "oMLX (Lokal)", preset: .omlx, endpointURL: "http://127.0.0.1:8000/v1", apiKey: "admin", model: model, isRemote: false)
    }

    public static func defaultRemote(model: String = "Qwen3.6-35B-A3B-oQ6e-fp16-mtp") -> LLMServerProfile {
        LLMServerProfile(id: "remote", name: "oMLX (Remote)", preset: .omlx, endpointURL: "http://remote-host.local:8072/v1",
                         apiKey: "admin", model: model.isEmpty ? "Qwen3.6-35B-A3B-oQ6e-fp16-mtp" : model, isRemote: true)
    }
}

public struct HippoSettings: Codable, Equatable, Sendable {
    // 1. Erscheinungsbild & Systemintegration
    public var appearanceMode: AppAppearanceMode = .system
    /// Flow look (theme, text size, accent, glass, colour field, motion). Replaces `appearanceMode` / `accentChoice`,
    /// which stay only to read settings written under the former app name.
    public var appearance = AppearanceSettings()
    public var accentChoice: AccentChoice = .indigo
    public var interfaceLanguage: InterfaceLanguage = .system
    public var showMenuBarItem: Bool = true
    public var showDockIcon: Bool = true
    public var autoOpenMainWindowOnLaunch: Bool = true

    // 2. Speicherpfade
    public var customStorageDirectory: String = ""

    // 3. Energie & Akku-Management
    public var energyMode: HippoEnergyMode = .auto
    public var hardwareMemoryTier: HardwareMemoryTierSetting = .auto
    public var desktopLoadBudget: DesktopLoadBudget = .full
    public var indexOnlyOnACPower: Bool = false
    public var pauseOnLowPowerMode: Bool = true
    public var throttlingMode: IndexingThrottleMode = .turbo
    public var batteryThrottlingMode: IndexingThrottleMode = .ecoSilent
    public var idleMemoryMode: IdleMemoryMode = .aggressiveUnloadOnIdle
    public var idleTimeoutMinutes: Int = 5
    /// Uses Apple Neural Engine via Core ML for supported models when installed (0% GPU load).
    public var preferNeuralEngine: Bool = true
    /// Engine preference per energy tier (default `.automatic` = Standard).
    public var engineForSaverMode: EnergyEnginePreference = .automatic
    public var engineForBalancedMode: EnergyEnginePreference = .automatic
    public var engineForMaximumMode: EnergyEnginePreference = .automatic
    /// Unload previously resident embedding/reranker engine before loading another engine/model to prevent RAM stacking.
    public var unloadBeforeSwitchingModel: Bool = true
    /// Automatically fall back to llama.cpp Metal when Core ML / ANE is unavailable or fails to load.
    public var allowCoreMLFallbackToLlama: Bool = true
    /// In Maximum mode, split bulk indexing across GPU (llama.cpp) and Neural Engine (Core ML) simultaneously when both are installed.
    public var allowDualGPUAndANEInMaxMode: Bool = true
    /// Optional Advanced overrides (0 = automatic from active energy mode).
    public var advancedEmbedBatchChunks: Int = 0
    public var advancedLlamaContextTokens: Int = 0
    public var advancedMLXCacheLimitMB: Int = 0
    public var advancedRenderWorkers: Int = 0
    public var advancedMaxChunkTokens: Int = 0

    /// Local LLM endpoint lifecycle (oMLX, LM Studio, Ollama): auto-start server, auto-load model, optional idle unload.
    public var autoStartLocalEndpoint: Bool = true
    public var autoLoadEndpointModel: Bool = true
    public var autoUnloadEndpointModelOnIdle: Bool = false
    public var endpointIdleUnloadMinutes: Int = 10
    /// Configurable user-space Watt caps (0 = off) for local indexing and local LLM endpoints (remote clusters unaffected).
    public var batteryWattCap: Int = 15
    public var acWattCap: Int = 0
    /// Watt cap for language models that run on this Mac, apart from the one for indexing.
    public var llmWattCapMode: LLMWattCapMode = .off
    public var llmWattCap: Int = 20
    /// Continuous Batching policy for Create & background enrichment (Search / Find stays single-stream).
    public var llmBatchingMode: LLMBatchingMode = .automatic

    // 4. Chunking & Textextraktion
    public var targetChunkSize: Int = 850
    public var chunkOverlap: Int = 150
    public var minChunkLength: Int = 60

    // 5. EmbeddingGemma 2 & Suche (MRL Dimensionen, Text-Only, Task-Prompts)
    public var defaultEngine: EngineKind = .llamaMetal
    public var embeddingDimension: MatryoshkaDimension = .d768
    /// How visual vectors are computed for figures during indexing: adaptive (full slide for lectures, contextual crop for scripts/books), full page, crops only, or disabled.
    public var imageVectorMode: ImageVectorMode = .adaptive {
        didSet {
            let enabled = (imageVectorMode != .disabled)
            if imageVectorsEnabled != enabled { imageVectorsEnabled = enabled }
        }
    }
    /// Image vectors for figures (vision tower of EmbeddingGemma). Synchronized with `imageVectorMode`.
    public var imageVectorsEnabled: Bool = true {
        didSet {
            if !imageVectorsEnabled && imageVectorMode != .disabled {
                imageVectorMode = .disabled
            } else if imageVectorsEnabled && imageVectorMode == .disabled {
                imageVectorMode = .adaptive
            }
        }
    }
    public var embeddingTaskMode: EmbeddingTaskMode = .auto
    /// What the ask view searches: text and figures together (default), only text, or only figures.
    public var searchContentMode: SearchContentMode = .all
    /// Figures need at least this similarity to appear among mixed results (text-to-image scores run lower).
    public var minFigureScore: Double = 0.25
    /// At most this many figures go to a vision-capable AI model with the question.
    public var maxImagesForLLM: Int = 4

    // 6. Ergebnis-Anzeige & Retrieval-Umfang
    public var chunkDisplayMode: ChunkDisplayMode = .cleaned
    public var retrievalTopKPool: Int = 20
    public var maxDisplayedResults: Int = 8
    public var defaultTopK: Int = 8
    public var defaultContextRadius: Int = 1
    public var showSurroundingContextExpanded: Bool = true
    /// Own weights for the passage search instead of the text model's lab-tuned ones (`SearchWeights.recommended`).
    public var customSearchWeights: Bool = false
    public var searchWeights: SearchWeights = SearchWeights(word: 0, exact: 0.25, trigram: 0.25)
    public var hybridDenseWeight: Double = 0.65
    public var hybridBM25Weight: Double = 0.35
    public var minCosineScore: Double = 0.32
    /// Merge neighbouring hits from the same section into one coherent parent passage.
    public var enableAutoMerging: Bool = true
    /// Swappable RAG-Store indexing & retrieval engine.
    public var ragStoreEngine: RAGStoreEngineKind = .hybrid
    /// Graph-Store extraction mode (Model-free Lazy-HippoRAG vs. LLM OpenIE).
    public var graphBuildMode: GraphBuildMode = .fastNLP
    /// Per-query depth mode in the Ask view (Fast / Connected / Deep Research).
    public var searchDepthMode: SearchDepthMode = .fast
    /// Compute recursive RAPTOR cluster summaries on top of the deterministic Smart-TOC tree.
    public var enableTreeRAPTORSummaries: Bool = false
    /// Use stored Contextual Retrieval headers & atomic propositions during search/synthesis.
    public var enableContextualEnrichment: Bool = false

    // 7. Re-Ranker Einstellungen
    public var enableReranker: Bool = true
    public var selectedRerankerModel: RerankerModelKind = .bgeRerankerV2M3
    public var rerankCandidatePoolSize: Int = 18
    /// Catalogue id of the cross-encoder that re-sorts the hits (nil = off, the default). When set and installed it
    /// replaces the lexical rule. Stored as `neuralReranker` by older versions (same ids, "none" = off).
    public var rerankerModelID: String? = nil

    // Modelle
    /// Text-search model picked in the catalogue; nil = the model of the active index. Differs from the active index
    /// until "Neu indizieren" has built the new one ("Modell gewechselt – Index muss neu angelegt werden").
    public var embeddingModelID: String? = nil
    /// Vision model used for figure vectors; nil = use the active embedding model if it supports images, else EmbeddingGemma 2.
    public var imageEmbeddingModelID: String? = nil
    /// Speech-to-text model for lecture recordings (default: built-in Apple SpeechAnalyzer).
    public var transcriptionModelID: String = ModelCatalog.Recommended.transcription
    /// Generate short AI descriptions for figures while indexing (uses the model assigned to `.imageDescription`).
    public var enableAIImageDescriptions: Bool = false
    /// Pause lecture transcription on battery power (unless in Max / turbo energy mode).
    public var transcribeOnlyOnACPower: Bool = true
    /// Unload local speech recognition models immediately once a transcription batch or voice query finishes.
    public var unloadTranscriberImmediately: Bool = true
    /// Active text-to-speech engine for local audio learning & podcasts (default: Apple System 0 MB; upgrades on install).
    public var ttsModelID: String = ModelCatalog.Recommended.tts
    /// Voice ID for Podcast Host A (or single-speaker reading).
    public var ttsVoiceHostA: String = "M1"
    /// Voice ID for Podcast Host B (distinct second voice in 2-speaker dialogues).
    public var ttsVoiceHostB: String = "F1"
    /// Speech rate multiplier for neural TTS (0.75...1.45, default 1.05).
    public var ttsSpeed: Double = 1.05
    /// macOS voice for reading documents aloud; empty = best installed voice of the language.
    public var readerSystemVoiceID: String = ""
    /// Speed of reading aloud (0.8–2).
    public var readerSpeechRate: Double = 1.0
    /// The model may look into the rest of the library when the open document does not answer a question.
    public var readerAsksLibrary: Bool = true
    /// Two questions that lead on after every answer in the reader.
    public var readerSuggestsQuestions: Bool = true
    /// Days without use after which study artifacts and chats move to the archive; 0 = never.
    public var artifactAutoArchiveDays: Int = 0
    /// Days after which archive and trash are emptied; 0 = never.
    public var artifactAutoDeleteDays: Int = 0
    /// Unload local neural TTS models immediately after playback or `.m4a` export finishes.
    public var unloadTTSImmediately: Bool = true
    /// Additionally compute direct audio embeddings when using an audio-capable embedding model (EmbeddingGemma 2).
    public var directAudioEmbeddingsEnabled: Bool = false
    /// Starred catalogue models, listed first.
    public var favoriteModelIDs: [String] = []

    // Sprache
    public var contentLanguage: ContentLanguage = .mixed
    public var answerLanguage: AnswerLanguage = .auto

    // 8. Lokale KI-Synthese (oMLX / LM Studio / OpenAI Endpoint)
    public var enableAISynthesis: Bool = true
    public var enableThinking: LLMChoice<Bool> = false
    public var aiSynthesisTrigger: AISynthesisTriggerMode = .automatic
    /// Server profiles for AI answers; the active one is mirrored into the llm* fields below.
    public var llmProfiles: [LLMServerProfile] = []
    public var activeLLMProfileID: String = ""
    /// Profile used once when the active server does not answer ("" = no fallback, "apple" = Apple on this Mac).
    public var fallbackLLMProfileID: String = ""
    /// Who writes the answers: "" = the active server profile, or an Apple model (`AnswerProviderID`).
    public var answerProviderID: String = AnswerProviderID.server
    /// Provider per other task (`AITask` raw value → "" = like the answers, an Apple id or a profile id).
    public var taskProviders: [String: String] = [:]
    /// Apple Private Cloud Compute may be used (requests leave the Mac). Off by default.
    public var allowPrivateCloudCompute: Bool = false
    /// Experimental Apple Neural Engine LLM via Core AI (macOS 27+). Off by default.
    public var allowCoreAILLM: Bool = false
    /// Local path to a Core AI `LanguageBundle` directory for the experimental Neural Engine LLM provider.
    public var coreAILLMModelPath: String = ""
    public var llmProviderPreset: LLMProviderPreset = .omlx
    public var llmEndpointURL: String = "http://127.0.0.1:8000/v1"
    public var llmApiKey: String = "admin"
    /// Only for gated models such as Phonon 40M German. Encrypted in the file like the API keys (`SettingsSecrets`).
    public var huggingFaceToken: String = ""
    public var llmSelectedModel: String = "Qwen3.5-4B-MLX-4bit"
    public var llmTemperature: LLMChoice<Double> = .server
    public var llmMaxTokens: LLMChoice<Int> = 1024
    /// Tokens on top of the length for a model that thinks before it writes. Qwen 3.6 thinks 9,000 tokens about a slide deck.
    public var llmThinkingReserve: Int = 16_384
    /// Deviations per task (`AITask` raw value); missing: `LLMTaskParameters.standard`.
    public var llmTaskParameters: [String: LLMTaskParameters] = [:]
    /// 1: the temperature may be left to the server. Files before that always hold a number.
    public var llmParameterRevision: Int = 1
    public var maxChunksForLLM: Int = 5
    /// Per-model profiles (Model Profile > Global Settings > Server Defaults), keyed by normalized model ID.
    public var llmModelProfiles: [String: LLMModelProfile] = [:]
    /// Active built-in or custom answer prompt template ID.
    public var activeAnswerTemplateID: String = LLMAnswerTemplate.preciseID
    /// User-created custom answer prompt templates.
    public var customAnswerTemplates: [LLMAnswerTemplate] = []
    /// User-added custom Hugging Face models (GGUF / Core ML) merged into the catalogue.
    public var customCatalogModels: [ModelDescriptor] = []
    public var llmSystemPrompt: String = """
Du bist ein präziser wissenschaftlicher und technischer Fachassistent in Hippo. \
Beantworte die gestellte Frage direkt, strukturiert und ausschließlich auf Basis der übergebenen Dokumentabschnitte. \
Nenne konkrete Fakten (z. B. genaue Parameter, Grenzwerte, Algorithmen, Definitionen) und zitiere deine Quellen im Text immer mit der Nummer des jeweiligen Abschnitts in eckigen Klammern wie [1], [2]. \
Wenn die Antwort nicht in den Quellen enthalten ist, weise klar darauf hin.
"""

    // 9. Apple Vision Figure-Cropping
    public var enableFigureCropping: Bool = true
    public var minFigureAreaRatio: Double = 0.08
    public var renderDPI: Int = 150

    // 10. Agenten-Zugriff (CLI & MCP über den App-Daemon)
    public var agentAccessEnabled: Bool = true
    public var shareSelectionWithAgents: Bool = true

    // 11. Ordner-Synchronisation (noch nicht implementiert, nur für Rückwärtskompatibilität)
    public var autoWatchFolders: Bool = true
    public var watchIntervalMinutes: Int = 30

    // 12. Systemintegration
    public var quickSearchEnabled: Bool = true
    public var quickSearchShortcut: QuickSearchShortcut = .optionCommandSpace

    // 13. Ersteinrichtung / Onboarding
    public var hasCompletedOnboarding: Bool = false

    public var shouldShowOnboarding: Bool {
        if !hasCompletedOnboarding {
            let status = HippoModelDownloader.checkEmbeddingGemmaStatus()
            let hasDB = FileManager.default.fileExists(atPath: HippoPaths.databaseURL.path)
            if status.isReady && hasDB {
                return false
            }
            return true
        }
        return false
    }

    public init() { ensureProfiles() }

    public func preferredEngine(for tier: EffectiveEnergyProfile.Tier) -> EnergyEnginePreference {
        switch tier {
        case .saver: return engineForSaverMode
        case .balanced: return engineForBalancedMode
        case .maximum: return engineForMaximumMode
        }
    }

    public mutating func resetAdvancedEngineOverrides() {
        advancedEmbedBatchChunks = 0
        advancedLlamaContextTokens = 0
        advancedMLXCacheLimitMB = 0
        advancedRenderWorkers = 0
        advancedMaxChunkTokens = 0
        engineForSaverMode = .automatic
        engineForBalancedMode = .automatic
        engineForMaximumMode = .automatic
        preferNeuralEngine = true
        allowCoreMLFallbackToLlama = true
        allowDualGPUAndANEInMaxMode = true
        unloadBeforeSwitchingModel = true
    }

    public func resolvedMemoryClass(for hardware: HippoHardwareProfile = .current) -> HardwareMemoryClass {
        hardware.resolvedMemoryClass(for: hardwareMemoryTier)
    }

    /// Resets manual engine and RAM-profile overrides and applies hardware-appropriate performance defaults
    /// for the detected Mac (including Desktop vs. MacBook handling).
    public mutating func applyRecommendedPerformance(for hardware: HippoHardwareProfile = .current) {
        hardwareMemoryTier = .auto
        let memClass = hardware.detectedMemoryClass
        resetAdvancedEngineOverrides()
        allowDualGPUAndANEInMaxMode = hardware.recommendedDualGPUAndANE(memoryClass: memClass)
        let recommendedMode = hardware.recommendedEnergyMode(memoryClass: memClass)
        recommendedMode.apply(to: &self)
        if hardware.isDesktop {
            indexOnlyOnACPower = false
            desktopLoadBudget = .full
        } else {
            batteryWattCap = 15
            acWattCap = 0
        }
    }

    public var hasAdvancedEngineOverrides: Bool {
        advancedEmbedBatchChunks > 0 || advancedLlamaContextTokens > 0 || advancedMLXCacheLimitMB > 0
            || advancedRenderWorkers > 0 || advancedMaxChunkTokens > 0
            || engineForSaverMode != .automatic || engineForBalancedMode != .automatic || engineForMaximumMode != .automatic
    }

    public var allAnswerTemplates: [LLMAnswerTemplate] {
        LLMAnswerTemplate.builtIn + customAnswerTemplates
    }

    public func modelProfile(for model: String) -> LLMModelProfile {
        llmModelProfiles[LLMModelProfile.key(for: model)] ?? LLMModelProfile()
    }

    public mutating func setModelProfile(_ profile: LLMModelProfile, for model: String) {
        let key = LLMModelProfile.key(for: model)
        guard !key.isEmpty else { return }
        if profile.isEmpty {
            llmModelProfiles.removeValue(forKey: key)
        } else {
            llmModelProfiles[key] = profile
        }
    }

    public func resolvedSystemPrompt() -> String {
        if activeAnswerTemplateID == LLMAnswerTemplate.preciseID {
            let trimmed = llmSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return llmSystemPrompt }
        }
        if let tpl = allAnswerTemplates.first(where: { $0.id == activeAnswerTemplateID }) {
            return tpl.systemPrompt
        }
        return llmSystemPrompt
    }

    // MARK: Server profiles

    public var activeLLMProfile: LLMServerProfile? { llmProfiles.first { $0.id == activeLLMProfileID } }
    public var fallbackLLMProfile: LLMServerProfile? {
        fallbackLLMProfileID.isEmpty || fallbackLLMProfileID == activeLLMProfileID ? nil : llmProfiles.first { $0.id == fallbackLLMProfileID }
    }

    /// Ensures at least one endpoint profile exists; migrates legacy single-endpoint configs without recreating deleted remote dummies.
    public mutating func ensureProfiles() {
        if llmProfiles.isEmpty {
            let trimmedURL = llmEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let isLocal = trimmedURL.isEmpty || trimmedURL.contains("127.0.0.1") || trimmedURL.contains("localhost")
            if isLocal {
                var local = LLMServerProfile.defaultLocal(model: llmSelectedModel)
                if !trimmedURL.isEmpty { local.endpointURL = trimmedURL }
                local.apiKey = llmApiKey
                local.preset = llmProviderPreset
                local.name = llmProviderPreset.defaultProfileName(isRemote: false)
                llmProfiles = [local]
                activeLLMProfileID = local.id
            } else {
                let remote = LLMServerProfile(
                    id: "remote",
                    name: llmProviderPreset.defaultProfileName(isRemote: true),
                    preset: llmProviderPreset,
                    endpointURL: trimmedURL,
                    apiKey: llmApiKey,
                    model: llmSelectedModel,
                    isRemote: true
                )
                llmProfiles = [LLMServerProfile.defaultLocal(model: llmSelectedModel), remote]
                activeLLMProfileID = remote.id
                fallbackLLMProfileID = "local"
            }
            return
        }
        if activeLLMProfile == nil, let first = llmProfiles.first {
            activeLLMProfileID = first.id
            applyActiveProfile()
        }
    }

    /// Copies the active profile into the llm* fields that the rest of the app reads.
    public mutating func applyActiveProfile() {
        guard let p = activeLLMProfile else { return }
        llmEndpointURL = p.endpointURL
        llmApiKey = p.apiKey
        llmSelectedModel = p.model
        llmProviderPreset = p.preset
    }

    /// Writes edits of the llm* fields back into the active profile.
    public mutating func storeFieldsIntoActiveProfile() {
        guard let i = llmProfiles.firstIndex(where: { $0.id == activeLLMProfileID }) else { return }
        llmProfiles[i].endpointURL = llmEndpointURL
        llmProfiles[i].apiKey = llmApiKey
        llmProfiles[i].model = llmSelectedModel
        llmProfiles[i].preset = llmProviderPreset
    }

    /// Weights the passage search uses for `modelID` (own ones when set).
    public func effectiveSearchWeights(modelID: String) -> SearchWeights {
        customSearchWeights ? searchWeights : SearchWeights.recommended(for: modelID)
    }

    // MARK: Providers per task

    /// Provider of a task: "" = the active server profile, an Apple id, or a profile id. Private Cloud Compute
    /// falls back to Apple on this Mac unless it is allowed.
    public func provider(for task: AITask) -> String {
        var id = task == .answers ? answerProviderID : (taskProviders[task.rawValue] ?? "")
        if task != .answers, id.isEmpty { id = answerProviderID }
        if id == AnswerProviderID.applePrivateCloud, !allowPrivateCloudCompute { id = AnswerProviderID.appleOnDevice }
        if id == AnswerProviderID.coreAINeuralEngine, !allowCoreAILLM { id = AnswerProviderID.server }
        if !id.isEmpty, !AnswerProviderID.isBuiltIn(id), !llmProfiles.contains(where: { $0.id == id }) { id = AnswerProviderID.server }
        return id
    }

    /// Settings copy that sends `task` to its provider: a built-in model (Apple / Core AI), or a server profile in the llm* fields.
    public func routed(for task: AITask) -> HippoSettings {
        var c = self
        let id = provider(for: task)
        if AnswerProviderID.isBuiltIn(id) {
            c.answerProviderID = id
            return c
        }
        c.answerProviderID = AnswerProviderID.server
        if let profile = llmProfiles.first(where: { $0.id == id }) { c = c.using(profile: profile) }
        if task != .answers, !taskParameters(task).model.isEmpty { c.llmSelectedModel = taskParameters(task).model }
        return c
    }

    /// Name of a provider for labels ("Apple Intelligence", "Neural Engine (Core AI)", profile displayTitle).
    public func providerName(_ id: String) -> String {
        switch id {
        case AnswerProviderID.appleOnDevice: return "Apple Intelligence"
        case AnswerProviderID.applePrivateCloud: return "Private Cloud Compute"
        case AnswerProviderID.coreAINeuralEngine:
            let st = CoreAILLMRegistry.status(modelPath: coreAILLMModelPath)
            return st.modelName.isEmpty ? "Neural Engine (Core AI)" : "Core AI · \(st.modelName)"
        case AnswerProviderID.server: return activeLLMProfile?.displayTitle ?? "Server"
        default: return llmProfiles.first { $0.id == id }?.displayTitle ?? id
        }
    }

    /// The answer route used once when the primary one fails: Apple on this Mac, Core AI ANE, or a server profile.
    public var answerFallback: (settings: HippoSettings, name: String)? {
        let primary = provider(for: .answers)
        let id = fallbackLLMProfileID
        guard !id.isEmpty, id != primary else { return nil }
        var c = self
        if id == AnswerProviderID.appleOnDevice || (id == AnswerProviderID.coreAINeuralEngine && allowCoreAILLM) {
            c.answerProviderID = id
            return (c, providerName(id))
        }
        // With a built-in model answering, the active server profile itself is a valid fallback.
        guard let profile = llmProfiles.first(where: { $0.id == id }),
              AnswerProviderID.isBuiltIn(primary) || id != activeLLMProfileID else { return nil }
        c = c.using(profile: profile)
        c.answerProviderID = AnswerProviderID.server
        return (c, profile.displayTitle)
    }

    /// Settings copy that talks to another profile (used for the fallback).
    public func using(profile p: LLMServerProfile) -> HippoSettings {
        var c = self
        c.llmEndpointURL = p.endpointURL
        c.llmApiKey = p.apiKey
        c.llmSelectedModel = p.model
        c.llmProviderPreset = p.preset
        return c
    }

    /// Keys older versions wrote that no property carries any more.
    private enum LegacyKeys: String, CodingKey {
        case neuralReranker
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HippoSettings()
        appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? d.appearanceMode
        accentChoice = try c.decodeIfPresent(AccentChoice.self, forKey: .accentChoice) ?? d.accentChoice
        if let stored = try? c.decodeIfPresent(AppearanceSettings.self, forKey: .appearance) {
            appearance = stored
        } else {
            // Settings from before the rename: carry the chosen theme and accent over to the Flow look.
            appearance = AppearanceSettings(colorScheme: appearanceMode.flowColorScheme, accent: accentChoice.flowAccent)
        }
        interfaceLanguage = try c.decodeIfPresent(InterfaceLanguage.self, forKey: .interfaceLanguage) ?? d.interfaceLanguage
        showMenuBarItem = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarItem) ?? d.showMenuBarItem
        showDockIcon = try c.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? d.showDockIcon
        autoOpenMainWindowOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoOpenMainWindowOnLaunch) ?? d.autoOpenMainWindowOnLaunch
        customStorageDirectory = try c.decodeIfPresent(String.self, forKey: .customStorageDirectory) ?? d.customStorageDirectory
        indexOnlyOnACPower = try c.decodeIfPresent(Bool.self, forKey: .indexOnlyOnACPower) ?? d.indexOnlyOnACPower
        pauseOnLowPowerMode = try c.decodeIfPresent(Bool.self, forKey: .pauseOnLowPowerMode) ?? d.pauseOnLowPowerMode
        throttlingMode = try c.decodeIfPresent(IndexingThrottleMode.self, forKey: .throttlingMode) ?? d.throttlingMode
        batteryThrottlingMode = try c.decodeIfPresent(IndexingThrottleMode.self, forKey: .batteryThrottlingMode) ?? d.batteryThrottlingMode
        if let decodedMode = try c.decodeIfPresent(HippoEnergyMode.self, forKey: .energyMode) {
            energyMode = decodedMode
        } else {
            energyMode = HippoEnergyMode.from(throttling: throttlingMode, battery: batteryThrottlingMode) ?? d.energyMode
        }
        hardwareMemoryTier = (try? c.decodeIfPresent(HardwareMemoryTierSetting.self, forKey: .hardwareMemoryTier)) ?? d.hardwareMemoryTier
        desktopLoadBudget = (try? c.decodeIfPresent(DesktopLoadBudget.self, forKey: .desktopLoadBudget)) ?? d.desktopLoadBudget
        idleMemoryMode = try c.decodeIfPresent(IdleMemoryMode.self, forKey: .idleMemoryMode) ?? d.idleMemoryMode
        idleTimeoutMinutes = try c.decodeIfPresent(Int.self, forKey: .idleTimeoutMinutes) ?? d.idleTimeoutMinutes
        preferNeuralEngine = try c.decodeIfPresent(Bool.self, forKey: .preferNeuralEngine) ?? d.preferNeuralEngine
        engineForSaverMode = try c.decodeIfPresent(EnergyEnginePreference.self, forKey: .engineForSaverMode) ?? d.engineForSaverMode
        engineForBalancedMode = try c.decodeIfPresent(EnergyEnginePreference.self, forKey: .engineForBalancedMode) ?? d.engineForBalancedMode
        engineForMaximumMode = try c.decodeIfPresent(EnergyEnginePreference.self, forKey: .engineForMaximumMode) ?? d.engineForMaximumMode
        unloadBeforeSwitchingModel = try c.decodeIfPresent(Bool.self, forKey: .unloadBeforeSwitchingModel) ?? d.unloadBeforeSwitchingModel
        allowCoreMLFallbackToLlama = try c.decodeIfPresent(Bool.self, forKey: .allowCoreMLFallbackToLlama) ?? d.allowCoreMLFallbackToLlama
        allowDualGPUAndANEInMaxMode = try c.decodeIfPresent(Bool.self, forKey: .allowDualGPUAndANEInMaxMode) ?? d.allowDualGPUAndANEInMaxMode
        advancedEmbedBatchChunks = try c.decodeIfPresent(Int.self, forKey: .advancedEmbedBatchChunks) ?? d.advancedEmbedBatchChunks
        advancedLlamaContextTokens = try c.decodeIfPresent(Int.self, forKey: .advancedLlamaContextTokens) ?? d.advancedLlamaContextTokens
        advancedMLXCacheLimitMB = try c.decodeIfPresent(Int.self, forKey: .advancedMLXCacheLimitMB) ?? d.advancedMLXCacheLimitMB
        advancedRenderWorkers = try c.decodeIfPresent(Int.self, forKey: .advancedRenderWorkers) ?? d.advancedRenderWorkers
        advancedMaxChunkTokens = try c.decodeIfPresent(Int.self, forKey: .advancedMaxChunkTokens) ?? d.advancedMaxChunkTokens
        autoStartLocalEndpoint = try c.decodeIfPresent(Bool.self, forKey: .autoStartLocalEndpoint) ?? d.autoStartLocalEndpoint
        autoLoadEndpointModel = try c.decodeIfPresent(Bool.self, forKey: .autoLoadEndpointModel) ?? d.autoLoadEndpointModel
        autoUnloadEndpointModelOnIdle = try c.decodeIfPresent(Bool.self, forKey: .autoUnloadEndpointModelOnIdle) ?? d.autoUnloadEndpointModelOnIdle
        endpointIdleUnloadMinutes = try c.decodeIfPresent(Int.self, forKey: .endpointIdleUnloadMinutes) ?? d.endpointIdleUnloadMinutes
        batteryWattCap = try c.decodeIfPresent(Int.self, forKey: .batteryWattCap) ?? d.batteryWattCap
        acWattCap = try c.decodeIfPresent(Int.self, forKey: .acWattCap) ?? d.acWattCap
        llmWattCapMode = (try? c.decodeIfPresent(LLMWattCapMode.self, forKey: .llmWattCapMode)) ?? d.llmWattCapMode
        llmWattCap = try c.decodeIfPresent(Int.self, forKey: .llmWattCap) ?? d.llmWattCap
        llmBatchingMode = try c.decodeIfPresent(LLMBatchingMode.self, forKey: .llmBatchingMode) ?? d.llmBatchingMode
        targetChunkSize = try c.decodeIfPresent(Int.self, forKey: .targetChunkSize) ?? d.targetChunkSize
        chunkOverlap = try c.decodeIfPresent(Int.self, forKey: .chunkOverlap) ?? d.chunkOverlap
        minChunkLength = try c.decodeIfPresent(Int.self, forKey: .minChunkLength) ?? d.minChunkLength
        defaultEngine = try c.decodeIfPresent(EngineKind.self, forKey: .defaultEngine) ?? d.defaultEngine
        embeddingDimension = try c.decodeIfPresent(MatryoshkaDimension.self, forKey: .embeddingDimension) ?? d.embeddingDimension
        if let mode = try c.decodeIfPresent(ImageVectorMode.self, forKey: .imageVectorMode) {
            imageVectorMode = mode
            imageVectorsEnabled = (mode != .disabled)
        } else {
            let enabled = try c.decodeIfPresent(Bool.self, forKey: .imageVectorsEnabled) ?? d.imageVectorsEnabled
            imageVectorsEnabled = enabled
            imageVectorMode = enabled ? .adaptive : .disabled
        }
        embeddingTaskMode = try c.decodeIfPresent(EmbeddingTaskMode.self, forKey: .embeddingTaskMode) ?? d.embeddingTaskMode
        chunkDisplayMode = try c.decodeIfPresent(ChunkDisplayMode.self, forKey: .chunkDisplayMode) ?? d.chunkDisplayMode
        retrievalTopKPool = try c.decodeIfPresent(Int.self, forKey: .retrievalTopKPool) ?? d.retrievalTopKPool
        maxDisplayedResults = try c.decodeIfPresent(Int.self, forKey: .maxDisplayedResults) ?? d.maxDisplayedResults
        defaultTopK = try c.decodeIfPresent(Int.self, forKey: .defaultTopK) ?? d.defaultTopK
        defaultContextRadius = try c.decodeIfPresent(Int.self, forKey: .defaultContextRadius) ?? d.defaultContextRadius
        showSurroundingContextExpanded = try c.decodeIfPresent(Bool.self, forKey: .showSurroundingContextExpanded) ?? d.showSurroundingContextExpanded
        customSearchWeights = try c.decodeIfPresent(Bool.self, forKey: .customSearchWeights) ?? d.customSearchWeights
        searchWeights = try c.decodeIfPresent(SearchWeights.self, forKey: .searchWeights) ?? d.searchWeights
        hybridDenseWeight = try c.decodeIfPresent(Double.self, forKey: .hybridDenseWeight) ?? d.hybridDenseWeight
        hybridBM25Weight = try c.decodeIfPresent(Double.self, forKey: .hybridBM25Weight) ?? d.hybridBM25Weight
        minCosineScore = try c.decodeIfPresent(Double.self, forKey: .minCosineScore) ?? d.minCosineScore
        enableAutoMerging = try c.decodeIfPresent(Bool.self, forKey: .enableAutoMerging) ?? d.enableAutoMerging
        ragStoreEngine = try c.decodeIfPresent(RAGStoreEngineKind.self, forKey: .ragStoreEngine) ?? d.ragStoreEngine
        graphBuildMode = try c.decodeIfPresent(GraphBuildMode.self, forKey: .graphBuildMode) ?? d.graphBuildMode
        searchDepthMode = try c.decodeIfPresent(SearchDepthMode.self, forKey: .searchDepthMode) ?? d.searchDepthMode
        enableTreeRAPTORSummaries = try c.decodeIfPresent(Bool.self, forKey: .enableTreeRAPTORSummaries) ?? d.enableTreeRAPTORSummaries
        enableContextualEnrichment = try c.decodeIfPresent(Bool.self, forKey: .enableContextualEnrichment) ?? d.enableContextualEnrichment
        enableReranker = try c.decodeIfPresent(Bool.self, forKey: .enableReranker) ?? d.enableReranker
        selectedRerankerModel = try c.decodeIfPresent(RerankerModelKind.self, forKey: .selectedRerankerModel) ?? d.selectedRerankerModel
        rerankCandidatePoolSize = try c.decodeIfPresent(Int.self, forKey: .rerankCandidatePoolSize) ?? d.rerankCandidatePoolSize
        if let id = try c.decodeIfPresent(String.self, forKey: .rerankerModelID) {
            rerankerModelID = id.isEmpty ? nil : id
        } else if let legacy = try decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(String.self, forKey: .neuralReranker),
                  legacy != "none" {
            rerankerModelID = legacy
        } else {
            rerankerModelID = d.rerankerModelID
        }
        embeddingModelID = try c.decodeIfPresent(String.self, forKey: .embeddingModelID) ?? d.embeddingModelID
        favoriteModelIDs = try c.decodeIfPresent([String].self, forKey: .favoriteModelIDs) ?? d.favoriteModelIDs
        contentLanguage = try c.decodeIfPresent(ContentLanguage.self, forKey: .contentLanguage) ?? d.contentLanguage
        answerLanguage = try c.decodeIfPresent(AnswerLanguage.self, forKey: .answerLanguage) ?? d.answerLanguage
        enableAISynthesis = try c.decodeIfPresent(Bool.self, forKey: .enableAISynthesis) ?? d.enableAISynthesis
        enableThinking = try c.decodeIfPresent(LLMChoice<Bool>.self, forKey: .enableThinking) ?? d.enableThinking
        aiSynthesisTrigger = try c.decodeIfPresent(AISynthesisTriggerMode.self, forKey: .aiSynthesisTrigger) ?? d.aiSynthesisTrigger
        // Not the defaults of `HippoSettings()` (which already holds a local profile): missing keys mean "migrate".
        llmProfiles = try c.decodeIfPresent([LLMServerProfile].self, forKey: .llmProfiles) ?? []
        activeLLMProfileID = try c.decodeIfPresent(String.self, forKey: .activeLLMProfileID) ?? ""
        fallbackLLMProfileID = try c.decodeIfPresent(String.self, forKey: .fallbackLLMProfileID) ?? d.fallbackLLMProfileID
        answerProviderID = try c.decodeIfPresent(String.self, forKey: .answerProviderID) ?? d.answerProviderID
        taskProviders = try c.decodeIfPresent([String: String].self, forKey: .taskProviders) ?? d.taskProviders
        allowPrivateCloudCompute = try c.decodeIfPresent(Bool.self, forKey: .allowPrivateCloudCompute) ?? d.allowPrivateCloudCompute
        allowCoreAILLM = try c.decodeIfPresent(Bool.self, forKey: .allowCoreAILLM) ?? d.allowCoreAILLM
        coreAILLMModelPath = try c.decodeIfPresent(String.self, forKey: .coreAILLMModelPath) ?? d.coreAILLMModelPath
        llmProviderPreset = try c.decodeIfPresent(LLMProviderPreset.self, forKey: .llmProviderPreset) ?? d.llmProviderPreset
        llmEndpointURL = try c.decodeIfPresent(String.self, forKey: .llmEndpointURL) ?? d.llmEndpointURL
        llmApiKey = try c.decodeIfPresent(String.self, forKey: .llmApiKey) ?? d.llmApiKey
        huggingFaceToken = try c.decodeIfPresent(String.self, forKey: .huggingFaceToken) ?? d.huggingFaceToken
        llmSelectedModel = try c.decodeIfPresent(String.self, forKey: .llmSelectedModel) ?? d.llmSelectedModel
        llmTemperature = try c.decodeIfPresent(LLMChoice<Double>.self, forKey: .llmTemperature) ?? d.llmTemperature
        llmMaxTokens = try c.decodeIfPresent(LLMChoice<Int>.self, forKey: .llmMaxTokens) ?? d.llmMaxTokens
        llmThinkingReserve = try c.decodeIfPresent(Int.self, forKey: .llmThinkingReserve) ?? d.llmThinkingReserve
        llmTaskParameters = try c.decodeIfPresent([String: LLMTaskParameters].self, forKey: .llmTaskParameters) ?? d.llmTaskParameters
        // 0.2 was the former fixed value, not a choice of the user.
        if try c.decodeIfPresent(Int.self, forKey: .llmParameterRevision) == nil, llmTemperature == 0.2 { llmTemperature = .server }
        maxChunksForLLM = try c.decodeIfPresent(Int.self, forKey: .maxChunksForLLM) ?? d.maxChunksForLLM
        llmModelProfiles = try c.decodeIfPresent([String: LLMModelProfile].self, forKey: .llmModelProfiles) ?? d.llmModelProfiles
        activeAnswerTemplateID = try c.decodeIfPresent(String.self, forKey: .activeAnswerTemplateID) ?? d.activeAnswerTemplateID
        customAnswerTemplates = try c.decodeIfPresent([LLMAnswerTemplate].self, forKey: .customAnswerTemplates) ?? d.customAnswerTemplates
        customCatalogModels = try c.decodeIfPresent([ModelDescriptor].self, forKey: .customCatalogModels) ?? d.customCatalogModels
        searchContentMode = try c.decodeIfPresent(SearchContentMode.self, forKey: .searchContentMode) ?? d.searchContentMode
        minFigureScore = try c.decodeIfPresent(Double.self, forKey: .minFigureScore) ?? d.minFigureScore
        maxImagesForLLM = try c.decodeIfPresent(Int.self, forKey: .maxImagesForLLM) ?? d.maxImagesForLLM
        // Prompts written before the rename still use the former app name; only that name changes.
        llmSystemPrompt = (try c.decodeIfPresent(String.self, forKey: .llmSystemPrompt) ?? d.llmSystemPrompt)
            .replacingOccurrences(of: "Fachassistent in \(LegacyMigration.legacyFolderName)", with: "Fachassistent in Hippo")
        enableFigureCropping = try c.decodeIfPresent(Bool.self, forKey: .enableFigureCropping) ?? d.enableFigureCropping
        minFigureAreaRatio = try c.decodeIfPresent(Double.self, forKey: .minFigureAreaRatio) ?? d.minFigureAreaRatio
        renderDPI = try c.decodeIfPresent(Int.self, forKey: .renderDPI) ?? d.renderDPI
        agentAccessEnabled = try c.decodeIfPresent(Bool.self, forKey: .agentAccessEnabled) ?? d.agentAccessEnabled
        shareSelectionWithAgents = try c.decodeIfPresent(Bool.self, forKey: .shareSelectionWithAgents) ?? d.shareSelectionWithAgents
        autoWatchFolders = try c.decodeIfPresent(Bool.self, forKey: .autoWatchFolders) ?? d.autoWatchFolders
        watchIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .watchIntervalMinutes) ?? d.watchIntervalMinutes
        quickSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .quickSearchEnabled) ?? d.quickSearchEnabled
        quickSearchShortcut = try c.decodeIfPresent(QuickSearchShortcut.self, forKey: .quickSearchShortcut) ?? d.quickSearchShortcut
        hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? d.hasCompletedOnboarding
        imageEmbeddingModelID = try c.decodeIfPresent(String.self, forKey: .imageEmbeddingModelID)
        transcriptionModelID = try c.decodeIfPresent(String.self, forKey: .transcriptionModelID) ?? d.transcriptionModelID
        enableAIImageDescriptions = try c.decodeIfPresent(Bool.self, forKey: .enableAIImageDescriptions) ?? d.enableAIImageDescriptions
        transcribeOnlyOnACPower = try c.decodeIfPresent(Bool.self, forKey: .transcribeOnlyOnACPower) ?? d.transcribeOnlyOnACPower
        unloadTranscriberImmediately = try c.decodeIfPresent(Bool.self, forKey: .unloadTranscriberImmediately) ?? d.unloadTranscriberImmediately
        ttsModelID = try c.decodeIfPresent(String.self, forKey: .ttsModelID) ?? d.ttsModelID
        ttsVoiceHostA = try c.decodeIfPresent(String.self, forKey: .ttsVoiceHostA) ?? d.ttsVoiceHostA
        ttsVoiceHostB = try c.decodeIfPresent(String.self, forKey: .ttsVoiceHostB) ?? d.ttsVoiceHostB
        ttsSpeed = try c.decodeIfPresent(Double.self, forKey: .ttsSpeed) ?? d.ttsSpeed
        readerSystemVoiceID = try c.decodeIfPresent(String.self, forKey: .readerSystemVoiceID) ?? d.readerSystemVoiceID
        readerAsksLibrary = try c.decodeIfPresent(Bool.self, forKey: .readerAsksLibrary) ?? d.readerAsksLibrary
        readerSuggestsQuestions = try c.decodeIfPresent(Bool.self, forKey: .readerSuggestsQuestions) ?? d.readerSuggestsQuestions
        readerSpeechRate = min(2, max(0.8, try c.decodeIfPresent(Double.self, forKey: .readerSpeechRate) ?? d.readerSpeechRate))
        artifactAutoArchiveDays = max(0, try c.decodeIfPresent(Int.self, forKey: .artifactAutoArchiveDays) ?? d.artifactAutoArchiveDays)
        artifactAutoDeleteDays = max(0, try c.decodeIfPresent(Int.self, forKey: .artifactAutoDeleteDays) ?? d.artifactAutoDeleteDays)
        unloadTTSImmediately = try c.decodeIfPresent(Bool.self, forKey: .unloadTTSImmediately) ?? d.unloadTTSImmediately
        directAudioEmbeddingsEnabled = try c.decodeIfPresent(Bool.self, forKey: .directAudioEmbeddingsEnabled) ?? d.directAudioEmbeddingsEnabled
        ensureProfiles()
    }
}

public final class HippoSettingsManager: @unchecked Sendable {
    public static let shared = HippoSettingsManager()

    private let lock = NSLock()
    private let secrets = SettingsSecrets()
    private var fileHasPlainSecrets = false
    private var _settings: HippoSettings

    private static var settingsFileURL: URL {
        // Isolated instances (benchmarks, tests) keep their settings next to their data.
        if let home = LegacyMigration.environment("HOME") {
            return URL(fileURLWithPath: home).appendingPathComponent("settings.json")
        }
        return LegacyMigration.defaultApplicationSupport().appendingPathComponent("settings.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.settingsFileURL),
           let decoded = try? JSONDecoder().decode(HippoSettings.self, from: data) {
            self._settings = secrets.revealing(decoded)
            self.fileHasPlainSecrets = SettingsSecrets.hasPlainSecrets(decoded)
        } else {
            self._settings = HippoSettings()
        }
    }

    public var settings: HippoSettings {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _settings
        }
        set {
            lock.lock()
            _settings = newValue
            lock.unlock()
            save()
        }
    }

    public func update(_ block: (inout HippoSettings) -> Void) {
        lock.lock()
        block(&_settings)
        lock.unlock()
        save()
    }

    public func save() {
        lock.lock()
        let toSave = _settings
        let url = Self.settingsFileURL
        lock.unlock()

        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(secrets.hiding(toSave))
            try Self.writePrivately(data, to: url)
        } catch {
            fputs("Warning: Could not save HippoSettings: \(error)\n", stderr)
        }
    }

    /// At launch, for a file of an earlier version: its keys do not wait for the next change of a setting.
    public func encryptPlainSecrets() {
        guard lock.withLock({ defer { fileHasPlainSecrets = false }; return fileHasPlainSecrets }) else { return }
        save()
    }

    /// Only the user may read the file: it holds the API keys (encrypted, see `SettingsSecrets`) and the user's choices.
    static func writePrivately(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func resetToDefaults() {
        lock.lock()
        _settings = HippoSettings()
        lock.unlock()
        save()
    }
}


// MARK: - Former look → Flow look

extension AppAppearanceMode {
    public var flowColorScheme: AppearanceColorScheme {
        switch self {
        case .system: return .system
        case .light: return .light
        case .dark: return .dark
        }
    }
}

extension AccentChoice {
    public var flowAccent: AppearanceAccent {
        switch self {
        case .indigo: return .indigo
        case .blue: return .ocean
        case .teal: return .teal
        case .green: return .sage
        case .orange: return .amber
        case .pink: return .rose
        case .purple: return .violet
        case .graphite: return .graphite
        }
    }
}
