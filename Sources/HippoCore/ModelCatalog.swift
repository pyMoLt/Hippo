import Foundation

// MARK: - Catalogue types

/// What a model does in Hippo.
public enum ModelRole: String, Codable, CaseIterable, Sendable {
    case embedding, reranker, transcription, tts
}

/// Kinds of input a model understands.
public enum ModelModality: String, Codable, CaseIterable, Sendable, Comparable {
    case text, image, audio, video
    public var displayName: String {
        switch self {
        case .text: return "Text"
        case .image: return "Bild"
        case .audio: return "Audio"
        case .video: return "Video"
        }
    }
    public var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .audio: return "waveform"
        case .video: return "film"
        }
    }
    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// Engine a model file runs on.
public enum ModelRuntime: String, Codable, Sendable {
    case llamaGGUF, mlx, coreML
    public var displayName: String {
        switch self {
        case .llamaGGUF: return "GGUF · Metal"
        case .mlx: return "MLX"
        case .coreML: return "Core ML · Neural Engine"
        }
    }
}

/// Stylised speed shown on model cards (from lab measurements, rounded on purpose: other Macs differ).
public enum SpeedTier: Int, Codable, Sendable, Comparable {
    case slow, medium, fast, veryFast
    public var displayName: String {
        switch self {
        case .slow: return "Langsam"
        case .medium: return "Mittel"
        case .fast: return "Schnell"
        case .veryFast: return "Sehr schnell"
        }
    }
    public var symbol: String {
        switch self {
        case .slow: return "tortoise"
        case .medium: return "gauge.with.dots.needle.50percent"
        case .fast: return "hare"
        case .veryFast: return "bolt.fill"
        }
    }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Stylised memory need (by weight size): small < 1 GB, medium 1–3 GB, large > 3 GB.
public enum MemoryTier: Int, Codable, Sendable, Comparable {
    case small, medium, large
    public var displayName: String {
        switch self {
        case .small: return "RAM klein"
        case .medium: return "RAM mittel"
        case .large: return "RAM groß"
        }
    }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// How an embedding is pooled or a reranker scores (llama.cpp pooling or a head applied by Hippo).
public enum ModelPooling: String, Codable, Sendable {
    case mean, last, cls
    /// llama.cpp rank pooling (`/rerank`): BGE, Qwen3, Qwen3-VL rerankers.
    case rank
    /// Last-token embedding + MLP head shipped next to the GGUF (jina-reranker-m0).
    case lastTokenMLP
    /// Mean embedding + linear head stored in the GGUF metadata (Nemotron rerank GGUF).
    case meanLinearHead
    /// Listwise per-token hidden states (`<|embed_token|>` & `<|rerank_token|>`) + 2-layer MLP projector (`jina-reranker-v3`).
    case listwiseJinaV3
}

/// Whether a model can be used today.
public enum ModelAvailability: Codable, Equatable, Sendable {
    case available
    /// Listed and downloadable later; `reason` explains what is missing (runtime, fixed file …).
    case pending(reason: String)

    public var isAvailable: Bool { self == .available }
}

/// One downloadable file of a model.
public struct ModelFile: Codable, Equatable, Sendable {
    public var repo: String
    public var path: String
    public var sizeMB: Int
    /// Stored under this name (defaults to the last path component).
    public var localName: String?

    public init(repo: String, path: String, sizeMB: Int, localName: String? = nil) {
        self.repo = repo
        self.path = path
        self.sizeMB = sizeMB
        self.localName = localName
    }

    public var url: URL { URL(string: "https://huggingface.co/\(repo)/resolve/main/\(path)")! }
    public var sha256: String? { ModelCatalog.checksums["\(repo)/\(path)"] }
    public var fileName: String { localName ?? (path as NSString).lastPathComponent }
}

/// One catalogue entry. Speed, memory and accuracy are stylised tiers from Hippo's lab (lab/results/VERDICT.md).
public struct ModelDescriptor: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var vendor: String
    public var role: ModelRole
    public var modalities: [ModelModality]
    public var parameters: String
    /// License as written by the vendor (e.g. "Apache-2.0", "CC-BY-NC-4.0").
    public var license: String
    public var commercialUse: Bool
    public var summary: String
    /// 1…3 stars for text retrieval, from the reference test.
    public var accuracyStars: Int
    public var speed: SpeedTier
    public var memory: MemoryTier
    public var runtime: ModelRuntime
    public var files: [ModelFile]
    public var dimension: Int
    public var contextTokens: Int
    public var pooling: ModelPooling
    /// `{q}` = question. Empty = the model's native prompt (used for rerankers).
    public var queryTemplate: String
    /// `{title}`, `{body}`, `{full}` (= title + body).
    public var documentTemplate: String
    public var availability: ModelAvailability
    /// Optional family identifier shared across engine variants (e.g. GGUF and Core ML for the same model share one vector space).
    public var vectorFamilyID: String? = nil
    /// Public German WER (%) on FLEURS for speech recognition models (lower is better).
    public var werGerman: Double? = nil
    /// Public English WER (%) on Open ASR Leaderboard for speech recognition models (lower is better).
    public var werEnglish: Double? = nil
    /// Concise throughput hint shown on model cards (e.g. "~40× Echtzeit").
    public var speedHint: String? = nil
    /// Minimum macOS major version required to execute this model (e.g. 27 for Core AI).
    public var minimumMacOSMajor: Int? = nil
    /// Optional external installer key (e.g. "fluidAudio") for multi-bundle Core ML packages managed inside Hippo's Models folder.
    public var externalInstaller: String? = nil
    /// Approximate download size (MB) when files are managed via `externalInstaller`.
    public var estimatedDownloadSizeMB: Int? = nil
    /// True for gated Hugging Face repos requiring an access token (e.g. Phonon 40m DE).
    public var requiresHFToken: Bool = false
    /// Hugging Face repository ID used by external MLX/CoreML installers (e.g. `mlx-community/ZONOS3-Mini`).
    public var externalRepoID: String? = nil
    /// Default voices for Podcast Host A / Host B and full selectable voice preset list.
    public var defaultVoiceA: String? = nil
    public var defaultVoiceB: String? = nil
    public var availableVoices: [String] = []

    public init(
        id: String,
        name: String,
        vendor: String,
        role: ModelRole,
        modalities: [ModelModality],
        parameters: String,
        license: String,
        commercialUse: Bool,
        summary: String,
        accuracyStars: Int,
        speed: SpeedTier,
        memory: MemoryTier,
        runtime: ModelRuntime,
        files: [ModelFile],
        dimension: Int,
        contextTokens: Int,
        pooling: ModelPooling,
        queryTemplate: String,
        documentTemplate: String,
        availability: ModelAvailability,
        vectorFamilyID: String? = nil,
        werGerman: Double? = nil,
        werEnglish: Double? = nil,
        speedHint: String? = nil,
        minimumMacOSMajor: Int? = nil,
        externalInstaller: String? = nil,
        estimatedDownloadSizeMB: Int? = nil,
        requiresHFToken: Bool = false,
        externalRepoID: String? = nil,
        defaultVoiceA: String? = nil,
        defaultVoiceB: String? = nil,
        availableVoices: [String] = []
    ) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.role = role
        self.modalities = modalities
        self.parameters = parameters
        self.license = license
        self.commercialUse = commercialUse
        self.summary = summary
        self.accuracyStars = accuracyStars
        self.speed = speed
        self.memory = memory
        self.runtime = runtime
        self.files = files
        self.dimension = dimension
        self.contextTokens = contextTokens
        self.pooling = pooling
        self.queryTemplate = queryTemplate
        self.documentTemplate = documentTemplate
        self.availability = availability
        self.vectorFamilyID = vectorFamilyID
        self.werGerman = werGerman
        self.werEnglish = werEnglish
        self.speedHint = speedHint
        self.minimumMacOSMajor = minimumMacOSMajor
        self.externalInstaller = externalInstaller
        self.estimatedDownloadSizeMB = estimatedDownloadSizeMB
        self.requiresHFToken = requiresHFToken
        self.externalRepoID = externalRepoID
        self.defaultVoiceA = defaultVoiceA
        self.defaultVoiceB = defaultVoiceB
        self.availableVoices = availableVoices
    }

    /// Added by the user (Models → Advanced), not part of the catalogue.
    public var isOwn: Bool { id.hasPrefix("custom-") }

    /// Canonical model ID for vector spaces so switching engines (e.g. llama.cpp ↔ Core ML ANE) keeps the existing index intact.
    public var effectiveVectorModelID: String { vectorFamilyID ?? id }

    /// True for system-provided models that require no Hippo download (e.g. Apple SpeechAnalyzer).
    public var isBuiltIn: Bool { files.isEmpty && externalInstaller == nil && availability == .available }

    /// True when the current macOS version satisfies `minimumMacOSMajor`.
    public var isSupportedOnCurrentOS: Bool {
        guard let req = minimumMacOSMajor else { return true }
        return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= req
    }

    /// Available in the catalogue AND supported on this macOS version.
    public var isAvailableOnCurrentOS: Bool { availability.isAvailable && isSupportedOnCurrentOS }

    /// Whether this embedding model ships a vision projector (`mmproj`) usable in llama.cpp.
    public var hasGGUFVision: Bool {
        runtime == .llamaGGUF && files.contains { $0.fileName.lowercased().contains("mmproj") }
    }

    /// Whether this embedding model has a native image encoder (GGUF `mmproj` or Clipstral MLX vision tower).
    public var hasVisionEncoder: Bool {
        hasGGUFVision || (runtime == .mlx && modalities.contains(.image))
    }

    /// Result of the reference test (MRR@10, text search) – orders "Genauigkeit", never shown as a number.
    public var labScore: Double { ModelCatalog.labScores[id] ?? 0 }

    public var downloadSizeMB: Int {
        if let est = estimatedDownloadSizeMB, files.isEmpty { return est }
        return files.reduce(0) { $0 + $1.sizeMB }
    }

