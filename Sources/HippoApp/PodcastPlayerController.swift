import AVFoundation
import Foundation
import HippoAudio
import HippoCore

/// Interactive local podcast player + voice recorder for "Einwerfen & Nachfragen"
/// and spoken Feynman Active Recall.
/// Uses Hippo's native Swift neural TTS engines (`HippoTTSService`: Supertonic 3 Core ML, Pocket TTS DE/EN/Small,
/// Phonon Core ML EN/DE, Kokoro ANE v3, oMLX `/v1/audio/speech`) via `AVAudioEngine`, with automatic download-free
/// `AVSpeechSynthesizer` fallback, streaming sentence playback, immediate unload, and native `.m4a` export.
@MainActor
@Observable
public final class PodcastPlayerController: NSObject, @preconcurrency AVSpeechSynthesizerDelegate {
    public var script: PodcastScript?
    public var currentTurnIndex: Int = 0
    public var isPlaying: Bool = false
    public var isPaused: Bool = false
    public var isSynthesizingTurn: Bool = false
    public var speechRate: Float = 0.52 // AVSpeechUtteranceDefaultSpeechRate ~0.5
    public var isAnsweringInterruption: Bool = false
    public var lastInterruptionQuestion: String = ""
    public var lastInterruptionAnswer: String = ""
    /// Sources of that answer, in the order of its numbers.
    public var lastInterruptionAnchors: [SourceAnchor] = []
    public var playbackError: String? = nil

    // M4A Audio Export progress
    public var isExportingAudio: Bool = false
    public var audioExportProgress: Double = 0
    public var audioExportStatus: String = ""

    // Microphone voice input (for Feynman & Podcast Interruption via local ASR + Glossary Correction)
    public var isRecordingVoice: Bool = false
    public var isTranscribingVoice: Bool = false
    public var voiceStatusText: String = ""

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var playerNode: AVAudioPlayerNode?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var activeSettings: HippoSettings = HippoSettingsManager.shared.settings
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var recordingURL: URL?
    @ObservationIgnored private var isSpeakingInterruption = false

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public func load(_ newScript: PodcastScript) {
        stop()
        script = newScript
        currentTurnIndex = 0
        lastInterruptionQuestion = ""
        lastInterruptionAnswer = ""
        playbackError = nil
    }

    public func togglePlayPause(settings: HippoSettings? = nil) {
        if let settings { activeSettings = settings }
        guard let script, !script.turns.isEmpty else { return }
        if isPlaying && !isPaused {
            if usesNeuralEngine(activeSettings) {
                playerNode?.pause()
            } else {
                synthesizer.pauseSpeaking(at: .word)
            }
            isPaused = true
        } else if isPlaying && isPaused {
            if usesNeuralEngine(activeSettings) {
                playerNode?.play()
            } else {
                synthesizer.continueSpeaking()
            }
            isPaused = false
        } else {
            speakFromTurn(at: min(currentTurnIndex, script.turns.count - 1), settings: activeSettings)
        }
    }

    public func stop() {
        isSpeakingInterruption = false
        playbackTask?.cancel()
        playbackTask = nil
        stopAudioEngine()
        synthesizer.stopSpeaking(at: .immediate)
        isPlaying = false
        isPaused = false
        isSynthesizingTurn = false
        if activeSettings.unloadTTSImmediately {
            Task { await HippoTTSService.shared.unload() }
        }
    }

    public func jumpToTurn(_ index: Int, settings: HippoSettings? = nil) {
        if let settings { activeSettings = settings }
        guard let script, script.turns.indices.contains(index) else { return }
        stopWithoutUnload()
        currentTurnIndex = index
        speakFromTurn(at: index, settings: activeSettings)
    }

    public func stepTurn(_ delta: Int, settings: HippoSettings? = nil) {
        if let settings { activeSettings = settings }
        guard let script, !script.turns.isEmpty else { return }
        let next = max(0, min(script.turns.count - 1, currentTurnIndex + delta))
        jumpToTurn(next, settings: activeSettings)
    }

    public func pauseForInterruption() {
        if isPlaying && !isPaused {
            if usesNeuralEngine(activeSettings) {
                playerNode?.pause()
            } else {
                synthesizer.pauseSpeaking(at: .word)
            }
            isPaused = true
        }
    }

