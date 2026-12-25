// Cohere Transcribe 2 / Nano (model type `cohere_asr_v2`) on MLX.
// Ported from mlx-audio's `cohere_asr_v2` (MIT License, Copyright © 2026 Neywa Labs Inc.),
// itself adapted from the Apache-2.0 Transformers implementation. Module and weight names
// follow the MLX checkpoints (`mlx-community/cohere-transcribe-2.0[-nano]-8bit`).
// Word-timestamp heads are not ported; their weights are skipped when loading.

import Foundation
import MLX
import MLXFast
import MLXNN

// MARK: - Configuration

public struct CohereTranscribe2Config: Decodable, Sendable {
    public struct RoPE: Decodable, Sendable {
        let ropeTheta: Float
        enum CodingKeys: String, CodingKey { case ropeTheta = "rope_theta" }
    }

    public struct Encoder: Decodable, Sendable {
        let hiddenSize: Int
        let numHiddenLayers: Int
        let numAttentionHeads: Int
        let intermediateSize: Int
        let mlpBias: Bool
        let attentionBias: Bool
        let rmsNormEps: Float
        let ropeParameters: RoPE
        let convolutionBias: Bool
        let convKernelSize: Int
        let subsamplingFactor: Int
        let subsamplingConvChannels: Int
        let numMelBins: Int

        enum CodingKeys: String, CodingKey {
            case hiddenSize = "hidden_size", numHiddenLayers = "num_hidden_layers"
            case numAttentionHeads = "num_attention_heads", intermediateSize = "intermediate_size"
            case mlpBias = "mlp_bias", attentionBias = "attention_bias", rmsNormEps = "rms_norm_eps"
            case ropeParameters = "rope_parameters", convolutionBias = "convolution_bias"
            case convKernelSize = "conv_kernel_size", subsamplingFactor = "subsampling_factor"
            case subsamplingConvChannels = "subsampling_conv_channels", numMelBins = "num_mel_bins"
        }
    }

    public struct Decoder: Decodable, Sendable {
        let vocabSize: Int
        let hiddenSize: Int
        let numHiddenLayers: Int
        let numAttentionHeads: Int
        let numKeyValueHeads: Int
        let headDim: Int
        let intermediateSize: Int
        let rmsNormEps: Float
        let ropeParameters: RoPE
        let attentionBias: Bool
        let mlpBias: Bool
        let maxPositionEmbeddings: Int
        let encoderHiddenSize: Int

        enum CodingKeys: String, CodingKey {
            case vocabSize = "vocab_size", hiddenSize = "hidden_size", numHiddenLayers = "num_hidden_layers"
            case numAttentionHeads = "num_attention_heads", numKeyValueHeads = "num_key_value_heads"
            case headDim = "head_dim", intermediateSize = "intermediate_size", rmsNormEps = "rms_norm_eps"
            case ropeParameters = "rope_parameters", attentionBias = "attention_bias", mlpBias = "mlp_bias"
            case maxPositionEmbeddings = "max_position_embeddings", encoderHiddenSize = "encoder_hidden_size"
        }
    }

    public struct Quantization: Decodable, Sendable {
        let groupSize: Int
        let bits: Int
        enum CodingKeys: String, CodingKey { case groupSize = "group_size", bits }
    }

    public struct AlignmentHead: Decodable, Sendable {
        let wordTimestampLayer: Int
        let vocabSize: Int
        let wordBoundaryLayer: Int
        let hiddenSize: Int
        let kernelSize: Int
        let wordBoundaryDilations: [Int]

        enum CodingKeys: String, CodingKey {
            case wordTimestampLayer = "word_timestamp_layer"
            case vocabSize = "vocab_size"
            case wordBoundaryLayer = "word_boundary_layer"
            case hiddenSize = "hidden_size"
            case kernelSize = "kernel_size"
            case wordBoundaryDilations = "word_boundary_dilations"
        }
    }

    let modelType: String
    let encoder: Encoder
    let decoder: Decoder
    let eosTokenId: Int
    let decoderStartTokenId: Int
    let quantization: Quantization?
    let alignmentHead: AlignmentHead?

    enum CodingKeys: String, CodingKey {
        case modelType = "model_type", encoder = "encoder_config", decoder = "decoder_config"
        case eosTokenId = "eos_token_id", decoderStartTokenId = "decoder_start_token_id", quantization
        case alignmentHead = "alignment_head_config"
    }
}

public enum CohereTranscribe2Error: Error, LocalizedError {
    case incompatibleCheckpoint(String)
    case unsupportedLanguage(String)

    public var errorDescription: String? {
        switch self {
        case .incompatibleCheckpoint(let reason): "Incompatible Cohere Transcribe 2 checkpoint: \(reason)"
        case .unsupportedLanguage(let code): "Cohere Transcribe 2 does not support the language \(code)."
        }
    }
}

// MARK: - Building blocks

/// Additive mask (0 keep / -1e9 drop) from a boolean "valid" vector, shaped [batch, 1, 1, time].
private func additiveMask(_ valid: MLXArray, dtype: DType) -> MLXArray {
    MLX.where(valid, MLXArray(Float(0)), MLXArray(Float(-1e9))).asType(dtype).expandedDimensions(axes: [1, 2])
}

final class C2FeedForward: Module, UnaryLayer {
    @ModuleInfo(key: "gate_proj") var gate: Linear
    @ModuleInfo(key: "up_proj") var up: Linear
    @ModuleInfo(key: "down_proj") var down: Linear

