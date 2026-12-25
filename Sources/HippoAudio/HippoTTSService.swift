import AVFoundation
import CoreML
import Darwin
import FluidAudio
import Foundation
import HippoCore
import PhononTTS
#if canImport(MLXAudioTTS)
import HuggingFace
import MLX
@preconcurrency import MLXAudioCore
@preconcurrency import MLXAudioTTS

private final class MLXSpeechModelBox: @unchecked Sendable {
    let model: any SpeechGenerationModel
    init(_ model: any SpeechGenerationModel) { self.model = model }
}
#endif

// MARK: - Native Swift Neural TTS Bridge & Service (no Python)

public enum HippoTTSError: Error, LocalizedError {
    case modelNotInstalled(String)
    case hfTokenRequired(String)
    case phononExporterMissing
    case phononExportFailed(String)
    case downloadFailed(String)
    case endpointUnavailable(String)
    case synthesisFailed(String)
    case m4aExportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let name):
            return "%@ ist noch nicht geladen. Lade es unter Einstellungen → Modelle → Sprachausgabe.".localizedText(name)
        case .hfTokenRequired(let repo):
            return "Für %@ wird ein Hugging-Face-Token benötigt (Einstellungen → Modelle → Erweitert → Hugging-Face-Token) sowie Zustimmung auf huggingface.co/%@.".localizedText(repo, repo)
        case .phononExporterMissing:
            return "Der Core-ML-Exporter (phonon-coreml-export) fehlt in dieser App-Version."
        case .phononExportFailed(let msg):
            return "Phonon Core-ML-Export fehlgeschlagen: \(msg)"
        case .downloadFailed(let msg):
            return "TTS-Modell-Download fehlgeschlagen: %@".localizedText(msg)
        case .endpointUnavailable(let msg):
            return "Audio-Endpunkt nicht erreichbar: %@".localizedText(msg)
        case .synthesisFailed(let msg):
            return "Sprachsynthese fehlgeschlagen: \(msg)"
        case .m4aExportFailed(let msg):
            return "Audio-Export (.m4a) fehlgeschlagen: \(msg)"
        }
    }
}

public struct SynthesizedAudio: Sendable {
    public var samples: [Float]
    public var sampleRate: Int

    public init(samples: [Float], sampleRate: Int) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / Double(sampleRate)
    }
}

/// Registers all native Swift TTS external installers (Supertonic 3, Pocket TTS, Pocket Small,
/// Phonon Core ML, Kokoro ANE, and optional MLXAudioTTS) into `HippoCore.ExternalModelStorageRegistry`,
/// keeping every downloaded file strictly inside `~/Library/Application Support/Hippo/Models/catalog/<id>/`.
public enum HippoTTSBridge {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var registered = false

    public static func register() {
        let shouldRegister = lock.withLock { () -> Bool in
            if registered { return false }
            registered = true
            return true
        }
        guard shouldRegister else { return }

        // 1. Supertonic 3 Core ML (FluidAudio)
        ExternalModelStorageRegistry.shared.register(
            installerKey: "supertonic3CoreML",
            isInstalled: { model in hasMarker(for: model) },
            download: { model, progress in try await installSupertonic3(model, progress: progress) }
        )

        // 2. Pocket TTS Core ML (FluidAudio: german 6L, german_24l, english)
        ExternalModelStorageRegistry.shared.register(
            installerKey: "pocketTTSCoreML",
            isInstalled: { model in hasMarker(for: model) },
            download: { model, progress in try await installPocketTTS(model, progress: progress) }
        )

        // 3. Pocket TTS Small ANE (FluidAudio: english18m)
        ExternalModelStorageRegistry.shared.register(
            installerKey: "pocketTTSSmallCoreML",
            isInstalled: { model in hasMarker(for: model) },
            download: { model, progress in try await installPocketSmall(model, progress: progress) }
        )

        // 4. Phonon Core ML (gradium-ai/xn-ptts 0.9.0 + bundled phonon-coreml-export, no Python)
        ExternalModelStorageRegistry.shared.register(
            installerKey: "phononCoreML",
            isInstalled: { model in isPhononInstalled(model) },
            download: { model, progress in try await installPhonon(model, progress: progress) }
        )

        // 5. Kokoro-82M ANE v3 (FluidAudio)
        ExternalModelStorageRegistry.shared.register(
            installerKey: "kokoroAneCoreML",
            isInstalled: { model in hasMarker(for: model) },
            download: { model, progress in try await installKokoroAne(model, progress: progress) }
        )

        // 6. MLX-Swift TTS (Neywa-Labs/mlx-audio-swift when linked)
        ExternalModelStorageRegistry.shared.register(
            installerKey: "mlxAudioTTS",
            isInstalled: { model in hasMarker(for: model) },
            download: { model, progress in try await installMLXAudioTTS(model, progress: progress) }
        )
    }

    private static func hasMarker(for model: ModelDescriptor) -> Bool {
        FileManager.default.fileExists(atPath: ModelStore.externalInstallMarkerURL(for: model).path)
    }