    /// Prompt template wrapping the media marker when encoding images with llama.cpp `mtmd`.
    public func formatImagePrompt(marker: String) -> String {
        if id.hasPrefix("nemotron-3.5-embed") { return "passage: \(marker)" }
        if id.hasPrefix("qwen3-vl-embedding") {
            return "<|im_start|>system\nRepresent the user's input.<|im_end|>\n<|im_start|>user\n\(marker)<|im_end|>\n<|im_start|>assistant\n"
        }
        return marker
    }
}

// MARK: - Catalogue

/// All models Hippo offers, embedders and rerankers. Recommended defaults per role are
/// in `ModelCatalog.recommended`.
public enum ModelCatalog {
    static let questionInstruct = "Instruct: Given a question, retrieve passages that answer the question\nQuery:{q}"
    static let qwenVLQuery = "<|im_start|>system\nRetrieve passages that answer the question.<|im_end|>\n<|im_start|>user\n{q}<|im_end|>\n<|im_start|>assistant\n"
    static let qwenVLDoc = "<|im_start|>system\nRepresent the user's input.<|im_end|>\n<|im_start|>user\n{full}<|im_end|>\n<|im_start|>assistant\n"

    public static let builtInEmbeddings: [ModelDescriptor] = [
        ModelDescriptor(
            id: "nemotron-3.5-embed-1b", name: "Nemotron 3.5 Embed 1B", vendor: "NVIDIA", role: .embedding,
            modalities: [.text, .image], parameters: "1,5 Mrd.", license: "OpenMDW-1.1", commercialUse: true,
            summary: "Qualitätsstandard für Text und Bilder: im Labor bei Text- und Bildsuche vorn, ein gemeinsamer Vektorraum.",
            accuracyStars: 3, speed: .medium, memory: .medium, runtime: .llamaGGUF,
            files: [ModelFile(repo: "W4D/Nemotron-3.5-Embed-1B-GGUF", path: "Nemotron-3.5-Embed-1B-Q8_0.gguf", sizeMB: 1164),
                    ModelFile(repo: "W4D/Nemotron-3.5-Embed-1B-GGUF", path: "Nemotron-3.5-Embed-1B-BF16-mmproj.gguf", sizeMB: 799)],
            dimension: 2048, contextTokens: 8192, pooling: .mean,
            queryTemplate: "query: {q}", documentTemplate: "passage: {full}", availability: .available),
        ModelDescriptor(
            id: "jina-v5-omni-nano", name: "Jina Embeddings v5 omni nano", vendor: "Jina AI", role: .embedding,
            modalities: [.text], parameters: "0,24 Mrd. (Text)", license: "CC-BY-NC-4.0", commercialUse: false,
            summary: "Schnell, klein und fast so genau wie Nemotron; GGUF nur für Text (kein Bildprojektor). Nur private Nutzung.",
            accuracyStars: 3, speed: .fast, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "jinaai/jina-embeddings-v5-omni-nano-retrieval-GGUF", path: "jina-embeddings-v5-omni-nano-retrieval-Q8_0.gguf", sizeMB: 222)],
            dimension: 768, contextTokens: 8192, pooling: .last,
            queryTemplate: "Query: {q}", documentTemplate: "Document: {full}", availability: .available),
        ModelDescriptor(
            id: "embeddinggemma-2", name: "EmbeddingGemma 2", vendor: "Google", role: .embedding,
            modalities: [.text, .image, .audio], parameters: "0,3 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Tempo-Standard und frei nutzbar: schnell, sparsam, Text, Bilder und Audio in einem Raum. Läuft auch auf der Neural Engine.",
            accuracyStars: 2, speed: .fast, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "ggml-org/embeddinggemma-2-GGUF", path: "embeddinggemma-2-Q8_0.gguf", sizeMB: 296),
                    ModelFile(repo: "ggml-org/embeddinggemma-2-GGUF", path: "mmproj-embeddinggemma-2-Q8_0.gguf", sizeMB: 529)],
            dimension: 768, contextTokens: 8192, pooling: .mean,
            queryTemplate: "task: question answering | query: {q}", documentTemplate: "title: {title} | text: {body}", availability: .available),
        ModelDescriptor(
            id: "nemotron-3.5-embed-8b", name: "Nemotron 3.5 Embed 8B", vendor: "NVIDIA", role: .embedding,
            modalities: [.text, .image], parameters: "8 Mrd.", license: "OpenMDW-1.1", commercialUse: true,
            summary: "Maximale Genauigkeit (im Labor die beste), aber langsam beim Indizieren – für den Max-Modus.",
            accuracyStars: 3, speed: .slow, memory: .large, runtime: .llamaGGUF,
            files: [ModelFile(repo: "W4D/Nemotron-3.5-Embed-8B-GGUF", path: "Nemotron-3.5-Embed-8B-Q8_0.gguf", sizeMB: 8067)],
            dimension: 4096, contextTokens: 8192, pooling: .mean,
            queryTemplate: "query: {q}", documentTemplate: "passage: {full}", availability: .available),
        ModelDescriptor(
            id: "qwen3-vl-embedding-8b", name: "Qwen3-VL-Embedding 8B", vendor: "Qwen", role: .embedding,
            modalities: [.text, .image, .video], parameters: "8 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Sehr genau, frei nutzbar, für Text, Bild und Video. Groß und langsam.",
            accuracyStars: 3, speed: .slow, memory: .large, runtime: .llamaGGUF,
            files: [ModelFile(repo: "dam2452/Qwen3-VL-Embedding-8B-GGUF", path: "Qwen3-VL-Embedding-8B-Q8_0.gguf", sizeMB: 7675)],
            dimension: 4096, contextTokens: 32768, pooling: .last,
            queryTemplate: qwenVLQuery, documentTemplate: qwenVLDoc, availability: .available),
        ModelDescriptor(
            id: "jina-v5-omni-small", name: "Jina Embeddings v5 omni small", vendor: "Jina AI", role: .embedding,
            modalities: [.text], parameters: "0,68 Mrd. (Text)", license: "CC-BY-NC-4.0", commercialUse: false,
            summary: "Größere Schwester von nano mit 32K Kontext; GGUF nur für Text. Nur private Nutzung.",
            accuracyStars: 2, speed: .medium, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "jinaai/jina-embeddings-v5-omni-small-retrieval-GGUF", path: "jina-embeddings-v5-omni-small-retrieval-Q8_0.gguf", sizeMB: 610)],
            dimension: 1024, contextTokens: 32768, pooling: .last,
            queryTemplate: "Query: {q}", documentTemplate: "Document: {full}", availability: .available),
        ModelDescriptor(
            id: "qwen3-embedding-8b", name: "Qwen3-Embedding 8B", vendor: "Qwen", role: .embedding,
            modalities: [.text], parameters: "8 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Großes reines Textmodell, frei nutzbar.",
            accuracyStars: 2, speed: .slow, memory: .large, runtime: .llamaGGUF,
            files: [ModelFile(repo: "Qwen/Qwen3-Embedding-8B-GGUF", path: "Qwen3-Embedding-8B-Q8_0.gguf", sizeMB: 7674)],
            dimension: 4096, contextTokens: 32768, pooling: .last,
            queryTemplate: questionInstruct, documentTemplate: "{full}", availability: .available),
        ModelDescriptor(
            id: "qwen3-embedding-4b", name: "Qwen3-Embedding 4B", vendor: "Qwen", role: .embedding,
            modalities: [.text], parameters: "4 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Mittelgroßes Textmodell, frei nutzbar.",
            accuracyStars: 2, speed: .slow, memory: .large, runtime: .llamaGGUF,
            files: [ModelFile(repo: "Qwen/Qwen3-Embedding-4B-GGUF", path: "Qwen3-Embedding-4B-Q8_0.gguf", sizeMB: 4081)],
            dimension: 2560, contextTokens: 32768, pooling: .last,
            queryTemplate: questionInstruct, documentTemplate: "{full}", availability: .available),
        ModelDescriptor(
            id: "qwen3-vl-embedding-2b", name: "Qwen3-VL-Embedding 2B", vendor: "Qwen", role: .embedding,
            modalities: [.text, .image], parameters: "2 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Multimodales Qwen-Modell mit Bildprojektor, stark bei englischen Abbildungen, frei nutzbar.",
            accuracyStars: 2, speed: .slow, memory: .medium, runtime: .llamaGGUF,
            files: [ModelFile(repo: "alan314159/Qwen3-VL-Embedding-2B-Q8_0-GGUF", path: "qwen3-vl-embedding-2b-q8_0.gguf", sizeMB: 1749),
                    ModelFile(repo: "DevQuasar/Qwen.Qwen3-VL-Embedding-2B-GGUF", path: "mmproj-Qwen.Qwen3-VL-Embedding-2B.f16.gguf", sizeMB: 781)],
            dimension: 2048, contextTokens: 32768, pooling: .last,
            queryTemplate: qwenVLQuery, documentTemplate: qwenVLDoc, availability: .available),
        ModelDescriptor(
            id: "granite-embedding-311m-r2", name: "Granite Embedding 311M R2", vendor: "IBM", role: .embedding,
            modalities: [.text], parameters: "0,31 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Kompaktes, schnelles Textmodell mit 32K Kontext.",
            accuracyStars: 1, speed: .fast, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "sonalect/granite-embedding-311m-multilingual-r2-GGUF", path: "granite-embedding-311m-multilingual-r2-q8_0.gguf", sizeMB: 330)],
            dimension: 768, contextTokens: 32768, pooling: .cls,
            queryTemplate: "{q}", documentTemplate: "{full}", availability: .available),
        ModelDescriptor(
            id: "qwen3-embedding-0.6b", name: "Qwen3-Embedding 0.6B", vendor: "Qwen", role: .embedding,
            modalities: [.text], parameters: "0,6 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Kleines Qwen-Textmodell, frei nutzbar.",
            accuracyStars: 1, speed: .medium, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "Qwen/Qwen3-Embedding-0.6B-GGUF", path: "Qwen3-Embedding-0.6B-Q8_0.gguf", sizeMB: 610)],
            dimension: 1024, contextTokens: 32768, pooling: .last,
            queryTemplate: questionInstruct, documentTemplate: "{full}", availability: .available),
        ModelDescriptor(
            id: "granite-embedding-97m-r2", name: "Granite Embedding 97M R2", vendor: "IBM", role: .embedding,
            modalities: [.text], parameters: "0,1 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Winzig und sehr schnell – für ältere Macs oder als sparsame Wahl.",
            accuracyStars: 1, speed: .veryFast, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "trinhrepo/granite-embedding-97m-multilingual-r2-GGUF", path: "granite-embedding-97M-multilingual-r2-Q8_0.gguf", sizeMB: 110)],
            dimension: 384, contextTokens: 32768, pooling: .cls,
            queryTemplate: "{q}", documentTemplate: "{full}", availability: .available),
        ModelDescriptor(
            id: "harrier-oss-v1-270m", name: "Harrier OSS v1 270M", vendor: "Microsoft", role: .embedding,
            modalities: [.text], parameters: "0,27 Mrd.", license: "MIT", commercialUse: true,
            summary: "Kleines Microsoft-Textmodell.",
            accuracyStars: 1, speed: .fast, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "cstr/harrier-270m-GGUF", path: "harrier-270m-q8_0.gguf", sizeMB: 287)],
            dimension: 640, contextTokens: 32768, pooling: .last,
            queryTemplate: "Instruct: Given a question, retrieve passages that answer the question\nQuery: {q}", documentTemplate: "{full}",
            availability: .pending(reason: "Die verfügbare GGUF-Datei ist fehlerhaft (Tokenizer-Metadaten); eine geprüfte Konvertierung folgt.")),
        ModelDescriptor(
            id: "harrier-oss-v1-0.6b", name: "Harrier OSS v1 0.6B", vendor: "Microsoft", role: .embedding,
            modalities: [.text], parameters: "0,6 Mrd.", license: "MIT", commercialUse: true,
            summary: "Mittleres Microsoft-Textmodell (laut Hersteller sehr stark).",
            accuracyStars: 1, speed: .medium, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "cstr/harrier-0.6b-GGUF", path: "harrier-0.6b-q8_0.gguf", sizeMB: 610)],
            dimension: 1024, contextTokens: 32768, pooling: .last,
            queryTemplate: "Instruct: Given a question, retrieve passages that answer the question\nQuery: {q}", documentTemplate: "{full}",
            availability: .pending(reason: "Die verfügbare GGUF-Datei ist defekt; eine geprüfte Konvertierung folgt.")),
        ModelDescriptor(
            id: "jina-v5-omni-nano-coreml", name: "Jina Embeddings v5 omni nano (Core ML · ANE)", vendor: "Jina AI · Core ML", role: .embedding,
            modalities: [.text], parameters: "0,24 Mrd. (Text)", license: "CC-BY-NC-4.0", commercialUse: false,
            summary: "Apple Neural Engine (597/602 Ops auf ANE): ~2,2 ms pro Anfrage, ~145 Abschnitte/s bei 0 % GPU-Last und ~80 MB RAM. Gleicher Vektorraum wie GGUF.",
            accuracyStars: 3, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "tolgaerdonmez/jina-embeddings-v5-omni-nano-coreml", path: "model.mlpackage/Manifest.json", sizeMB: 0, localName: "model.mlpackage/Manifest.json"),
                ModelFile(repo: "tolgaerdonmez/jina-embeddings-v5-omni-nano-coreml", path: "model.mlpackage/Data/com.apple.CoreML/model.mlmodel", sizeMB: 1, localName: "model.mlpackage/Data/com.apple.CoreML/model.mlmodel"),
                ModelFile(repo: "tolgaerdonmez/jina-embeddings-v5-omni-nano-coreml", path: "model.mlpackage/Data/com.apple.CoreML/weights/weight.bin", sizeMB: 405, localName: "model.mlpackage/Data/com.apple.CoreML/weights/weight.bin"),
                ModelFile(repo: "tolgaerdonmez/jina-embeddings-v5-omni-nano-coreml", path: "tokenizer.json", sizeMB: 16, localName: "tokenizer.json"),
            ],
            dimension: 768, contextTokens: 2048, pooling: .last,
            queryTemplate: "Query: {q}", documentTemplate: "Document: {full}", availability: .available,
            vectorFamilyID: "jina-v5-omni-nano"),
        ModelDescriptor(
            id: "embeddinggemma-2-coreml", name: "EmbeddingGemma 2 (Core ML · ANE)", vendor: "Google · FluidInference", role: .embedding,
            modalities: [.text], parameters: "0,3 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Apple Neural Engine (100 % ANE): ~2,5 ms pro Anfrage (3,4× schneller als Metal), 0 % GPU-Last, pack_256 Batching. Gleicher Vektorraum wie GGUF.",
            accuracyStars: 2, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "FluidInference/embeddinggemma-2-coreml", path: "EmbeddingGemma2Text.mlpackage/Manifest.json", sizeMB: 0, localName: "EmbeddingGemma2Text.mlpackage/Manifest.json"),
                ModelFile(repo: "FluidInference/embeddinggemma-2-coreml", path: "EmbeddingGemma2Text.mlpackage/Data/com.apple.CoreML/model.mlmodel", sizeMB: 7, localName: "EmbeddingGemma2Text.mlpackage/Data/com.apple.CoreML/model.mlmodel"),
                ModelFile(repo: "FluidInference/embeddinggemma-2-coreml", path: "EmbeddingGemma2Text.mlpackage/Data/com.apple.CoreML/weights/weight.bin", sizeMB: 264, localName: "EmbeddingGemma2Text.mlpackage/Data/com.apple.CoreML/weights/weight.bin"),
                ModelFile(repo: "FluidInference/embeddinggemma-2-coreml", path: "embeddings.bf16", sizeMB: 256, localName: "embeddings.bf16"),
                ModelFile(repo: "FluidInference/embeddinggemma-2-coreml", path: "tokenizer.json", sizeMB: 31, localName: "tokenizer.json"),
                ModelFile(repo: "FluidInference/embeddinggemma-2-coreml", path: "config.json", sizeMB: 0, localName: "config.json"),
            ],
            dimension: 768, contextTokens: 512, pooling: .mean,
            queryTemplate: "task: question answering | query: {q}", documentTemplate: "title: {title} | text: {body}", availability: .available,
            vectorFamilyID: "embeddinggemma-2"),
        ModelDescriptor(
            id: "granite-embedding-311m-r2-coreml", name: "Granite Embedding 311M R2 (Core ML · ANE)", vendor: "IBM · Core ML", role: .embedding,
            modalities: [.text], parameters: "0,31 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Apple Neural Engine (Mixed-FP16, query128 & passage512): kompakt, sparsam und frei nutzbar. Gleicher Vektorraum wie GGUF.",
            accuracyStars: 1, speed: .fast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "rankun203/granite-embedding-311m-multilingual-r2-coreml", path: "mixed-fp16/SemanticEncoder.mlpackage/Manifest.json", sizeMB: 0, localName: "SemanticEncoder.mlpackage/Manifest.json"),
                ModelFile(repo: "rankun203/granite-embedding-311m-multilingual-r2-coreml", path: "mixed-fp16/SemanticEncoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", sizeMB: 1, localName: "SemanticEncoder.mlpackage/Data/com.apple.CoreML/model.mlmodel"),
                ModelFile(repo: "rankun203/granite-embedding-311m-multilingual-r2-coreml", path: "mixed-fp16/SemanticEncoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", sizeMB: 595, localName: "SemanticEncoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"),
                ModelFile(repo: "rankun203/granite-embedding-311m-multilingual-r2-coreml", path: "mixed-fp16/tokenizer.json", sizeMB: 32, localName: "tokenizer.json"),
                ModelFile(repo: "rankun203/granite-embedding-311m-multilingual-r2-coreml", path: "mixed-fp16/tokenizer_config.json", sizeMB: 1, localName: "tokenizer_config.json"),
            ],
            dimension: 768, contextTokens: 512, pooling: .cls,
            queryTemplate: "{q}", documentTemplate: "{full}", availability: .available,
            vectorFamilyID: "granite-embedding-311m-r2"),
        ModelDescriptor(
            id: "granite-embedding-97m-r2-coreml", name: "Granite Embedding 97M R2 (Core ML · ANE)", vendor: "IBM · Core ML", role: .embedding,
            modalities: [.text], parameters: "0,1 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Winziges ANE-Textmodell (Mixed-FP16) für extrem geringen Strom- und Speicherbedarf. Gleicher Vektorraum wie GGUF.",
            accuracyStars: 1, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "rankun203/granite-embedding-97m-multilingual-r2-coreml", path: "mixed-fp16/SemanticEncoder.mlpackage/Manifest.json", sizeMB: 0, localName: "SemanticEncoder.mlpackage/Manifest.json"),
                ModelFile(repo: "rankun203/granite-embedding-97m-multilingual-r2-coreml", path: "mixed-fp16/SemanticEncoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", sizeMB: 1, localName: "SemanticEncoder.mlpackage/Data/com.apple.CoreML/model.mlmodel"),
                ModelFile(repo: "rankun203/granite-embedding-97m-multilingual-r2-coreml", path: "mixed-fp16/SemanticEncoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", sizeMB: 186, localName: "SemanticEncoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"),
                ModelFile(repo: "rankun203/granite-embedding-97m-multilingual-r2-coreml", path: "mixed-fp16/tokenizer.json", sizeMB: 24, localName: "tokenizer.json"),
                ModelFile(repo: "rankun203/granite-embedding-97m-multilingual-r2-coreml", path: "mixed-fp16/tokenizer_config.json", sizeMB: 0, localName: "tokenizer_config.json"),
            ],
            dimension: 384, contextTokens: 512, pooling: .cls,
            queryTemplate: "{q}", documentTemplate: "{full}", availability: .available,
            vectorFamilyID: "granite-embedding-97m-r2"),
        ModelDescriptor(
            id: "mistral-multimodal-embed-1b", name: "Mistral Multimodal Embed 1B (Clipstral)", vendor: "Mistral AI", role: .embedding,
            modalities: [.image, .video], parameters: "1,24 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Schnellster Bild-Spezialist im Labor (~30 Bilder/s, natives MLX 8-bit); ideal als Bildsuch-Partner neben einem starken Textmodell.",
            accuracyStars: 2, speed: .veryFast, memory: .medium, runtime: .mlx,
            files: ["model.safetensors", "model.safetensors.index.json", "config.json", "tokenizer.json", "tokenizer_config.json",
                    "special_tokens_map.json", "preprocessor_config.json"].map {
                ModelFile(repo: "Xylolabs/Mistral-Multimodal-Embed-1B-MLX-8bit", path: $0, sizeMB: $0 == "model.safetensors" ? 1670 : ($0 == "tokenizer.json" ? 16 : 0))
            },
            dimension: 1024, contextTokens: 512, pooling: .last,
            queryTemplate: "{q}", documentTemplate: "{full}",
            availability: .available),
    ]

    public static let builtInRerankers: [ModelDescriptor] = [
        ModelDescriptor(
            id: "nemotron-3.5-rerank-1b", name: "Nemotron 3.5 Rerank 1B", vendor: "NVIDIA", role: .reranker,
            modalities: [.text, .image], parameters: "1 Mrd.", license: "OpenMDW-1.1", commercialUse: true,
            summary: "Verbessert selbst die besten Treffer noch; doppelt so schnell wie Qwen3-VL-Reranker.",
            accuracyStars: 3, speed: .slow, memory: .medium, runtime: .llamaGGUF,
            files: [ModelFile(repo: "vitalyff/Nemotron-3.5-Rerank-1B-GGUF", path: "Nemotron-3.5-Rerank-1B-f16.gguf", sizeMB: 2184)],
            dimension: 0, contextTokens: 8192, pooling: .meanLinearHead,
            queryTemplate: "", documentTemplate: "", availability: .available),
        ModelDescriptor(
            id: "qwen3-vl-reranker-2b", name: "Qwen3-VL-Reranker 2B", vendor: "Qwen", role: .reranker,
            modalities: [.text, .image], parameters: "2 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Im Labor der genaueste Reranker; langsamer, frei nutzbar.",
            accuracyStars: 3, speed: .slow, memory: .medium, runtime: .llamaGGUF,
            files: [ModelFile(repo: "gorse-io/Qwen3-VL-Reranker-2B-GGUF", path: "Qwen3-VL-Reranker-2B-Q8_0.gguf", sizeMB: 1749)],
            dimension: 0, contextTokens: 8192, pooling: .rank,
            queryTemplate: "", documentTemplate: "", availability: .available),
        ModelDescriptor(
            id: "jina-reranker-m0", name: "Jina Reranker m0", vendor: "Jina AI", role: .reranker,
            modalities: [.text, .image], parameters: "2,4 Mrd.", license: "CC-BY-NC-4.0", commercialUse: false,
            summary: "Multimodaler Reranker, im Labor knapp hinter Nemotron. Nur private Nutzung.",
            accuracyStars: 3, speed: .slow, memory: .medium, runtime: .llamaGGUF,
            files: [ModelFile(repo: "jinaai/jina-reranker-m0-GGUF", path: "jina-reranker-m0-Q8_0.gguf", sizeMB: 1570),
                    ModelFile(repo: "jinaai/jina-reranker-m0-GGUF", path: "mlp_weights.npz", sizeMB: 3, localName: "jina-reranker-m0-mlp_weights.npz")],
            dimension: 0, contextTokens: 8192, pooling: .lastTokenMLP,
            queryTemplate: "", documentTemplate: "", availability: .available),
        ModelDescriptor(
            id: "bge-reranker-v2-m3", name: "BGE Reranker v2-M3", vendor: "BAAI", role: .reranker,
            modalities: [.text], parameters: "0,57 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Schneller Text-Reranker; hilft bei schwächeren Embeddings, verschlechtert die besten.",
            accuracyStars: 2, speed: .medium, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "gpustack/bge-reranker-v2-m3-GGUF", path: "bge-reranker-v2-m3-Q8_0.gguf", sizeMB: 606)],
            dimension: 0, contextTokens: 8192, pooling: .rank,
            queryTemplate: "", documentTemplate: "", availability: .available),
        ModelDescriptor(
            id: "qwen3-reranker-0.6b", name: "Qwen3 Reranker 0.6B", vendor: "Qwen", role: .reranker,
            modalities: [.text], parameters: "0,6 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Kleiner Text-Reranker; wie BGE nur bei schwächeren Embeddings hilfreich.",
            accuracyStars: 2, speed: .medium, memory: .small, runtime: .llamaGGUF,
            files: [ModelFile(repo: "ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF", path: "qwen3-reranker-0.6b-q8_0.gguf", sizeMB: 610)],
            dimension: 0, contextTokens: 8192, pooling: .rank,
            queryTemplate: "", documentTemplate: "", availability: .available),
        ModelDescriptor(
            id: "bge-reranker-v2-m3-coreml", name: "BGE Reranker v2-M3 (Core ML · ANE)", vendor: "BAAI · Core ML", role: .reranker,
            modalities: [.text], parameters: "0,57 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "INT8-quantisierte Core-ML-Fassung für die Apple Neural Engine: sortiert Treffer bei 0 % GPU-Last nach.",
            accuracyStars: 2, speed: .fast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "ozymandias211/bge-reranker-v2-m3-coreml-int8", path: "reranker.mlpackage/Manifest.json", sizeMB: 0, localName: "reranker.mlpackage/Manifest.json"),
                ModelFile(repo: "ozymandias211/bge-reranker-v2-m3-coreml-int8", path: "reranker.mlpackage/Data/com.apple.CoreML/model.mlmodel", sizeMB: 0, localName: "reranker.mlpackage/Data/com.apple.CoreML/model.mlmodel"),
                ModelFile(repo: "ozymandias211/bge-reranker-v2-m3-coreml-int8", path: "reranker.mlpackage/Data/com.apple.CoreML/weights/weight.bin", sizeMB: 544, localName: "reranker.mlpackage/Data/com.apple.CoreML/weights/weight.bin"),
                ModelFile(repo: "BAAI/bge-reranker-v2-m3", path: "tokenizer.json", sizeMB: 17, localName: "tokenizer.json"),
                ModelFile(repo: "BAAI/bge-reranker-v2-m3", path: "tokenizer_config.json", sizeMB: 0, localName: "tokenizer_config.json"),
            ],
            dimension: 0, contextTokens: 512, pooling: .rank,
            queryTemplate: "", documentTemplate: "", availability: .available,
            vectorFamilyID: "bge-reranker-v2-m3"),
        ModelDescriptor(
            id: "qwen3-reranker-0.6b-coreml", name: "Qwen3 Reranker 0.6B (Core ML · ANE)", vendor: "Qwen · OpenInfinity", role: .reranker,
            modalities: [.text], parameters: "0,6 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Vorkompilierte INT8-Core-ML-Fassung (2.566/2.573 Ops auf Neural Engine, 9 Längen-Buckets L128–L768), 0 % GPU-Last.",
            accuracyStars: 2, speed: .fast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8", path: "Qwen3Reranker.mlmodelc/analytics/coremldata.bin", sizeMB: 0, localName: "Qwen3Reranker.mlmodelc/analytics/coremldata.bin"),
                ModelFile(repo: "OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8", path: "Qwen3Reranker.mlmodelc/coremldata.bin", sizeMB: 0, localName: "Qwen3Reranker.mlmodelc/coremldata.bin"),
                ModelFile(repo: "OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8", path: "Qwen3Reranker.mlmodelc/model.mil", sizeMB: 7, localName: "Qwen3Reranker.mlmodelc/model.mil"),
                ModelFile(repo: "OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8", path: "Qwen3Reranker.mlmodelc/weights/weight.bin", sizeMB: 571, localName: "Qwen3Reranker.mlmodelc/weights/weight.bin"),
                ModelFile(repo: "OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8", path: "tokenizer.json", sizeMB: 11, localName: "tokenizer.json"),
                ModelFile(repo: "OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8", path: "config.json", sizeMB: 0, localName: "config.json"),
            ],
            dimension: 0, contextTokens: 768, pooling: .rank,
            queryTemplate: "", documentTemplate: "", availability: .available,
            vectorFamilyID: "qwen3-reranker-0.6b"),
        ModelDescriptor(
            id: "qwen3-reranker-4b", name: "Qwen3 Reranker 4B", vendor: "Qwen", role: .reranker,
            modalities: [.text], parameters: "4 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Großer Text-Reranker.",
            accuracyStars: 1, speed: .slow, memory: .large, runtime: .llamaGGUF,
            files: [ModelFile(repo: "Mungert/Qwen3-Reranker-4B-GGUF", path: "Qwen3-Reranker-4B-q8_0.gguf", sizeMB: 4081)],
            dimension: 0, contextTokens: 8192, pooling: .rank,
            queryTemplate: "", documentTemplate: "", availability: .pending(reason: "Die verfügbare GGUF-Datei liefert falsche Werte; eine geprüfte Quelle folgt.")),
        ModelDescriptor(
            id: "jina-reranker-v3", name: "Jina Reranker v3", vendor: "Jina AI", role: .reranker,
            modalities: [.text], parameters: "0,6 Mrd.", license: "CC-BY-NC-4.0", commercialUse: false,
            summary: "Listenweiser Text-Reranker: bewertet bis zu 20 Treffer gemeinsam in einem Durchgang (Qwen3-Basis + MLP-Projektor). Nur private Nutzung.",
            accuracyStars: 3, speed: .fast, memory: .small, runtime: .llamaGGUF,
            files: [
                ModelFile(repo: "jinaai/jina-reranker-v3-GGUF", path: "jina-reranker-v3-Q4_K_M.gguf", sizeMB: 379),
                ModelFile(repo: "jinaai/jina-reranker-v3-GGUF", path: "projector.safetensors", sizeMB: 3, localName: "jina-reranker-v3-projector.safetensors"),
            ],
            dimension: 0, contextTokens: 8192, pooling: .listwiseJinaV3,
            queryTemplate: "", documentTemplate: "", availability: .available),
    ]

    public static let builtInTranscribers: [ModelDescriptor] = [
        ModelDescriptor(
            id: "parakeet-ultra-coreml", name: "Parakeet Ultra (Core ML · ANE)", vendor: "NVIDIA · FluidAudio", role: .transcription,
            modalities: [.audio], parameters: "0,6 Mrd.", license: "CC-BY-4.0", commercialUse: true,
            summary: "Tempo-Standard ab macOS 26: ultraschnelle Vorlesungs-Transkription auf der Apple Neural Engine (~40× Echtzeit, 25 europäische Sprachen, 0 % GPU-Last, Wort-Zeitstempel).",
            accuracyStars: 3, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [],
            dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            werGerman: 4.35, speedHint: "~40× Echtzeit", externalInstaller: "fluidAudio", estimatedDownloadSizeMB: 632),
        ModelDescriptor(
            id: "cohere-transcribe-2-8bit-mlx", name: "Cohere Transcribe 2 (2B · MLX)", vendor: "Cohere · MLX", role: .transcription,
            modalities: [.audio], parameters: "2,0 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Qualitäts-Maximum für Deutsch & medizinische Fachbegriffe (2,45 % DE WER, 14 Sprachen, Wort-Zeitstempel, entfernt Füllwörter). Läuft lokal über MLX ab macOS 26.",
            accuracyStars: 3, speed: .fast, memory: .medium, runtime: .mlx,
            files: [
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-8bit", path: "model.safetensors", sizeMB: 2449, localName: "model.safetensors"),
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-8bit", path: "config.json", sizeMB: 0, localName: "config.json"),
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-8bit", path: "tokenizer.json", sizeMB: 2, localName: "tokenizer.json"),
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-8bit", path: "alignment_tokenizer/tokenizer.json", sizeMB: 2, localName: "alignment_tokenizer/tokenizer.json"),
            ],
            dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            werGerman: 2.45, werEnglish: 4.97, speedHint: "~12× Echtzeit"),
        ModelDescriptor(
            id: "cohere-transcribe-2-nano-8bit-mlx", name: "Cohere Transcribe 2 Nano (MLX)", vendor: "Cohere · MLX", role: .transcription,
            modalities: [.audio], parameters: "0,45 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Kompakter Qualitätsstandard mit Wort-Zeitstempeln (3,68 % DE WER, 14 Sprachen, geringer Speicherbedarf); läuft ab macOS 26 auf Apple Silicon.",
            accuracyStars: 3, speed: .veryFast, memory: .small, runtime: .mlx,
            files: [
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-nano-8bit", path: "model.safetensors", sizeMB: 539, localName: "model.safetensors"),
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-nano-8bit", path: "config.json", sizeMB: 0, localName: "config.json"),
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-nano-8bit", path: "tokenizer.json", sizeMB: 2, localName: "tokenizer.json"),
                ModelFile(repo: "mlx-community/cohere-transcribe-2.0-nano-8bit", path: "alignment_tokenizer/tokenizer.json", sizeMB: 2, localName: "alignment_tokenizer/tokenizer.json"),
            ],
            dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            werGerman: 3.68, werEnglish: 5.77, speedHint: "~25× Echtzeit"),
        ModelDescriptor(
            id: "whisper-large-v3-turbo-8bit-mlx", name: "Whisper Large v3 Turbo (MLX)", vendor: "OpenAI · MLX", role: .transcription,
            modalities: [.audio], parameters: "0,8 Mrd.", license: "MIT", commercialUse: true,
            summary: "Sehr robust bei Fachbegriffen und gemischten Sprachen (3,64 % DE WER, Wort-Zeitstempel); läuft lokal über MLX.",
            accuracyStars: 3, speed: .fast, memory: .small, runtime: .mlx,
            files: [
                ModelFile(repo: "mlx-community/whisper-large-v3-turbo-8bit", path: "model.safetensors", sizeMB: 824),
                ModelFile(repo: "mlx-community/whisper-large-v3-turbo-8bit", path: "config.json", sizeMB: 0),
                ModelFile(repo: "mlx-community/whisper-large-v3-turbo-8bit", path: "multilingual.tiktoken", sizeMB: 1),
            ],
            dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            werGerman: 3.64, werEnglish: 7.83, speedHint: "~18× Echtzeit"),
        ModelDescriptor(
            id: "parakeet-tdt-v3-coreml", name: "Parakeet TDT v3 (Core ML · ANE)", vendor: "NVIDIA · FluidAudio", role: .transcription,
            modalities: [.audio], parameters: "0,6 Mrd.", license: "CC-BY-4.0", commercialUse: true,
            summary: "Schnelles mehrsprachiges Core-ML-Modell auf der Neural Engine (25 europäische Sprachen, INT8-Encoder, ab macOS 26).",
            accuracyStars: 2, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [],
            dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            werGerman: 5.01, werEnglish: 6.32, speedHint: "~35× Echtzeit", externalInstaller: "fluidAudio", estimatedDownloadSizeMB: 650),
        ModelDescriptor(
            id: "cohere-transcribe-2-nano-coreai", name: "Cohere Transcribe 2 Nano (Core AI · ANE)", vendor: "Cohere · Core AI", role: .transcription,
            modalities: [.audio], parameters: "0,45 Mrd.", license: "Apache-2.0", commercialUse: true,
            summary: "Extrem sparsame Core-AI-Fassung auf der Neural Engine (3,68 % DE WER, ~4 J/Min., 0 % GPU). Ideal für lange Vorlesungen ab macOS 27.",
            accuracyStars: 3, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "alignment-tokenizer.json", sizeMB: 2, localName: "alignment-tokenizer.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "decoder-graph.json", sizeMB: 0, localName: "decoder-graph.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "decoder_cross.aimodel/main.hash", sizeMB: 0, localName: "decoder_cross.aimodel/main.hash"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "decoder_cross.aimodel/main.mlirb", sizeMB: 8, localName: "decoder_cross.aimodel/main.mlirb"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "decoder_cross.aimodel/metadata.json", sizeMB: 0, localName: "decoder_cross.aimodel/metadata.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "decoder_step.aimodel/main.hash", sizeMB: 0, localName: "decoder_step.aimodel/main.hash"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "decoder_step.aimodel/main.mlirb", sizeMB: 73, localName: "decoder_step.aimodel/main.mlirb"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "decoder_step.aimodel/metadata.json", sizeMB: 0, localName: "decoder_step.aimodel/metadata.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "embeddings.f32", sizeMB: 64, localName: "embeddings.f32"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "embeddings.json", sizeMB: 0, localName: "embeddings.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "encoder_0.aimodel/main.hash", sizeMB: 0, localName: "encoder_0.aimodel/main.hash"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "encoder_0.aimodel/main.mlirb", sizeMB: 341, localName: "encoder_0.aimodel/main.mlirb"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "encoder_0.aimodel/metadata.json", sizeMB: 0, localName: "encoder_0.aimodel/metadata.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "mel-filter.f32", sizeMB: 0, localName: "mel-filter.f32"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "metadata.json", sizeMB: 0, localName: "metadata.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "prompts.json", sizeMB: 0, localName: "prompts.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "subsampling.aimodel/main.hash", sizeMB: 0, localName: "subsampling.aimodel/main.hash"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "subsampling.aimodel/main.mlirb", sizeMB: 3, localName: "subsampling.aimodel/main.mlirb"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "subsampling.aimodel/metadata.json", sizeMB: 0, localName: "subsampling.aimodel/metadata.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "tokenizer.json", sizeMB: 2, localName: "tokenizer.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "vocabulary.json", sizeMB: 0, localName: "vocabulary.json"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "window.f32", sizeMB: 0, localName: "window.f32"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "word-timestamp-bias.f32", sizeMB: 0, localName: "word-timestamp-bias.f32"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "word-timestamp.f16", sizeMB: 22, localName: "word-timestamp.f16"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "word_boundary.aimodel/main.hash", sizeMB: 0, localName: "word_boundary.aimodel/main.hash"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "word_boundary.aimodel/main.mlirb", sizeMB: 4, localName: "word_boundary.aimodel/main.mlirb"),
                ModelFile(repo: "coder543/cohere-transcribe-2.0-nano-glade", path: "word_boundary.aimodel/metadata.json", sizeMB: 0, localName: "word_boundary.aimodel/metadata.json"),
            ],
            dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            werGerman: 3.68, werEnglish: 5.77, speedHint: "~30× Echtzeit", minimumMacOSMajor: 27),
        ModelDescriptor(
            id: "parakeet-ultra-coreai", name: "Parakeet Ultra (Core AI · ANE)", vendor: "NVIDIA · Apple Core AI", role: .transcription,
            modalities: [.audio], parameters: "0,6 Mrd.", license: "CC-BY-4.0 / BSD-3", commercialUse: true,
            summary: "Core-AI-Streaming-Fassung von Parakeet Ultra auf der Neural Engine (~40× Echtzeit, 0,23 GB Peak-RAM). Erfordert macOS 27.",
            accuracyStars: 3, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [
                ModelFile(repo: "maxffarrell/parakeet-ultra-coreai", path: "model.zip", sizeMB: 1112, localName: "model.zip"),
            ],
            dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            werGerman: 4.35, speedHint: "~40× Echtzeit", minimumMacOSMajor: 27),
        ModelDescriptor(
            id: "apple-speechanalyzer", name: "Apple SpeechAnalyzer", vendor: "Apple", role: .transcription,
            modalities: [.audio], parameters: "System", license: "Apple macOS 26", commercialUse: true,
            summary: "In macOS 26 eingebaut, kein Download (0 MB); schneller System-Fallback, aber schwächer bei medizinischen Fachbegriffen als Parakeet oder Cohere.",
            accuracyStars: 2, speed: .veryFast, memory: .small, runtime: .coreML,
            files: [], dimension: 0, contextTokens: 0, pooling: .mean,
            queryTemplate: "", documentTemplate: "", availability: .available,
            speedHint: "~15× Echtzeit"),
    ]

    public static var embeddings: [ModelDescriptor] {
        merge(builtIn: builtInEmbeddings, role: .embedding)
    }

    public static var rerankers: [ModelDescriptor] {
        merge(builtIn: builtInRerankers, role: .reranker)
    }

    public static var transcribers: [ModelDescriptor] {
        merge(builtIn: builtInTranscribers, role: .transcription)
    }

    public static var ttsModels: [ModelDescriptor] {
        merge(builtIn: builtInTTS, role: .tts)
    }

    // MARK: - Built-in Neural TTS Catalogue (native Swift: Core ML ANE + MLX-Swift, no Python)

    public static let builtInTTS: [ModelDescriptor] = [
        // Tier 1: Core ML / Neural Engine (FluidAudio 0.18.7 & gradium-ai/xn-ptts 0.9.0)
        ModelDescriptor(
            id: "tts-supertonic-3-coreml",
            name: "Supertonic 3 (Core ML · ANE)",
            vendor: "Supertone · FluidAudio",
            role: .tts,
            modalities: [.audio],
            parameters: "66 M",
            license: "Apache-2.0",
            commercialUse: true,
            summary: "Standard-Empfehlung für 2-Sprecher-Lernpodcasts: DE & EN, 10 Stimmen (M1–M5, F1–F5), extrem schnell & akkuschonend auf der Apple Neural Engine (0 % GPU-Last).",
            accuracyStars: 3,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~120× Echtzeit",
            externalInstaller: "supertonic3CoreML",
            estimatedDownloadSizeMB: 310,
            defaultVoiceA: "M1",
            defaultVoiceB: "F1",
            availableVoices: ["M1", "M2", "M3", "M4", "M5", "F1", "F2", "F3", "F4", "F5"]
        ),
        ModelDescriptor(
            id: "tts-pocket-de-coreml",
            name: "Pocket TTS Deutsch 6L (Core ML)",
            vendor: "Kyutai · FluidAudio",
            role: .tts,
            modalities: [.audio],
            parameters: "100 M",
            license: "CC-BY-4.0",
            commercialUse: true,
            summary: "Schnelle deutsche Flow-Matching-Stimmen (6 Layer) mit 24 kHz und klaren Sprecherprofilen (juergen, alba, marius, …) direkt in Swift.",
            accuracyStars: 3,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~25× Echtzeit",
            externalInstaller: "pocketTTSCoreML",
            estimatedDownloadSizeMB: 240,
            defaultVoiceA: "juergen",
            defaultVoiceB: "alba",
            availableVoices: ["juergen", "alba", "marius", "javert", "jean", "fantine", "cosette", "eponine", "azelma"]
        ),
        ModelDescriptor(
            id: "tts-pocket-de-24l-coreml",
            name: "Pocket TTS Deutsch 24L (Core ML · Qualität)",
            vendor: "Kyutai · FluidAudio",
            role: .tts,
            modalities: [.audio],
            parameters: "300 M",
            license: "CC-BY-4.0",
            commercialUse: true,
            summary: "Hochwertige 24-Layer-Fassung von Pocket TTS für besonders natürliche deutsche Betonung bei Fachbegriffen und langen Sätzen.",
            accuracyStars: 3,
            speed: .fast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~12× Echtzeit",
            externalInstaller: "pocketTTSCoreML",
            estimatedDownloadSizeMB: 520,
            defaultVoiceA: "juergen",
            defaultVoiceB: "alba",
            availableVoices: ["juergen", "alba", "marius", "javert", "jean", "fantine", "cosette", "eponine", "azelma"]
        ),
        ModelDescriptor(
            id: "tts-pocket-en-coreml",
            name: "Pocket TTS English (Core ML)",
            vendor: "Kyutai · FluidAudio",
            role: .tts,
            modalities: [.audio],
            parameters: "100 M",
            license: "CC-BY-4.0",
            commercialUse: true,
            summary: "Aktuelles englisches Pocket-TTS-Sprachpaket mit natürlicher Zahlen- und Fachbegriff-Aussprache bei 24 kHz.",
            accuracyStars: 3,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~25× Echtzeit",
            externalInstaller: "pocketTTSCoreML",
            estimatedDownloadSizeMB: 240,
            defaultVoiceA: "alba",
            defaultVoiceB: "marius",
            availableVoices: ["alba", "marius", "javert", "jean", "fantine", "cosette", "eponine", "azelma"]
        ),
        ModelDescriptor(
            id: "tts-pocket-en-small-coreml",
            name: "Pocket TTS Small 18M (Core ML · ANE)",
            vendor: "Kyutai · FluidAudio",
            role: .tts,
            modalities: [.audio],
            parameters: "18 M",
            license: "CC-BY-4.0",
            commercialUse: true,
            summary: "Winziges englisches ANE-Modell (~65 MB) mit extrem geringer Latenz für blitzschnelle Live-Rückfragen im Energiesparmodus.",
            accuracyStars: 2,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~60× Echtzeit",
            externalInstaller: "pocketTTSSmallCoreML",
            estimatedDownloadSizeMB: 65,
            defaultVoiceA: "alba",
            defaultVoiceB: "marius",
            availableVoices: ["alba", "marius", "javert", "jean", "fantine", "cosette"]
        ),
        ModelDescriptor(
            id: "tts-phonon-en-31m-coreml",
            name: "Phonon 31M English (Core ML · ANE)",
            vendor: "Gradium · xn-ptts",
            role: .tts,
            modalities: [.audio],
            parameters: "31 M",
            license: "Apache-2.0",
            commercialUse: true,
            summary: "Frei zugängliches englisches Neural-Engine-Modell (~64× Echtzeit) mit sehr natürlicher Sprechmelodie, lokal ins Core-ML-Format exportiert (ohne Token).",
            accuracyStars: 3,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~64× Echtzeit",
            externalInstaller: "phononCoreML",
            estimatedDownloadSizeMB: 190,
            requiresHFToken: false,
            externalRepoID: "gradium/phonon-31m-en",
            defaultVoiceA: "emma",
            defaultVoiceB: "kent",
            availableVoices: ["emma", "kent", "kelly", "john", "sydney", "megan"]
        ),
        ModelDescriptor(
            id: "tts-phonon-de-40m-coreml",
            name: "Phonon 40M Deutsch (Core ML · ANE)",
            vendor: "Gradium · xn-ptts",
            role: .tts,
            modalities: [.audio],
            parameters: "40 M",
            license: "Gated (HF)",
            commercialUse: false,
            summary: "Hochwertige deutsche Stimmen auf der Neural Engine (~64× Echtzeit). Erfordert ein kostenloses Hugging-Face-Token (verschlüsselt gespeichert).",
            accuracyStars: 3,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~64× Echtzeit",
            externalInstaller: "phononCoreML",
            estimatedDownloadSizeMB: 230,
            requiresHFToken: true,
            externalRepoID: "gradium/phonon-40m-de",
            defaultVoiceA: "mia",
            defaultVoiceB: "maximilian",
            availableVoices: ["mia", "maximilian", "karl", "clara", "lukas", "anna"]
        ),
        ModelDescriptor(
            id: "tts-kokoro-en-ane",
            name: "Kokoro-82M English (Core ML · ANE v3)",
            vendor: "Hexgrad · FluidAudio",
            role: .tts,
            modalities: [.audio],
            parameters: "82 M",
            license: "Apache-2.0",
            commercialUse: true,
            summary: "Sehr beliebte englische Studio-Stimmen (Heart, Bella, Michael, Emma, George) über Core ML ANE v3 ohne GPU-Last.",
            accuracyStars: 3,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~35× Echtzeit",
            externalInstaller: "kokoroAneCoreML",
            estimatedDownloadSizeMB: 180,
            defaultVoiceA: "af_heart",
            defaultVoiceB: "am_michael",
            availableVoices: ["af_heart", "af_bella", "am_michael", "bf_emma", "bm_george", "af_sarah", "am_adam"]
        ),
        // Tier 2: MLX-Swift GPU (Neywa-Labs/mlx-audio-swift — native Swift, no Python)
        ModelDescriptor(
            id: "tts-zonos3-mini-mlx",
            name: "ZONOS3-Mini (MLX · DE & EN)",
            vendor: "Zyphra · mlx-audio-swift",
            role: .tts,
            modalities: [.audio],
            parameters: "0,5 B",
            license: "Apache-2.0",
            commercialUse: true,
            summary: "MLX-Empfehlung für Deutsch & Englisch: sehr ausdrucksstarke Stimmen (Wolfgang, Liesel) komplett nativ auf Apple Silicon via MLX-Swift ohne Python.",
            accuracyStars: 3,
            speed: .fast,
            memory: .small,
            runtime: .mlx,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~15× Echtzeit",
            externalInstaller: "mlxAudioTTS",
            estimatedDownloadSizeMB: 1350,
            externalRepoID: "mlx-community/ZONOS3-Mini",
            defaultVoiceA: "wolfgang",
            defaultVoiceB: "liesel",
            availableVoices: ["wolfgang", "liesel", "wyatt", "savannah", "rupert", "imogen", "jett"]
        ),
        ModelDescriptor(
            id: "tts-ming3-0.5b-mlx",
            name: "Ming-3.0 TTS 0.5B (MLX)",
            vendor: "InclusionAI · mlx-audio-swift",
            role: .tts,
            modalities: [.audio],
            parameters: "0,5 B",
            license: "MIT",
            commercialUse: true,
            summary: "Kompaktes MIT-lizenziertes MLX-Sprachmodell mit natürlichen Stimmen (UK_George, UK_Charlotte, US_Emma) direkt auf Apple Silicon GPU.",
            accuracyStars: 3,
            speed: .fast,
            memory: .medium,
            runtime: .mlx,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~12× Echtzeit",
            externalInstaller: "mlxAudioTTS",
            estimatedDownloadSizeMB: 2950,
            externalRepoID: "mlx-community/Ming-3.0-tts-0.5B-bf16",
            defaultVoiceA: "UK_George",
            defaultVoiceB: "UK_Charlotte",
            availableVoices: ["UK_George", "UK_Charlotte", "US_Emma", "US_Liam"]
        ),
        ModelDescriptor(
            id: "tts-qwen3-tts-mlx",
            name: "Qwen3-TTS 0.6B (MLX · 8-bit)",
            vendor: "Alibaba Qwen · mlx-audio-swift",
            role: .tts,
            modalities: [.audio],
            parameters: "0,6 B",
            license: "Apache-2.0",
            commercialUse: true,
            summary: "Mehrsprachige Qwen3-TTS-Stimmen (Deutsch, Englisch u. a.) mit CustomVoice-Stimmen (Serena, Ryan, Vivian, Aiden) nativ in MLX-Swift.",
            accuracyStars: 3,
            speed: .fast,
            memory: .small,
            runtime: .mlx,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~14× Echtzeit",
            externalInstaller: "mlxAudioTTS",
            estimatedDownloadSizeMB: 750,
            externalRepoID: "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit",
            defaultVoiceA: "ryan",
            defaultVoiceB: "serena",
            availableVoices: ["ryan", "serena", "vivian", "aiden", "eric", "dylan", "ono_anna", "sohee"]
        ),
        ModelDescriptor(
            id: "tts-voxcpm2-8bit-mlx",
            name: "VoxCPM 2 (MLX · 8-bit)",
            vendor: "OpenBMB · mlx-audio-swift",
            role: .tts,
            modalities: [.audio],
            parameters: "1,2 B",
            license: "Apache-2.0",
            commercialUse: true,
            summary: "Kontextsensitive High-Fidelity-Sprachsynthese (DE & EN) über MLX-Swift – ideal für anspruchsvolle Hörskripte.",
            accuracyStars: 3,
            speed: .medium,
            memory: .medium,
            runtime: .mlx,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~8× Echtzeit",
            externalInstaller: "mlxAudioTTS",
            estimatedDownloadSizeMB: 3100,
            externalRepoID: "mlx-community/VoxCPM2-8bit",
            defaultVoiceA: "default",
            defaultVoiceB: "default",
            availableVoices: ["default"]
        ),
        ModelDescriptor(
            id: "tts-omnivoice-mlx",
            name: "OmniVoice (MLX · 8-bit)",
            vendor: "mlx-audio-swift",
            role: .tts,
            modalities: [.audio],
            parameters: "0,6 B",
            license: "Apache-2.0",
            commercialUse: true,
            summary: "Universelles mehrsprachiges MLX-TTS-Modell (DE, EN & 600+ Sprachen) direkt im Hippo-Support-Ordner.",
            accuracyStars: 2,
            speed: .fast,
            memory: .small,
            runtime: .mlx,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "~12× Echtzeit",
            externalInstaller: "mlxAudioTTS",
            estimatedDownloadSizeMB: 680,
            externalRepoID: "mlx-community/OmniVoice-8bit",
            defaultVoiceA: "default",
            defaultVoiceB: "default",
            availableVoices: ["default"]
        ),
        // Tier 3: Server Endpoint (Kokoro DE / Reverb via oMLX) & Apple System Fallback
        ModelDescriptor(
            id: "tts-omlx-speech",
            name: "oMLX / OpenAI Audio-Server (/v1/audio/speech)",
            vendor: "Externer Server (oMLX)",
            role: .tts,
            modalities: [.audio],
            parameters: "Server",
            license: "Lokal",
            commercialUse: true,
            summary: "Nutzt deinen aktiven oMLX- oder OpenAI-kompatiblen Audio-Endpunkt (z. B. Kokoro Deutsch Martin/Victoria/Thorsten oder Reverb-TTS) ohne zusätzlichen Download in Hippo.",
            accuracyStars: 3,
            speed: .veryFast,
            memory: .small,
            runtime: .mlx,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "Server-Tempo",
            defaultVoiceA: "alloy",
            defaultVoiceB: "nova",
            availableVoices: ["alloy", "nova", "echo", "shimmer", "onyx", "fable"]
        ),
        ModelDescriptor(
            id: "tts-apple-system",
            name: "Apple Systemstimmen",
            vendor: "Apple",
            role: .tts,
            modalities: [.audio],
            parameters: "System",
            license: "macOS",
            commercialUse: true,
            summary: "In macOS eingebaut, 0 MB Download, sofort startklar für Vorlesen & Podcasts – für natürlichere Stimmen Supertonic 3, Pocket TTS, Phonon oder ZONOS3-Mini installieren.",
            accuracyStars: 1,
            speed: .veryFast,
            memory: .small,
            runtime: .coreML,
            files: [],
            dimension: 0,
            contextTokens: 0,
            pooling: .mean,
            queryTemplate: "",
            documentTemplate: "",
            availability: .available,
            speedHint: "Echtzeit",
            defaultVoiceA: "system-a",
            defaultVoiceB: "system-b",
            availableVoices: ["system-a", "system-b"]
        ),
    ]

    private static func merge(builtIn: [ModelDescriptor], role: ModelRole) -> [ModelDescriptor] {
        let custom = HippoSettingsManager.shared.settings.customCatalogModels.filter { $0.role == role }
        guard !custom.isEmpty else { return builtIn }
        let existingIDs = Set(builtIn.map(\.id))
        return builtIn + custom.filter { !existingIDs.contains($0.id) }
    }

    public static func isBuiltInCatalogModel(id: String) -> Bool {
        builtInEmbeddings.contains(where: { $0.id == id })
            || builtInRerankers.contains(where: { $0.id == id })
            || builtInTranscribers.contains(where: { $0.id == id })
            || builtInTTS.contains(where: { $0.id == id })
    }

    public static var all: [ModelDescriptor] { embeddings + rerankers + transcribers + ttsModels }

    public static var usableTTSModels: [ModelDescriptor] {
        ttsModels.filter(\.isAvailableOnCurrentOS)
    }

    public static var usableImageModels: [ModelDescriptor] {
        embeddings.filter { $0.availability.isAvailable && $0.hasVisionEncoder }
    }

    public static var usableTranscribers: [ModelDescriptor] {
        transcribers.filter(\.isAvailableOnCurrentOS)
    }

    public static func model(id: String) -> ModelDescriptor? { all.first { $0.id == id } }

    /// All engine variants (e.g. GGUF + Core ML) belonging to the same vector family.
    public static func variants(forFamilyID familyID: String, role: ModelRole? = nil) -> [ModelDescriptor] {
        all.filter { $0.effectiveVectorModelID == familyID && (role == nil || $0.role == role) }
    }

    /// Core ML / ANE counterpart for a model ID (or itself if already Core ML).
    public static func coreMLCounterpart(for modelID: String) -> ModelDescriptor? {
        let family = model(id: modelID)?.effectiveVectorModelID ?? modelID
        return all.first { $0.effectiveVectorModelID == family && $0.runtime == .coreML && $0.availability.isAvailable }
    }

    /// GGUF / llama.cpp counterpart for a model ID (or itself if already GGUF).
    public static func ggufCounterpart(for modelID: String) -> ModelDescriptor? {
        let family = model(id: modelID)?.effectiveVectorModelID ?? modelID
        return all.first { $0.effectiveVectorModelID == family && $0.runtime == .llamaGGUF && $0.availability.isAvailable }
    }

    /// Recommended defaults:
    /// quality standard (Nemotron 1B text + image), speed standard (EmbeddingGemma 2),
    /// "thorough" re-ranking (off by default), and built-in transcription.
    public enum Recommended {
        public static let textSearch = "nemotron-3.5-embed-1b"
        public static let imageSearch = "nemotron-3.5-embed-1b"
        public static let speedStandard = "embeddinggemma-2"
        public static let freeAndFast = "embeddinggemma-2"
        public static let thoroughReranker = "nemotron-3.5-rerank-1b"
        public static let transcription = "apple-speechanalyzer"
        public static let transcriptionFast = "parakeet-ultra-coreml"
        public static let transcriptionQuality = "cohere-transcribe-2-8bit-mlx"
        public static let transcriptionQualityMLX = "cohere-transcribe-2-nano-8bit-mlx"
        public static let transcriptionCoreAIFast = "parakeet-ultra-coreai"
        public static let transcriptionCoreAIQuality = "cohere-transcribe-2-nano-coreai"
        public static let tts = "tts-apple-system"
        public static let ttsCoreMLFast = "tts-supertonic-3-coreml"
        public static let ttsCoreMLQualityDE = "tts-pocket-de-coreml"
        public static let ttsPhononEN = "tts-phonon-en-31m-coreml"
        public static let ttsPhononDE = "tts-phonon-de-40m-coreml"
        public static let ttsMLXQualityDE = "tts-zonos3-mini-mlx"
    }

    /// "Nutzen": accuracy first, then speed, memory and breadth of modalities (lab weighting 60/15/10/15).
    public static func usefulness(_ m: ModelDescriptor) -> Double {
        let accuracy = Double(m.accuracyStars) / 3
        let speed = Double(m.speed.rawValue) / 3
        let memory = 1 - Double(m.memory.rawValue) / 2
        let breadth = Double(m.modalities.count - 1) / 3
        return 0.60 * accuracy + 0.15 * speed + 0.10 * memory + 0.15 * breadth
    }
}

