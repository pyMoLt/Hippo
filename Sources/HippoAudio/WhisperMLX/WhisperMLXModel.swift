import Foundation
import MLX
import MLXFast
import MLXNN

public enum WhisperMLXError: Error, LocalizedError {
    case incompatibleCheckpoint(String)
    case unsupportedLanguage(String)

    public var errorDescription: String? {
        switch self {
        case .incompatibleCheckpoint(let detail): "Incompatible Whisper MLX checkpoint: \(detail)"
        case .unsupportedLanguage(let code): "Whisper does not support language \(code)"
        }
    }
}

/// `config.json` of the mlx-community Whisper checkpoints.
public struct WhisperMLXConfig: Codable, Sendable {
    public struct Quantization: Codable, Sendable {
        public let groupSize: Int
        public let bits: Int
        enum CodingKeys: String, CodingKey { case groupSize = "group_size", bits }
    }

    public let nMels: Int
    public let nAudioCtx: Int
    public let nAudioState: Int
    public let nAudioHead: Int
    public let nAudioLayer: Int
    public let nVocab: Int
    public let nTextCtx: Int
    public let nTextState: Int
    public let nTextHead: Int
    public let nTextLayer: Int
    public let quantization: Quantization?

    enum CodingKeys: String, CodingKey {
        case nMels = "n_mels", nAudioCtx = "n_audio_ctx", nAudioState = "n_audio_state", nAudioHead = "n_audio_head"
        case nAudioLayer = "n_audio_layer", nVocab = "n_vocab", nTextCtx = "n_text_ctx", nTextState = "n_text_state"
        case nTextHead = "n_text_head", nTextLayer = "n_text_layer", quantization
    }
}

/// Self-attention keys/values grown in 128-token blocks, plus the cross-attention
/// keys/values of the current audio window (computed once per window).
final class WhisperLayerCache {
    static let step = 128
    var keys: MLXArray?
    var values: MLXArray?
    var crossKeys: MLXArray?
    var crossValues: MLXArray?
    var offset = 0

    func update(keys newKeys: MLXArray, values newValues: MLXArray) -> (MLXArray, MLXArray) {
        let previous = offset
        let added = newKeys.dim(1)
        if keys == nil || previous + added > keys!.dim(1) {
            let blocks = (Self.step + added - 1) / Self.step
            let shape = [newKeys.dim(0), blocks * Self.step, newKeys.dim(2)]
            let kAlloc = MLXArray.zeros(shape, dtype: newKeys.dtype)
            let vAlloc = MLXArray.zeros(shape, dtype: newValues.dtype)
            if let currentK = keys, let currentV = values {
                keys = concatenated([currentK[0..., ..<previous, 0...], kAlloc], axis: 1)
                values = concatenated([currentV[0..., ..<previous, 0...], vAlloc], axis: 1)
            } else {
                keys = kAlloc
                values = vAlloc
            }
        }
        offset += added
        keys![0..., previous ..< offset, 0...] = newKeys
        values![0..., previous ..< offset, 0...] = newValues
        return (keys![0..., ..<offset, 0...], values![0..., ..<offset, 0...])
    }
}

final class WhisperAttention: Module {
    let heads: Int
    @ModuleInfo(key: "query") var query: Linear
    @ModuleInfo(key: "key") var key: Linear
    @ModuleInfo(key: "value") var value: Linear
    @ModuleInfo(key: "out") var out: Linear

    init(state: Int, heads: Int) {
        self.heads = heads
        _query.wrappedValue = Linear(state, state)
        _key.wrappedValue = Linear(state, state, bias: false)
        _value.wrappedValue = Linear(state, state)
        _out.wrappedValue = Linear(state, state)
    }

    private func split(_ x: MLXArray) -> MLXArray {
        x.reshaped(x.dim(0), x.dim(1), heads, -1).transposed(0, 2, 1, 3)
    }