    init(hidden: Int, intermediate: Int, bias: Bool) {
        _gate.wrappedValue = Linear(hidden, intermediate, bias: bias)
        _up.wrappedValue = Linear(hidden, intermediate, bias: bias)
        _down.wrappedValue = Linear(intermediate, hidden, bias: bias)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray { down(silu(gate(x)) * up(x)) }
}

/// Step-grown self-attention KV cache plus the cross-attention keys/values of one chunk.
/// Pre-allocates in 128-token blocks (matching `mlx-swift-lm`'s `KVCacheSimple`) to avoid
/// per-token `concatenated` reallocations and Metal buffer churn.
final class C2LayerCache {
    static let step = 128
    var keys: MLXArray?
    var values: MLXArray?
    var crossKeys: MLXArray?
    var crossValues: MLXArray?
    var offset = 0

    func update(keys newKeys: MLXArray, values newValues: MLXArray) -> (MLXArray, MLXArray) {
        let previous = offset
        let added = newKeys.dim(2)
        let needsGrow = keys == nil || (previous + added) > keys!.dim(2)
        if needsGrow {
            let step = Self.step
            let nSteps = (step + added - 1) / step
            let kAlloc = MLXArray.zeros([newKeys.dim(0), newKeys.dim(1), nSteps * step, newKeys.dim(3)], dtype: newKeys.dtype)
            let vAlloc = MLXArray.zeros([newValues.dim(0), newValues.dim(1), nSteps * step, newValues.dim(3)], dtype: newValues.dtype)
            if var currentK = keys, var currentV = values {
                if previous % step != 0 {
                    currentK = currentK[.ellipsis, ..<previous, 0...]
                    currentV = currentV[.ellipsis, ..<previous, 0...]
                }
                keys = concatenated([currentK, kAlloc], axis: 2)
                values = concatenated([currentV, vAlloc], axis: 2)
            } else {
                keys = kAlloc
                values = vAlloc
            }
        }
        offset += added
        keys?[.ellipsis, previous ..< offset, 0...] = newKeys
        values?[.ellipsis, previous ..< offset, 0...] = newValues
        return (keys![.ellipsis, ..<offset, 0...], values![.ellipsis, ..<offset, 0...])
    }
}

final class C2Attention: Module {
    let heads: Int
    let kvHeads: Int
    let headDim: Int
    let scale: Float
    let cross: Bool
    let rope: RoPE?

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "o_proj") var oProj: Linear
    @ModuleInfo(key: "q_norm") var qNorm: RMSNorm
    @ModuleInfo(key: "k_norm") var kNorm: RMSNorm

    init(hidden: Int, heads: Int, kvHeads: Int, headDim: Int, bias: Bool, outputBias: Bool, eps: Float, theta: Float, cross: Bool) {
        self.heads = heads
        self.kvHeads = kvHeads
        self.headDim = headDim
        self.scale = 1 / Float(headDim).squareRoot()
        self.cross = cross
        self.rope = cross ? nil : RoPE(dimensions: headDim, traditional: false, base: theta)
        _qProj.wrappedValue = Linear(hidden, heads * headDim, bias: bias)
        _kProj.wrappedValue = Linear(hidden, kvHeads * headDim, bias: bias)
        _vProj.wrappedValue = Linear(hidden, kvHeads * headDim, bias: bias)
        _oProj.wrappedValue = Linear(heads * headDim, hidden, bias: outputBias)
        _qNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: eps)
        _kNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: eps)
    }

    func callAsFunction(_ x: MLXArray, mask: MLXArray?, cache: C2LayerCache? = nil, memory: MLXArray? = nil) -> MLXArray {
        let b = x.dim(0), t = x.dim(1)
        var q = qNorm(qProj(x).reshaped(b, t, heads, headDim)).transposed(0, 2, 1, 3)
        var k: MLXArray
        var v: MLXArray
        if cross, let cachedKeys = cache?.crossKeys, let cachedValues = cache?.crossValues {
            k = cachedKeys
            v = cachedValues
        } else {
            let source = cross ? memory! : x
            k = kNorm(kProj(source).reshaped(b, -1, kvHeads, headDim)).transposed(0, 2, 1, 3)
            v = vProj(source).reshaped(b, -1, kvHeads, headDim).transposed(0, 2, 1, 3)
            if cross, let cache {
                cache.crossKeys = k
                cache.crossValues = v
            }
        }
        if let rope {
            let offset = cache?.offset ?? 0
            q = rope(q, offset: offset)
            k = rope(k, offset: offset)
            if let cache {
                (k, v) = cache.update(keys: k, values: v)
            }
        }
        let y = MLXFast.scaledDotProductAttention(
            queries: q, keys: k, values: v, scale: scale, mask: mask.map { .array($0) } ?? .none)
        return oProj(y.transposed(0, 2, 1, 3).reshaped(b, t, -1))
    }
}

final class C2Convolution: Module {
    @ModuleInfo(key: "pointwise_conv1") var pointwise1: Conv1d
    @ModuleInfo(key: "depthwise_conv") var depthwise: Conv1d
    @ModuleInfo(key: "norm") var norm: BatchNorm
    @ModuleInfo(key: "pointwise_conv2") var pointwise2: Conv1d

