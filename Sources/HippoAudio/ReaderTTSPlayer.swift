import AVFoundation
import Foundation
import HippoCore

/// How far the reader computes speech ahead of the voice, by energy mode.
public struct TTSReadAheadPolicy: Equatable, Sendable {
    /// Sentences computed in advance.
    public let prefetchAhead: Int
    /// Finished sentences kept in memory for jumping back.
    public let retainBehind: Int
    /// Part of the current sentence that has to be spoken before the next ones are computed.
    public let prefetchTriggerRatio: Double
    /// Release the voice model as soon as reading stops.
    public let unloadImmediatelyOnStop: Bool

    public init(prefetchAhead: Int, retainBehind: Int, prefetchTriggerRatio: Double, unloadImmediatelyOnStop: Bool) {
        self.prefetchAhead = prefetchAhead
        self.retainBehind = retainBehind
        self.prefetchTriggerRatio = prefetchTriggerRatio
        self.unloadImmediatelyOnStop = unloadImmediatelyOnStop
    }

    public static func forMode(_ mode: HippoEnergyMode, onBattery: Bool) -> TTSReadAheadPolicy {
        switch mode {
        case .saver:
            // Only the current sentence, and one more shortly before it ends.
            return .init(prefetchAhead: 1, retainBehind: 0, prefetchTriggerRatio: 0.70, unloadImmediatelyOnStop: true)
        case .balanced:
            return .init(prefetchAhead: 3, retainBehind: 2, prefetchTriggerRatio: 0.25, unloadImmediatelyOnStop: onBattery)
        case .maximum:
            // About a page around the voice: jumping back and forth never waits.
            return .init(prefetchAhead: 8, retainBehind: 6, prefetchTriggerRatio: 0, unloadImmediatelyOnStop: false)
        case .auto:
            return forMode(onBattery ? .saver : .maximum, onBattery: onBattery)
        }
    }

    /// Sentences that stay in memory while `index` is spoken.
    public func window(around index: Int, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let lower = max(0, min(index - retainBehind, count))
        return lower..<max(lower, min(count, index + prefetchAhead + 1))
    }

    /// Sentences to compute next, in the order they are needed.
    public func missing(around index: Int, count: Int, buffered: Set<Int>) -> [Int] {
        guard index < count else { return [] }
        return (index..<window(around: index, count: count).upperBound).filter { !buffered.contains($0) }
    }
}

/// One sentence with its place in the document.
public struct ReaderSentence: Equatable, Identifiable, Sendable {
    public var id: String { "\(page):\(range.location)" }
    public var text: String
    public var page: Int
    /// UTF-16 range in the text of the page.
    public var range: NSRange

    public init(text: String, page: Int, range: NSRange) {
        self.text = text
        self.page = page
        self.range = range
    }
}

/// Plays one computed sentence at a time. Replaced by a silent one in tests.
@MainActor
public protocol ReaderSpeechOutput: AnyObject {
    /// Returns when the sentence has been played or stopped.
    func play(_ audio: SynthesizedAudio, rate: Double) async
    func pause()
    func resume()
    func setRate(_ rate: Double)
    func setVolume(_ volume: Float)
    func stop()
}

/// Reads a document aloud, sentence by sentence, with a small sliding buffer of computed speech.
@MainActor
@Observable
public final class ReaderTTSPlayer: NSObject {
    public enum State: Equatable, Sendable { case stopped, preparing, playing, paused }

    public typealias Synthesis = @Sendable (_ text: String, _ language: String, _ settings: HippoSettings) async throws -> SynthesizedAudio

    public private(set) var state: State = .stopped
    public private(set) var sentences: [ReaderSentence] = []
    public private(set) var index = 0
    /// Part of the sentence being spoken right now (system voices only), UTF-16 in the sentence text.
    public private(set) var spokenRange: NSRange?
    public private(set) var bufferedAhead = 0
    public private(set) var policy = TTSReadAheadPolicy.forMode(.balanced, onBattery: false)
    public private(set) var errorText: String?
    public var speed: Double = 1.0 {
        didSet {
            guard speed != oldValue else { return }
            output.setRate(speed)
            if usesSystemVoice, state == .playing { restartCurrent() }
        }
    }

    /// 0…1
    public var volume: Float = 1 {
        didSet { output.setVolume(volume) }
    }