    /// Speaks an interactive interruption answer using `StreamingSentenceSplitter` for low-latency clause playback.
    public func speakInterruptionReply(_ text: String, settings: HippoSettings? = nil) {
        if let settings { activeSettings = settings }
        stopWithoutUnload()
        isSpeakingInterruption = true
        isPlaying = true
        isPaused = false
        playbackError = nil

        if usesNeuralEngine(activeSettings) {
            let cfg = activeSettings
            playbackTask = Task { [weak self] in
                guard let self else { return }
                var splitter = StreamingSentenceSplitter(minFirstChars: 4, minNextChars: 15)
                var clauses = splitter.push(text)
                clauses.append(contentsOf: splitter.flush())
                let lang = self.resolvedLanguage(cfg)
                let voice = self.voiceForSpeaker("Host A", settings: cfg)
                do {
                    for clause in clauses {
                        try Task.checkCancellation()
                        self.isSynthesizingTurn = true
                        let audio = try await HippoTTSService.shared.synthesize(
                            text: clause,
                            voice: voice,
                            language: lang,
                            modelID: cfg.ttsModelID,
                            speed: cfg.ttsSpeed,
                            settings: cfg,
                            autoUnloadAfter: false
                        )
                        self.isSynthesizingTurn = false
                        try Task.checkCancellation()
                        await self.playBufferAndWait(audio)
                    }
                } catch is CancellationError {
                } catch {
                    self.playbackError = error.localizedDescription
                    // Graceful download-free fallback so user always hears the reply
                    self.speak(self.makeSystemUtterance(text: text, speaker: "Host A"))
                    return
                }
                self.isSynthesizingTurn = false
                self.isSpeakingInterruption = false
                self.isPlaying = false
                self.isPaused = false
                if cfg.unloadTTSImmediately {
                    await HippoTTSService.shared.unload()
                }
            }
        } else {
            let utterance = makeSystemUtterance(text: SpeechTextNormalizer.normalize(text, language: resolvedLanguage(activeSettings)), speaker: "Host A")
            speak(utterance)
        }
    }

    // MARK: - Native .m4a Podcast Export (AVAssetWriter AAC, 0 ffmpeg)

    public func exportEpisodeToM4A(settings: HippoSettings, to destinationURL: URL) async -> Bool {
        guard let script, !script.turns.isEmpty, !isExportingAudio else { return false }
        activeSettings = settings
        isExportingAudio = true
        audioExportProgress = 0.02
        audioExportStatus = "Bereite Audio-Export vor …".flowLocalized
        playbackError = nil
        defer {
            isExportingAudio = false
            audioExportProgress = 0
            audioExportStatus = ""
        }

        let modelID = settings.ttsModelID
        let lang = resolvedLanguage(settings)
        var segments: [AudioExportChapterSegment] = []
        let total = script.turns.count

        do {
            for (idx, turn) in script.turns.enumerated() {
                try Task.checkCancellation()
                audioExportStatus = String(format: "Synthetisiere Beitrag %d von %d (%@) …".flowLocalized, idx + 1, total, turn.speaker)
                audioExportProgress = 0.05 + 0.82 * Double(idx) / Double(max(1, total))
                if modelID == "tts-apple-system" {
                    let text = SpeechTextNormalizer.normalize(turn.text, language: lang)
                    let audio = try await SystemVoiceRecorder.record(makeSystemUtterance(text: text, speaker: turn.speaker))
                    segments.append(AudioExportChapterSegment(sectionTitle: turn.section, speaker: turn.speaker, samples: audio.samples, sampleRate: Int(audio.sampleRate)))
                    continue
                }
                let voice = voiceForSpeaker(turn.speaker, settings: settings)
                let audio = try await HippoTTSService.shared.synthesize(
                    text: turn.text,
                    voice: voice,
                    language: lang,
                    modelID: modelID,
                    speed: settings.ttsSpeed,
                    settings: settings,
                    autoUnloadAfter: false
                )
                segments.append(AudioExportChapterSegment(
                    sectionTitle: turn.section,
                    speaker: turn.speaker,
                    samples: audio.samples,
                    sampleRate: audio.sampleRate
                ))
            }

            audioExportStatus = "Codiere AAC (.m4a) …".flowLocalized
            audioExportProgress = 0.92
            try await HippoAudioM4AExporter.exportM4A(
                segments: segments,
                title: script.title,
                to: destinationURL
            )
            audioExportProgress = 1.0
            if settings.unloadTTSImmediately {
                await HippoTTSService.shared.unload()
            }
            return true
        } catch {
            playbackError = error.localizedDescription
            if settings.unloadTTSImmediately {
                await HippoTTSService.shared.unload()
            }
            return false
        }
    }

    // MARK: - Playback Internals

    private func usesNeuralEngine(_ settings: HippoSettings) -> Bool {
        let id = settings.ttsModelID
        guard id != "tts-apple-system", let model = ModelCatalog.model(id: id) else { return false }
        return model.isBuiltIn || ModelStore.isInstalled(model)
    }

