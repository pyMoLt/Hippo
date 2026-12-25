import Foundation
import XCTest
@testable import HippoCore
@testable import HippoAudio

final class MultimodalAudioTests: XCTestCase {
    func testAudioFormatsAndDocumentKind() {
        XCTAssertTrue(DocumentFormats.isAudioOrVideo("/tmp/vorlesung.m4a"))
        XCTAssertTrue(DocumentFormats.isAudioOrVideo("/tmp/clip.mp4"))
        XCTAssertTrue(DocumentFormats.isVideo("/tmp/clip.mov"))
        XCTAssertFalse(DocumentFormats.isVideo("/tmp/clip.m4a"))
        XCTAssertTrue(DocumentFormats.isSupported(URL(fileURLWithPath: "/tmp/vl.mp3")))
        XCTAssertEqual(DocumentKind.classify(title: "Kardiologie", filePath: "/tmp/vl.m4a", pageCount: 12), .recording)
    }

    func testTranscriptSegmentsAndStoreRoundTrip() throws {
        let words: [TranscriptWord] = (0..<30).map { i in
            let w = i % 10 == 9 ? "Satzende." : "Wort\(i)"
            return TranscriptWord(word: w, startSeconds: Double(i * 4), endSeconds: Double(i * 4 + 3))
        }
        let segments = TranscriptFormatting.buildSegments(text: "", words: words, durationSeconds: 120, targetDuration: 35)
        XCTAssertGreaterThanOrEqual(segments.count, 2)
        XCTAssertEqual(segments.first?.id, 1)
        XCTAssertEqual(segments.first?.timeRangeLabel, "00:00–00:39")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-transcript-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let transcript = RecordingTranscript(
            documentID: "doc_rec_1",
            title: "Vorlesung Kardiologie",
            sourcePath: "/tmp/vl.m4a",
            durationSeconds: 120,
            language: "de",
            engineUsed: "Apple SpeechAnalyzer",
            segments: segments,
            words: words
        )
        try TranscriptStore.save(transcript, dir: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: TranscriptStore.jsonURL(for: "doc_rec_1", dir: dir).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: TranscriptStore.markdownURL(for: "doc_rec_1", dir: dir).path))

        let loaded = TranscriptStore.load(documentID: "doc_rec_1", dir: dir)
        XCTAssertEqual(loaded, transcript)
        let md = try String(contentsOf: TranscriptStore.markdownURL(for: "doc_rec_1", dir: dir), encoding: .utf8)
        XCTAssertTrue(md.contains("## [00:00–00:39]"))
        XCTAssertTrue(md.contains("Vorlesung Kardiologie"))