    /// `memory == nil`: self-attention (causal `mask` while decoding several tokens).
    /// With `wantQK` the attention scores are returned (for word alignment).
    func callAsFunction(
        _ x: MLXArray, memory: MLXArray? = nil, mask: MLXArray? = nil,
        cache: WhisperLayerCache? = nil, wantQK: Bool = false
    ) -> (MLXArray, MLXArray?) {
        let q = query(x)
        var k: MLXArray
        var v: MLXArray
        if let memory {
            if let cached = cache?.crossKeys, let cachedValues = cache?.crossValues {
                k = cached
                v = cachedValues
            } else {
                k = key(memory)
                v = value(memory)
                cache?.crossKeys = k
                cache?.crossValues = v
            }
        } else {
            k = key(x)
            v = value(x)
            if let cache { (k, v) = cache.update(keys: k, values: v) }
        }
        let b = x.dim(0), t = x.dim(1), state = x.dim(2)
        let headDim = state / heads
        let qh = split(q), kh = split(k), vh = split(v)
        if wantQK {
            let scale = pow(Float(headDim), -0.25)
            var qk = matmul(qh * scale, (kh * scale).transposed(0, 1, 3, 2))
            if let mask { qk = qk + mask }
            let weights = softmax(qk.asType(.float32), axis: -1).asType(vh.dtype)
            let y = matmul(weights, vh).transposed(0, 2, 1, 3).reshaped(b, t, state)
            return (out(y), qk)
        }
        let y = MLXFast.scaledDotProductAttention(
            queries: qh, keys: kh, values: vh, scale: 1 / Float(headDim).squareRoot(), mask: mask.map { .array($0) } ?? .none)
        return (out(y.transposed(0, 2, 1, 3).reshaped(b, t, state)), nil)
    }
}

final class WhisperBlock: Module {
    @ModuleInfo(key: "attn") var attn: WhisperAttention
    @ModuleInfo(key: "attn_ln") var attnLN: LayerNorm
    @ModuleInfo(key: "cross_attn") var crossAttn: WhisperAttention?
    @ModuleInfo(key: "cross_attn_ln") var crossAttnLN: LayerNorm?
    @ModuleInfo(key: "mlp1") var mlp1: Linear
    @ModuleInfo(key: "mlp2") var mlp2: Linear
    @ModuleInfo(key: "mlp_ln") var mlpLN: LayerNorm

    init(state: Int, heads: Int, cross: Bool) {
        _attn.wrappedValue = WhisperAttention(state: state, heads: heads)
        _attnLN.wrappedValue = LayerNorm(dimensions: state)
        _crossAttn.wrappedValue = cross ? WhisperAttention(state: state, heads: heads) : nil
        _crossAttnLN.wrappedValue = cross ? LayerNorm(dimensions: state) : nil
        _mlp1.wrappedValue = Linear(state, 4 * state)
        _mlp2.wrappedValue = Linear(4 * state, state)
        _mlpLN.wrappedValue = LayerNorm(dimensions: state)
    }

    func callAsFunction(
        _ x: MLXArray, memory: MLXArray? = nil, mask: MLXArray? = nil,
        cache: WhisperLayerCache? = nil, wantQK: Bool = false
    ) -> (MLXArray, MLXArray?) {
        var x = x + attn(attnLN(x), mask: mask, cache: cache).0
        var crossQK: MLXArray?
        if let crossAttn, let crossAttnLN, let memory {
            let (y, qk) = crossAttn(crossAttnLN(x), memory: memory, cache: cache, wantQK: wantQK)
            x = x + y
            crossQK = qk
        }
        return (x + mlp2(gelu(mlp1(mlpLN(x)))), crossQK)
    }
}

final class WhisperAudioEncoder: Module {
    @ModuleInfo(key: "conv1") var conv1: Conv1d
    @ModuleInfo(key: "conv2") var conv2: Conv1d
    @ModuleInfo(key: "blocks") var blocks: [WhisperBlock]
    @ModuleInfo(key: "ln_post") var lnPost: LayerNorm
    /// Fixed sinusoids, not a checkpoint parameter (boxed so module reflection skips it).
    private let positions: ConstantBox