    private func resolvedLanguage(_ settings: HippoSettings) -> String {
        switch settings.contentLanguage {
        case .english: return "en"
        case .german: return "de"
        case .mixed:
            return Locale.current.language.languageCode?.identifier == "en" ? "en" : "de"
        }
    }

    private func voiceForSpeaker(_ speaker: String, settings: HippoSettings) -> String {
        let model = ModelCatalog.model(id: settings.ttsModelID)
        let isB = speaker.localizedCaseInsensitiveContains("B")
        let candidate = isB ? settings.ttsVoiceHostB : settings.ttsVoiceHostA
        if let valid = model?.availableVoices, !valid.isEmpty {
            if valid.contains(candidate) { return candidate }
            return isB ? (model?.defaultVoiceB ?? valid.last ?? candidate) : (model?.defaultVoiceA ?? valid.first ?? candidate)
        }
        return candidate
    }

    private func stopWithoutUnload() {
        isSpeakingInterruption = false
        playbackTask?.cancel()
        playbackTask = nil
        stopAudioEngine()
        synthesizer.stopSpeaking(at: .immediate)
        isSynthesizingTurn = false
    }

    private func speakFromTurn(at startIndex: Int, settings: HippoSettings) {
        guard let script, script.turns.indices.contains(startIndex) else {
            isPlaying = false
            isPaused = false
            return
        }
        playbackError = nil
        currentTurnIndex = startIndex
        isPlaying = true
        isPaused = false
        isSpeakingInterruption = false

        if usesNeuralEngine(settings) {
            playbackTask = Task { [weak self] in
                guard let self else { return }
                let lang = self.resolvedLanguage(settings)
                for idx in startIndex..<script.turns.count {
                    guard !Task.isCancelled else { break }
                    self.currentTurnIndex = idx
                    let turn = script.turns[idx]
                    let voice = self.voiceForSpeaker(turn.speaker, settings: settings)
                    do {
                        self.isSynthesizingTurn = true
                        let audio = try await HippoTTSService.shared.synthesize(
                            text: turn.text,
                            voice: voice,
                            language: lang,
                            modelID: settings.ttsModelID,
                            speed: settings.ttsSpeed,
                            settings: settings,
                            autoUnloadAfter: false
                        )
                        self.isSynthesizingTurn = false
                        guard !Task.isCancelled else { break }
                        await self.playBufferAndWait(audio)
                        if idx + 1 < script.turns.count {
                            try? await Task.sleep(nanoseconds: 350_000_000)
                        }
                    } catch is CancellationError {
                        break
                    } catch {
                        self.isSynthesizingTurn = false
                        self.playbackError = error.localizedDescription
                        // Fall back cleanly to system voice for remaining turns
                        self.speakSystemTurn(at: idx)
                        return
                    }
                }
                self.isSynthesizingTurn = false
                self.isPlaying = false
                self.isPaused = false
                if settings.unloadTTSImmediately {
                    await HippoTTSService.shared.unload()
                }
            }
        } else {
            speakSystemTurn(at: startIndex)
        }
    }

    private func speakSystemTurn(at index: Int) {
        guard let script, script.turns.indices.contains(index) else {
            isPlaying = false
            isPaused = false
            return
        }
        currentTurnIndex = index
        isPlaying = true
        isPaused = false
        isSpeakingInterruption = false
        let turn = script.turns[index]
        let normalized = SpeechTextNormalizer.normalize(turn.text, language: resolvedLanguage(activeSettings))
        speak(makeSystemUtterance(text: normalized, speaker: turn.speaker))
    }