// MARK: - Scores of the reference test

extension ModelCatalog {
    /// MRR@10 of the reference test (rerankers on Nemotron-1B candidates). 0 = not measured.
    static let labScores: [String: Double] = [
        "nemotron-3.5-embed-1b": 0.935,
        "jina-v5-omni-nano": 0.911,
        "jina-v5-omni-nano-coreml": 0.911,
        "embeddinggemma-2": 0.829,
        "embeddinggemma-2-coreml": 0.829,
        "nemotron-3.5-embed-8b": 0.962,
        "qwen3-vl-embedding-8b": 0.924,
        "jina-v5-omni-small": 0.879,
        "qwen3-embedding-8b": 0.879,
        "qwen3-embedding-4b": 0.859,
        "qwen3-vl-embedding-2b": 0.856,
        "granite-embedding-311m-r2": 0.786,
        "granite-embedding-311m-r2-coreml": 0.786,
        "qwen3-embedding-0.6b": 0.784,
        "granite-embedding-97m-r2": 0.739,
        "granite-embedding-97m-r2-coreml": 0.739,
        "harrier-oss-v1-270m": 0.653,
        "harrier-oss-v1-0.6b": 0.184,
        "mistral-multimodal-embed-1b": 0.327,
        "nemotron-3.5-rerank-1b": 0.952,
        "qwen3-vl-reranker-2b": 0.956,
        "jina-reranker-m0": 0.932,
        "bge-reranker-v2-m3": 0.884,
        "bge-reranker-v2-m3-coreml": 0.884,
        "qwen3-reranker-0.6b": 0.878,
        "qwen3-reranker-0.6b-coreml": 0.878,
        "qwen3-reranker-4b": 0.254,
        "jina-reranker-v3": 0.915,
        "cohere-transcribe-2-8bit-mlx": 0.99,
        "cohere-transcribe-2-nano-8bit-mlx": 0.975,
        "cohere-transcribe-2-nano-coreai": 0.97,
        "whisper-large-v3-turbo-8bit-mlx": 0.965,
        "parakeet-ultra-coreml": 0.96,
        "parakeet-ultra-coreai": 0.955,
        "parakeet-tdt-v3-coreml": 0.94,
        "apple-speechanalyzer": 0.85,
        "tts-supertonic-3-coreml": 0.99,
        "tts-phonon-de-40m-coreml": 0.985,
        "tts-zonos3-mini-mlx": 0.98,
        "tts-pocket-de-24l-coreml": 0.975,
        "tts-pocket-de-coreml": 0.97,
        "tts-phonon-en-31m-coreml": 0.965,
        "tts-qwen3-tts-mlx": 0.96,
        "tts-kokoro-en-ane": 0.955,
        "tts-ming3-0.5b-mlx": 0.95,
        "tts-voxcpm2-8bit-mlx": 0.945,
        "tts-pocket-en-coreml": 0.94,
        "tts-pocket-en-small-coreml": 0.93,
        "tts-omnivoice-mlx": 0.92,
        "tts-omlx-speech": 0.91,
        "tts-apple-system": 0.80,
    ]
}