    private static func writeMarker(for model: ModelDescriptor, engine: String) throws {
        let marker = ModelStore.externalInstallMarkerURL(for: model)
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = "{\"engine\":\"\(engine)\",\"installedAt\":\(Int(Date().timeIntervalSince1970))}"
        try Data(payload.utf8).write(to: marker, options: .atomic)
    }

    // MARK: - Pocket Language Mapping

    static func pocketLanguage(for modelID: String) -> PocketTtsLanguage {
        switch modelID {
        case "tts-pocket-de-24l-coreml": return .german24L
        case "tts-pocket-de-coreml": return .german
        default: return .english
        }
    }

    // MARK: - Installers (100 % Swift, Files Strictly Under Hippo ModelStore)

    /// Neural Engine build in int6: about 2.7 times faster than FP16.
    fileprivate static let supertonicVariantToken = "ane-\(Supertonic3Quantization.int6.rawValue)"

    private static func installSupertonic3(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let totalBytes = Int64(max(1, model.downloadSizeMB)) * 1_048_576

        let prevOffline = ModelHub.offlineMode
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = prevOffline }

        // Must be the variant that is opened later (`supertonicVariant`).
        try await Supertonic3ResourceDownloader.ensureModels(directory: dir, veVariant: supertonicVariantToken) { prog in
            let frac = max(0, min(0.85, prog.fractionCompleted * 0.85))
            progress(ModelDownloadProgress(receivedBytes: Int64(Double(totalBytes) * frac), totalBytes: totalBytes, phase: .downloading))
        }
        let voices = Supertonic3Voice.allCases
        for (idx, voice) in voices.enumerated() {
            try Task.checkCancellation()
            try await Supertonic3ResourceDownloader.downloadVoiceStyle(voice, directory: dir)
            let frac = 0.85 + 0.14 * Double(idx + 1) / Double(max(1, voices.count))
            progress(ModelDownloadProgress(receivedBytes: Int64(Double(totalBytes) * frac), totalBytes: totalBytes, phase: .downloading))
        }
        try writeMarker(for: model, engine: "supertonic3-coreml-0.18.7")
        progress(ModelDownloadProgress(receivedBytes: totalBytes, totalBytes: totalBytes, phase: .verifying))
    }

    private static func installPocketTTS(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let totalBytes = Int64(max(1, model.downloadSizeMB)) * 1_048_576

        let prevOffline = ModelHub.offlineMode
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = prevOffline }

        progress(ModelDownloadProgress(receivedBytes: totalBytes / 10, totalBytes: totalBytes, phase: .downloading))
        let lang = pocketLanguage(for: model.id)
        let manager = PocketTtsManager(
            defaultVoice: model.defaultVoiceA ?? PocketTtsConstants.defaultVoice,
            language: lang,
            directory: dir,
            placement: .gpu
        )
        try await manager.initialize()
        await manager.cleanup()
        try writeMarker(for: model, engine: "pocket-tts-coreml-\(lang.rawValue)")
        progress(ModelDownloadProgress(receivedBytes: totalBytes, totalBytes: totalBytes, phase: .verifying))
    }

    private static func installPocketSmall(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let totalBytes = Int64(max(1, model.downloadSizeMB)) * 1_048_576

        let prevOffline = ModelHub.offlineMode
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = prevOffline }

        _ = try await PocketTtsSmallDownloader.ensurePack(.english18m, directory: dir) { prog in
            let frac = max(0.05, min(0.95, prog.fractionCompleted))
            progress(ModelDownloadProgress(receivedBytes: Int64(Double(totalBytes) * frac), totalBytes: totalBytes, phase: .downloading))
        }
        try writeMarker(for: model, engine: "pocket-tts-small-18m")
        progress(ModelDownloadProgress(receivedBytes: totalBytes, totalBytes: totalBytes, phase: .verifying))
    }

    private static func installKokoroAne(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let totalBytes = Int64(max(1, model.downloadSizeMB)) * 1_048_576

        let prevOffline = ModelHub.offlineMode
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = prevOffline }

        progress(ModelDownloadProgress(receivedBytes: totalBytes / 10, totalBytes: totalBytes, phase: .downloading))
        let manager = KokoroAneManager(
            variant: .english,
            defaultVoice: model.defaultVoiceA ?? "af_heart",
            directory: dir,
            version: .v3
        )
        try await manager.initialize(preloadVoices: Set(model.availableVoices.prefix(4)))
        await manager.cleanup()
        try writeMarker(for: model, engine: "kokoro-ane-v3")
        progress(ModelDownloadProgress(receivedBytes: totalBytes, totalBytes: totalBytes, phase: .verifying))
    }

    // MARK: - Phonon Core ML Pure-Swift Downloader & Bundled Exporter (no Python)

    static func phononCoreMLDirectory(for model: ModelDescriptor) -> URL {
        ModelStore.directory(for: model).resolvingSymlinksInPath().appendingPathComponent("coreml", isDirectory: true)
    }

    static func phononExporterURL() -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("phonon-coreml-export"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Helpers/phonon-coreml-export"),
        ]
        return candidates.compactMap { $0 }.first { fm.isExecutableFile(atPath: $0.path) }
    }

    private static func isPhononInstalled(_ model: ModelDescriptor) -> Bool {
        let bundleJSON = phononCoreMLDirectory(for: model).appendingPathComponent("bundle.json")
        return FileManager.default.fileExists(atPath: bundleJSON.path) && hasMarker(for: model)
    }

    private static func installPhonon(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        guard let repo = model.externalRepoID else {
            throw HippoTTSError.downloadFailed("Fehlende Hugging-Face-Repository-ID für %@".localizedText(model.name))
        }
        let token = HippoSettingsManager.shared.settings.usableHuggingFaceToken()
        if model.requiresHFToken && (token == nil || token?.isEmpty == true) {
            throw HippoTTSError.hfTokenRequired(repo)
        }
        guard let exporter = phononExporterURL() else {
            throw HippoTTSError.phononExporterMissing
        }

        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        let voicesDir = dir.appendingPathComponent("voices", isDirectory: true)
        try FileManager.default.createDirectory(at: voicesDir, withIntermediateDirectories: true)

        let totalBytes = Int64(max(1, model.downloadSizeMB)) * 1_048_576
        progress(ModelDownloadProgress(receivedBytes: 0, totalBytes: totalBytes, phase: .downloading))

        // 1. Discover repo file list via Hugging Face tree API (no Python huggingface_hub needed!)
        let treeFiles = try await listHFRepoFiles(repo: repo, token: token)
        let neededFiles = treeFiles.filter { path in
            path == "config.json" || path == "tokenizer.json" || path == "model.q8.gguf"
                || (path.hasPrefix("voices/") && path.hasSuffix(".safetensors"))
        }
        guard neededFiles.contains("model.q8.gguf") else {
            throw HippoTTSError.downloadFailed("model.q8.gguf nicht in %@ gefunden.".localizedText(repo))
        }

        // 2. Download weights, config, tokenizer & voice safetensors directly into Hippo's catalog folder
        for (idx, relPath) in neededFiles.enumerated() {
            try Task.checkCancellation()
            let dest = dir.appendingPathComponent(relPath)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try await downloadHFFile(repo: repo, path: relPath, token: token, to: dest)
            }
            let frac = 0.85 * Double(idx + 1) / Double(max(1, neededFiles.count))
            progress(ModelDownloadProgress(receivedBytes: Int64(Double(totalBytes) * frac), totalBytes: totalBytes, phase: .downloading))
        }

        // 3. Convert local Q8 model + voices into Neural Engine Core ML bundle (~1 s, arm64 helper)
        progress(ModelDownloadProgress(receivedBytes: Int64(Double(totalBytes) * 0.90), totalBytes: totalBytes, phase: .verifying))
        let target = phononCoreMLDirectory(for: model)
        let staging = dir.appendingPathComponent("coreml.partial", isDirectory: true)
        try? FileManager.default.removeItem(at: staging)

        let proc = Process()
        proc.executableURL = exporter
        proc.arguments = ["--model", dir.path, "--quant", "q8", "--voices", voicesDir.path, staging.path]
        var env = ProcessInfo.processInfo.environment
        env["RUST_LOG"] = "warn"
        proc.environment = env
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0,
              FileManager.default.fileExists(atPath: staging.appendingPathComponent("bundle.json").path) else {
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            try? FileManager.default.removeItem(at: staging)
            throw HippoTTSError.phononExportFailed(errText.isEmpty ? "exit \(proc.terminationStatus)" : errText)
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: staging, to: target)

        try writeMarker(for: model, engine: "phonon-coreml-0.9.0")
        progress(ModelDownloadProgress(receivedBytes: totalBytes, totalBytes: totalBytes, phase: .verifying))
    }

    private static func listHFRepoFiles(repo: String, token: String?) async throws -> [String] {
        guard let url = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true") else {
            throw HippoTTSError.downloadFailed("Ungültige Repo-URL: %@".localizedText(repo))
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HippoTTSError.hfTokenRequired(repo)
            }
            guard (200...299).contains(http.statusCode) else {
                throw HippoTTSError.downloadFailed("HTTP %@ für %@".localizedText("\(http.statusCode)", repo))
            }
        }
        guard let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            guard (item["type"] as? String) == "file" else { return nil }
            return item["path"] as? String
        }
    }

    private static func downloadHFFile(repo: String, path: String, token: String?, to destination: URL) async throws {
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(encodedPath)") else {
            throw HippoTTSError.downloadFailed("Ungültige Datei-URL: %@".localizedText(path))
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 300
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (tmpURL, response) = try await URLSession.shared.download(for: req)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HippoTTSError.hfTokenRequired(repo)
            }
            guard (200...299).contains(http.statusCode) else {
                throw HippoTTSError.downloadFailed("HTTP \(http.statusCode) für \(path)")
            }
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmpURL, to: destination)
    }

    private static func installMLXAudioTTS(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        #if canImport(MLXAudioTTS)
        guard let repo = model.externalRepoID, let repoID = Repo.ID(rawValue: repo) else {
            throw HippoTTSError.downloadFailed("Ungültige Repo-ID für %@".localizedText(model.name))
        }
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let totalBytes = Int64(max(1, model.downloadSizeMB)) * 1_048_576
        progress(ModelDownloadProgress(receivedBytes: 0, totalBytes: totalBytes, phase: .downloading))

        let cache = HubCache(cacheDirectory: dir)
        let token = HippoSettingsManager.shared.settings.usableHuggingFaceToken()
        let client: HubClient = (token != nil && !(token?.isEmpty ?? true))
            ? HubClient(host: HubClient.defaultHost, bearerToken: token!, cache: cache)
            : HubClient(cache: cache)

        // Download safetensors, configs, tokenizers & voice embeddings (.npz for ZONOS3) with live progress
        _ = try await ModelUtils.resolveOrDownloadModel(
            client: client,
            cache: cache,
            repoID: repoID,
            requiredExtension: "safetensors",
            additionalMatchingPatterns: ["*.npz", "*.tiktoken", "*.model", "*.spm", "*.bin"],
            progressHandler: { prog in
                let frac = max(0.02, min(0.92, prog.fractionCompleted * 0.92))
                progress(ModelDownloadProgress(
                    receivedBytes: Int64(Double(totalBytes) * frac),
                    totalBytes: totalBytes,
                    phase: .downloading
                ))
            }
        )

        // Ming-3.0 requires the shared campplus speaker encoder weights offline inside the same HubCache
        if model.id == "tts-ming3-0.5b-mlx",
           let speakerRepo = Repo.ID(rawValue: "mlx-community/Step-Audio-2-token2wav") {
            _ = try await client.downloadFile(
                at: "campplus.safetensors",
                from: speakerRepo,
                revision: "e21026b660069e6d1b9ac5c9a51e08ed0201f30e"
            )
        }

        try writeMarker(for: model, engine: "mlx-audio-swift-0.2.2")
        progress(ModelDownloadProgress(receivedBytes: totalBytes, totalBytes: totalBytes, phase: .verifying))
        #else
        throw ModelDownloadError.pending("MLXAudioTTS ist in diesem Build nicht verlinkt.")
        #endif
    }
}