    init(hidden: Int, kernel: Int, bias: Bool) {
        _pointwise1.wrappedValue = Conv1d(inputChannels: hidden, outputChannels: 2 * hidden, kernelSize: 1, bias: bias)
        _depthwise.wrappedValue = Conv1d(
            inputChannels: hidden, outputChannels: hidden, kernelSize: kernel, padding: kernel / 2, groups: hidden, bias: bias)
        _norm.wrappedValue = BatchNorm(featureCount: hidden, eps: 1e-5)
        _pointwise2.wrappedValue = Conv1d(inputChannels: hidden, outputChannels: hidden, kernelSize: 1, bias: bias)
    }

    func callAsFunction(_ x: MLXArray, valid: MLXArray) -> MLXArray {
        let parts = split(pointwise1(x), parts: 2, axis: -1)
        var h = parts[0] * sigmoid(parts[1])
        h = h * valid.expandedDimensions(axis: -1).asType(h.dtype)
        return pointwise2(silu(norm(depthwise(h))))
    }
}

/// Three stride-2 stages (8× in time and frequency); weight keys `layers.0/2/3/5/6`
/// are mapped to `conv0/2/3/5/6` when loading (the SiLU layers in between have no weights).
final class C2Subsampler: Module {
    @ModuleInfo(key: "conv0") var conv0: Conv2d
    @ModuleInfo(key: "conv2") var conv2: Conv2d
    @ModuleInfo(key: "conv3") var conv3: Conv2d
    @ModuleInfo(key: "conv5") var conv5: Conv2d
    @ModuleInfo(key: "conv6") var conv6: Conv2d
    @ModuleInfo(key: "linear") var linear: Linear

    init(_ c: CohereTranscribe2Config.Encoder) {
        let d = c.subsamplingConvChannels
        _conv0.wrappedValue = Conv2d(inputChannels: 1, outputChannels: d, kernelSize: 3, stride: 2, padding: 1)
        _conv2.wrappedValue = Conv2d(inputChannels: d, outputChannels: d, kernelSize: 3, stride: 2, padding: 1, groups: d)
        _conv3.wrappedValue = Conv2d(inputChannels: d, outputChannels: d, kernelSize: 1)
        _conv5.wrappedValue = Conv2d(inputChannels: d, outputChannels: d, kernelSize: 3, stride: 2, padding: 1, groups: d)
        _conv6.wrappedValue = Conv2d(inputChannels: d, outputChannels: d, kernelSize: 1)
        _linear.wrappedValue = Linear(d * (c.numMelBins / c.subsamplingFactor), c.hiddenSize)
    }

    /// `features` [batch, time, mel]; returns [batch, time/8, hidden] and the new valid length.
    func callAsFunction(_ features: MLXArray, length: Int) -> (MLXArray, Int) {
        var length = length
        func masked(_ x: MLXArray) -> MLXArray {
            let valid = MLXArray(0 ..< x.dim(1)) .< length
            return x * valid.reshaped(1, -1, 1, 1).asType(x.dtype)
        }
        var x = features * (MLXArray(0 ..< features.dim(1)) .< length).reshaped(1, -1, 1).asType(features.dtype)
        x = x.expandedDimensions(axis: -1)
        length = (length - 1) / 2 + 1
        x = silu(masked(conv0(x)))
        length = (length - 1) / 2 + 1
        x = masked(conv2(x))
        x = silu(masked(conv3(x)))
        length = (length - 1) / 2 + 1
        x = masked(conv5(x))
        x = silu(masked(conv6(x)))
        // Channel-major flattening within each time step, as in PyTorch.
        x = x.transposed(0, 1, 3, 2).reshaped(x.dim(0), x.dim(1), -1)
        return (linear(x), length)
    }
}

final class C2EncoderLayer: Module {
    @ModuleInfo(key: "feed_forward1") var feedForward1: C2FeedForward
    @ModuleInfo(key: "feed_forward2") var feedForward2: C2FeedForward
    @ModuleInfo(key: "self_attn") var selfAttention: C2Attention
    @ModuleInfo(key: "conv") var convolution: C2Convolution
    @ModuleInfo(key: "norm_feed_forward1") var normFeedForward1: RMSNorm
    @ModuleInfo(key: "norm_feed_forward2") var normFeedForward2: RMSNorm
    @ModuleInfo(key: "norm_self_att") var normSelfAttention: RMSNorm
    @ModuleInfo(key: "norm_conv") var normConvolution: RMSNorm

    init(_ c: CohereTranscribe2Config.Encoder) {
        let h = c.hiddenSize
        _feedForward1.wrappedValue = C2FeedForward(hidden: h, intermediate: c.intermediateSize, bias: c.mlpBias)
        _feedForward2.wrappedValue = C2FeedForward(hidden: h, intermediate: c.intermediateSize, bias: c.mlpBias)
        _selfAttention.wrappedValue = C2Attention(
            hidden: h, heads: c.numAttentionHeads, kvHeads: c.numAttentionHeads, headDim: h / c.numAttentionHeads,
            bias: c.attentionBias, outputBias: true, eps: c.rmsNormEps, theta: c.ropeParameters.ropeTheta, cross: false)
        _convolution.wrappedValue = C2Convolution(hidden: h, kernel: c.convKernelSize, bias: c.convolutionBias)
        _normFeedForward1.wrappedValue = RMSNorm(dimensions: h, eps: c.rmsNormEps)
        _normFeedForward2.wrappedValue = RMSNorm(dimensions: h, eps: c.rmsNormEps)
        _normSelfAttention.wrappedValue = RMSNorm(dimensions: h, eps: c.rmsNormEps)
        _normConvolution.wrappedValue = RMSNorm(dimensions: h, eps: c.rmsNormEps)
    }

