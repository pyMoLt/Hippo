// Cohere Transcribe 2 Nano on the Neural Engine (Core AI, macOS 27).
//
// Host for the Core AI bundles in coder543's "Glade" format (`cohere-transcribe-coreai-v2`,
// Apache-2.0): Cohere's audio frontend, subsampling and encoder stages, cross projection and a
// greedy decoder loop over KV-cache buckets. The contract was worked out against the MLX
// reference (identical tokens): additive masks (0 / -inf), interleaved RoPE pairs (theta 10 000),
// and `decisions` = per 2048-token vocabulary shard its best logit, then its index.
// CoreAI is weak-linked; every declaration requires macOS 27.

import Accelerate
import CoreAI
import Foundation

@available(macOS 27.0, iOS 27.0, *)
public enum CohereCoreAIError: Error, LocalizedError {
    case missingFile(String)
    case missingFunction(String)
    case unsupportedPrompt(String)

    public var errorDescription: String? {
        switch self {
        case .missingFile(let name): "The Cohere Transcribe 2 (Core AI) bundle is missing \(name)."
        case .missingFunction(let name): "The Cohere Transcribe 2 (Core AI) bundle has no graph \(name)."
        case .unsupportedPrompt(let key): "Cohere Transcribe 2 (Core AI) has no prompt for \(key)."
        }
    }
}

// MARK: - NDArray helpers

@available(macOS 27.0, iOS 27.0, *)
private func fill(_ array: inout NDArray, _ values: [Float16]) {
    array.mutableView(as: Float16.self).withUnsafeMutablePointer { pointer, shape, strides in
        let rank = shape.count
        var dims = [Int](repeating: 0, count: rank), steps = [Int](repeating: 0, count: rank)
        var contiguous = true, expected = 1
        for d in stride(from: rank - 1, through: 0, by: -1) {
            dims[d] = shape[d]; steps[d] = strides[d]
            if steps[d] != expected && dims[d] > 1 { contiguous = false }
            expected *= dims[d]
        }
        if contiguous {
            values.withUnsafeBufferPointer { pointer.update(from: $0.baseAddress!, count: min($0.count, expected)) }
            return
        }
        var index = [Int](repeating: 0, count: rank)
        for value in values {
            var offset = 0
            for d in 0 ..< rank { offset += index[d] * steps[d] }
            pointer[offset] = value
            var d = rank - 1
            while d >= 0 { index[d] += 1; if index[d] < dims[d] { break }; index[d] = 0; d -= 1 }
        }
    }
}

@available(macOS 27.0, iOS 27.0, *)
private func read(_ array: NDArray) -> [Float16] {
    array.view(as: Float16.self).withUnsafePointer { pointer, shape, strides in
        let rank = shape.count
        var dims = [Int](repeating: 0, count: rank), steps = [Int](repeating: 0, count: rank)
        var total = 1, contiguous = true
        for d in stride(from: rank - 1, through: 0, by: -1) {
            dims[d] = shape[d]; steps[d] = strides[d]
            if steps[d] != total && dims[d] > 1 { contiguous = false }
            total *= dims[d]
        }
        if contiguous { return Array(UnsafeBufferPointer(start: pointer, count: total)) }
        var out = [Float16]()
        out.reserveCapacity(total)
        var index = [Int](repeating: 0, count: rank)
        for _ in 0 ..< total {
            var offset = 0
            for d in 0 ..< rank { offset += index[d] * steps[d] }
            out.append(pointer[offset])
            var d = rank - 1
            while d >= 0 { index[d] += 1; if index[d] < dims[d] { break }; index[d] = 0; d -= 1 }
        }
        return out
    }
}

@available(macOS 27.0, iOS 27.0, *)
private struct Graph {
    let function: InferenceFunction
    let descriptor: InferenceFunctionDescriptor

    init(_ model: AIModel, _ name: String) throws {
        guard let function = try model.loadFunction(named: name), let descriptor = model.functionDescriptor(for: name) else {
            throw CohereCoreAIError.missingFunction(name)
        }
        self.function = function
        self.descriptor = descriptor
    }

    func input(_ name: String) -> NDArray {
        guard case let .ndArray(d) = descriptor.inputDescriptor(of: name) else { preconditionFailure("input \(name)") }
        return NDArray(descriptor: d)
    }

    func output(_ name: String) -> NDArray {
        guard case let .ndArray(d) = descriptor.outputDescriptor(of: name) else { preconditionFailure("output \(name)") }
        return NDArray(descriptor: d)
    }
}

// MARK: - Model

@available(macOS 27.0, iOS 27.0, *)
public final class CohereTranscribe2CoreAIModel: @unchecked Sendable {
    static let frames = 3584, melBins = 128, nfft = 512, hop = 160, encoderFrames = 448