    /// Called when a sentence starts (mark it, turn the page).
    @ObservationIgnored public var onSentence: ((ReaderSentence) -> Void)?
    /// Delivers what comes after the last sentence, usually the next page; nil ends the reading.
    @ObservationIgnored public var nextSentences: (() -> [ReaderSentence]?)?
    /// The engine failed; reading has stopped.
    @ObservationIgnored public var onFailure: ((String) -> Void)?

    @ObservationIgnored private let output: ReaderSpeechOutput
    @ObservationIgnored private let synthesis: Synthesis
    @ObservationIgnored private let unloadEngine: @Sendable () async -> Void
    @ObservationIgnored private let isOnBattery: () -> Bool
    @ObservationIgnored private let isUnderPressure: () -> Bool
    @ObservationIgnored private var settings = HippoSettings()
    @ObservationIgnored private var language = "de"
    @ObservationIgnored private var buffer: [Int: SynthesizedAudio] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var prefetch: Task<Void, Never>?
    @ObservationIgnored private var computing: [Int: Task<SynthesizedAudio, Error>] = [:]
    @ObservationIgnored private var idleUnload: Task<Void, Never>?
    /// The model is being released right now; a new start has to wait for it, or it would lose the model halfway.
    @ObservationIgnored private var unloading: Task<Void, Never>?
    @ObservationIgnored private var pressureSource: DispatchSourceMemoryPressure?
    /// Rises with every jump, so that results for the previous position are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private lazy var systemVoice = AVSpeechSynthesizer()
    @ObservationIgnored private var utteranceEnd: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var pauseEnd: CheckedContinuation<Void, Never>?

    /// Without a chosen voice model the voices of macOS read; they need no extra memory.
    public static let systemVoiceModelID = "tts-apple-system"
    static let idleUnloadSeconds = 180.0

    public init(
        output: ReaderSpeechOutput? = nil,
        synthesis: Synthesis? = nil,
        unloadEngine: @escaping @Sendable () async -> Void = { await HippoTTSService.shared.unload() },
        isOnBattery: @escaping () -> Bool = { PowerManager.shared.isOnBattery() },
        isUnderPressure: @escaping () -> Bool = { false }
    ) {
        self.output = output ?? AudioEngineSpeechOutput()
        self.synthesis = synthesis ?? { text, language, settings in
            try await HippoTTSService.shared.synthesize(
                text: text, voice: settings.ttsVoiceHostA, language: language, modelID: settings.ttsModelID, speed: 1, settings: settings
            )
        }
        self.unloadEngine = unloadEngine
        self.isOnBattery = isOnBattery
        self.isUnderPressure = isUnderPressure
        super.init()
    }

    public var isActive: Bool { state != .stopped }
    public var current: ReaderSentence? { sentences.indices.contains(index) ? sentences[index] : nil }
    private var usesSystemVoice: Bool { settings.ttsModelID == Self.systemVoiceModelID || settings.ttsModelID.isEmpty }

    // MARK: Control

    public func start(_ new: [ReaderSentence], at position: Int = 0, language: String, settings: HippoSettings) {
        halt()
        guard !new.isEmpty else { return }
        self.settings = settings
        self.language = language
        sentences = new
        index = max(0, min(position, new.count - 1))
        errorText = nil
        idleUnload?.cancel()
        watchMemoryPressure()
        run()
    }

    public func pause() {
        guard state == .playing || state == .preparing else { return }
        state = .paused
        if usesSystemVoice { systemVoice.pauseSpeaking(at: .word) } else { output.pause() }
    }

    public func resume() {
        guard state == .paused else { return }
        state = .playing
        if pauseEnd != nil {
            // Paused before the sentence began.
            finishPause()
        } else if usesSystemVoice {
            if !systemVoice.continueSpeaking() { restartCurrent() }
        } else {
            output.resume()
        }
    }

    public func toggle() { state == .paused ? resume() : pause() }
    public func next() { jump(to: index + 1) }
    public func previous() { jump(to: index - 1) }

    public func jump(to position: Int) {
        guard isActive, sentences.indices.contains(position) else { return }
        interrupt()
        index = position
        run()
    }

    public func stop() {
        guard isActive || !buffer.isEmpty else { return }
        halt()
        sentences = []
        index = 0
        pressureSource?.cancel()
        pressureSource = nil
        guard !usesSystemVoice else { return }
        let unloadEngine = unloadEngine
        if policy.unloadImmediatelyOnStop {
            unloading = Task { await unloadEngine() }
        } else {
            // The model stays ready for a moment, but never for good.
            idleUnload = Task {
                try? await Task.sleep(for: .seconds(Self.idleUnloadSeconds))
                if !Task.isCancelled { await unloadEngine() }
            }
        }
    }

