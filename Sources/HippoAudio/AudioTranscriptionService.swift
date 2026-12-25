import AVFoundation
import CohereTranscribe2ASR
import CohereTranscribe2CoreAI
import CoreAISpeechVendored
import Darwin
import Foundation
import HippoCore
import MLX
import Speech

/// Local lecture transcription service (macOS 26+ / macOS 27 Core AI).
/// Supports:
/// - **Parakeet Ultra / TDT v3 (Core ML · ANE via FluidAudio)** (~40× real-time, macOS 26+, 0% GPU)
/// - **Cohere Transcribe 2 (2B · MLX 8-bit)** (2.45% DE WER, highest German & medical accuracy, macOS 26+)
/// - **Cohere Transcribe 2 Nano (MLX 8-bit)** (3.68% DE WER, compact & fast, macOS 26+)
/// - **Whisper Large v3 Turbo (MLX 8-bit)** (3.64% DE WER, robust medical terminology)
/// - **Parakeet Ultra & Cohere Transcribe 2 Nano (Core AI · ANE)** (macOS 27+)
/// - **Apple SpeechAnalyzer** (built-in macOS 26+, zero download fallback)
///
/// Automatically unloads any previously loaded transcription model before loading a new one,
/// and supports immediate post-job unloading (default on) or generation-guarded idle unloading.
public actor AudioTranscriptionService {
    public static let shared = AudioTranscriptionService()

    private var whisperModel: WhisperMLXModel?
    private var whisperLoadedID: String?
    private var cohereMLXModel: CohereTranscribe2Model?
    private var cohereMLXLoadedID: String?
    private var parakeetCoreAIStorage: Any?
    private var cohereCoreAIStorage: Any?
    private let parakeetFluidAudio = ParakeetFluidAudioRuntime()
    private var activeLoadedModelID: String?
    private var idleUnloadTimer = ASRIdleUnloadTimer()

    public struct TranscriptionOutput: Sendable {
        public let transcript: RecordingTranscript
        public let samples: [Float]
    }

    public init() {}

    /// Currently resident transcription model ID in memory (nil when unloaded).
    public func loadedModelID() -> String? {
        activeLoadedModelID
    }

    /// Unloads all resident transcription engines and returns MLX / heap cache memory immediately.
    public func unload() async {
        idleUnloadTimer.cancel()
        whisperModel = nil
        whisperLoadedID = nil
        cohereMLXModel = nil
        cohereMLXLoadedID = nil
        parakeetCoreAIStorage = nil
        cohereCoreAIStorage = nil
        activeLoadedModelID = nil
        await parakeetFluidAudio.unload()
        Memory.clearCache()
        malloc_zone_pressure_relief(nil, 0)
    }

    /// Completes a transcription session or batch: unloads immediately when `immediate` (or the user setting
    /// `unloadTranscriberImmediately`) is enabled; otherwise schedules a generation-guarded idle unload.
    public func finishSession(
        immediate: Bool? = nil,
        idleSeconds: TimeInterval? = nil
    ) async {
        let shouldUnloadNow = immediate ?? HippoSettingsManager.shared.settings.unloadTranscriberImmediately
        if shouldUnloadNow {
            await unload()
            return
        }
        let delay = idleSeconds ?? PowerManager.shared.effectiveProfile().audioIdleTimeoutSeconds
        idleUnloadTimer.schedule(after: delay) { [weak self] gen in
            await self?.handleIdleTimerFired(generation: gen)
        }
    }

    private func handleIdleTimerFired(generation: UInt64) async {
        guard idleUnloadTimer.isCurrent(generation) else { return }
        idleUnloadTimer.detach()
        await unload()
    }

    /// Transcribes an audio or video file into a timestamped `RecordingTranscript`.
    /// Audio decoding runs outside the actor so multi-file batches in Maximum mode overlap PCM decoding with inference.
    /// Pass `autoUnloadAfter: false` during a multi-file audio batch and call `await finishSession()` once the batch ends.
    public nonisolated func transcribe(
        fileURL: URL,
        documentID: String,
        title: String,
        modelID: String,
        language: String? = nil,
        maxPerformance: Bool = false,
        autoUnloadAfter: Bool? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> TranscriptionOutput {
        progress?("Lese Audiospur aus %@ …".localizedText(fileURL.lastPathComponent))
        let decoded = try await AudioFileDecoder.load16kMono(url: fileURL)
        guard !decoded.samples.isEmpty else {
            throw AudioFileDecoder.DecodeError.noAudioTrack(fileURL.lastPathComponent)
        }
        return try await runInference(
            decoded: decoded,
            fileURL: fileURL,
            documentID: documentID,
            title: title,
            modelID: modelID,
            language: language,
            maxPerformance: maxPerformance,
            autoUnloadAfter: autoUnloadAfter,
            progress: progress
        )
    }

    private func runInference(
        decoded: AudioFileDecoder.DecodedAudio,
        fileURL: URL,
        documentID: String,
        title: String,
        modelID: String,
        language: String?,
        maxPerformance: Bool,
        autoUnloadAfter: Bool?,
        progress: (@Sendable (String) -> Void)?
    ) async throws -> TranscriptionOutput {
        idleUnloadTimer.cancel()
        defer {
            // Only schedule/perform automatic post-call unload when caller did not explicitly defer it to batch end.
            if autoUnloadAfter != false {
                let immediate = autoUnloadAfter ?? HippoSettingsManager.shared.settings.unloadTranscriberImmediately
                let idleSec = PowerManager.shared.effectiveProfile().audioIdleTimeoutSeconds
                if immediate {
                    Task { await self.unload() }
                } else {
                    idleUnloadTimer.schedule(after: idleSec) { [weak self] gen in
                        await self?.handleIdleTimerFired(generation: gen)
                    }
                }
            }
        }

        let lang = resolvedLanguage(language)
        let energy = PowerManager.shared.effectiveProfile()
        let text: String
        let words: [TranscriptWord]
        let engineLabel: String

        if (modelID == "parakeet-ultra-coreml" || modelID == "parakeet-tdt-v3-coreml"),
           let descriptor = ModelCatalog.model(id: modelID),
           ModelStore.isInstalled(descriptor) {
            progress?("Transkribiere mit %@ …".localizedText(descriptor.name))
            if activeLoadedModelID != descriptor.id {
                await unload()
            }
            let chunkWorkers = maxPerformance ? max(2, energy.coreMLConcurrency) : (energy.tier == .balanced ? 2 : 1)
            let res = try await parakeetFluidAudio.transcribe(
                samples: decoded.samples,
                descriptor: descriptor,
                language: lang,
                chunkWorkers: chunkWorkers
            )
            activeLoadedModelID = descriptor.id
            text = res.text
            words = res.words
            engineLabel = descriptor.name
        } else if modelID == "parakeet-ultra-coreai",
           let descriptor = ModelCatalog.model(id: modelID),
           ModelStore.isInstalled(descriptor) {
            if #available(macOS 27.0, *) {
                progress?("Transkribiere mit Parakeet Ultra (Core AI · ANE) …".localizedText())
                let res = try await transcribeWithParakeetCoreAI(samples: decoded.samples, descriptor: descriptor)
                activeLoadedModelID = descriptor.id
                text = res.text
                words = res.words
                engineLabel = descriptor.name
            } else {
                progress?("macOS 27 für Parakeet Core AI erforderlich – wechsle auf Apple SpeechAnalyzer …".localizedText())
                let res = try await transcribeWithAppleSpeech(samples: decoded.samples, language: lang, fileURL: fileURL)
                text = res.text; words = res.words; engineLabel = "Apple SpeechAnalyzer"
            }
        } else if modelID == "cohere-transcribe-2-nano-coreai",
                  let descriptor = ModelCatalog.model(id: modelID),
                  ModelStore.isInstalled(descriptor) {
            if #available(macOS 27.0, *) {
                progress?("Transkribiere mit Cohere Transcribe 2 Nano (Core AI · ANE) …".localizedText())
                let res = try await transcribeWithCohereCoreAI(samples: decoded.samples, descriptor: descriptor, language: lang)
                activeLoadedModelID = descriptor.id
                text = res.text
                words = res.words
                engineLabel = descriptor.name
            } else {
                progress?("macOS 27 für Cohere Core AI erforderlich – wechsle auf Apple SpeechAnalyzer …".localizedText())
                let res = try await transcribeWithAppleSpeech(samples: decoded.samples, language: lang, fileURL: fileURL)
                text = res.text; words = res.words; engineLabel = "Apple SpeechAnalyzer"
            }
        } else if (modelID == "cohere-transcribe-2-nano-8bit-mlx" || modelID == "cohere-transcribe-2-8bit-mlx"),
                  let descriptor = ModelCatalog.model(id: modelID),
                  ModelStore.isInstalled(descriptor) {
            progress?("Transkribiere mit \(descriptor.name) …")
            let res = try await transcribeWithCohereMLX(
                samples: decoded.samples,
                descriptor: descriptor,
                language: lang,
                maxPerformance: maxPerformance
            )
            activeLoadedModelID = descriptor.id
            text = res.text
            words = res.words.map { TranscriptWord(word: $0.word, startSeconds: $0.start, endSeconds: $0.end) }
            engineLabel = descriptor.name
        } else if modelID == "whisper-large-v3-turbo-8bit-mlx",
                  let descriptor = ModelCatalog.model(id: modelID),
                  ModelStore.isInstalled(descriptor) {
            progress?("Transkribiere mit Whisper Large v3 Turbo (MLX) …".localizedText())
            let res = try await transcribeWithWhisperMLX(
                samples: decoded.samples,
                descriptor: descriptor,
                language: lang,
                maxPerformance: maxPerformance
            )
            activeLoadedModelID = descriptor.id
            text = res.text
            words = res.words.map { TranscriptWord(word: $0.word, startSeconds: $0.start, endSeconds: $0.end) }
            engineLabel = descriptor.name
        } else {
            progress?("Transkribiere mit Apple SpeechAnalyzer …".localizedText())
            let res = try await transcribeWithAppleSpeech(samples: decoded.samples, language: lang, fileURL: fileURL)
            text = res.text
            words = res.words
            engineLabel = "Apple SpeechAnalyzer"
        }

        let segments = TranscriptFormatting.buildSegments(
            text: text,
            words: words,
            durationSeconds: decoded.durationSeconds
        )
        let transcript = RecordingTranscript(
            documentID: documentID,
            title: title,
            sourcePath: fileURL.path,
            durationSeconds: decoded.durationSeconds,
            language: lang ?? "auto",
            engineUsed: engineLabel,
            segments: segments,
            words: words
        )
        return TranscriptionOutput(transcript: transcript, samples: decoded.samples)
    }

    private func resolvedLanguage(_ explicit: String?) -> String? {
        if let explicit, !explicit.isEmpty, explicit != "auto" { return explicit }
        let content = HippoSettingsManager.shared.settings.contentLanguage
        switch content {
        case .german: return "de"
        case .english: return "en"
        case .mixed: return "de"
        }
    }

    // MARK: - Parakeet Ultra (Core AI · Apple Neural Engine, macOS 27+)

    @available(macOS 27.0, *)
    private func transcribeWithParakeetCoreAI(
        samples: [Float],
        descriptor: ModelDescriptor
    ) async throws -> (text: String, words: [TranscriptWord]) {
        if parakeetCoreAIStorage == nil {
            await unload()
            let base = ModelStore.directory(for: descriptor).resolvingSymlinksInPath()
            let bundleDir = Self.findCoreAIBundle(in: base) ?? base
            parakeetCoreAIStorage = try await SpeechRecognitionModel(resourcesAt: bundleDir)
        }
        guard let model = parakeetCoreAIStorage as? SpeechRecognitionModel else {
            throw NSError(domain: "HippoAudio", code: 10, userInfo: [NSLocalizedDescriptionKey: "Parakeet Ultra (Core AI) konnte nicht geladen werden.".localizedText()])
        }

        let updates = try await model.startStream(endpointing: EndpointingConfig(), deferredDecode: false)
        let collector = Task { () -> [(text: String, start: Double, end: Double)] in
            var finals: [(String, Double, Double)] = []
            for try await update in updates {
                if case let .finalized(segment) = update {
                    let clean = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { finals.append((clean, segment.startTime, segment.endTime)) }
                }
            }
            return finals
        }

        let push = await model.activeStreamingConfig.map { $0.chunkFrames * $0.samplesPerEncoderFrame } ?? 16_000
        var offset = 0
        while offset < samples.count {
            let end = min(offset + max(push, 1), samples.count)
            try await model.append(pcm: Array(samples[offset..<end]))
            offset = end
        }
        _ = try await model.finishStream()
        let finals = try await collector.value

        var words: [TranscriptWord] = []
        for seg in finals {
            let pieces = seg.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let total = Double(max(1, pieces.reduce(0) { $0 + $1.count + 1 }))
            let span = max(seg.end - seg.start, 0.01)
            var cursor = seg.start
            for piece in pieces {
                let len = span * Double(piece.count + 1) / total
                words.append(TranscriptWord(word: piece, startSeconds: cursor, endSeconds: cursor + len * 0.9))
                cursor += len
            }
        }
        return (words.map(\.word).joined(separator: " "), words)
    }

    private static func findCoreAIBundle(in base: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: base.appendingPathComponent("metadata.json").path) { return base }
        if let children = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
            for child in children where fm.fileExists(atPath: child.appendingPathComponent("metadata.json").path) {
                return child
            }
        }
        return nil
    }

    // MARK: - Cohere Transcribe 2 Nano (Core AI · Apple Neural Engine, macOS 27+)

    @available(macOS 27.0, *)
    private func transcribeWithCohereCoreAI(
        samples: [Float],
        descriptor: ModelDescriptor,
        language: String?
    ) async throws -> (text: String, words: [TranscriptWord]) {
        if cohereCoreAIStorage == nil {
            await unload()
            let dir = ModelStore.directory(for: descriptor).resolvingSymlinksInPath()
            cohereCoreAIStorage = try await CohereTranscribe2CoreAIModel(bundleDirectory: dir)
        }
        guard let model = cohereCoreAIStorage as? CohereTranscribe2CoreAIModel else {
            throw NSError(domain: "HippoAudio", code: 11, userInfo: [NSLocalizedDescriptionKey: "Cohere Transcribe 2 Nano (Core AI) konnte nicht geladen werden.".localizedText()])
        }

        // Split long lectures into ~30 s quiet-boundary chunks so timestamps stay accurate on ANE.
        let chunkSize = 30 * 16_000
        var texts: [String] = []
        var words: [TranscriptWord] = []
        var pos = 0
        while pos < samples.count {
            let end = min(samples.count, pos + chunkSize)
            let slice = Array(samples[pos..<end])
            let startSec = Double(pos) / 16_000.0
            let endSec = Double(end) / 16_000.0
            let chunkText = try await model.transcribe(audio: slice, language: language ?? "de", mode: "clean")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunkText.isEmpty {
                texts.append(chunkText)
                let pieces = chunkText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                let total = Double(max(1, pieces.reduce(0) { $0 + $1.count + 1 }))
                let span = max(0.05, endSec - startSec)
                var cursor = startSec
                for piece in pieces {
                    let len = span * Double(piece.count + 1) / total
                    words.append(TranscriptWord(word: piece, startSeconds: cursor, endSeconds: cursor + len * 0.9))
                    cursor += len
                }
            }
            pos = end
        }
        return (texts.joined(separator: " "), words)
    }

    // MARK: - Cohere Transcribe 2 Nano (MLX 8-bit, macOS 26+)

    private func transcribeWithCohereMLX(
        samples: [Float],
        descriptor: ModelDescriptor,
        language: String?,
        maxPerformance: Bool
    ) async throws -> CohereTranscriptionResult {
        let energy = PowerManager.shared.effectiveProfile()
        Memory.cacheLimit = min(energy.mlxCacheLimitBytes, (maxPerformance ? 256 : 64) * 1024 * 1024)
        if cohereMLXLoadedID != descriptor.id || cohereMLXModel == nil {
            await unload()
            cohereMLXModel = try CohereTranscribe2Model.fromDirectory(ModelStore.directory(for: descriptor).resolvingSymlinksInPath())
            cohereMLXLoadedID = descriptor.id
        }
        guard let model = cohereMLXModel else {
            throw NSError(domain: "HippoAudio", code: 12, userInfo: [NSLocalizedDescriptionKey: "%@ konnte nicht geladen werden.".localizedText(descriptor.name)])
        }
        let opts = CohereDecodingOptions(mode: .clean, pipelinedDecode: maxPerformance)
        let result = try model.transcribeWithTimestamps(
            audio: samples,
            language: language ?? "de",
            options: opts,
            wordTimestamps: true
        )
        if !maxPerformance { Memory.clearCache() }
        return result
    }

    // MARK: - Whisper MLX

    private func transcribeWithWhisperMLX(
        samples: [Float],
        descriptor: ModelDescriptor,
        language: String?,
        maxPerformance: Bool
    ) async throws -> WhisperMLXResult {
        Memory.cacheLimit = (maxPerformance ? 256 : 64) * 1024 * 1024
        if whisperLoadedID != descriptor.id || whisperModel == nil {
            await unload()
            whisperModel = try WhisperMLXModel.fromDirectory(ModelStore.directory(for: descriptor).resolvingSymlinksInPath())
            whisperLoadedID = descriptor.id
        }
        guard let model = whisperModel else {
            throw WhisperMLXError.incompatibleCheckpoint("Whisper MLX konnte nicht geladen werden.")
        }
        let options = WhisperMLXOptions(
            wordTimestamps: true,
            pipelinedDecode: maxPerformance,
            clearCacheAfterChunk: !maxPerformance
        )
        let result = try model.transcribe(audio: samples, language: language, options: options)
        if !maxPerformance { Memory.clearCache() }
        return result
    }

    // MARK: - Apple SpeechAnalyzer (macOS 26+)

    private func transcribeWithAppleSpeech(
        samples: [Float],
        language: String?,
        fileURL: URL
    ) async throws -> (text: String, words: [TranscriptWord]) {
        let locale = language?.lowercased().hasPrefix("en") == true
            ? Locale(identifier: "en-US") : Locale(identifier: "de-DE")
        let module = DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence]
        )
        let status = await AssetInventory.status(forModules: [module])
        if status == .supported || status == .downloading {
            if let req = try? await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try? await req.downloadAndInstall()
            }
        }
        if await AssetInventory.status(forModules: [module]) == .installed {
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
                ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
            let analyzer = SpeechAnalyzer(modules: [module])
            try await analyzer.prepareToAnalyze(in: format)

            let collector = Task { () -> [DictationTranscriber.Result] in
                var results: [DictationTranscriber.Result] = []
                for try await result in module.results where result.isFinal {
                    results.append(result)
                }
                return results
            }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let chunkSamples = 16_000 * 30
            var offset = 0
            while offset < samples.count {
                let end = min(samples.count, offset + chunkSamples)
                let slice = Array(samples[offset..<end])
                let buffer = try Self.pcmBuffer(from: slice, format: format)
                continuation.yield(AnalyzerInput(buffer: buffer))
                offset = end
            }
            continuation.finish()
            try await analyzer.start(inputSequence: stream)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            let results = try await collector.value

            var fullText = ""
            var words: [TranscriptWord] = []
            for result in results {
                let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !piece.isEmpty else { continue }
                fullText += fullText.isEmpty ? piece : " " + piece
                for run in result.text.runs {
                    let runText = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !runText.isEmpty, let range = run.audioTimeRange else { continue }
                    words.append(TranscriptWord(
                        word: runText,
                        startSeconds: range.start.seconds,
                        endSeconds: range.end.seconds
                    ))
                }
            }
            return (fullText, words)
        }

        return try await transcribeWithSFSpeechFallback(fileURL: fileURL, locale: locale)
    }

    private func transcribeWithSFSpeechFallback(
        fileURL: URL,
        locale: Locale
    ) async throws -> (text: String, words: [TranscriptWord]) {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw NSError(domain: "HippoAudio", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Apple-Spracherkennung ist auf diesem Mac nicht verfügbar. Alternativ Parakeet Ultra, Cohere Transcribe 2 Nano oder Whisper unter Modelle laden.".localizedText()
            ])
        }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = true

        return try await withCheckedThrowingContinuation { cont in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                if resumed { return }
                if let error {
                    resumed = true
                    cont.resume(throwing: error)
                    return
                }
                if let result, result.isFinal {
                    resumed = true
                    let words = result.bestTranscription.segments.map { seg in
                        TranscriptWord(
                            word: seg.substring,
                            startSeconds: seg.timestamp,
                            endSeconds: seg.timestamp + seg.duration
                        )
                    }
                    cont.resume(returning: (result.bestTranscription.formattedString, words))
                }
            }
        }
    }

    private static func pcmBuffer(from samples: [Float], format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count))!
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer {
            input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count)
        }
        if format == source { return input }
        guard let converter = AVAudioConverter(from: source, to: format) else {
            throw NSError(domain: "HippoAudio", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Audioformat für Apple SpeechAnalyzer nicht unterstützt.".localizedText()
            ])
        }
        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / 16_000) + 1024
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)!
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        return output
    }
}
