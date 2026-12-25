import Foundation
import Testing
@testable import HippoAudio
@testable import HippoCore

@Suite("Local transcription & immediate unload")
struct TranscriptionTests {

    @Test("Transcriber catalog exposes FluidAudio Parakeet Core ML, Cohere 2B MLX, and WER benchmarks")
    func transcriberCatalogMetadata() {
        let transcribers = ModelCatalog.builtInTranscribers
        let ids = Set(transcribers.map(\.id))

        #expect(ids.contains("parakeet-ultra-coreml"))
        #expect(ids.contains("parakeet-tdt-v3-coreml"))
        #expect(ids.contains("cohere-transcribe-2-8bit-mlx"))
        #expect(ids.contains("cohere-transcribe-2-nano-8bit-mlx"))
        #expect(ids.contains("whisper-large-v3-turbo-8bit-mlx"))
        #expect(ids.contains("parakeet-ultra-coreai"))
        #expect(ids.contains("cohere-transcribe-2-nano-coreai"))
        #expect(ids.contains("apple-speechanalyzer"))

        let parakeet = ModelCatalog.model(id: "parakeet-ultra-coreml")!
        #expect(parakeet.externalInstaller == FluidAudioASRBridge.installerKey)
        #expect(parakeet.downloadSizeMB == 632)
        #expect(parakeet.isBuiltIn == false)
        #expect(parakeet.werGerman == 4.35)
        #expect(parakeet.minimumMacOSMajor == nil)
        #expect(parakeet.isAvailableOnCurrentOS == true)

        let cohere2B = ModelCatalog.model(id: "cohere-transcribe-2-8bit-mlx")!
        #expect(cohere2B.werGerman == 2.45)
        #expect(cohere2B.werEnglish == 4.97)
        #expect(cohere2B.files.count == 4)
        #expect(cohere2B.files.first?.sha256 == "e9b0b6e871d69f3a79567a335775d1db33cf88c5cfec6f90f2f0f2bdb43f8571")

        let coreAIParakeet = ModelCatalog.model(id: "parakeet-ultra-coreai")!
        #expect(coreAIParakeet.minimumMacOSMajor == 27)

        let apple = ModelCatalog.model(id: "apple-speechanalyzer")!
        #expect(apple.isBuiltIn == true)
        #expect(apple.downloadSizeMB == 0)

        #expect(ModelCatalog.Recommended.transcriptionFast == "parakeet-ultra-coreml")
        #expect(ModelCatalog.Recommended.transcriptionQuality == "cohere-transcribe-2-8bit-mlx")
    }

    @Test("FluidAudio version directory stays strictly inside Hippo ModelStore directory")
    func fluidAudioPathStaysInsideHippoModels() {
        let model = ModelCatalog.model(id: "parakeet-ultra-coreml")!
        let base = ModelStore.directory(for: model).resolvingSymlinksInPath()
        let versionDir = FluidAudioASRBridge.versionDirectory(for: model, version: .ultra)
        #expect(versionDir.deletingLastPathComponent().path == base.path)
        #expect(versionDir.lastPathComponent.contains("parakeet"))
    }

    @Test("HippoSettings decodes legacy settings JSON without unloadTranscriberImmediately defaulting to true")
    func settingsBackwardCompatibility() throws {
        let legacyJSON = #"{"transcriptionModelID":"parakeet-ultra-coreml"}"#
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.transcriptionModelID == "parakeet-ultra-coreml")
        #expect(decoded.unloadTranscriberImmediately == true)
    }

    @Test("SentencePiece token merging reconstructs German medical compound words with accurate spans")
    func sentencePieceTokenMerging() {
        let tokens: [(String, Double, Double)] = [
            ("▁Prä", 0.00, 0.15),
            ("eklamp", 0.15, 0.42),
            ("sie", 0.42, 0.58),
            ("▁und", 0.62, 0.78),
            ("▁HELLP", 0.80, 1.15),
            ("-Syndrom", 1.15, 1.55),
        ]
        let words = FluidAudioASRBridge.mergeSentencePieceTokens(tokens)
        #expect(words.count == 3)
        #expect(words[0].word == "Präeklampsie")
        #expect(abs(words[0].startSeconds - 0.00) < 0.001)
        #expect(abs(words[0].endSeconds - 0.58) < 0.001)
        #expect(words[1].word == "und")
        #expect(words[2].word == "HELLP-Syndrom")
        #expect(abs(words[2].endSeconds - 1.55) < 0.001)
    }

    @Test("Generation-guarded ASRIdleUnloadTimer ignores cancelled generations and fires current one")
    func generationGuardedIdleTimer() async throws {
        var timer = ASRIdleUnloadTimer()
        let fired = LockBox<[UInt64]>([])

        timer.schedule(after: 0.05) { gen in
            fired.withLock { $0.append(gen) }
        }
        let cancelledGen = timer.generation
        timer.cancel()
        #expect(timer.isCurrent(cancelledGen) == false)

        timer.schedule(after: 0.03) { gen in
            fired.withLock { $0.append(gen) }
        }
        let activeGen = timer.generation
        #expect(timer.isCurrent(activeGen) == true)

        // A busy Mac runs the timer late, so wait for it; afterwards the cancelled one gets the time to show up wrongly.
        for _ in 0..<100 where fired.withLock({ $0.isEmpty }) { try await Task.sleep(nanoseconds: 30_000_000) }
        try await Task.sleep(nanoseconds: 120_000_000)
        let recorded = fired.withLock { $0 }
        #expect(recorded == [activeGen])
    }

    @Test("AudioTranscriptionService immediate finishSession leaves loadedModelID nil")
    func immediateFinishSessionUnloads() async {
        let svc = AudioTranscriptionService()
        await svc.finishSession(immediate: true)
        let resident = await svc.loadedModelID()
        #expect(resident == nil)
    }
}

private final class LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.withLock { body(&value) }
    }
}