    private func playBufferAndWait(_ audio: SynthesizedAudio) async {
        guard !audio.samples.isEmpty, audio.sampleRate > 0 else { return }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(audio.sampleRate), channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.samples.count)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(audio.samples.count)
        if let ch = buffer.floatChannelData?[0] {
            audio.samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { ch.update(from: base, count: audio.samples.count) }
            }
        }

        stopAudioEngine()
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        if Self.isSilent { engine.mainMixerNode.outputVolume = 0 }
        do {
            try engine.start()
        } catch {
            playbackError = error.localizedDescription
            return
        }
        self.audioEngine = engine
        self.playerNode = node

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let resumed = LockedFlag()
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                if resumed.testAndSet() {
                    cont.resume()
                }
            }
            node.play()
        }
        stopAudioEngine()
    }

    /// Automated runs (`HIPPO_SILENT`) go through the whole playback without a sound.
    private static let isSilent = ProcessInfo.processInfo.environment["HIPPO_SILENT"] == "1"

    private func speak(_ utterance: AVSpeechUtterance) {
        if Self.isSilent { utterance.volume = 0 }
        synthesizer.speak(utterance)
    }

    private func stopAudioEngine() {
        playerNode?.stop()
        audioEngine?.stop()
        playerNode = nil
        audioEngine = nil
    }

    private func makeSystemUtterance(text: String, speaker: String) -> AVSpeechUtterance {
        let utt = AVSpeechUtterance(string: text)
        utt.rate = max(0.35, min(0.68, speechRate))
        let lang = resolvedLanguage(activeSettings)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) }
        if speaker.localizedCaseInsensitiveContains("B"), voices.count >= 2 {
            utt.voice = voices[1]
            utt.pitchMultiplier = 1.05
        } else {
            utt.voice = voices.first ?? AVSpeechSynthesisVoice(language: lang == "en" ? "en-US" : "de-DE")
            utt.pitchMultiplier = 0.98
        }
        return utt
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if isSpeakingInterruption {
            isSpeakingInterruption = false
            isPlaying = false
            isPaused = false
            return
        }
        guard isPlaying, !isPaused, let script else { return }
        let next = currentTurnIndex + 1
        if next < script.turns.count {
            speakSystemTurn(at: next)
        } else {
            isPlaying = false
            isPaused = false
        }
    }

    // MARK: - Local Microphone Recording + Hippo ASR Transcription + Glossary Correction

    public func startVoiceRecording() {
        guard !isRecordingVoice else { return }
        pauseForInterruption()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-voice-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let rec = try AVAudioRecorder(url: url, settings: settings)
            rec.prepareToRecord()
            if rec.record() {
                recorder = rec
                recordingURL = url
                isRecordingVoice = true
                voiceStatusText = "Aufnahme läuft …".flowLocalized
            } else {
                voiceStatusText = "Mikrofon konnte nicht gestartet werden".flowLocalized
            }
        } catch {
            voiceStatusText = error.localizedDescription
        }
    }

    public func stopAndTranscribeVoice(settings: HippoSettings, glossaryTerms: [String] = []) async -> String? {
        guard isRecordingVoice else { return nil }
        recorder?.stop()
        recorder = nil
        isRecordingVoice = false
        guard let url = recordingURL else { return nil }
        recordingURL = nil
        defer { try? FileManager.default.removeItem(at: url) }

        isTranscribingVoice = true
        voiceStatusText = "Transkribiere lokal …".flowLocalized
        defer {
            isTranscribingVoice = false
            voiceStatusText = ""
        }
        do {
            let lang: String? = settings.contentLanguage == .mixed ? nil : settings.contentLanguage.rawValue
            let output = try await AudioTranscriptionService.shared.transcribe(
                fileURL: url,
                documentID: "voice-input",
                title: "Spracheingabe",
                modelID: settings.transcriptionModelID,
                language: lang,
                autoUnloadAfter: settings.unloadTranscriberImmediately
            )
            let rawText = output.transcript.segments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { return nil }
            return glossaryTerms.isEmpty ? rawText : TranscriptGlossaryCorrector.correct(rawText, glossaryTerms: glossaryTerms)
        } catch {
            voiceStatusText = error.localizedDescription
            return nil
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func testAndSet() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}

/// Lets a system voice speak into memory instead of the loudspeaker.
@MainActor
private enum SystemVoiceRecorder {
    static func record(_ utterance: AVSpeechUtterance) async throws -> (samples: [Float], sampleRate: Double) {
        let synthesizer = AVSpeechSynthesizer(), collector = Collector()
        synthesizer.write(utterance) { collector.add($0) }
        // An empty buffer marks the end; a voice that has been removed never sends one.
        let deadline = ContinuousClock.now + .seconds(120)
        while !collector.isFinished {
            guard ContinuousClock.now < deadline else { throw CocoaError(.featureUnsupported) }
            try await Task.sleep(for: .milliseconds(30))
        }
        return try withExtendedLifetime(synthesizer) { try collector.result() }
    }

    /// The buffers arrive on a queue of the system.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [Float] = [], sampleRate = 0.0, finished = false

        var isFinished: Bool { lock.withLock { finished } }

        func add(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            lock.withLock {
                let count = Int(pcm.frameLength)
                guard count > 0 else { finished = true; return }
                sampleRate = pcm.format.sampleRate
                if let data = pcm.floatChannelData?[0] {
                    samples.append(contentsOf: UnsafeBufferPointer(start: data, count: count))
                } else if let data = pcm.int16ChannelData?[0] {
                    samples.append(contentsOf: UnsafeBufferPointer(start: data, count: count).map { Float($0) / 32_768 })
                }
            }
        }

        func result() throws -> (samples: [Float], sampleRate: Double) {
            try lock.withLock {
                guard !samples.isEmpty, sampleRate > 0 else { throw CocoaError(.featureUnsupported) }
                return (samples, sampleRate)
            }
        }
    }
}