        TranscriptStore.remove(documentID: "doc_rec_1", dir: dir)
        XCTAssertNil(TranscriptStore.load(documentID: "doc_rec_1", dir: dir))
    }

    func testAudioFileDecoderRoundTripWAV() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-wav-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 0.5 s 440 Hz sine wave at 16 kHz
        let count = 8000
        let samples: [Float] = (0..<count).map { i in sin(Float(i) * 2 * .pi * 440 / 16000) * 0.5 }
        let wavURL = dir.appendingPathComponent("tone.wav")
        try AudioFileDecoder.writeWAV(samples: samples[...], to: wavURL)

        let decoded = try await AudioFileDecoder.load16kMono(url: wavURL)
        XCTAssertEqual(decoded.samples.count, count, accuracy: 32)
        XCTAssertEqual(decoded.durationSeconds, 0.5, accuracy: 0.02)
    }

    /// Live check of every transcription engine on synthetic German speech (macOS `say`). Downloads the models
    /// into the test-private temp folder. `HIPPO_TEST_ASR=1`, optional `HIPPO_ASR_IDS=id1,id2`.
    func testLiveTranscriptionEngines() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["HIPPO_TEST_ASR"] == "1" else { throw XCTSkip("Set HIPPO_TEST_ASR=1") }
        let single = "Die Präeklampsie ist definiert durch einen Blutdruck von mindestens einhundertvierzig zu neunzig Millimeter Quecksilbersäule nach der zwanzigsten Schwangerschaftswoche. Die Therapie der ersten Wahl bei Krampfanfällen ist Magnesiumsulfat."
        let reference = env["HIPPO_ASR_LONG"] == "1" ? Array(repeating: single, count: 8).joined(separator: " ") : single
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-asr-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let aiff = dir.appendingPathComponent("speech.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Anna", "-o", aiff.path, reference]
        try say.run(); say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0)

        func norm(_ s: String) -> [String] {
            s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        func wer(_ ref: [String], _ hyp: [String]) -> Double {
            var d = Array(0...hyp.count)
            for i in 1...ref.count {
                var prev = d[0]; d[0] = i
                for j in 1...max(hyp.count, 1) where !hyp.isEmpty {
                    let tmp = d[j]
                    d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (ref[i - 1] == hyp[j - 1] ? 0 : 1))
                    prev = tmp
                }
            }
            return Double(d[hyp.count]) / Double(ref.count)
        }

        let ids = (env["HIPPO_ASR_IDS"] ?? "apple-speechanalyzer,cohere-transcribe-2-nano-8bit-mlx,cohere-transcribe-2-nano-coreai,parakeet-ultra-coreai,whisper-large-v3-turbo-8bit-mlx")
            .split(separator: ",").map(String.init)
        for id in ids {
            guard let model = ModelCatalog.model(id: id) else { XCTFail("unknown \(id)"); continue }
            do {
                // Reuse an earlier download (the temp folder name changes with every test process).
                if let cache = env["HIPPO_ASR_CACHE"], !ModelStore.isInstalled(model) {
                    let src = URL(fileURLWithPath: cache).appendingPathComponent(id)
                    if FileManager.default.fileExists(atPath: src.path) {
                        try FileManager.default.createDirectory(at: ModelStore.catalogDir, withIntermediateDirectories: true)
                        try? FileManager.default.createSymbolicLink(at: ModelStore.directory(for: model), withDestinationURL: src)
                    }
                }
                if !ModelStore.isInstalled(model) {
                    let t = DispatchTime.now().uptimeNanoseconds
                    try await ModelDownloader.download(model) { _ in }
                    print(String(format: "ASR | %@ downloaded in %.0f s", id, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e9))
                }
                XCTAssertTrue(ModelStore.isInstalled(model), "\(id) not installed after download")
                guard ModelStore.isInstalled(model) || model.isBuiltIn else { continue }
                // Cold run (model load, ANE compile) and warm run.
                _ = try await AudioTranscriptionService.shared.transcribe(
                    fileURL: aiff, documentID: "w-\(id)", title: "Test", modelID: id, language: "de")
                let t0 = DispatchTime.now().uptimeNanoseconds
                let out = try await AudioTranscriptionService.shared.transcribe(
                    fileURL: aiff, documentID: "t-\(id)", title: "Test", modelID: id, language: "de")
                let sec = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
                let text = out.transcript.segments.map(\.text).joined(separator: " ")
                let w = wer(norm(reference), norm(text))
                print(String(format: "ASR | %@ | engine=%@ | dur=%.1fs | warm=%.2fs (%.1fx realtime) | words=%d | WER=%.1f%%\n     \"%@\"",
                             id, out.transcript.engineUsed, out.transcript.durationSeconds, sec, out.transcript.durationSeconds / sec, out.transcript.words.count, w * 100, text))
                XCTAssertFalse(text.isEmpty, "\(id) empty transcript")
                XCTAssertLessThan(w, 0.5, "\(id) WER too high")
                if !model.isBuiltIn { XCTAssertEqual(out.transcript.engineUsed, model.name, "\(id) fell back to another engine") }
                await AudioTranscriptionService.shared.unload()
            } catch {
                XCTFail("\(id) failed: \(error)")
            }
        }
    }

    func testRound2CatalogStandardsAndProjectors() {
        XCTAssertEqual(ModelCatalog.Recommended.textSearch, "nemotron-3.5-embed-1b")
        XCTAssertEqual(ModelCatalog.Recommended.imageSearch, "nemotron-3.5-embed-1b")
        XCTAssertEqual(ModelCatalog.Recommended.speedStandard, "embeddinggemma-2")
        XCTAssertEqual(ModelCatalog.Recommended.transcription, "apple-speechanalyzer")

        let nemotron = ModelCatalog.model(id: "nemotron-3.5-embed-1b")
        XCTAssertNotNil(nemotron)
        XCTAssertTrue(nemotron?.hasGGUFVision == true)
        XCTAssertEqual(nemotron?.files.count, 2)
        XCTAssertTrue(nemotron?.files[1].sha256 != nil)
        XCTAssertEqual(nemotron?.formatImagePrompt(marker: "<__media__>"), "passage: <__media__>")

        let apple = ModelCatalog.model(id: "apple-speechanalyzer")
        XCTAssertTrue(apple?.isBuiltIn == true)
        XCTAssertTrue(apple.map { ModelStore.isInstalled($0) } == true)

        let whisper = ModelCatalog.model(id: "whisper-large-v3-turbo-8bit-mlx")
        XCTAssertEqual(whisper?.role, .transcription)
        XCTAssertTrue(whisper?.files.first?.sha256 != nil)
    }
}