    func callAsFunction(_ x: MLXArray, valid: MLXArray, mask: MLXArray) -> MLXArray {
        var x = x + 0.5 * feedForward1(normFeedForward1(x))
        x = x + selfAttention(normSelfAttention(x), mask: mask)
        x = x + convolution(normConvolution(x), valid: valid)
        return x + 0.5 * feedForward2(normFeedForward2(x))
    }
}

final class C2Encoder: Module {
    @ModuleInfo(key: "subsampler") var subsampler: C2Subsampler
    @ModuleInfo(key: "layers") var layers: [C2EncoderLayer]
    @ModuleInfo(key: "out_norm") var outNorm: RMSNorm

    init(_ c: CohereTranscribe2Config.Encoder) {
        _subsampler.wrappedValue = C2Subsampler(c)
        _layers.wrappedValue = (0 ..< c.numHiddenLayers).map { _ in C2EncoderLayer(c) }
        _outNorm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
    }

    /// Returns encoded states [1, frames, hidden], the boolean valid vector [1, frames],
    /// and any requested intermediate encoder layer states (0-indexed).
    func callAsFunction(_ features: MLXArray, length: Int, captureLayers: Set<Int> = []) -> (MLXArray, MLXArray, [Int: MLXArray]) {
        var (x, frames) = subsampler(features, length: length)
        let valid = (MLXArray(0 ..< x.dim(1)) .< frames).reshaped(1, -1)
        let mask = additiveMask(valid, dtype: x.dtype)
        var captured: [Int: MLXArray] = [:]
        for (index, layer) in layers.enumerated() {
            x = layer(x, valid: valid, mask: mask)
            if captureLayers.contains(index) {
                captured[index] = x
            }
            eval(x)  // bounded graph per layer, as in the reference
        }
        frames = 0
        return (outNorm(x), valid, captured)
    }
}

final class C2DecoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttention: C2Attention
    @ModuleInfo(key: "encoder_attn") var encoderAttention: C2Attention
    @ModuleInfo(key: "mlp") var mlp: C2FeedForward
    @ModuleInfo(key: "input_layernorm") var inputNorm: RMSNorm
    @ModuleInfo(key: "post_attention_layernorm") var postAttentionNorm: RMSNorm
    @ModuleInfo(key: "final_layernorm") var finalNorm: RMSNorm

    init(_ c: CohereTranscribe2Config.Decoder) {
        let h = c.hiddenSize
        _selfAttention.wrappedValue = C2Attention(
            hidden: h, heads: c.numAttentionHeads, kvHeads: c.numKeyValueHeads, headDim: c.headDim,
            bias: c.attentionBias, outputBias: c.attentionBias, eps: c.rmsNormEps, theta: c.ropeParameters.ropeTheta, cross: false)
        _encoderAttention.wrappedValue = C2Attention(
            hidden: h, heads: c.numAttentionHeads, kvHeads: c.numAttentionHeads, headDim: c.headDim,
            bias: c.attentionBias, outputBias: c.attentionBias, eps: c.rmsNormEps, theta: c.ropeParameters.ropeTheta, cross: true)
        _mlp.wrappedValue = C2FeedForward(hidden: h, intermediate: c.intermediateSize, bias: c.mlpBias)
        _inputNorm.wrappedValue = RMSNorm(dimensions: h, eps: c.rmsNormEps)
        _postAttentionNorm.wrappedValue = RMSNorm(dimensions: h, eps: c.rmsNormEps)
        _finalNorm.wrappedValue = RMSNorm(dimensions: h, eps: c.rmsNormEps)
    }

    func callAsFunction(_ x: MLXArray, memory: MLXArray, selfMask: MLXArray?, crossMask: MLXArray, cache: C2LayerCache) -> MLXArray {
        var x = x + selfAttention(inputNorm(x), mask: selfMask, cache: cache)
        x = x + encoderAttention(postAttentionNorm(x), mask: crossMask, cache: cache, memory: memory)
        return x + mlp(finalNorm(x))
    }
}

final class C2Decoder: Module {
    @ModuleInfo(key: "embed_tokens") var embedTokens: Embedding
    @ModuleInfo(key: "layers") var layers: [C2DecoderLayer]
    @ModuleInfo(key: "norm") var norm: RMSNorm
    @ModuleInfo(key: "proj") var proj: Linear

    init(_ c: CohereTranscribe2Config.Decoder) {
        _embedTokens.wrappedValue = Embedding(embeddingCount: c.vocabSize, dimensions: c.hiddenSize)
        _layers.wrappedValue = (0 ..< c.numHiddenLayers).map { _ in C2DecoderLayer(c) }
        _norm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
        _proj.wrappedValue = Linear(c.encoderHiddenSize, c.hiddenSize, bias: false)
    }

    /// Logits of the last position (tied embeddings).
    func callAsFunction(_ ids: MLXArray, memory: MLXArray, crossMask: MLXArray, caches: [C2LayerCache]) -> MLXArray {
        var x = embedTokens(ids)
        let length = ids.dim(1)
        let selfMask: MLXArray? = length > 1
            ? MultiHeadAttention.createAdditiveCausalMask(length).asType(x.dtype) : nil
        for (layer, cache) in zip(layers, caches) {
            x = layer(x, memory: memory, selfMask: selfMask, crossMask: crossMask, cache: cache)
        }
        return embedTokens.asLinear(norm(x[0..., (length - 1)..., 0...]))
    }
}

