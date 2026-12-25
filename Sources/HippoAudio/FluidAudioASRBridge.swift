import CoreML
import Darwin
import FluidAudio
import Foundation
import HippoCore

/// Generation-guarded idle-unload timer (a cancelled generation never unloads a newer one).
/// Cancelling bumps `generation` so an already-fired timer waiting to enter an actor is cleanly ignored.
public struct ASRIdleUnloadTimer: Sendable {
    public private(set) var generation: UInt64 = 0
    private var task: Task<Void, Never>?
    public private(set) var deadline: Date?

    public init() {}

    public mutating func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        deadline = nil
    }

    public mutating func schedule(after seconds: TimeInterval, fire: @escaping @Sendable (UInt64) async -> Void) {
        cancel()
        let scheduled = generation
        let clamped = max(0, seconds)
        deadline = Date().addingTimeInterval(clamped)
        task = Task {
            if clamped > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                } catch {
                    return
                }
            }
            await fire(scheduled)
        }
    }

    public func isCurrent(_ scheduled: UInt64) -> Bool {
        scheduled == generation
    }

    public mutating func detach() {
        task = nil
        deadline = nil
    }
}

/// Registers FluidAudio Core ML speech-recognition downloads & installation checks with `HippoCore`'s
/// `ExternalModelStorageRegistry`, keeping every downloaded byte inside `~/Library/Application Support/Hippo/Models/catalog/<id>/`.
public enum FluidAudioASRBridge {
    public static let installerKey = "fluidAudio"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var registered = false

    public static func register() {
        let shouldRegister = lock.withLock { () -> Bool in
            if registered { return false }
            registered = true
            return true
        }
        guard shouldRegister else { return }

        // Keep FluidAudio offline by default so inference never triggers surprise network calls.
        ModelHub.offlineMode = true

        ExternalModelStorageRegistry.shared.register(
            installerKey: installerKey,
            isInstalled: { model in
                isInstalled(model)
            },
            download: { model, progress in
                try await download(model, progress: progress)
            }
        )
    }

    public static func asrVersion(for modelID: String) -> AsrModelVersion? {
        switch modelID {
        case "parakeet-ultra-coreml": return .ultra
        case "parakeet-tdt-v3-coreml": return .v3
        default: return nil
        }
    }

    /// Directory passed to `AsrModels.download(to:)` / `AsrModels.load(from:)`.
    /// FluidAudio resolves `repoPath` as `targetDir.deletingLastPathComponent().appendingPathComponent(repo.folderName)`,
    /// so nesting `<repoFolder>` inside `ModelStore.directory(for: model)` keeps every artifact inside Hippo's catalog folder.
    public static func versionDirectory(for model: ModelDescriptor, version: AsrModelVersion) -> URL {
        let folderName = AsrModels.defaultCacheDirectory(for: version).lastPathComponent
        return ModelStore.directory(for: model)
            .resolvingSymlinksInPath()
            .appendingPathComponent(folderName, isDirectory: true)
    }

    public static func isInstalled(_ model: ModelDescriptor) -> Bool {
        guard let version = asrVersion(for: model.id) else {
            return FileManager.default.fileExists(atPath: ModelStore.externalInstallMarkerURL(for: model).path)
        }
        let targetDir = versionDirectory(for: model, version: version)
        if AsrModels.modelsExist(at: targetDir, version: version, encoderPrecision: .int8) {
            return true
        }
        return FileManager.default.fileExists(atPath: ModelStore.externalInstallMarkerURL(for: model).path)
            && FileManager.default.fileExists(atPath: targetDir.path)
    }

    public static func download(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        guard let version = asrVersion(for: model.id) else {
            throw ModelDownloadError.externalInstallerUnavailable(model.id)
        }
        let baseDir = ModelStore.directory(for: model).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let targetDir = versionDirectory(for: model, version: version)
        let expectedBytes = Int64(max(1, model.downloadSizeMB)) * 1_048_576

        let prevOffline = ModelHub.offlineMode
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = prevOffline }

        progress(ModelDownloadProgress(receivedBytes: 0, totalBytes: expectedBytes, phase: .downloading))