    /// Voice or engine changed while reading: go on with the new one from the current sentence.
    public func apply(settings new: HippoSettings) {
        guard new.ttsModelID != settings.ttsModelID || new.ttsVoiceHostA != settings.ttsVoiceHostA
            || new.readerSystemVoiceID != settings.readerSystemVoiceID || new.energyMode != settings.energyMode else { return }
        let voiceChanged = new.ttsModelID != settings.ttsModelID || new.ttsVoiceHostA != settings.ttsVoiceHostA
            || new.readerSystemVoiceID != settings.readerSystemVoiceID
        if voiceChanged { interrupt() }
        settings = new
        if voiceChanged {
            buffer.removeAll()
            if isActive { run() }
        }
    }

    /// Computed speech is only a convenience: under memory pressure it goes first.
    public func dropBuffer() {
        buffer = buffer.filter { $0.key == index }
        updateBufferedCount()
    }

    // MARK: Reading

    private func halt() {
        interrupt()
        buffer.removeAll()
        bufferedAhead = 0
        spokenRange = nil
        state = .stopped
    }

    private func interrupt() {
        generation += 1
        loop?.cancel()
        prefetch?.cancel()
        computing.values.forEach { $0.cancel() }
        computing.removeAll()
        output.stop()
        if systemVoice.isSpeaking || systemVoice.isPaused { systemVoice.stopSpeaking(at: .immediate) }
        finishUtterance()
        finishPause()
        spokenRange = nil
    }

    private func restartCurrent() {
        interrupt()
        run()
    }

    private func run() {
        generation += 1
        let generation = generation
        state = usesSystemVoice || buffer[index] != nil ? .playing : .preparing
        loop = Task { [weak self] in await self?.read(generation) }
    }

    private func read(_ generation: Int) async {
        while !Task.isCancelled, generation == self.generation {
            if index >= sentences.count {
                guard let more = nextSentences?(), !more.isEmpty else { return stop() }
                // Only what can still be reached by jumping back stays in the list.
                sentences = more
                index = 0
                buffer.removeAll()
            }
            policy = .forMode(settings.energyMode, onBattery: isOnBattery())
            let sentence = sentences[index]
            onSentence?(sentence)
            if usesSystemVoice {
                await waitWhilePaused()
                guard generation == self.generation else { return }
                state = .playing
                await speakWithSystemVoice(sentence.text)
            } else {
                if buffer[index] == nil, state != .paused { state = .preparing }
                if let unloading {
                    await unloading.value
                    self.unloading = nil
                }
                guard generation == self.generation else { return }
                do {
                    let audio = try await audio(for: index)
                    await waitWhilePaused()
                    guard generation == self.generation else { return }
                    state = .playing
                    startPrefetch(after: audio, generation: generation)
                    await output.play(audio, rate: speed)
                } catch is CancellationError {
                    return
                } catch {
                    guard generation == self.generation else { return }
                    let message = error.localizedDescription
                    errorText = message
                    stop()
                    onFailure?(message)
                    return
                }
            }
            guard generation == self.generation, !Task.isCancelled else { return }
            prefetch?.cancel()
            index += 1
            trimBuffer()
        }
    }

    private func audio(for position: Int) async throws -> SynthesizedAudio {
        if let ready = buffer[position] { return ready }
        if let running = computing[position] { return try await running.value }
        let text = sentences[position].text
        let generation = generation
        // The task stores its own result: whoever waits for it finds it in the buffer, and it is kept even when the
        // request for it has been replaced in the meantime.
        let task = Task { @MainActor [weak self, synthesis, language, settings] in
            let result: Result<SynthesizedAudio, Error>
            do { result = .success(try await synthesis(text, language, settings)) } catch { result = .failure(error) }
            guard let self, generation == self.generation else { throw CancellationError() }
            computing[position] = nil
            let audio = try result.get()
            buffer[position] = audio
            updateBufferedCount()
            return audio
        }
        computing[position] = task
        return try await task.value
    }