// MARK: - Unified Neural TTS Actor (Immediate Unload + Silence Trimming)

public actor HippoTTSService {
    public static let shared = HippoTTSService()

    private var activeModelID: String?
    private var supertonicManager: Supertonic3Manager?
    private var supertonicStyles: [String: Supertonic3VoiceStyle] = [:]
    private var pocketManagers: [String: PocketTtsManager] = [:]
    private var pocketSmallManager: PocketTtsSmallManager?
    private var kokoroManager: KokoroAneManager?
    private var phononInstances: [String: Phonon] = [:]
    #if canImport(MLXAudioTTS)
    private var mlxModels: [String: MLXSpeechModelBox] = [:]
    #endif

    public init() {}

    public func loadedModelID() -> String? { activeModelID }

    /// Releases every loaded neural TTS engine and returns freed pages to macOS immediately.
    public func unload() async {
        if let sup = supertonicManager { await sup.cleanup() }
        supertonicManager = nil
        supertonicStyles.removeAll()
        for (_, pm) in pocketManagers { await pm.cleanup() }
        pocketManagers.removeAll()
        pocketSmallManager = nil
        if let k = kokoroManager { await k.cleanup() }
        kokoroManager = nil
        phononInstances.removeAll()
        #if canImport(MLXAudioTTS)
        mlxModels.removeAll()
        Memory.clearCache()
        #endif
        activeModelID = nil
        malloc_zone_pressure_relief(nil, 0)
    }

    /// Synthesizes one utterance with the selected model and voice, returning mono Float32 PCM + sample rate.
    public func synthesize(
        text: String,
        voice: String,
        language: String = "de",
        modelID: String,
        speed: Double = 1.05,
        settings: HippoSettings = HippoSettingsManager.shared.settings,
        autoUnloadAfter: Bool = false
    ) async throws -> SynthesizedAudio {
        let normalized = SpeechTextNormalizer.normalize(text, language: language)
        guard !normalized.isEmpty else {
            return SynthesizedAudio(samples: [], sampleRate: 24_000)
        }

        // Unload previous TTS engine when switching models so only one occupies memory at a time
        if let current = activeModelID, current != modelID {
            await unload()
        }

        defer {
            if autoUnloadAfter {
                Task { await self.unload() }
            }
        }

        switch modelID {
        case "tts-supertonic-3-coreml":
            return try await synthesizeSupertonic3(text: normalized, voice: voice, language: language, speed: speed)

        case "tts-pocket-de-coreml", "tts-pocket-de-24l-coreml", "tts-pocket-en-coreml":
            return try await synthesizePocketTTS(modelID: modelID, text: normalized, voice: voice)

        case "tts-pocket-en-small-coreml":
            return try await synthesizePocketSmall(text: normalized, voice: voice)

        case "tts-phonon-en-31m-coreml", "tts-phonon-de-40m-coreml":
            return try await synthesizePhonon(modelID: modelID, text: normalized, voice: voice)

        case "tts-kokoro-en-ane":
            return try await synthesizeKokoroAne(text: normalized, voice: voice, speed: speed)

        case "tts-omlx-speech":
            return try await synthesizeViaOMLX(text: normalized, voice: voice, speed: speed, settings: settings)

        default:
            #if canImport(MLXAudioTTS)
            if let desc = ModelCatalog.model(id: modelID), desc.externalInstaller == "mlxAudioTTS" {
                return try await synthesizeMLXAudioTTS(model: desc, text: normalized, voice: voice, language: language, speed: speed)
            }
            #endif
            throw HippoTTSError.synthesisFailed("Unbekannte TTS-Engine: \(modelID)")
        }
    }

    // MARK: - Engine Implementations

    /// The variant that is on disk: earlier versions of Hippo installed the slower FP16 build.
    private static func supertonicVariant(in directory: URL) -> Supertonic3VectorEstimator {
        let repo = directory.appendingPathComponent(Repo.supertonic3.folderName)
        let isComplete = ModelNames.Supertonic3.requiredFiles(veVariant: HippoTTSBridge.supertonicVariantToken)
            .allSatisfy { FileManager.default.fileExists(atPath: repo.appendingPathComponent($0).path) }
        return isComplete ? .aneBucketed(.int6) : .fp16Dynamic
    }

    private func synthesizeSupertonic3(
        text: String,
        voice: String,
        language: String,
        speed: Double
    ) async throws -> SynthesizedAudio {
        guard let model = ModelCatalog.model(id: "tts-supertonic-3-coreml"), ModelStore.isInstalled(model) else {
            throw HippoTTSError.modelNotInstalled("Supertonic 3 (Core ML)")
        }
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        let manager: Supertonic3Manager
        if let existing = supertonicManager {
            manager = existing
        } else {
            let created = Supertonic3Manager(directory: dir, computeUnits: .cpuAndNeuralEngine, vectorEstimator: Self.supertonicVariant(in: dir))
            try await created.initialize()
            supertonicManager = created
            activeModelID = model.id
            manager = created
        }

        let resolvedVoice = Supertonic3Voice(rawValue: voice) ?? .default
        let style: Supertonic3VoiceStyle
        if let cached = supertonicStyles[resolvedVoice.rawValue] {
            style = cached
        } else {
            let loaded = try await Supertonic3ResourceDownloader.loadVoiceStyle(resolvedVoice, directory: dir)
            supertonicStyles[resolvedVoice.rawValue] = loaded
            style = loaded
        }

        let langCode = language.lowercased().hasPrefix("en") ? "en" : "de"
        let clampedSpeed = Float(max(0.75, min(1.45, speed)))
        let result = try await manager.synthesize(
            text: text,
            language: langCode,
            style: style,
            totalSteps: Supertonic3Constants.defaultTotalSteps,
            speed: clampedSpeed,
            silenceDuration: 0.05
        )
        let trimmed = Self.trimSilence(result.samples, sampleRate: 44_100)
        return SynthesizedAudio(samples: trimmed, sampleRate: 44_100)
    }

    private func synthesizePocketTTS(
        modelID: String,
        text: String,
        voice: String
    ) async throws -> SynthesizedAudio {
        guard let model = ModelCatalog.model(id: modelID), ModelStore.isInstalled(model) else {
            throw HippoTTSError.modelNotInstalled(ModelCatalog.model(id: modelID)?.name ?? modelID)
        }
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        let lang = HippoTTSBridge.pocketLanguage(for: modelID)
        let manager: PocketTtsManager
        if let existing = pocketManagers[modelID] {
            manager = existing
        } else {
            let created = PocketTtsManager(
                defaultVoice: model.defaultVoiceA ?? PocketTtsConstants.defaultVoice,
                language: lang,
                directory: dir,
                placement: .gpu
            )
            try await created.initialize()
            pocketManagers[modelID] = created
            activeModelID = modelID
            manager = created
        }
        let wavData = try await manager.synthesize(text: text, voice: voice.isEmpty ? nil : voice)
        let decoded = try Self.decodeAudioDataToFloatPCM(wavData, fallbackSampleRate: PocketTtsConstants.audioSampleRate)
        return SynthesizedAudio(samples: Self.trimSilence(decoded.samples, sampleRate: decoded.sampleRate), sampleRate: decoded.sampleRate)
    }

    private func synthesizePocketSmall(text: String, voice: String) async throws -> SynthesizedAudio {
        guard let model = ModelCatalog.model(id: "tts-pocket-en-small-coreml"), ModelStore.isInstalled(model) else {
            throw HippoTTSError.modelNotInstalled("Pocket TTS Small 18M")
        }
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        let manager: PocketTtsSmallManager
        if let existing = pocketSmallManager {
            manager = existing
        } else {
            let created = PocketTtsSmallManager(model: .english18m, defaultVoice: model.defaultVoiceA ?? "alba")
            let pack = try await PocketTtsSmallDownloader.ensurePack(.english18m, directory: dir)
            try await created.load(from: pack)
            pocketSmallManager = created
            activeModelID = model.id
            manager = created
        }
        let samples = try await manager.synthesizeSamples(text: text, voice: voice.isEmpty ? nil : voice)
        return SynthesizedAudio(samples: Self.trimSilence(samples, sampleRate: PocketTtsConstants.audioSampleRate), sampleRate: PocketTtsConstants.audioSampleRate)
    }

    private func synthesizePhonon(modelID: String, text: String, voice: String) async throws -> SynthesizedAudio {
        guard let model = ModelCatalog.model(id: modelID), ModelStore.isInstalled(model) else {
            throw HippoTTSError.modelNotInstalled(ModelCatalog.model(id: modelID)?.name ?? modelID)
        }
        let coremlDir = HippoTTSBridge.phononCoreMLDirectory(for: model)
        let phononLang: PhononTTS.Language = modelID.contains("-de-") ? .german : .english
        let phonon: Phonon
        if let existing = phononInstances[modelID] {
            phonon = existing
        } else {
            let loaded = try await Phonon.load(models: coremlDir, language: phononLang, computeUnit: .neuralEngine)
            phononInstances[modelID] = loaded
            activeModelID = modelID
            phonon = loaded
        }
        let wanted = voice.precomposedStringWithCanonicalMapping.lowercased()
        if let match = phonon.voices.first(where: { $0.precomposedStringWithCanonicalMapping.lowercased() == wanted }),
           phonon.voice != match {
            try await phonon.setVoice(match)
        }
        let samples = try await phonon.synthesize(text)
        return SynthesizedAudio(samples: Self.trimSilence(samples, sampleRate: 24_000), sampleRate: 24_000)
    }

    private func synthesizeKokoroAne(text: String, voice: String, speed: Double) async throws -> SynthesizedAudio {
        guard let model = ModelCatalog.model(id: "tts-kokoro-en-ane"), ModelStore.isInstalled(model) else {
            throw HippoTTSError.modelNotInstalled("Kokoro-82M ANE")
        }
        let dir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        let manager: KokoroAneManager
        if let existing = kokoroManager {
            manager = existing
        } else {
            let created = KokoroAneManager(variant: .english, defaultVoice: model.defaultVoiceA ?? "af_heart", directory: dir, version: .v3)
            try await created.initialize()
            kokoroManager = created
            activeModelID = model.id
            manager = created
        }
        let wavData = try await manager.synthesize(text: text, voice: voice.isEmpty ? nil : voice, speed: Float(max(0.75, min(1.45, speed))))
        let decoded = try Self.decodeAudioDataToFloatPCM(wavData, fallbackSampleRate: 24_000)
        return SynthesizedAudio(samples: Self.trimSilence(decoded.samples, sampleRate: decoded.sampleRate), sampleRate: decoded.sampleRate)
    }

    private func synthesizeViaOMLX(
        text: String,
        voice: String,
        speed: Double,
        settings: HippoSettings
    ) async throws -> SynthesizedAudio {
        guard let profile = settings.activeLLMProfile, !profile.endpointURL.isEmpty else {
            throw HippoTTSError.endpointUnavailable("Kein aktiver oMLX-/OpenAI-Endpunkt konfiguriert.")
        }
        let base = profile.endpointURL.hasSuffix("/") ? String(profile.endpointURL.dropLast()) : profile.endpointURL
        let endpointString = base.hasSuffix("/v1") ? "\(base)/audio/speech" : "\(base)/v1/audio/speech"
        guard let url = URL(string: endpointString) else {
            throw HippoTTSError.endpointUnavailable("Ungültige URL: %@".localizedText(endpointString))
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !profile.usableApiKey.isEmpty {
            req.setValue("Bearer \(profile.usableApiKey)", forHTTPHeaderField: "Authorization")
        }
        let payload: [String: Any] = [
            "model": profile.model.isEmpty ? "kokoro" : profile.model,
            "input": text,
            "voice": voice.isEmpty ? "alloy" : voice,
            "response_format": "wav",
            "speed": max(0.75, min(1.45, speed)),
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let msg = String(decoding: data.prefix(240), as: UTF8.self)
            throw HippoTTSError.endpointUnavailable("HTTP \(http.statusCode): \(msg)")
        }
        let decoded = try Self.decodeAudioDataToFloatPCM(data, fallbackSampleRate: 24_000)
        return SynthesizedAudio(samples: Self.trimSilence(decoded.samples, sampleRate: decoded.sampleRate), sampleRate: decoded.sampleRate)
    }

    #if canImport(MLXAudioTTS)
    private func synthesizeMLXAudioTTS(
        model: ModelDescriptor,
        text: String,
        voice: String,
        language: String,
        speed: Double
    ) async throws -> SynthesizedAudio {
        guard ModelStore.isInstalled(model), let repo = model.externalRepoID else {
            throw HippoTTSError.modelNotInstalled(model.name)
        }
        let box: MLXSpeechModelBox
        if let existing = mlxModels[model.id] {
            box = existing
        } else {
            let cache = HubCache(cacheDirectory: ModelStore.directory(for: model).resolvingSymlinksInPath())
            let m = try await TTS.loadModel(modelRepo: repo, hfToken: HippoSettingsManager.shared.settings.usableHuggingFaceToken(), cache: cache)
            let wrapped = MLXSpeechModelBox(m)
            mlxModels[model.id] = wrapped
            activeModelID = model.id
            box = wrapped
        }
        let isEnglish = language.lowercased().hasPrefix("en")
        let resolvedLanguage: String? = (model.id == "tts-qwen3-tts-mlx")
            ? (isEnglish ? "english" : "german")
            : (isEnglish ? "en" : "de")
        let resolvedVoice = (voice.isEmpty || voice == "default") ? nil : voice
        _ = speed
        let (samples, sr): ([Float], Int) = try await Self.runMLXSpeechGeneration(
            box: box,
            text: text,
            voice: resolvedVoice,
            language: resolvedLanguage
        )
        return SynthesizedAudio(samples: Self.trimSilence(samples, sampleRate: sr), sampleRate: sr)
    }

    private nonisolated static func runMLXSpeechGeneration(
        box: MLXSpeechModelBox,
        text: String,
        voice: String?,
        language: String?
    ) async throws -> ([Float], Int) {
        let m = box.model
        let audioArray = try await m.generate(
            text: text,
            voice: voice,
            refAudio: nil,
            refText: nil,
            language: language,
            generationParameters: m.defaultGenerationParameters
        )
        return (audioArray.asArray(Float.self), m.sampleRate)
    }
    #endif

    // MARK: - Audio DSP Helpers (Silence Trimming & WAV/Audio Decoding)

    /// Trims leading/trailing near-silence with cosine micro-fades.
    public nonisolated static func trimSilence(
        _ samples: [Float],
        sampleRate: Int,
        thresholdDB: Float = -48.0,
        keepSeconds: Double = 0.08
    ) -> [Float] {
        guard !samples.isEmpty, sampleRate > 0 else { return samples }
        let threshold = powf(10, thresholdDB / 20)
        let window = max(1, Int(Double(sampleRate) * 0.02))
        var firstLoud: Int?
        var lastLoud: Int?
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + window)
            var peak: Float = 0
            for idx in offset..<end {
                let amp = abs(samples[idx])
                if amp > peak { peak = amp }
            }
            if peak > threshold {
                if firstLoud == nil { firstLoud = offset }
                lastLoud = end
            }
            offset = end
        }
        guard let first = firstLoud, let last = lastLoud else { return samples }
        let keep = Int(Double(sampleRate) * keepSeconds)
        let start = max(0, first - keep)
        let stop = min(samples.count, last + keep)
        var result = Array(samples[start..<stop])
        let fadeIn = min(Int(Double(sampleRate) * 0.010), result.count / 4)
        let fadeOut = min(Int(Double(sampleRate) * 0.015), result.count / 4)
        if start > 0 && fadeIn > 1 {
            for i in 0..<fadeIn {
                let t = Float(i) / Float(fadeIn - 1)
                result[i] *= 0.5 * (1 - cosf(.pi * t))
            }
        }
        if stop < samples.count && fadeOut > 1 {
            for i in 0..<fadeOut {
                let t = Float(i) / Float(fadeOut - 1)
                result[result.count - fadeOut + i] *= 0.5 * (1 + cosf(.pi * t))
            }
        }
        return result
    }

    public nonisolated static func decodeAudioDataToFloatPCM(_ data: Data, fallbackSampleRate: Int = 24_000) throws -> SynthesizedAudio {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-tts-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try data.write(to: tmp, options: .atomic)
        let audioFile = try AVAudioFile(forReading: tmp)
        let sr = Int(audioFile.processingFormat.sampleRate.rounded())
        let frameCount = AVAudioFrameCount(audioFile.length)
        guard frameCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: audioFile.processingFormat.sampleRate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return SynthesizedAudio(samples: [], sampleRate: sr > 0 ? sr : fallbackSampleRate)
        }
        try audioFile.read(into: buf)
        guard let ch = buf.floatChannelData?[0] else {
            return SynthesizedAudio(samples: [], sampleRate: sr > 0 ? sr : fallbackSampleRate)
        }
        return SynthesizedAudio(samples: Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength))), sampleRate: sr > 0 ? sr : fallbackSampleRate)
    }

    /// Linearly resamples mono Float32 PCM to `targetSampleRate` (e.g. 24 kHz → 44.1 kHz for unified M4A export).
    public nonisolated static func resample(_ samples: [Float], from sourceRate: Int, to targetRate: Int) -> [Float] {
        guard !samples.isEmpty, sourceRate > 0, targetRate > 0, sourceRate != targetRate else { return samples }
        let ratio = Double(sourceRate) / Double(targetRate)
        let outCount = max(1, Int((Double(samples.count) / ratio).rounded()))
        var out = [Float](repeating: 0, count: outCount)
        for i in 0..<outCount {
            let srcPos = Double(i) * ratio
            let idx = Int(srcPos)
            let frac = Float(srcPos - Double(idx))
            if idx + 1 < samples.count {
                out[i] = samples[idx] * (1 - frac) + samples[idx + 1] * frac
            } else if idx < samples.count {
                out[i] = samples[idx]
            }
        }
        return out
    }
}