final class C2Core: Module {
    @ModuleInfo(key: "encoder") var encoder: C2Encoder
    @ModuleInfo(key: "decoder") var decoder: C2Decoder

    init(_ config: CohereTranscribe2Config) {
        _encoder.wrappedValue = C2Encoder(config.encoder)
        _decoder.wrappedValue = C2Decoder(config.decoder)
    }
}

// MARK: - Tokenizer

/// BPE with byte fallback from `tokenizer.json`: encoding, decoding, and prompt tokens.
public struct CohereTranscribe2Tokenizer: Sendable {
    let pieces: [String]
    let special: Set<Int>
    let ids: [String: Int]
    let mergeRanks: [String: Int]

    init(directory: URL) throws {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("tokenizer.json")))
        guard let root = object as? [String: Any], let model = root["model"] as? [String: Any],
              let vocab = model["vocab"] as? [String: Int] else {
            throw CohereTranscribe2Error.incompatibleCheckpoint("tokenizer.json without a BPE vocabulary")
        }
        var ids = vocab
        var special = Set<Int>()
        for token in root["added_tokens"] as? [[String: Any]] ?? [] {
            if let content = token["content"] as? String, let id = token["id"] as? Int {
                ids[content] = id
                if (token["special"] as? Bool) ?? true {
                    special.insert(id)
                }
            }
        }
        var pieces = [String](repeating: "", count: (ids.values.max() ?? 0) + 1)
        for (piece, id) in ids { pieces[id] = piece }
        var mergeRanks: [String: Int] = [:]
        if let rawMerges = model["merges"] as? [[String]] {
            mergeRanks.reserveCapacity(rawMerges.count)
            for (rank, pair) in rawMerges.enumerated() where pair.count == 2 {
                mergeRanks["\(pair[0])\u{0000}\(pair[1])"] = rank
            }
        } else if let rawMergeStrings = model["merges"] as? [String] {
            mergeRanks.reserveCapacity(rawMergeStrings.count)
            for (rank, line) in rawMergeStrings.enumerated() {
                let parts = line.split(separator: " ", maxSplits: 1)
                if parts.count == 2 {
                    mergeRanks["\(parts[0])\u{0000}\(parts[1])"] = rank
                }
            }
        }
        self.pieces = pieces
        self.special = special
        self.ids = ids
        self.mergeRanks = mergeRanks
    }

    func id(_ token: String) throws -> Int {
        guard let id = ids[token] else { throw CohereTranscribe2Error.incompatibleCheckpoint("missing token \(token)") }
        return id
    }

    /// SentencePiece-style BPE encoding matching `tokenizer.json` (NFKC, prepend `▁`, space → `▁`, byte fallback).
    public func encode(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = "\u{2581}" + text.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: " ", with: "\u{2581}")
        var symbols: [String] = []
        symbols.reserveCapacity(normalized.count)
        for ch in normalized {
            let s = String(ch)
            if ids[s] != nil {
                symbols.append(s)
            } else {
                for byte in s.utf8 {
                    symbols.append(String(format: "<0x%02X>", byte))
                }
            }
        }
        guard symbols.count > 1 else { return symbols }
        while symbols.count > 1 {
            var bestRank = Int.max
            var bestIndex = -1
            for i in 0 ..< (symbols.count - 1) {
                if let rank = mergeRanks["\(symbols[i])\u{0000}\(symbols[i + 1])"], rank < bestRank {
                    bestRank = rank
                    bestIndex = i
                }
            }
            guard bestIndex >= 0 else { break }
            let merged = symbols[bestIndex] + symbols[bestIndex + 1]
            symbols[bestIndex] = merged
            symbols.remove(at: bestIndex + 1)
        }
        return symbols
    }

    public func decode(_ tokens: [Int]) -> String {
        decodeRaw(tokens.filter { !special.contains($0) }).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func decodeRaw(_ tokens: [Int]) -> String {
        var bytes: [UInt8] = []
        for token in tokens where token >= 0 && token < pieces.count {
            let piece = pieces[token]
            if piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">"), let byte = UInt8(piece.dropFirst(3).prefix(2), radix: 16) {
                bytes.append(byte)
            } else {
                bytes.append(contentsOf: Array(piece.replacingOccurrences(of: "\u{2581}", with: " ").utf8))
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Returns all non-special token IDs whose decoded text (after trimming spaces)
    /// consists exclusively of characters in `characters`, including byte-fallback tokens.
    public func tokenIDs(matchingCharacters characters: String) -> [Int] {
        let allowed = CharacterSet(charactersIn: characters)
        var matched: [Int] = []
        for id in 0 ..< pieces.count where !special.contains(id) {
            let decoded = decode([id])
            if !decoded.isEmpty, decoded.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
                matched.append(id)
            }
        }
        return matched
    }
}

// MARK: - Model

/// Transcript style of Cohere Transcribe 2: `verbatim` keeps fillers and repetitions, `clean` drops them.
public enum CohereTranscriptMode: String, Sendable {
    case verbatim
    case clean
}

/// Decoding controls for Cohere Transcribe 2 / Nano.
public struct CohereDecodingOptions: Sendable, Equatable {
    public var mode: CohereTranscriptMode
    /// `true` sends `<|pnc|>`, `false` sends `<|nopnc|>`.
    public var punctuationPrompt: Bool
    /// Optional ITN prompt token (`nil` omits it; `false` appends `<|noitn|>`, `true` appends `<|itn|>`).
    public var itnPrompt: Bool?
    /// Characters whose pure-punctuation tokens are masked out before greedy argMax.
    public var suppressedCharacters: String?
    /// Queue decoder step `t + 1` before reading token `t` back, so the GPU does not
    /// wait for the CPU between tokens. Same tokens, no extra memory.
    public var pipelinedDecode: Bool

    public init(
        mode: CohereTranscriptMode = .verbatim,
        punctuationPrompt: Bool = true,
        itnPrompt: Bool? = nil,
        suppressedCharacters: String? = nil,
        pipelinedDecode: Bool = true
    ) {
        self.mode = mode
        self.punctuationPrompt = punctuationPrompt
        self.itnPrompt = itnPrompt
        self.suppressedCharacters = suppressedCharacters
        self.pipelinedDecode = pipelinedDecode
    }
}

public final class CohereTranscribe2Model: Module, @unchecked Sendable {
    public static let supportedLanguages = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]
    public let config: CohereTranscribe2Config
    let tokenizer: CohereTranscribe2Tokenizer
    let frontend: CohereAudioFrontend
    private var cachedMaskKey: String?
    private var cachedLogitMask: MLXArray?
    private lazy var wordAligner = CohereWordAligner(tokenizer: tokenizer)

    @ModuleInfo(key: "model") var core: C2Core
    @ModuleInfo(key: "word_timestamp_head") var wordTimestampHead: Conv1d?
    @ModuleInfo(key: "word_boundary_head") var wordBoundaryHead: C2WordBoundaryHead?

    public var supportsWordTimestamps: Bool {
        config.alignmentHead != nil && wordTimestampHead != nil && wordBoundaryHead != nil
    }

    init(config: CohereTranscribe2Config, tokenizer: CohereTranscribe2Tokenizer) {
        self.config = config
        self.tokenizer = tokenizer
        self.frontend = CohereAudioFrontend(sampleRate: 16_000, melBins: config.encoder.numMelBins)
        _core.wrappedValue = C2Core(config)
        if let alignment = config.alignmentHead {
            _wordTimestampHead.wrappedValue = Conv1d(
                inputChannels: config.encoder.hiddenSize,
                outputChannels: alignment.vocabSize,
                kernelSize: 1
            )
            _wordBoundaryHead.wrappedValue = C2WordBoundaryHead(encoder: config.encoder, alignment: alignment)
        } else {
            _wordTimestampHead.wrappedValue = nil
            _wordBoundaryHead.wrappedValue = nil
        }
    }

    /// Decoder prompt: start token, context, transcript, punctuation, mode, language (`nil` = detect), optional ITN.
    public func promptTokens(
        language: String?,
        mode: CohereTranscriptMode,
        punctuationPrompt: Bool = true,
        itnPrompt: Bool? = nil
    ) throws -> [Int] {
        let languageToken: String
        if let language {
            guard Self.supportedLanguages.contains(language) else { throw CohereTranscribe2Error.unsupportedLanguage(language) }
            languageToken = "<|\(language)|>"
        } else {
            languageToken = "<|unklang|>"
        }
        var names = [
            "<|startofcontext|>",
            "<|startoftranscript|>",
            punctuationPrompt ? "<|pnc|>" : "<|nopnc|>",
            "<|\(mode.rawValue)|>",
            languageToken,
        ]
        if let itnPrompt {
            names.append(itnPrompt ? "<|itn|>" : "<|noitn|>")
        }
        return [config.decoderStartTokenId] + (try names.map { try tokenizer.id($0) })
    }

    /// Transcribes 16 kHz mono audio of any length in ≤ 35 s chunks cut at quiet points.
    public func transcribe(
        audio: [Float],
        language: String?,
        mode: CohereTranscriptMode = .verbatim,
        maxTokens: Int = 1_024
    ) throws -> String {
        try transcribe(audio: audio, language: language, options: CohereDecodingOptions(mode: mode), maxTokens: maxTokens)
    }

    /// Transcribes 16 kHz mono audio with explicit decoding options (prompt flags and optional logit mask).
    public func transcribe(
        audio: [Float],
        language: String?,
        options: CohereDecodingOptions,
        maxTokens: Int = 1_024
    ) throws -> String {
        try transcribeWithTimestamps(
            audio: audio,
            language: language,
            options: options,
            wordTimestamps: false,
            maxTokens: maxTokens
        ).text
    }

    /// Transcribes 16 kHz mono audio with optional sub-10 ms word timestamps via Cohere's
    /// CTC + boundary alignment heads.
    public func transcribeWithTimestamps(
        audio: [Float],
        language: String?,
        options: CohereDecodingOptions = CohereDecodingOptions(),
        wordTimestamps: Bool = true,
        maxTokens: Int = 1_024
    ) throws -> CohereTranscriptionResult {
        guard !audio.isEmpty else { return CohereTranscriptionResult(text: "") }
        let prompt = try promptTokens(
            language: language,
            mode: options.mode,
            punctuationPrompt: options.punctuationPrompt,
            itnPrompt: options.itnPrompt
        )
        let logitMask = logitMask(for: options.suppressedCharacters)
        let budget = min(maxTokens, config.decoder.maxPositionEmbeddings - prompt.count)
        let computeTimestamps = wordTimestamps && supportsWordTimestamps
        var texts: [String] = []
        var words: [CohereWordTiming] = []
        for range in Self.chunkRanges(audio) {
            let offsetSeconds = Double(range.lowerBound) / 16_000.0
            let chunk = autoreleasepool {
                transcribeChunk(
                    Array(audio[range]),
                    language: language,
                    prompt: prompt,
                    budget: budget,
                    logitMask: logitMask,
                    pipelined: options.pipelinedDecode,
                    wordTimestamps: computeTimestamps,
                    offsetSeconds: offsetSeconds
                )
            }
            if !chunk.text.isEmpty { texts.append(chunk.text) }
            if !chunk.words.isEmpty { words.append(contentsOf: chunk.words) }
            Memory.clearCache()
        }
        let text = texts.joined(separator: ["ja", "zh"].contains(language ?? "") ? "" : " ")
        return CohereTranscriptionResult(text: text, words: words)
    }

    private func logitMask(for suppressedCharacters: String?) -> MLXArray? {
        guard let suppressedCharacters, !suppressedCharacters.isEmpty else { return nil }
        if cachedMaskKey == suppressedCharacters, let cachedLogitMask { return cachedLogitMask }
        let ids = tokenizer.tokenIDs(matchingCharacters: suppressedCharacters)
        guard !ids.isEmpty else { return nil }
        let vocabSize = config.decoder.vocabSize
        var bias = [Float](repeating: 0, count: vocabSize)
        for id in ids where id >= 0 && id < vocabSize {
            bias[id] = -1e4
        }
        let dtype = core.decoder.norm.weight.dtype
        let mask = MLXArray(bias).asType(dtype).reshaped(1, 1, vocabSize)
        eval(mask)
        cachedMaskKey = suppressedCharacters
        cachedLogitMask = mask
        return mask
    }

    private func transcribeChunk(
        _ samples: [Float],
        language: String?,
        prompt: [Int],
        budget: Int,
        logitMask: MLXArray?,
        pipelined: Bool,
        wordTimestamps: Bool,
        offsetSeconds: Double
    ) -> CohereTranscriptionResult {
        let dtype = core.decoder.norm.weight.dtype
        let features = frontend.extract(samples).transposed(0, 2, 1).asType(dtype)  // [1, time, mel]
        let length = max(CohereAudioFrontend.normalizationFrameCount(sampleCount: samples.count), 1)
        let captureLayers: Set<Int>
        if wordTimestamps, let alignment = config.alignmentHead {
            captureLayers = [alignment.wordTimestampLayer, alignment.wordBoundaryLayer]
        } else {
            captureLayers = []
        }
        var captured: [Int: MLXArray]
        let text: String
        do {
            let (encoded, valid, capturedStates) = core.encoder(features, length: length, captureLayers: captureLayers)
            captured = capturedStates
            let memory = core.decoder.proj(encoded)
            let crossMask = additiveMask(valid, dtype: memory.dtype)
            eval(memory, crossMask)
            let caches = core.decoder.layers.map { _ in C2LayerCache() }
            let promptLogits = core.decoder(MLXArray(prompt.map(Int32.init)).reshaped(1, -1), memory: memory, crossMask: crossMask, caches: caches)
            let tokens = pipelined
                ? decodePipelined(promptLogits, budget: budget, logitMask: logitMask, memory: memory, crossMask: crossMask, caches: caches)
                : decodeSynchronous(promptLogits, budget: budget, logitMask: logitMask, memory: memory, crossMask: crossMask, caches: caches)
            text = tokenizer.decode(tokens)
        }
        // Decoder KV caches, `encoded`, `memory`, and `crossMask` are now released before alignment runs.
        guard wordTimestamps, !text.isEmpty,
              let alignment = config.alignmentHead,
              let timestampHead = wordTimestampHead,
              let boundaryHead = wordBoundaryHead,
              let tsStates = captured.removeValue(forKey: alignment.wordTimestampLayer),
              let bdStates = captured.removeValue(forKey: alignment.wordBoundaryLayer)
        else {
            return CohereTranscriptionResult(text: text)
        }

        let validEncFrames = min(bdStates.dim(1), (length + 7) / 8)
        let validMelFrames = min(features.dim(1), length)
        guard validEncFrames > 0, validMelFrames > 0 else {
            return CohereTranscriptionResult(text: text)
        }

        let ctcDType = timestampHead.weight.dtype
        let ctc = timestampHead(tsStates[0..., 0 ..< validEncFrames, 0...].asType(ctcDType))
        let boundary = boundaryHead(
            states: bdStates[0..., 0 ..< validEncFrames, 0...].asType(.float32),
            features: features[0..., 0 ..< validMelFrames, 0...].asType(.float32)
        )
        let words = wordAligner.align(
            text: text,
            language: language,
            ctcLogits: ctc,
            boundaryLogits: boundary,
            melFrameCount: validMelFrames,
            offsetSeconds: offsetSeconds
        )
        return CohereTranscriptionResult(text: text, words: words)
    }

    /// Greedy token of the last position as a lazy `[1, 1]` array (masked tokens never win).
    private func greedyToken(_ logits: MLXArray, logitMask: MLXArray?) -> MLXArray {
        (logitMask.map { logits + $0 } ?? logits).argMax(axis: -1)
    }

    /// Reference loop: each token is read back before the next step is built.
    private func decodeSynchronous(
        _ promptLogits: MLXArray, budget: Int, logitMask: MLXArray?,
        memory: MLXArray, crossMask: MLXArray, caches: [C2LayerCache]
    ) -> [Int] {
        var logits = promptLogits
        var tokens: [Int] = []
        for _ in 0 ..< max(budget, 0) {
            let token = greedyToken(logits, logitMask: logitMask).item(Int.self)
            if token == config.eosTokenId { break }
            tokens.append(token)
            logits = core.decoder(MLXArray([Int32(token)]).reshaped(1, 1), memory: memory, crossMask: crossMask, caches: caches)
        }
        return tokens
    }

    /// One-token lookahead (as in mlx-lm): step `t + 1` is queued with the still lazy
    /// token `t` as input, then token `t` is read while the GPU computes. At EOS the
    /// lookahead step is discarded with the chunk's caches.
    private func decodePipelined(
        _ promptLogits: MLXArray, budget: Int, logitMask: MLXArray?,
        memory: MLXArray, crossMask: MLXArray, caches: [C2LayerCache]
    ) -> [Int] {
        guard budget > 0 else { return [] }
        var current = greedyToken(promptLogits, logitMask: logitMask)
        asyncEval(current)
        var tokens: [Int] = []
        for step in 0 ..< budget {
            var next: MLXArray?
            if step + 1 < budget {
                let logits = core.decoder(current, memory: memory, crossMask: crossMask, caches: caches)
                let queued = greedyToken(logits, logitMask: logitMask)
                asyncEval(queued)
                next = queued
            }
            let token = current.item(Int.self)
            if token == config.eosTokenId { break }
            tokens.append(token)
            guard let next else { break }
            current = next
        }
        return tokens
    }

    /// ≤ 35 s chunks; a cut falls on the quietest 100 ms window in the chunk's last 5 s.
    static func chunkRanges(_ audio: [Float], sampleRate: Int = 16_000) -> [Range<Int>] {
        let chunk = 35 * sampleRate, search = 5 * sampleRate, window = 1_600
        var ranges: [Range<Int>] = []
        var position = 0
        while position < audio.count {
            var end = min(position + chunk, audio.count)
            if end < audio.count {
                var best = end - search, bestEnergy = Float.greatestFiniteMagnitude
                var index = end - search
                while index < end - window {
                    var energy: Float = 0
                    for i in index ..< index + window { energy += audio[i] * audio[i] }
                    if energy < bestEnergy { bestEnergy = energy; best = index }
                    index += window
                }
                end = best
            }
            ranges.append(position ..< end)
            position = end
        }
        return ranges
    }

    // MARK: Loading

    public static func fromDirectory(_ directory: URL) throws -> CohereTranscribe2Model {
        let config = try JSONDecoder().decode(CohereTranscribe2Config.self, from: Data(contentsOf: directory.appendingPathComponent("config.json")))
        guard config.modelType == "cohere_asr_v2" else {
            throw CohereTranscribe2Error.incompatibleCheckpoint("model type \(config.modelType)")
        }
        let model = CohereTranscribe2Model(config: config, tokenizer: try CohereTranscribe2Tokenizer(directory: directory))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "safetensors" }
        guard !files.isEmpty else { throw CohereTranscribe2Error.incompatibleCheckpoint("no safetensors in \(directory.lastPathComponent)") }
        var weights: [String: MLXArray] = [:]
        for file in files { weights.merge(try MLX.loadArrays(url: file)) { _, new in new } }
        let normalized = normalizeKeys(weights, alignmentHead: config.alignmentHead)
        if let quantization = config.quantization {
            quantize(model: model) { path, _ in
                normalized["\(path).scales"] == nil ? nil : (quantization.groupSize, quantization.bits, .affine)
            }
        }
        do {
            try model.update(parameters: ModuleParameters.unflattened(normalized), verify: .all)
        } catch {
            throw CohereTranscribe2Error.incompatibleCheckpoint(error.localizedDescription)
        }
        model.train(false)
        eval(model)
        Memory.clearCache()
        return model
    }

    /// Maps the subsampler's list indices to named convolutions and aligns the word-timestamp head key.
    /// Stores the large 14,965-class CTC head in `bfloat16` (halving its resident footprint with the
    /// same dynamic range as FP32; gathered columns are promoted to FP32 before Viterbi), while keeping
    /// the small 6.5 MB `word_boundary_head` in FP32 for exact `GroupNorm`.
    static func normalizeKeys(
        _ weights: [String: MLXArray],
        alignmentHead: CohereTranscribe2Config.AlignmentHead? = nil
    ) -> [String: MLXArray] {
        var result: [String: MLXArray] = [:]
        let tsPrefix = alignmentHead.map { "word_timestamp_head.\($0.wordTimestampLayer)." }
        for (key, value) in weights where !key.hasSuffix("num_batches_tracked") {
            if key.hasPrefix("word_") {
                if let tsPrefix, key.hasPrefix(tsPrefix) {
                    let suffix = String(key.dropFirst(tsPrefix.count))
                    result["word_timestamp_head.\(suffix)"] = value.asType(.bfloat16)
                } else if alignmentHead != nil, key.hasPrefix("word_boundary_head.") {
                    result[key] = value.asType(.float32)
                }
                continue
            }
            var mapped = key
            for index in [0, 2, 3, 5, 6] {
                mapped = mapped.replacingOccurrences(of: "encoder.subsampler.layers.\(index).", with: "encoder.subsampler.conv\(index).")
            }
            result[mapped] = value
        }
        return result
    }
}
