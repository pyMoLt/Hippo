import AVFoundation
import Foundation
import Testing
@testable import HippoAudio
@testable import HippoCore

@Suite("Native Swift Neural TTS, Normalizer, Streaming Splitter & M4A Export")
struct SpeechTests {

    @Test("SpeechTextNormalizer expands German and English medical units and strips Markdown/citations")
    func speechTextNormalization() {
        let deInput = "## Therapie\n**Präeklampsie** [1]: Blutdruck ≥ 140/90 mmHg, z. B. Magnesiumsulfat 4 g i.v. und Proteinurie > 300 mg/24h [ABB:F1] (ca. 5%)."
        let deOut = SpeechTextNormalizer.normalize(deInput, language: "de")
        #expect(!deOut.contains("**"))
        #expect(!deOut.contains("[1]"))
        #expect(!deOut.contains("[ABB:F1]"))
        #expect(deOut.contains("Millimeter Quecksilbersäule"))
        #expect(deOut.contains("zum Beispiel"))
        #expect(deOut.contains("intravenös"))
        #expect(deOut.contains("Prozent"))

        let enInput = "Target BP ≤ 150/100 mmHg, e.g. labetalol i.v. [2]."
        let enOut = SpeechTextNormalizer.normalize(enInput, language: "en")
        #expect(enOut.contains("millimeters of mercury"))
        #expect(enOut.contains("for example"))
        #expect(enOut.contains("intravenous"))
        #expect(!enOut.contains("[2]"))
    }

    @Test("StreamingSentenceSplitter emits first clause early and preserves abbreviations and decimals")
    func streamingSentenceSplitter() {
        var splitter = StreamingSentenceSplitter(minFirstChars: 4, minNextChars: 15)
        var emitted: [String] = []
        let tokens = [
            "Ja, ", "genau! ",
            "Bei z. B. ", "1,5 mg/dl ", "steigt das Risiko ", "deutlich an. ",
            "Nächster Punkt"
        ]
        for tok in tokens {
            emitted.append(contentsOf: splitter.push(tok))
        }
        emitted.append(contentsOf: splitter.flush())

        #expect(emitted.count == 3)
        #expect(emitted[0] == "Ja, genau!")
        #expect(emitted[1].contains("z. B. 1,5 mg/dl"))
        #expect(emitted[2] == "Nächster Punkt")
    }

    @Test("TranscriptGlossaryCorrector repairs medical ASR typos using Graph-Store terms")
    func glossaryCorrection() {
        let glossary = ["Präeklampsie", "Magnesiumsulfat", "Betamethason", "Thrombozytopenie"]
        let raw = "Bei schwerer Preeklampsie geben wir Magnesumsulfat und Betametason."
        let fixed = TranscriptGlossaryCorrector.correct(raw, glossaryTerms: glossary)
        #expect(fixed.contains("Präeklampsie"))
        #expect(fixed.contains("Magnesiumsulfat"))
        #expect(fixed.contains("Betamethason"))
    }

    @Test("TTS catalog, HippoSettings defaults & Hugging Face token storage work cleanly")
    func catalogSettingsAndToken() throws {
        HippoTTSBridge.register()
        let tts = ModelCatalog.ttsModels
        #expect(tts.count >= 14)
        #expect(tts.contains { $0.id == "tts-supertonic-3-coreml" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-pocket-de-coreml" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-pocket-de-24l-coreml" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-pocket-en-small-coreml" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-phonon-en-31m-coreml" && !$0.requiresHFToken })
        #expect(tts.contains { $0.id == "tts-phonon-de-40m-coreml" && $0.requiresHFToken })
        #expect(tts.contains { $0.id == "tts-kokoro-en-ane" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-zonos3-mini-mlx" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-ming3-0.5b-mlx" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-qwen3-tts-mlx" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-voxcpm2-8bit-mlx" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-omnivoice-mlx" && $0.availability.isAvailable })
        #expect(tts.contains { $0.id == "tts-omlx-speech" && $0.isBuiltIn })
        #expect(tts.contains { $0.id == "tts-apple-system" && $0.isBuiltIn })
        #if !canImport(MLXAudioTTS)
        Issue.record("MLXAudioTTS should be linked natively in HippoAudio")
        #endif

        // Backward-compatible settings decoding
        let legacyJSON = Data("{\"energyMode\":\"balanced\"}".utf8)
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: legacyJSON)
        #expect(decoded.ttsModelID == ModelCatalog.Recommended.tts)
        #expect(decoded.unloadTTSImmediately == true)
        #expect(decoded.ttsVoiceHostA == "M1")
        #expect(decoded.ttsVoiceHostB == "F1")

        // The token of gated models
        var settings = HippoSettings()
        #expect(settings.usableHuggingFaceToken(environment: [:]) == nil)
        #expect(settings.usableHuggingFaceToken(environment: ["HF_TOKEN": " hf_env "]) == "hf_env")
        settings.huggingFaceToken = "hf_testToken123456"
        #expect(settings.usableHuggingFaceToken(environment: ["HF_TOKEN": "hf_env"]) == "hf_testToken123456")
        #expect(settings.maskedHuggingFaceToken == "hf_••••3456")
        let stored = try JSONDecoder().decode(HippoSettings.self, from: JSONEncoder().encode(settings))
        #expect(stored.huggingFaceToken == "hf_testToken123456")
    }

    @Test("Native AVAssetWriter M4A exporter writes valid AAC audio from mixed sample-rate buffers & unloads cleanly")
    func m4aExporterAndUnload() async throws {
        // Build two synthetic sine-wave turns (24 kHz + 44.1 kHz) with leading/trailing silence
        func sineSamples(freq: Double, duration: Double, sampleRate: Int, padSilenceSec: Double = 0.15) -> [Float] {
            let pad = Int(Double(sampleRate) * padSilenceSec)
            let tone = Int(Double(sampleRate) * duration)
            var out = [Float](repeating: 0, count: pad)
            for i in 0..<tone {
                out.append(Float(0.25 * sin(2.0 * .pi * freq * Double(i) / Double(sampleRate))))
            }
            out.append(contentsOf: repeatElement(Float(0), count: pad))
            return out
        }

        let rawA = sineSamples(freq: 440, duration: 0.40, sampleRate: 24_000, padSilenceSec: 0.25)
        let trimmedA = HippoTTSService.trimSilence(rawA, sampleRate: 24_000)
        #expect(trimmedA.count < rawA.count)
        #expect(trimmedA.count > 8_000)

        let rawB = sineSamples(freq: 660, duration: 0.35, sampleRate: 44_100, padSilenceSec: 0.10)
        let trimmedB = HippoTTSService.trimSilence(rawB, sampleRate: 44_100)

        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-c4-test-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: outURL) }

        try await HippoAudioM4AExporter.exportM4A(
            segments: [
                AudioExportChapterSegment(sectionTitle: "Intro", speaker: "Host A", samples: trimmedA, sampleRate: 24_000),
                AudioExportChapterSegment(sectionTitle: "Vertiefung", speaker: "Host B", samples: trimmedB, sampleRate: 44_100),
            ],
            title: "Hippo C4 Test Podcast",
            to: outURL
        )

        #expect(FileManager.default.fileExists(atPath: outURL.path))
        let file = try AVAudioFile(forReading: outURL)
        let durationSec = Double(file.length) / file.processingFormat.sampleRate
        #expect(durationSec > 1.0) // ~0.40s + 0.55s speaker gap + ~0.35s

        await HippoTTSService.shared.unload()
        let loaded = await HippoTTSService.shared.loadedModelID()
        #expect(loaded == nil)
    }
}