    private let embeddings: [Float]
    private let melFilter: [Float]
    private let window: [Float]
    private let prompts: [String: [Int]]
    private let pieces: [String]
    private let width: Int
    private let eos: Int
    private let buckets: [Int]
    private let selfChannels: Int
    private let subsampling: Graph
    private let encoders: [Graph]
    private let cross: Graph
    private var steps: [Int: Graph] = [:]

    /// The graph files of a bundle (for clearing the Core AI specialization cache).
    public static func graphURLs(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "aimodel" }
    }

    /// Loads and specializes the bundle for the Neural Engine (first time ~1 min, then cached).
    public init(bundleDirectory dir: URL) async throws {
        func data(_ name: String) throws -> Data {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { throw CohereCoreAIError.missingFile(name) }
            return try Data(contentsOf: url)
        }
        func floats(_ name: String) throws -> [Float] {
            try data(name).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        embeddings = try floats("embeddings.f32")
        melFilter = try floats("mel-filter.f32")
        window = try floats("window.f32")
        prompts = try JSONDecoder().decode([String: [Int]].self, from: data("prompts.json"))
        pieces = try JSONDecoder().decode([String].self, from: data("vocabulary.json"))
        let meta = try JSONSerialization.jsonObject(with: data("metadata.json")) as? [String: Any] ?? [:]
        let graph = try JSONSerialization.jsonObject(with: data("decoder-graph.json")) as? [String: Any] ?? [:]
        width = meta["decoder_width"] as? Int ?? 1024
        eos = meta["eos_id"] as? Int ?? 3
        buckets = graph["cache_buckets"] as? [Int] ?? [64, 256, 512]
        selfChannels = graph["self_cache_channels"] as? Int ?? 2048
        let stages = max(((meta["stage_boundaries"] as? [Int]) ?? []).count - 1, 1)

        let options = SpecializationOptions(preferredComputeUnitKind: .neuralEngine)
        func model(_ name: String) async throws -> AIModel {
            try await AIModel(contentsOf: dir.appendingPathComponent("\(name).aimodel"), options: options)
        }
        subsampling = try Graph(try await model("subsampling"), "frames_448")
        var stageGraphs: [Graph] = []
        for index in 0 ..< stages { stageGraphs.append(try Graph(try await model("encoder_\(index)"), "frames_448")) }
        encoders = stageGraphs
        cross = try Graph(try await model("decoder_cross"), "batch_1")
        let step = try await model("decoder_step")
        for bucket in buckets { steps[bucket] = try Graph(step, "batch_1_cache_\(bucket)") }
    }

    /// Transcribes 16 kHz mono audio in ≤ 35 s chunks; `mode` is "verbatim" or "clean",
    /// `language` an ISO code (nil = detect).
    public func transcribe(audio: [Float], language: String?, mode: String) async throws -> String {
        let key = "\(mode)/\(language ?? "auto")"
        guard let prompt = prompts[key] else { throw CohereCoreAIError.unsupportedPrompt(key) }
        var texts: [String] = []
        for range in Self.chunkRanges(audio) {
            let text = decode(try await transcribeChunk(Array(audio[range]), prompt: prompt))
            if !text.isEmpty { texts.append(text) }
        }
        return texts.joined(separator: ["ja", "zh"].contains(language ?? "") ? "" : " ")
    }

    // MARK: Chunk

    private static func length(_ n: Int) -> Int { (n - 1) / 2 + 1 }  // conv k3 s2 p1

    private static func mask(_ valid: Int, _ count: Int) -> [Float16] {
        (0 ..< count).map { $0 < valid ? 1 : 0 }
    }

    private func transcribeChunk(_ pcm: [Float], prompt: [Int], maxTokens: Int = 440) async throws -> [Int] {
        let (mel, validFrames) = features(pcm)
        let l1 = Self.length(max(validFrames, 1)), l2 = Self.length(l1), l3 = Self.length(l2)

        var melIn = subsampling.input("mel"); fill(&melIn, mel.map(Float16.init))
        var m1 = subsampling.input("mask1"); fill(&m1, Self.mask(l1, 1792))
        var m2 = subsampling.input("mask2"); fill(&m2, Self.mask(l2, 896))
        var m3 = subsampling.input("mask3"); fill(&m3, Self.mask(l3, Self.encoderFrames))
        var hidden = subsampling.output("hidden")
        var views = InferenceFunction.MutableViews(); views.insert(&hidden, for: "hidden")
        _ = try await subsampling.function.run(inputs: ["mel": melIn, "mask1": m1, "mask2": m2, "mask3": m3], outputViews: consume views)

        var valid = encoders[0].input("valid"); fill(&valid, Self.mask(l3, Self.encoderFrames))
        for encoder in encoders {
            var out = encoder.output("hidden")
            var stageViews = InferenceFunction.MutableViews(); stageViews.insert(&out, for: "hidden")
            _ = try await encoder.function.run(inputs: ["hidden": hidden, "valid": valid], outputViews: consume stageViews)
            hidden = out
        }

        var crossKeys = cross.output("keys"), crossValues = cross.output("values")
        var crossViews = InferenceFunction.MutableViews()
        crossViews.insert(&crossKeys, for: "keys"); crossViews.insert(&crossValues, for: "values")
        _ = try await cross.function.run(inputs: ["encoded": hidden], outputViews: consume crossViews)
        let crossMask: [Float16] = (0 ..< Self.encoderFrames).map { $0 < l3 ? 0 : -Float16.infinity }

        // Prompt prefill one token per step, then greedy; the self-attention cache
        // ping-pongs between two arrays per bucket.
        var bucket = buckets[0]
        var step = steps[bucket]!
        var keys = step.input("keys"), values = step.input("values")
        fill(&keys, [Float16](repeating: 0, count: selfChannels * bucket))
        fill(&values, [Float16](repeating: 0, count: selfChannels * bucket))
        var spareKeys = step.output("keys"), spareValues = step.output("values")
        var crossMaskIn = step.input("cross_mask"); fill(&crossMaskIn, crossMask)
        var tokens: [Int] = []
        var position = 0
        var next = prompt[0]
        while position < prompt.count + maxTokens {
            if position >= bucket {
                guard let grown = buckets.first(where: { $0 > position }) else { break }
                let oldKeys = read(keys), oldValues = read(values)
                var k = [Float16](repeating: 0, count: selfChannels * grown), v = k
                for c in 0 ..< selfChannels {
                    for t in 0 ..< bucket { k[c * grown + t] = oldKeys[c * bucket + t]; v[c * grown + t] = oldValues[c * bucket + t] }
                }
                bucket = grown
                step = steps[bucket]!
                keys = step.input("keys"); values = step.input("values")
                fill(&keys, k); fill(&values, v)
                spareKeys = step.output("keys"); spareValues = step.output("values")
                crossMaskIn = step.input("cross_mask"); fill(&crossMaskIn, crossMask)
            }
            var embedding = step.input("embedding")
            let row = next * width
            fill(&embedding, (0 ..< width).map { Float16(embeddings[row + $0]) })
            var write = step.input("write"); fill(&write, (0 ..< bucket).map { $0 == position ? 1 : 0 })
            var selfMask = step.input("self_mask"); fill(&selfMask, (0 ..< bucket).map { $0 <= position ? 0 : -Float16.infinity })
            var cos = step.input("rope_cos"), sin = step.input("rope_sin")
            var c = [Float16](repeating: 0, count: 64), s = c
            for i in 0 ..< 32 {
                let angle = Double(position) * pow(10_000, -Double(2 * i) / 64)
                c[2 * i] = Float16(Foundation.cos(angle)); c[2 * i + 1] = c[2 * i]
                s[2 * i] = Float16(Foundation.sin(angle)); s[2 * i + 1] = s[2 * i]
            }
            fill(&cos, c); fill(&sin, s)
            var decisions = step.output("decisions")
            var stepViews = InferenceFunction.MutableViews()
            stepViews.insert(&spareKeys, for: "keys"); stepViews.insert(&spareValues, for: "values")
            stepViews.insert(&decisions, for: "decisions")
            _ = try await step.function.run(
                inputs: ["embedding": embedding, "keys": keys, "values": values, "cross_keys": crossKeys, "cross_values": crossValues,
                         "write": write, "self_mask": selfMask, "cross_mask": crossMaskIn, "rope_cos": cos, "rope_sin": sin],
                outputViews: consume stepViews)
            swap(&keys, &spareKeys); swap(&values, &spareValues)
            position += 1
            if position < prompt.count { next = prompt[position]; continue }
            let token = Self.token(from: read(decisions))
            if token == eos || token < 0 { break }
            tokens.append(token)
            next = token
        }
        return tokens
    }

    /// `decisions`: [0..<n] each 2048-token shard's best logit, [n..<2n] its index in the shard.
    static func token(from d: [Float16]) -> Int {
        let shards = d.count / 2
        var best = 0
        for shard in 1 ..< shards where d[shard] > d[best] { best = shard }
        return best * 2048 + Int(d[shards + best])
    }

    // MARK: Frontend (Cohere: pre-emphasis, STFT 512/160, Slaney mel, log, per-feature MVN)

    private func features(_ pcm: [Float]) -> (mel: [Float], validFrames: Int) {
        let nfft = Self.nfft, hop = Self.hop, frames = Self.frames, bins = Self.melBins
        var x = pcm
        if x.count > 1 { for i in stride(from: x.count - 1, to: 0, by: -1) { x[i] -= 0.97 * x[i - 1] } }
        let padded = [Float](repeating: 0, count: nfft / 2) + x + [Float](repeating: 0, count: nfft / 2)
        let count = min(1 + (padded.count - nfft) / hop, frames)
        let validFrames = min(pcm.count / hop, count)
        var centered = [Float](repeating: 0, count: nfft)
        let left = (nfft - window.count) / 2
        for i in 0 ..< window.count { centered[left + i] = window[i] }

        let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nfft), .FORWARD)!
        defer { vDSP_DFT_DestroySetup(setup) }
        let spectrum = nfft / 2 + 1
        var powers = [Float](repeating: 0, count: spectrum * frames)
        var frame = [Float](repeating: 0, count: nfft)
        var re = [Float](repeating: 0, count: nfft / 2), im = re, outRe = re, outIm = re
        for t in 0 ..< count {
            for i in 0 ..< nfft { frame[i] = padded[t * hop + i] * centered[i] }
            for i in 0 ..< nfft / 2 { re[i] = frame[2 * i]; im[i] = frame[2 * i + 1] }
            vDSP_DFT_Execute(setup, re, im, &outRe, &outIm)
            // zrop output is scaled by 2; DC in re[0], Nyquist in im[0].
            let base = t * spectrum
            powers[base] = (outRe[0] / 2) * (outRe[0] / 2)
            powers[base + nfft / 2] = (outIm[0] / 2) * (outIm[0] / 2)
            for k in 1 ..< nfft / 2 { let r = outRe[k] / 2, m = outIm[k] / 2; powers[base + k] = r * r + m * m }
        }
        var mel = [Float](repeating: 0, count: bins * frames)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(bins), Int32(frames), Int32(spectrum),
                    1, melFilter, Int32(spectrum), powers, Int32(spectrum), 0, &mel, Int32(frames))
        for b in 0 ..< bins {
            let row = b * frames
            for t in 0 ..< count { mel[row + t] = log(mel[row + t] + 5.960464477539063e-08) }
            var mean: Float = 0
            for t in 0 ..< validFrames { mean += mel[row + t] }
            mean /= Float(max(validFrames, 1))
            var variance: Float = 0
            for t in 0 ..< validFrames { let d = mel[row + t] - mean; variance += d * d }
            let std = validFrames > 1 ? (variance / Float(validFrames - 1)).squareRoot() : 0
            for t in 0 ..< frames { mel[row + t] = t < validFrames ? (mel[row + t] - mean) / (std + 1e-5) : 0 }
        }
        return (mel, validFrames)
    }

    /// SentencePiece-style detokenization; special tokens are dropped.
    private func decode(_ ids: [Int]) -> String {
        var bytes: [UInt8] = []
        for id in ids where id >= 0 && id < pieces.count {
            let piece = pieces[id]
            if piece.hasPrefix("<|") || piece == "<unk>" || piece == "<pad>" { continue }
            if piece.count == 6, piece.hasPrefix("<0x"), let byte = UInt8(piece.dropFirst(3).prefix(2), radix: 16) {
                bytes.append(byte)
            } else {
                bytes.append(contentsOf: Array(piece.replacingOccurrences(of: "\u{2581}", with: " ").utf8))
            }
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// ≤ 35 s chunks; a cut falls on the quietest 100 ms window in the chunk's last 5 s.
    static func chunkRanges(_ audio: [Float]) -> [Range<Int>] {
        let chunk = 35 * 16_000, search = 5 * 16_000, size = 1_600
        var ranges: [Range<Int>] = []
        var position = 0
        while position < audio.count {
            var end = min(position + chunk, audio.count)
            if end < audio.count {
                var best = end - search, bestEnergy = Float.greatestFiniteMagnitude
                var index = end - search
                while index < end - size {
                    var energy: Float = 0
                    for i in index ..< index + size { energy += audio[i] * audio[i] }
                    if energy < bestEnergy { bestEnergy = energy; best = index }
                    index += size
                }
                end = best
            }
            ranges.append(position ..< end)
            position = end
        }
        return ranges
    }
}

/// Removes the Core AI specialization cache entry of one graph (when a model is deleted).
@available(macOS 27.0, iOS 27.0, *)
public enum CoreAICacheCleaner {
    public static func clear(_ graph: URL) throws {
        try AIModelCache.default.deleteEntries(for: graph)
    }
}