        // Poll downloaded bytes inside Hippo's model folder as fallback alongside FluidAudio's progress callback.
        let pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                let current = ModelStore.bytesOnDisk(model)
                if current > 0 {
                    let clamped = min(Int64(Double(expectedBytes) * 0.96), current)
                    progress(ModelDownloadProgress(receivedBytes: clamped, totalBytes: expectedBytes, phase: .downloading))
                }
            }
        }
        defer { pollTask.cancel() }

        _ = try await AsrModels.download(
            to: targetDir,
            force: false,
            version: version,
            encoderPrecision: .int8,
            progressHandler: { update in
                let fraction = max(0, min(1, update.fractionCompleted))
                let received = Int64(Double(expectedBytes) * fraction)
                progress(ModelDownloadProgress(receivedBytes: received, totalBytes: expectedBytes, phase: .downloading))
            }
        )

        progress(ModelDownloadProgress(receivedBytes: expectedBytes, totalBytes: expectedBytes, phase: .verifying))

        guard AsrModels.modelsExist(at: targetDir, version: version, encoderPrecision: .int8) else {
            throw ModelDownloadError.http(500, "%@ ist unvollständig".localizedText(model.name))
        }

        let markerPayload = """
        {"id":"\(model.id)","installer":"\(installerKey)","folder":"\(targetDir.lastPathComponent)","installedAt":\(Int(Date().timeIntervalSince1970))}
        """
        try Data(markerPayload.utf8).write(to: ModelStore.externalInstallMarkerURL(for: model), options: .atomic)
    }

    /// Merges raw SentencePiece token pieces (`▁` or leading space) into word-level `TranscriptWord` items.
    public static func mergeSentencePieceTokens(
        _ tokens: [(token: String, start: Double, end: Double)]
    ) -> [TranscriptWord] {
        var words: [TranscriptWord] = []
        var current = ""
        var currentStart: Double = 0
        var currentEnd: Double = 0

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                words.append(TranscriptWord(word: trimmed, startSeconds: currentStart, endSeconds: max(currentStart, currentEnd)))
            }
            current = ""
        }

        for item in tokens {
            let raw = item.token
            guard !raw.isEmpty else { continue }
            let startsWord = raw.hasPrefix("▁") || raw.hasPrefix(" ")
            let cleaned = raw.replacingOccurrences(of: "▁", with: " ").trimmingCharacters(in: .whitespaces)
            guard !cleaned.isEmpty else { continue }
            if startsWord || current.isEmpty {
                flush()
                current = cleaned
                currentStart = item.start
                currentEnd = item.end
            } else {
                current += cleaned
                currentEnd = max(currentEnd, item.end)
            }
        }
        flush()
        return words
    }
}

/// On-demand Core ML / Apple Neural Engine Parakeet runtime backed by `FluidAudio` (macOS 26+).
public actor ParakeetFluidAudioRuntime {
    private var asrManager: AsrManager?
    private var asrModels: AsrModels?
    private var loadedID: String?
    private var chunkConcurrency: Int = 1

    public init() {}

    public var currentModelID: String? { loadedID }

    public func unload() async {
        if let asrManager {
            await asrManager.cleanup()
        }
        asrManager = nil
        asrModels = nil
        loadedID = nil
        chunkConcurrency = 1
        malloc_zone_pressure_relief(nil, 0)
    }

    public func transcribe(
        samples: [Float],
        descriptor: ModelDescriptor,
        language: String?,
        chunkWorkers: Int
    ) async throws -> (text: String, words: [TranscriptWord]) {
        guard let version = FluidAudioASRBridge.asrVersion(for: descriptor.id) else {
            throw NSError(domain: "HippoAudio", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "Unbekanntes Parakeet-Core-ML-Modell: %@".localizedText(descriptor.id)
            ])
        }
        let targetDir = FluidAudioASRBridge.versionDirectory(for: descriptor, version: version)
        guard AsrModels.modelsExist(at: targetDir, version: version, encoderPrecision: .int8) else {
            throw NSError(domain: "HippoAudio", code: 21, userInfo: [
                NSLocalizedDescriptionKey: "%@ ist noch nicht heruntergeladen. Bitte unter Einstellungen → Modelle laden.".localizedText(descriptor.name)
            ])
        }

        let desiredWorkers = max(1, min(4, chunkWorkers))
        if loadedID != descriptor.id || asrManager == nil {
            await unload()
            ModelHub.offlineMode = true
            let loaded = try await AsrModels.load(
                from: targetDir,
                version: version,
                encoderPrecision: .int8
            )
            let manager = AsrManager(
                config: ASRConfig(parallelChunkConcurrency: desiredWorkers),
                models: loaded
            )
            self.asrModels = loaded
            self.asrManager = manager
            self.loadedID = descriptor.id
            self.chunkConcurrency = desiredWorkers
            malloc_zone_pressure_relief(nil, 0)
        } else if desiredWorkers != chunkConcurrency, let loaded = asrModels {
            self.asrManager = AsrManager(
                config: ASRConfig(parallelChunkConcurrency: desiredWorkers),
                models: loaded
            )
            self.chunkConcurrency = desiredWorkers
        }

        guard let manager = asrManager else {
            throw NSError(domain: "HippoAudio", code: 22, userInfo: [
                NSLocalizedDescriptionKey: "%@ konnte nicht initialisiert werden.".localizedText(descriptor.name)
            ])
        }

        // Parakeet TDT requires >= 1 second (16,000 samples @ 16 kHz); pad shorter voice clips with silence.
        let audio: [Float]
        if samples.count < 16_000 {
            var padded = samples
            padded.append(contentsOf: repeatElement(Float(0), count: 16_000 - samples.count))
            audio = padded
        } else {
            audio = samples
        }

        var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let fluidLang: Language? = {
            guard let code = language?.lowercased() else { return nil }
            if code.hasPrefix("de") { return .german }
            if code.hasPrefix("en") { return .english }
            return nil
        }()

        let result = try await manager.transcribe(audio, decoderState: &decoderState, language: fluidLang)
        let timings = buildWordTimings(from: result.tokenTimings ?? [])
        let words: [TranscriptWord]
        if !timings.isEmpty {
            words = timings.map {
                TranscriptWord(word: $0.word, startSeconds: $0.startTime, endSeconds: $0.endTime)
            }
        } else {
            let rawTokens = (result.tokenTimings ?? []).map { ($0.token, $0.startTime, $0.endTime) }
            words = FluidAudioASRBridge.mergeSentencePieceTokens(rawTokens)
        }
        let cleanText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanText, words)
    }
}
