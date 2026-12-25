import CoreGraphics
import Foundation
import HippoCore
import ImageIO
import MLX
import MLXFast
import MLXNN
import Tokenizers

/// Native Swift MLX backend for **Mistral Multimodal Embed 1B („Clipstral“)** (`Xylolabs/Mistral-Multimodal-Embed-1B-MLX-8bit`).
///
/// Implements the exact dual-encoder contrastive architecture from `modeling_mistral_contrastive.py`:
/// - **Text Tower (14-layer causal transformer, 8-bit affine MLX quantized):** RMSNorm, interleaved 1D RoPE (`theta = 1e6`),
///   SwiGLU MLP, EOS-token pooling (`eos_token_id = 2`), linear projection → 1024-D L2-normalized vector.
/// - **Vision Tower (24-layer Pixtral ViT, BF16):** `keep_ratio` resize (longest side 448, rounded up to multiples of 28),
///   CLIP mean/std normalization, stride-14 `patch_conv`, bidirectional 2D interleaved RoPE (`theta = 1e4`),
///   2×2 `patch_merger`, `contrastive_pre_norm`, `amax` pooling, `visual_projection` → 1024-D L2-normalized vector.
public actor ClipstralMLXBackend: EmbeddingBackend {
    public let engineKind: EngineKind = .mlxSwift
    public let engineName: String = "MLX · Mistral Multimodal Embed 1B (Clipstral)"

    private let baseDirectory: URL
    private var config: ClipstralConfig?
    private var weights: [String: MLXArray] = [:]
    private var tokenizer: (any Tokenizer)?
    private var qBits: Int = 8
    private var qGroupSize: Int = 64

    public private(set) var isTextLoaded: Bool = false
    public private(set) var isVisionLoaded: Bool = false

    private static let imageMean: [Float] = [0.48145466, 0.4578275, 0.40821073]
    private static let imageStd: [Float] = [0.26862954, 0.26130258, 0.27577711]

    struct ClipstralConfig: Decodable, Sendable {
        let eos_token_id: Int
        let ln_pre: Bool
        let patch_size: Int
        let projection_dim: Int
        let spatial_merge_size: Int
        let text_dim: Int
        let text_head_dim: Int
        let text_intermediate_size: Int
        let text_norm_eps: Float
        let text_num_attention_heads: Int
        let text_num_hidden_layers: Int
        let text_rope_theta: Float
        let vision_dim: Int
        let vision_head_dim: Int
        let vision_intermediate_size: Int
        let vision_norm_eps: Float
        let vision_num_attention_heads: Int
        let vision_num_hidden_layers: Int
        let vision_rope_theta: Float
        let quantization: Quant?
        struct Quant: Decodable, Sendable {
            let group_size: Int
            let bits: Int
        }
    }

    public init(directory: URL? = nil) {
        if let directory {
            self.baseDirectory = directory
        } else if let desc = ModelCatalog.model(id: "mistral-multimodal-embed-1b") {
            self.baseDirectory = ModelStore.directory(for: desc)
        } else {
            self.baseDirectory = ModelStore.catalogDir.appendingPathComponent("mistral-multimodal-embed-1b", isDirectory: true)
        }
    }

    public func loadTextTowerOnly() async throws {
        try await loadAllWeights()
    }

    public func loadVisionTower() async throws {
        try await loadAllWeights()
    }

    private func loadAllWeights() async throws {
        if isTextLoaded && isVisionLoaded { return }
        let dir = baseDirectory.resolvingSymlinksInPath()
        let cfgURL = dir.appendingPathComponent("config.json")
        let weightsURL = dir.appendingPathComponent("model.safetensors")
        guard FileManager.default.fileExists(atPath: cfgURL.path),
              FileManager.default.fileExists(atPath: weightsURL.path) else {
            throw EmbedderError.modelNotFound("Clipstral MLX Dateien fehlen unter \(dir.path)")
        }

        let energy = PowerManager.shared.effectiveProfile()
        Memory.cacheLimit = energy.mlxCacheLimitBytes

        let cfg = try JSONDecoder().decode(ClipstralConfig.self, from: Data(contentsOf: cfgURL))
        let tok = try await AutoTokenizer.from(modelFolder: dir, strict: false)
        let loaded = try MLX.loadArrays(url: weightsURL)

        self.config = cfg
        self.qBits = cfg.quantization?.bits ?? 8
        self.qGroupSize = cfg.quantization?.group_size ?? 64
        self.weights = loaded
        self.tokenizer = tok
        self.isTextLoaded = true
        self.isVisionLoaded = true
    }

    public func unloadVisionTower() async {
        // Single safetensors file holds both towers; keep loaded until full unload.
    }

    public func unloadAll() async {
        weights.removeAll()
        tokenizer = nil
        config = nil
        isTextLoaded = false
        isVisionLoaded = false
        Memory.clearCache()
    }

    public func currentMemoryBytes() async -> UInt64 {
        let active = UInt64(max(0, Memory.activeMemory))
        return active > 0 ? active : ProcessMemory.residentBytes()
    }

    // MARK: - Text Encoding

    public func embedQuery(_ text: String, dimension: MatryoshkaDimension = .d768) async throws -> [Float] {
        let out = try await encodeTexts([text])
        guard let first = out.first else { throw EmbedderError.encodingFailed("Leerer Clipstral-Textvektor") }
        return first
    }

    public func embedDocuments(_ docs: [(title: String?, body: String)], dimension: MatryoshkaDimension = .d768) async throws -> [[Float]] {
        guard !docs.isEmpty else { return [] }
        let texts = docs.map { d -> String in
            let title = d.title ?? ""
            let body = String(d.body.prefix(2000))
            return title.isEmpty ? body : "\(title)\n\(body)"
        }
        return try await encodeTexts(texts)
    }

    private func encodeTexts(_ texts: [String]) async throws -> [[Float]] {
        try await loadAllWeights()
        guard let cfg = config, let tokenizer else { throw EmbedderError.initializationFailed("Clipstral nicht geladen") }
        let energy = PowerManager.shared.effectiveProfile()
        Memory.cacheLimit = energy.mlxCacheLimitBytes

        let eos = cfg.eos_token_id
        let maxLen = 512
        var rows: [[Int]] = []
        rows.reserveCapacity(texts.count)
        for t in texts {
            var ids = tokenizer.encode(text: t, addSpecialTokens: true)
            if ids.count >= maxLen { ids = Array(ids.prefix(maxLen - 1)) }
            if ids.last != eos { ids.append(eos) }
            rows.append(ids)
        }

        var results = [[Float]](repeating: [], count: rows.count)
        let batchSize = max(1, energy.mlxBatchSize)
        for start in stride(from: 0, to: rows.count, by: batchSize) {
            let slice = Array(rows[start..<min(start + batchSize, rows.count)])
            let length = slice.map(\.count).max() ?? 1
            let bsz = slice.count
            var flatIDs = [Int32](repeating: 0, count: bsz * length)
            var flatMask = [Int32](repeating: 0, count: bsz * length)
            var eosPositions = [Int32](repeating: 0, count: bsz)
            for (b, row) in slice.enumerated() {
                eosPositions[b] = Int32(max(0, row.count - 1))
                for (t, tok) in row.enumerated() {
                    flatIDs[b * length + t] = Int32(tok)
                    flatMask[b * length + t] = 1
                }
            }

            let idArr = MLXArray(flatIDs).reshaped(bsz, length)
            let maskArr = MLXArray(flatMask).reshaped(bsz, length)

            var x = embedLookup(idArr, key: "text_model.embed_tokens")
            // Causal + key padding mask: [B, 1, L, L]
            let pos = MLXArray(0..<length)
            let causal = pos.expandedDimensions(axis: 1) .>= pos.expandedDimensions(axis: 0) // [L, L]
            let keyPad = maskArr.asType(.bool).reshaped(bsz, 1, 1, length)
            let attnMask = causal.reshaped(1, 1, length, length) .&& keyPad

            for layerIdx in 0..<cfg.text_num_hidden_layers {
                let p = "text_model.layers.\(layerIdx)"
                let h = rmsNorm(x, key: "\(p).input_layernorm.weight", eps: cfg.text_norm_eps)
                let q = linear(h, key: "\(p).self_attn.q_proj").reshaped(bsz, length, cfg.text_num_attention_heads, cfg.text_head_dim).transposed(0, 2, 1, 3)
                let k = linear(h, key: "\(p).self_attn.k_proj").reshaped(bsz, length, cfg.text_num_attention_heads, cfg.text_head_dim).transposed(0, 2, 1, 3)
                let v = linear(h, key: "\(p).self_attn.v_proj").reshaped(bsz, length, cfg.text_num_attention_heads, cfg.text_head_dim).transposed(0, 2, 1, 3)
                let qR = MLXFast.RoPE(q, dimensions: cfg.text_head_dim, traditional: true, base: cfg.text_rope_theta, scale: 1.0, offset: 0)
                let kR = MLXFast.RoPE(k, dimensions: cfg.text_head_dim, traditional: true, base: cfg.text_rope_theta, scale: 1.0, offset: 0)
                let scale = 1.0 / Float(cfg.text_head_dim).squareRoot()
                let attn = MLXFast.scaledDotProductAttention(queries: qR, keys: kR, values: v, scale: scale, mask: .array(attnMask))
                    .transposed(0, 2, 1, 3).reshaped(bsz, length, cfg.text_dim)
                x = x + linear(attn, key: "\(p).self_attn.o_proj")

                let f = rmsNorm(x, key: "\(p).post_attention_layernorm.weight", eps: cfg.text_norm_eps)
                let mlp = linear(silu(linear(f, key: "\(p).mlp.gate_proj")) * linear(f, key: "\(p).mlp.up_proj"), key: "\(p).mlp.down_proj")
                x = x + mlp
            }

            x = rmsNorm(x, key: "text_model.norm.weight", eps: cfg.text_norm_eps)
            // Gather EOS token hidden state per row
            let batchIdx = MLXArray(0..<bsz)
            let eosIdx = MLXArray(eosPositions)
            let pooled = x[batchIdx, eosIdx] // [B, text_dim]
            let projected = linear(pooled, key: "text_model.text_projection").asType(.float32)
            let norm = maximum(sqrt(sum(projected * projected, axis: -1, keepDims: true)), MLXArray(Float(1e-12)))
            let emb = projected / norm
            eval(emb)

            let flat = emb.asArray(Float.self)
            let dim = cfg.projection_dim
            for b in 0..<bsz {
                results[start + b] = Array(flat[(b * dim)..<((b + 1) * dim)])
            }
        }
        Memory.clearCache()
        return results
    }

    // MARK: - Vision Encoding (Pixtral ViT + 2D RoPE + 2x2 Patch Merger + Amax Pooling)

    public func embedImage(url: URL, softTokens: Int = 280, dimension: MatryoshkaDimension = .d768) async throws -> [Float] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw EmbedderError.encodingFailed("Bild konnte nicht geladen werden: \(url.lastPathComponent)")
        }
        return try await embedCGImage(cg, softTokens: softTokens, dimension: dimension)
    }

    public func embedCGImage(_ image: CGImage, softTokens: Int = 280, dimension: MatryoshkaDimension = .d768) async throws -> [Float] {
        try await loadAllWeights()
        guard let cfg = config else { throw EmbedderError.initializationFailed("Clipstral Vision nicht geladen") }
        let energy = PowerManager.shared.effectiveProfile()
        Memory.cacheLimit = energy.mlxCacheLimitBytes

        let gridUnit = cfg.patch_size * cfg.spatial_merge_size // 28
        let targetMax = 448
        let (nhwc, height, width) = try Self.preprocessImage(image, maxSide: targetMax, gridUnit: gridUnit)

        // patch_conv weight in MLX safetensors is already NHWC: [out=1024, kH=14, kW=14, in=3]
        guard let patchW = weights["vision_model.patch_conv.weight"] else {
            throw EmbedderError.initializationFailed("vision_model.patch_conv.weight fehlt")
        }
        let pix = MLXArray(nhwc).reshaped(1, height, width, 3).asType(patchW.dtype)
        var x = conv2d(pix, patchW, stride: IntOrPair(cfg.patch_size)) // [1, gh, gw, vision_dim]
        let gridH = x.dim(1)
        let gridW = x.dim(2)
        x = x.reshaped(1, gridH * gridW, cfg.vision_dim)
        if cfg.ln_pre {
            x = rmsNorm(x, key: "vision_model.ln_pre.weight", eps: cfg.vision_norm_eps)
        }

        let (cos2D, sin2D) = Self.precompute2DRoPE(headDim: cfg.vision_head_dim, gridH: gridH, gridW: gridW, theta: cfg.vision_rope_theta, dtype: x.dtype)
        let scale = 1.0 / Float(cfg.vision_head_dim).squareRoot()

        for layerIdx in 0..<cfg.vision_num_hidden_layers {
            let p = "vision_model.layers.\(layerIdx)"
            let h = rmsNorm(x, key: "\(p).input_layernorm.weight", eps: cfg.vision_norm_eps)
            let q = Self.applyInterleaved2DRoPE(
                linear(h, key: "\(p).self_attn.q_proj").reshaped(1, gridH * gridW, cfg.vision_num_attention_heads, cfg.vision_head_dim),
                cos: cos2D, sin: sin2D
            ).transposed(0, 2, 1, 3)
            let k = Self.applyInterleaved2DRoPE(
                linear(h, key: "\(p).self_attn.k_proj").reshaped(1, gridH * gridW, cfg.vision_num_attention_heads, cfg.vision_head_dim),
                cos: cos2D, sin: sin2D
            ).transposed(0, 2, 1, 3)
            let v = linear(h, key: "\(p).self_attn.v_proj")
                .reshaped(1, gridH * gridW, cfg.vision_num_attention_heads, cfg.vision_head_dim)
                .transposed(0, 2, 1, 3)
            let attn = MLXFast.scaledDotProductAttention(queries: q, keys: k, values: v, scale: scale, mask: .none)
                .transposed(0, 2, 1, 3).reshaped(1, gridH * gridW, cfg.vision_dim)
            x = x + linear(attn, key: "\(p).self_attn.o_proj")

            let f = rmsNorm(x, key: "\(p).post_attention_layernorm.weight", eps: cfg.vision_norm_eps)
            let mlp = linear(silu(linear(f, key: "\(p).mlp.gate_proj")) * linear(f, key: "\(p).mlp.up_proj"), key: "\(p).mlp.down_proj")
            x = x + mlp
        }

        x = rmsNorm(x, key: "vision_model.pre_mm_projector_norm.weight", eps: cfg.vision_norm_eps)

        // 2x2 PatchMerger matching PyTorch F.unfold channel order (dim, kh, kw) → dim*s*s
        let s = cfg.spatial_merge_size
        let mh = gridH / s
        let mw = gridW / s
        let merged = x.reshaped(1, mh, s, mw, s, cfg.vision_dim)
            .transposed(0, 1, 3, 5, 2, 4) // [1, mh, mw, dim, s, s]
            .reshaped(1, mh * mw, cfg.vision_dim * s * s)
        x = linear(merged, key: "vision_model.patch_merger.merging_layer")

        x = rmsNorm(x, key: "vision_model.contrastive_pre_norm.weight", eps: cfg.vision_norm_eps)
        let pooled = max(x, axis: 1) // [1, vision_dim] amax pooling
        let projected = linear(pooled, key: "vision_model.visual_projection").asType(.float32)
        let norm = maximum(sqrt(sum(projected * projected, axis: -1, keepDims: true)), MLXArray(Float(1e-12)))
        let emb = (projected / norm).squeezed(axis: 0)
        eval(emb)
        let vec = emb.asArray(Float.self)
        Memory.clearCache()
        return vec
    }

    // MARK: - Math & Preprocessing Helpers

    private func rmsNorm(_ x: MLXArray, key: String, eps: Float) -> MLXArray {
        let w = weights[key]!
        return MLXFast.rmsNorm(x, weight: w, eps: eps)
    }

    private func linear(_ x: MLXArray, key: String) -> MLXArray {
        let w = weights["\(key).weight"]!
        if let scales = weights["\(key).scales"], let biases = weights["\(key).biases"] {
            return quantizedMM(x, w, scales: scales, biases: biases, transpose: true, groupSize: qGroupSize, bits: qBits)
        }
        return matmul(x, w.T)
    }

    private func embedLookup(_ ids: MLXArray, key: String) -> MLXArray {
        let w = weights["\(key).weight"]!
        if let scales = weights["\(key).scales"], let biases = weights["\(key).biases"] {
            let flat = ids.reshaped(-1)
            let rows = dequantized(w[flat], scales: scales[flat], biases: biases[flat], groupSize: qGroupSize, bits: qBits, dtype: scales.dtype)
            return rows.reshaped(ids.shape + [rows.dim(-1)])
        }
        return w[ids]
    }

    /// 2D interleaved RoPE matching `precompute_freqs_cis_2d` in `modeling_mistral_contrastive.py`.
    private static func precompute2DRoPE(headDim: Int, gridH: Int, gridW: Int, theta: Float, dtype: DType) -> (MLXArray, MLXArray) {
        let half = headDim / 2
        let qtr = half / 2
        var invFreq = [Float](repeating: 0, count: half)
        for i in 0..<half {
            invFreq[i] = 1.0 / powf(theta, Float(2 * i) / Float(headDim))
        }
        var cosVals = [Float](repeating: 0, count: gridH * gridW * half)
        var sinVals = [Float](repeating: 0, count: gridH * gridW * half)
        for r in 0..<gridH {
            for c in 0..<gridW {
                let base = (r * gridW + c) * half
                for j in 0..<qtr {
                    let ah = Float(r) * invFreq[2 * j]
                    cosVals[base + j] = cosf(ah)
                    sinVals[base + j] = sinf(ah)
                    let aw = Float(c) * invFreq[2 * j + 1]
                    cosVals[base + qtr + j] = cosf(aw)
                    sinVals[base + qtr + j] = sinf(aw)
                }
            }
        }
        let cosArr = MLXArray(cosVals).reshaped(1, gridH * gridW, 1, half).asType(dtype)
        let sinArr = MLXArray(sinVals).reshaped(1, gridH * gridW, 1, half).asType(dtype)
        return (cosArr, sinArr)
    }

    /// Applies interleaved complex pair rotation (`view_as_complex`) to `[1, seq, heads, headDim]`.
    private static func applyInterleaved2DRoPE(_ x: MLXArray, cos: MLXArray, sin: MLXArray) -> MLXArray {
        let shape = x.shape
        let half = shape[3] / 2
        let pairs = x.reshaped(shape[0], shape[1], shape[2], half, 2)
        let even = pairs[0..., 0..., 0..., 0..., 0]
        let odd = pairs[0..., 0..., 0..., 0..., 1]
        let rotEven = even * cos - odd * sin
        let rotOdd = even * sin + odd * cos
        return stacked([rotEven, rotOdd], axis: -1).reshaped(shape)
    }

    /// `keep_ratio` resize (longest side `maxSide`, both sides rounded UP to multiples of `gridUnit = 28`) + CLIP norm.
    private static func preprocessImage(_ cg: CGImage, maxSide: Int, gridUnit: Int) throws -> ([Float], Int, Int) {
        let origW = max(1, cg.width)
        let origH = max(1, cg.height)
        let scale = Double(maxSide) / Double(max(origW, origH))
        func ceilGrid(_ v: Double) -> Int {
            max(gridUnit, Int(ceil(v / Double(gridUnit))) * gridUnit)
        }
        let targetW = ceilGrid(Double(origW) * scale)
        let targetH = ceilGrid(Double(origH) * scale)

        var rgba = [UInt8](repeating: 0, count: targetW * targetH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw EmbedderError.encodingFailed("CGContext für Clipstral fehlgeschlagen")
        }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        var out = [Float](repeating: 0, count: targetW * targetH * 3)
        let m0 = imageMean[0], m1 = imageMean[1], m2 = imageMean[2]
        let s0 = imageStd[0], s1 = imageStd[1], s2 = imageStd[2]
        for i in 0..<(targetW * targetH) {
            out[i * 3 + 0] = (Float(rgba[i * 4 + 0]) / 255.0 - m0) / s0
            out[i * 3 + 1] = (Float(rgba[i * 4 + 1]) / 255.0 - m1) / s1
            out[i * 3 + 2] = (Float(rgba[i * 4 + 2]) / 255.0 - m2) / s2
        }
        return (out, targetH, targetW)
    }
}