// MARK: - Native AVAssetWriter M4A Exporter (AAC + Embedded Metadata, 0 ffmpeg)

public struct AudioExportChapterSegment: Sendable {
    public var sectionTitle: String
    public var speaker: String
    public var samples: [Float]
    public var sampleRate: Int

    public init(sectionTitle: String, speaker: String, samples: [Float], sampleRate: Int) {
        self.sectionTitle = sectionTitle
        self.speaker = speaker
        self.samples = samples
        self.sampleRate = sampleRate
    }
}

public enum HippoAudioM4AExporter {

    /// Exports one or more synthesized mono segments as a standard AAC `.m4a` audio file using `AVAssetWriter`
    /// with natural inter-turn pauses (0.25 s same speaker, 0.55 s speaker change) and embedded metadata.
    @discardableResult
    public static func exportM4A(
        segments: [AudioExportChapterSegment],
        title: String,
        artist: String = "Hippo Lernstudio",
        to destinationURL: URL,
        targetSampleRate: Int = 44_100
    ) async throws -> URL {
        guard !segments.isEmpty else {
            throw HippoTTSError.m4aExportFailed("Keine Audio-Segmente zum Exportieren.")
        }

        // 1. Assemble unified Float32 mono track at 44.1 kHz with natural pauses
        var combined: [Float] = []
        var previousSpeaker = ""
        for (idx, seg) in segments.enumerated() where !seg.samples.isEmpty {
            if idx > 0 {
                let pauseSec = (seg.speaker != previousSpeaker) ? 0.55 : 0.25
                combined.append(contentsOf: repeatElement(Float(0), count: Int(Double(targetSampleRate) * pauseSec)))
            }
            let normalized = HippoTTSService.resample(seg.samples, from: seg.sampleRate, to: targetSampleRate)
            combined.append(contentsOf: normalized)
            previousSpeaker = seg.speaker
        }
        guard !combined.isEmpty else {
            throw HippoTTSError.m4aExportFailed("Leerer Audio-Puffer.")
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }

        // 2. Configure AVAssetWriter for `.m4a` (MPEG-4 Audio AAC 128 kbps)
        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .m4a)
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = title as NSString
        let artistItem = AVMutableMetadataItem()
        artistItem.identifier = .commonIdentifierArtist
        artistItem.value = artist as NSString
        writer.metadata = [titleItem, artistItem]

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(targetSampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128_000,
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else {
            throw HippoTTSError.m4aExportFailed("AVAssetWriterInput konnte nicht hinzugefügt werden.")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw HippoTTSError.m4aExportFailed(writer.error?.localizedDescription ?? "startWriting fehlgeschlagen")
        }
        writer.startSession(atSourceTime: .zero)

        // 3. Stream Float32 PCM chunks into CMSampleBuffer → AAC encoder
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(targetSampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard status == noErr, let formatDesc else {
            throw HippoTTSError.m4aExportFailed("CMAudioFormatDescriptionCreate fehlgeschlagen (\(status))")
        }

        let chunkFrames = 8_192
        var frameOffset = 0
        while frameOffset < combined.count {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            let count = min(chunkFrames, combined.count - frameOffset)
            let byteCount = count * MemoryLayout<Float>.size

            var blockBuffer: CMBlockBuffer?
            let bbStatus = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: 0,
                blockBufferOut: &blockBuffer
            )
            guard bbStatus == kCMBlockBufferNoErr, let blockBuffer else {
                throw HippoTTSError.m4aExportFailed("CMBlockBufferCreate fehlgeschlagen")
            }

            let replaceStatus = combined.withUnsafeBytes { rawBuf -> OSStatus in
                guard let base = rawBuf.baseAddress else { return -1 }
                let ptr = base.advanced(by: frameOffset * MemoryLayout<Float>.size)
                return CMBlockBufferReplaceDataBytes(with: ptr, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
            }
            guard replaceStatus == kCMBlockBufferNoErr else {
                throw HippoTTSError.m4aExportFailed("CMBlockBufferReplaceDataBytes fehlgeschlagen")
            }

            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(targetSampleRate)),
                presentationTimeStamp: CMTime(value: CMTimeValue(frameOffset), timescale: CMTimeScale(targetSampleRate)),
                decodeTimeStamp: .invalid
            )
            var sampleBuffer: CMSampleBuffer?
            let sbStatus = CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: blockBuffer,
                formatDescription: formatDesc,
                sampleCount: count,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sampleBuffer
            )
            guard sbStatus == noErr, let sampleBuffer else {
                throw HippoTTSError.m4aExportFailed("CMSampleBufferCreateReady fehlgeschlagen (\(sbStatus))")
            }
            if !input.append(sampleBuffer) {
                throw HippoTTSError.m4aExportFailed(writer.error?.localizedDescription ?? "append fehlgeschlagen")
            }
            frameOffset += count
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw HippoTTSError.m4aExportFailed(writer.error?.localizedDescription ?? "finishWriting fehlgeschlagen")
        }
        return destinationURL
    }
}