    init(_ c: WhisperMLXConfig) {
        _conv1.wrappedValue = Conv1d(inputChannels: c.nMels, outputChannels: c.nAudioState, kernelSize: 3, padding: 1)
        _conv2.wrappedValue = Conv1d(inputChannels: c.nAudioState, outputChannels: c.nAudioState, kernelSize: 3, stride: 2, padding: 1)
        _blocks.wrappedValue = (0 ..< c.nAudioLayer).map { _ in WhisperBlock(state: c.nAudioState, heads: c.nAudioHead, cross: false) }
        _lnPost.wrappedValue = LayerNorm(dimensions: c.nAudioState)
        positions = ConstantBox(Self.sinusoids(length: c.nAudioCtx, channels: c.nAudioState))
    }

    /// `mel`: `[batch, 3000, nMels]` → `[batch, 1500, state]`.
    func callAsFunction(_ mel: MLXArray) -> MLXArray {
        var x = gelu(conv1(mel))
        x = gelu(conv2(x))
        x = x + positions.value.asType(x.dtype)
        for block in blocks { x = block(x).0 }
        return lnPost(x)
    }

    static func sinusoids(length: Int, channels: Int, maxTimescale: Float = 10_000) -> MLXArray {
        let half = channels / 2
        let increment = log(maxTimescale) / Float(half - 1)
        let inverse = exp(-increment * MLXArray(0 ..< half).asType(.float32))
        let scaled = MLXArray(0 ..< length).asType(.float32).expandedDimensions(axis: 1) * inverse.expandedDimensions(axis: 0)
        return concatenated([sin(scaled), cos(scaled)], axis: 1)
    }
}

final class WhisperTextDecoder: Module {
    @ModuleInfo(key: "token_embedding") var tokenEmbedding: Embedding
    @ParameterInfo(key: "positional_embedding") var positionalEmbedding: MLXArray
    @ModuleInfo(key: "blocks") var blocks: [WhisperBlock]
    @ModuleInfo(key: "ln") var ln: LayerNorm

    init(_ c: WhisperMLXConfig) {
        _tokenEmbedding.wrappedValue = Embedding(embeddingCount: c.nVocab, dimensions: c.nTextState)
        _positionalEmbedding.wrappedValue = MLXArray.zeros([c.nTextCtx, c.nTextState])
        _blocks.wrappedValue = (0 ..< c.nTextLayer).map { _ in WhisperBlock(state: c.nTextState, heads: c.nTextHead, cross: true) }
        _ln.wrappedValue = LayerNorm(dimensions: c.nTextState)
    }

    /// Logits for every input position, plus cross-attention scores per layer when requested.
    func callAsFunction(
        _ ids: MLXArray, memory: MLXArray, caches: [WhisperLayerCache], wantQK: Bool = false, lastOnly: Bool = true
    ) -> (MLXArray, [MLXArray]) {
        let offset = caches.first?.offset ?? 0
        let length = ids.dim(1)
        var x = tokenEmbedding(ids) + positionalEmbedding[offset ..< (offset + length)]
        let mask: MLXArray? = length > 1
            ? MultiHeadAttention.createAdditiveCausalMask(length).asType(x.dtype) : nil
        var crossQK: [MLXArray] = []
        for (block, cache) in zip(blocks, caches) {
            let (y, qk) = block(x, memory: memory, mask: mask, cache: cache, wantQK: wantQK)
            x = y
            if let qk { crossQK.append(qk) }
        }
        if lastOnly { x = x[0..., (length - 1)..., 0...] }
        return (tokenEmbedding.asLinear(ln(x)), crossQK)
    }
}

final class ConstantBox: @unchecked Sendable {
    let value: MLXArray
    init(_ value: MLXArray) { self.value = value }
}

final class WhisperCore: Module {
    @ModuleInfo(key: "encoder") var encoder: WhisperAudioEncoder
    @ModuleInfo(key: "decoder") var decoder: WhisperTextDecoder

    init(_ c: WhisperMLXConfig) {
        _encoder.wrappedValue = WhisperAudioEncoder(c)
        _decoder.wrappedValue = WhisperTextDecoder(c)
    }
}
