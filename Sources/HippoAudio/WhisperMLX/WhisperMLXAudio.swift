import Foundation
import MLX
import MLXFFT

/// OpenAI Whisper log-mel frontend (`whisper.audio.log_mel_spectrogram`):
/// periodic Hann window, reflect-padded 400-point STFT, hop 160, Slaney
/// filterbank, log10 with an 8-decade floor, `(x + 4) / 4`.
public final class WhisperMLXAudio: @unchecked Sendable {
    public static let sampleRate = 16_000
    public static let nFFT = 400
    public static let hopLength = 160
    /// Samples and mel frames of one 30 s decoder window.
    public static let windowSamples = 30 * sampleRate
    public static let windowFrames = windowSamples / hopLength

    public let melBins: Int
    private let window: MLXArray
    private let filters: MLXArray

    public init(melBins: Int = 128) {
        self.melBins = melBins
        let n = Self.nFFT
        window = MLXArray((0 ..< n).map { 0.5 * (1 - cos(2 * Float.pi * Float($0) / Float(n))) })
        filters = Self.slaneyFilters(nFFT: n, melBins: melBins)
    }

    /// `[frames, melBins]` float32 log-mel of `samples` followed by 30 s of silence,
    /// as in `whisper.transcribe` (the floor uses the maximum over the whole input).
    public func logMel(_ samples: [Float], padSeconds: Int = 30) -> MLXArray {
        var audio = samples
        audio.append(contentsOf: repeatElement(0, count: padSeconds * Self.sampleRate))
        let pad = Self.nFFT / 2
        // Reflect padding (numpy "reflect": the edge sample is not repeated).
        let reflected = (1 ... pad).reversed().map { audio[$0] } + audio
            + (1 ... pad).map { audio[audio.count - 1 - $0] }
        let padded = MLXArray(reflected)
        let frameCount = 1 + (padded.dim(0) - Self.nFFT) / Self.hopLength
        let frames = asStrided(padded, [frameCount, Self.nFFT], strides: [Self.hopLength, 1], offset: 0)
        let spectrum = rfft(frames * window, axis: -1)
        // Whisper drops the last STFT frame.
        let power = MLX.abs(spectrum[0 ..< (frameCount - 1)]).square()
        var mel = MLX.matmul(power, filters)
        mel = MLX.log10(MLX.maximum(mel, MLXArray(Float(1e-10))))
        mel = MLX.maximum(mel, mel.max() - 8)
        return (mel + 4) / 4
    }

    /// Mel frames that hold real audio for `sampleCount` samples.
    public static func contentFrames(sampleCount: Int) -> Int {
        sampleCount / hopLength
    }

    /// librosa `mel(sr=16000, n_fft=400, n_mels=…, norm="slaney", htk=False)`, `[bins, mels]`.
    static func slaneyFilters(nFFT: Int, melBins: Int) -> MLXArray {
        let sampleRate = Float(Self.sampleRate)
        let frequencyBins = nFFT / 2 + 1
        let minMel = hzToMel(0)
        let maxMel = hzToMel(sampleRate / 2)
        let hzPoints = (0 ..< (melBins + 2)).map { melToHz(minMel + Float($0) * (maxMel - minMel) / Float(melBins + 1)) }
        var result = [Float](repeating: 0, count: frequencyBins * melBins)
        for bin in 0 ..< frequencyBins {
            let frequency = Float(bin) * sampleRate / Float(nFFT)
            for mel in 0 ..< melBins {
                let lower = hzPoints[mel], center = hzPoints[mel + 1], upper = hzPoints[mel + 2]
                let rising = (frequency - lower) / max(center - lower, 1e-12)
                let falling = (upper - frequency) / max(upper - center, 1e-12)
                result[bin * melBins + mel] = max(0, min(rising, falling)) * 2 / max(upper - lower, 1e-12)
            }
        }
        return MLXArray(result, [frequencyBins, melBins])
    }

    private static func hzToMel(_ hz: Float) -> Float {
        let spacing: Float = 200 / 3, minLogHz: Float = 1_000
        let logStep = log(Float(6.4)) / 27
        return hz >= minLogHz ? minLogHz / spacing + log(hz / minLogHz) / logStep : hz / spacing
    }

    private static func melToHz(_ mel: Float) -> Float {
        let spacing: Float = 200 / 3, minLogHz: Float = 1_000
        let minLogMel = minLogHz / spacing
        let logStep = log(Float(6.4)) / 27
        return mel >= minLogMel ? minLogHz * exp(logStep * (mel - minLogMel)) : spacing * mel
    }
}