    /// Computes the following sentences one after the other once enough of the current one has been spoken.
    private func startPrefetch(after audio: SynthesizedAudio, generation: Int) {
        prefetch?.cancel()
        let position = index
        let wait = audio.durationSeconds * policy.prefetchTriggerRatio / max(0.5, speed)
        prefetch = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            while !Task.isCancelled {
                guard let self, generation == self.generation, position == self.index, !self.isUnderPressure() else { return }
                guard let next = self.policy.missing(around: position, count: self.sentences.count, buffered: Set(self.buffer.keys)).first,
                      (try? await self.audio(for: next)) != nil else { return }
            }
        }
    }

    private func trimBuffer() {
        let window = policy.window(around: index, count: sentences.count)
        buffer = buffer.filter { window.contains($0.key) }
        updateBufferedCount()
    }

    private func updateBufferedCount() { bufferedAhead = buffer.keys.filter { $0 > index }.count }

    /// Indices in memory (tests).
    var bufferedIndices: Set<Int> { Set(buffer.keys) }

    private func watchMemoryPressure() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.dropBuffer() } }
        source.resume()
        pressureSource = source
    }

    // MARK: System voice

    private func speakWithSystemVoice(_ text: String) async {
        let utterance = AVSpeechUtterance(string: SpeechTextNormalizer.normalize(text, language: language))
        utterance.rate = Float(max(0.1, min(0.68, 0.5 * (0.55 + 0.45 * speed))))
        utterance.volume = volume
        utterance.voice = Self.systemVoice(id: settings.readerSystemVoiceID, language: language)
        systemVoice.delegate = self
        await withCheckedContinuation { continuation in
            utteranceEnd = continuation
            systemVoice.speak(utterance)
        }
    }

    private func waitWhilePaused() async {
        guard state == .paused else { return }
        await withCheckedContinuation { pauseEnd = $0 }
    }

    private func finishPause() {
        pauseEnd?.resume()
        pauseEnd = nil
    }

    private func finishUtterance() {
        utteranceEnd?.resume()
        utteranceEnd = nil
    }

    /// The chosen voice when it speaks the language of the text, else the best installed one.
    public static func systemVoice(id: String, language: String) -> AVSpeechSynthesisVoice? {
        if let chosen = AVSpeechSynthesisVoice(identifier: id), chosen.language.hasPrefix(language) { return chosen }
        return systemVoices(language: language).first ?? AVSpeechSynthesisVoice(language: language == "en" ? "en-US" : "de-DE")
    }

    /// Installed voices of a language, best quality first, without the joke voices.
    public static func systemVoices(language: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }
}

extension ReaderTTSPlayer: @preconcurrency AVSpeechSynthesizerDelegate {
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finishUtterance() }
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {}
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        spokenRange = characterRange
    }
}

/// Plays through the audio engine; the speed changes without a different pitch and without computing anything again.
@MainActor
final class AudioEngineSpeechOutput: ReaderSpeechOutput {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var format: AVAudioFormat?
    private var finished: CheckedContinuation<Void, Never>?
    private var playID = 0

    func play(_ audio: SynthesizedAudio, rate: Double) async {
        guard !audio.samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(audio.sampleRate), channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(audio.samples.count)
        audio.samples.withUnsafeBufferPointer { samples in
            buffer.floatChannelData?[0].update(from: samples.baseAddress!, count: samples.count)
        }
        guard prepare(format) else { return }
        pitch.rate = Float(rate)
        playID += 1
        let id = playID
        await withCheckedContinuation { continuation in
            finished = continuation
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                Task { @MainActor [weak self] in self?.complete(id) }
            }
            node.play()
        }
    }

    private func prepare(_ new: AVAudioFormat) -> Bool {
        if format != new {
            engine.stop()
            if format == nil {
                engine.attach(node)
                engine.attach(pitch)
            }
            engine.connect(node, to: pitch, format: new)
            engine.connect(pitch, to: engine.mainMixerNode, format: new)
            format = new
        }
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { return false }
        }
        return true
    }

    private func complete(_ id: Int) {
        guard id == playID else { return }
        finished?.resume()
        finished = nil
    }

    func pause() { node.pause() }
    func resume() { node.play() }
    func setRate(_ rate: Double) { pitch.rate = Float(rate) }
    func setVolume(_ volume: Float) { node.volume = volume }

    func stop() {
        playID += 1
        if format != nil { node.stop() }
        // A silent engine keeps the audio hardware awake.
        if engine.isRunning { engine.stop() }
        finished?.resume()
        finished = nil
    }
}