// MARK: - Checksums

extension ModelCatalog {
    /// SHA-256 of the verified files (Hugging Face LFS ids, the files used in the reference test). Small non-LFS files
    /// (configs) have none; their size is checked instead.
    static let checksums: [String: String] = [
        "Mungert/Qwen3-Reranker-4B-GGUF/Qwen3-Reranker-4B-q8_0.gguf": "d23f3ec7fb12682cf746cf60a7081c0c8084751b8e53d8e1d18449dd458ae500",
        "Qwen/Qwen3-Embedding-0.6B-GGUF/Qwen3-Embedding-0.6B-Q8_0.gguf": "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439",
        "Qwen/Qwen3-Embedding-4B-GGUF/Qwen3-Embedding-4B-Q8_0.gguf": "b60ae5ce2dd6a0b77f82cadf21def1f310a3e10cde380ad0081b07a9d416949d",
        "Qwen/Qwen3-Embedding-8B-GGUF/Qwen3-Embedding-8B-Q8_0.gguf": "d20ddc71e8a5c4344f2343481e242233a997dc5eaff442427a945836c97b4deb",
        "W4D/Nemotron-3.5-Embed-1B-GGUF/Nemotron-3.5-Embed-1B-Q8_0.gguf": "27c8e82c48828017c29f16fa87eb8958b19d3e35d8f25d73bf51b61efb2ec298",
        "W4D/Nemotron-3.5-Embed-1B-GGUF/Nemotron-3.5-Embed-1B-BF16-mmproj.gguf": "a817f969466a47547694d600bc74bb9111211b060c79629c57ae04fba436adac",
        "DevQuasar/Qwen.Qwen3-VL-Embedding-2B-GGUF/mmproj-Qwen.Qwen3-VL-Embedding-2B.f16.gguf": "3f89a7768ffa6606935319f71bf56bb71871249ba549bf1080a0caea7a088613",
        "mlx-community/whisper-large-v3-turbo-8bit/model.safetensors": "1dffa280543756dcdd5324250c811c2a1ba8654c363d7d0b1a5da2b1563629df",
        "W4D/Nemotron-3.5-Embed-8B-GGUF/Nemotron-3.5-Embed-8B-Q8_0.gguf": "dca5d7d993a50b954768cbc2052aa7a2e3a1632d0cff2e35055be5d8bd445c2b",
        "Xylolabs/Mistral-Multimodal-Embed-1B-MLX-8bit/model.safetensors": "47e7928bbffd0134013b0089655456b0b16b9cfba4309a972e64e065b4a6cd0b",
        "Xylolabs/Mistral-Multimodal-Embed-1B-MLX-8bit/tokenizer.json": "4cf03ba7a9f5527b5fb6f948b14d683a17a12e152ff9c7195aef3964b2e98471",
        "alan314159/Qwen3-VL-Embedding-2B-Q8_0-GGUF/qwen3-vl-embedding-2b-q8_0.gguf": "f143aa21187a444e1645bda6e584d942994124c196f155237e51b3f5b12930f4",
        "cstr/harrier-0.6b-GGUF/harrier-0.6b-q8_0.gguf": "de74d16f0b5fa79dd8b3f4946c45e6fba1ee9694e507ac19eda2e06864f08a8f",
        "cstr/harrier-270m-GGUF/harrier-270m-q8_0.gguf": "db410d2f5d39bc07f4b69064adfde70f0962da6bb51dc8288c2d1e08e3155b5e",
        "dam2452/Qwen3-VL-Embedding-8B-GGUF/Qwen3-VL-Embedding-8B-Q8_0.gguf": "dc0cdef7782b3a836eb32781320b3b9637d2d98f3ef53121ace81cb2cd2a5dcc",
        "ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF/qwen3-reranker-0.6b-q8_0.gguf": "22c9979ce4fbcdc5acdc310c6641c32797eff1aa980b8f7a2db8a8ea23429a48",
        "ggml-org/embeddinggemma-2-GGUF/embeddinggemma-2-Q8_0.gguf": "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135",
        "ggml-org/embeddinggemma-2-GGUF/mmproj-embeddinggemma-2-Q8_0.gguf": "0531309472a6bc6f4b146c3736eee7795ec9db1903c25490d3c937490cef6dd8",
        "gorse-io/Qwen3-VL-Reranker-2B-GGUF/Qwen3-VL-Reranker-2B-Q8_0.gguf": "70a843e3cff9ca845a00a60f079b470efb491c955e84a324a27319a7c73f27cc",
        "gpustack/bge-reranker-v2-m3-GGUF/bge-reranker-v2-m3-Q8_0.gguf": "a43c7c9b11a4c1517e5bf95151960e1621d1b72f7a493364b01e386cf1aaa1d3",
        "jinaai/jina-embeddings-v5-omni-nano-retrieval-GGUF/jina-embeddings-v5-omni-nano-retrieval-Q8_0.gguf": "effc48f467d4eedf8c5f246633a69b3446d1b9df0a21158e0895f86c2a50e9c7",
        "jinaai/jina-embeddings-v5-omni-small-retrieval-GGUF/jina-embeddings-v5-omni-small-retrieval-Q8_0.gguf": "8fd3a363dd158a67bd19708f86b4f678908ef320cb8302fcae102ba7ed7f7d9f",
        "jinaai/jina-reranker-m0-GGUF/jina-reranker-m0-Q8_0.gguf": "8a785993eb0030c4d6e537013e9b41846abb6df90f7c747fbf5bc8e729fe7a03",
        "jinaai/jina-reranker-m0-GGUF/mlp_weights.npz": "b7bea0fbe19940fbd1a98ffb3287bc74aec064646b4f602d287605ead9e36448",
        "jinaai/jina-reranker-v3-GGUF/jina-reranker-v3-Q4_K_M.gguf": "ac307418158012c3c87a83e40835b2090cf979c5ac8e38f36322bc2e1ca43f51",
        "jinaai/jina-reranker-v3-GGUF/projector.safetensors": "9d67c38edb8f2010e26b9877aef98c0d1fd975ffb734a03597e318cb5de74a09",
        "mlx-community/cohere-transcribe-2.0-8bit/model.safetensors": "e9b0b6e871d69f3a79567a335775d1db33cf88c5cfec6f90f2f0f2bdb43f8571",
        "mlx-community/cohere-transcribe-2.0-nano-8bit/model.safetensors": "f2f6c7d47702ff49b4b17d94f1876d92e136d6abfd74cc2364ddf0769764790f",
        "maxffarrell/parakeet-ultra-coreai/model.zip": "a0059f4740eecb077a60fb99ff6de3bb90880aabb5c009e2b19c6d41d269f430",
        "coder543/cohere-transcribe-2.0-nano-glade/encoder_0.aimodel/main.mlirb": "b305746becd5e1008fd30ab76e3ed764b728e05237a59c7a7105be9954097769",
        "coder543/cohere-transcribe-2.0-nano-glade/decoder_step.aimodel/main.mlirb": "95c2396c14fe3b59f33ebdcac63cc94f24c82caa3905ebcd7a8502102e447fe3",
        "coder543/cohere-transcribe-2.0-nano-glade/embeddings.f32": "cf28eb198d8a6427c1375c89b076bdb8c610d2627cbf912d360484d1cf36d17a",
        "coder543/cohere-transcribe-2.0-nano-glade/word-timestamp.f16": "7aa3a5f712fafd2e17e037aeeb4999f06468a1099280be143c0d1ac21ab472fa",
        "sonalect/granite-embedding-311m-multilingual-r2-GGUF/granite-embedding-311m-multilingual-r2-q8_0.gguf": "54c26b869523b870a99c6359775f4c320a0c16d1cdd0ca1446767299c80cd4d5",
        "trinhrepo/granite-embedding-97m-multilingual-r2-GGUF/granite-embedding-97M-multilingual-r2-Q8_0.gguf": "e52ab606180146f095056592b2ca16c1c1b48dbd8d80a41f27dca9480f121010",
        "vitalyff/Nemotron-3.5-Rerank-1B-GGUF/Nemotron-3.5-Rerank-1B-f16.gguf": "7cdbb108ceca09d794066ae40970b95020e68a42bbe1836b264298ea42df5df9",
    ]
}

// MARK: - Prompt templates

extension ModelDescriptor {
    /// Text the model embeds for a search question.
    public func formatQuery(_ question: String) -> String {
        queryTemplate.replacingOccurrences(of: "{q}", with: question)
    }

    /// Text the model embeds for a passage (same composition as in the reference test: body = breadcrumb + text, at most 6000
    /// characters; `{full}` = title + body).
    public func formatDocument(title: String?, body: String) -> String {
        let body = String(body.prefix(6000))
        let raw = title ?? ""
        return documentTemplate
            .replacingOccurrences(of: "{full}", with: "\(raw)\n\(body)")
            .replacingOccurrences(of: "{title}", with: raw.isEmpty ? "none" : raw)
            .replacingOccurrences(of: "{body}", with: body)
    }
}
