import AVFoundation
import Foundation

/// Decodes any macOS-supported audio or video file (m4a, mp3, wav, aac, flac, mp4, mov, m4v …)
/// into 16 kHz mono Float32 PCM samples for local transcription and optional audio embeddings.
public enum AudioFileDecoder {
    public static let sampleRate: Double = 16_000

    public struct DecodedAudio: Sendable {
        public let samples: [Float]
        public let durationSeconds: Double
    }

    public enum DecodeError: LocalizedError {
        case unreadable(String)
        case noAudioTrack(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "Audio-/Videodatei konnte nicht gelesen werden: %@".localizedText(name)
            case .noAudioTrack(let name): return "Keine Audiospur in \(name) gefunden."
            }
        }
    }

    /// Loads `url` as 16 kHz mono Float32 PCM via AVAssetReader (handles both audio-only and video containers).
    public static func load16kMono(url: URL) async throws -> DecodedAudio {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else {
            throw DecodeError.noAudioTrack(url.lastPathComponent)
        }
        let durationCM = try await asset.load(.duration)
        let duration = durationCM.seconds.isFinite ? max(0, durationCM.seconds) : 0

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw DecodeError.unreadable(url.lastPathComponent)
        }
        reader.add(output)
        guard reader.startReading() else {
            throw DecodeError.unreadable(reader.error?.localizedDescription ?? url.lastPathComponent)
        }

        var samples: [Float] = []
        if duration > 0 {
            samples.reserveCapacity(Int(duration * sampleRate) + 4096)
        }
        while reader.status == .reading {
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length >= 4 else { continue }
            let floatCount = length / MemoryLayout<Float>.size
            let startIdx = samples.count
            samples.append(contentsOf: repeatElement(Float(0), count: floatCount))
            samples.withUnsafeMutableBytes { dst in
                let offset = startIdx * MemoryLayout<Float>.size
                if let base = dst.baseAddress?.advanced(by: offset) {
                    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: floatCount * MemoryLayout<Float>.size, destination: base)
                }
            }
        }
        if reader.status == .failed {
            throw DecodeError.unreadable(reader.error?.localizedDescription ?? url.lastPathComponent)
        }
        let actualDuration = samples.isEmpty ? duration : Double(samples.count) / sampleRate
        return DecodedAudio(samples: samples, durationSeconds: actualDuration)
    }

    /// Writes a slice of 16 kHz mono Float32 samples as 16-bit PCM WAV (used for direct audio embeddings).
    public static func writeWAV(samples: ArraySlice<Float>, to url: URL, sampleRate: Int = 16_000) throws {
        let count = samples.count
        let dataBytes = count * 2
        var header = Data(capacity: 44 + dataBytes)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        header.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36 + dataBytes))
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(UInt16(1)) // mono
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        header.append(contentsOf: "data".utf8)
        appendLE(UInt32(dataBytes))
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            appendLE(Int16((clamped * 32767.0).rounded()))
        }
        try header.write(to: url, options: .atomic)
    }
}
