import Foundation
import MLX
import MLXNN

public struct WhisperMLXOptions: Sendable, Equatable {
    /// Characters whose pure-punctuation tokens are masked before argMax (Literal mode).
    public var suppressedCharacters: String?
    public var wordTimestamps: Bool
    /// Queue decoder step `t + 1` before reading token `t` (same tokens, no extra memory).
    public var pipelinedDecode: Bool
    /// Return MLX's buffer cache after every chunk (lowest memory).
    public var clearCacheAfterChunk: Bool
    public var maxTokens: Int

    public init(
        suppressedCharacters: String? = nil, wordTimestamps: Bool = true, pipelinedDecode: Bool = false,
        clearCacheAfterChunk: Bool = true, maxTokens: Int = 224
    ) {
        self.suppressedCharacters = suppressedCharacters
        self.wordTimestamps = wordTimestamps
        self.pipelinedDecode = pipelinedDecode
        self.clearCacheAfterChunk = clearCacheAfterChunk
        self.maxTokens = maxTokens
    }
}

public struct WhisperMLXResult: Sendable, Equatable {
    public let text: String
    public let words: [WhisperMLXWord]
    public let language: String?
}

/// Whisper (large-v3 family) on MLX: encoder + 4-layer decoder for Turbo, greedy
/// decoding without timestamp tokens, ≤ 30 s chunks cut at quiet points, word
/// timestamps from the alignment heads.
public final class WhisperMLXModel: @unchecked Sendable {
    public let config: WhisperMLXConfig
    public let tokenizer: WhisperMLXTokenizer
    let core: WhisperCore
    let audio: WhisperMLXAudio
    let alignmentHeads: [(Int, Int)]
    private var maskCache: [String: MLXArray] = [:]

    init(config: WhisperMLXConfig, tokenizer: WhisperMLXTokenizer, core: WhisperCore, alignmentHeads: [(Int, Int)]) {
        self.config = config
        self.tokenizer = tokenizer
        self.core = core
        self.audio = WhisperMLXAudio(melBins: config.nMels)
        self.alignmentHeads = alignmentHeads
    }

    /// Loads `config.json`, `multilingual.tiktoken` and the safetensors weights
    /// (FP16 or MLX-quantized) from one local folder. Never downloads.
    public static func fromDirectory(_ directory: URL) throws -> WhisperMLXModel {
        let config = try JSONDecoder().decode(WhisperMLXConfig.self, from: Data(contentsOf: directory.appendingPathComponent("config.json")))
        let tokenizer = try WhisperMLXTokenizer(
            tiktokenFile: directory.appendingPathComponent("multilingual.tiktoken"), vocabularySize: config.nVocab)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "safetensors" }
        guard !files.isEmpty else { throw WhisperMLXError.incompatibleCheckpoint("no safetensors file") }
        var weights: [String: MLXArray] = [:]
        for file in files { weights.merge(try MLX.loadArrays(url: file)) { _, new in new } }
        var heads: [(Int, Int)] = []
        if let raw = weights.removeValue(forKey: "alignment_heads") {
            let values = raw.asType(.int32).asArray(Int32.self)
            heads = stride(from: 0, to: values.count - 1, by: 2).map { (Int(values[$0]), Int(values[$0 + 1])) }
        }
        let core = WhisperCore(config)
        if let quantization = config.quantization {
            quantize(model: core) { path, _ in
                weights["\(path).scales"] == nil ? nil : (quantization.groupSize, quantization.bits, .affine)
            }
        }
        do {
            try core.update(parameters: ModuleParameters.unflattened(weights), verify: .all)
        } catch {
            throw WhisperMLXError.incompatibleCheckpoint(error.localizedDescription)
        }
        core.train(false)
        eval(core)
        Memory.clearCache()
        return WhisperMLXModel(config: config, tokenizer: tokenizer, core: core, alignmentHeads: heads)
    }

    /// Transcribes 16 kHz mono audio. `language == nil` detects it on the first chunk.
    public func transcribe(audio samples: [Float], language: String?, options: WhisperMLXOptions = WhisperMLXOptions()) throws -> WhisperMLXResult {
        guard !samples.isEmpty else { return WhisperMLXResult(text: "", words: [], language: language) }
        var languageCode = language
        if let code = language, tokenizer.languageToken(code) == nil { throw WhisperMLXError.unsupportedLanguage(code) }
        let bias = suppressionBias(options.suppressedCharacters)
        var texts: [String] = []
        var words: [WhisperMLXWord] = []
        for range in Self.chunkRanges(samples) {
            let chunk = Array(samples[range])
            let offset = Double(range.lowerBound) / Double(WhisperMLXAudio.sampleRate)
            let result = autoreleasepool { () -> (String, [WhisperMLXWord], String) in
                transcribeChunk(chunk, language: languageCode, bias: bias, options: options, offsetSeconds: offset)
            }
            languageCode = result.2
            if !result.0.isEmpty { texts.append(result.0) }
            words += result.1
            if options.clearCacheAfterChunk { Memory.clearCache() }
        }
        let separator = ["ja", "zh", "yue", "th"].contains(languageCode ?? "") ? "" : " "
        return WhisperMLXResult(text: texts.joined(separator: separator), words: words, language: languageCode)
    }

    private func transcribeChunk(
        _ samples: [Float], language: String?, bias: (first: MLXArray, rest: MLXArray),
        options: WhisperMLXOptions, offsetSeconds: Double
    ) -> (String, [WhisperMLXWord], String) {
        let dtype = core.decoder.positionalEmbedding.dtype
        let mel = audio.logMel(samples)[0 ..< WhisperMLXAudio.windowFrames].expandedDimensions(axis: 0).asType(dtype)
        let memory = core.encoder(mel)
        eval(memory)
        let code = language ?? detectLanguage(memory: memory)
        let languageToken = tokenizer.languageToken(code) ?? tokenizer.languageToken("en")!
        let start = tokenizer.startSequence(language: languageToken) + [tokenizer.noTimestamps]
        let budget = min(options.maxTokens, config.nTextCtx / 2)
        let tokens: [Int]
        do {
            let caches = core.decoder.blocks.map { _ in WhisperLayerCache() }
            let promptLogits = core.decoder(MLXArray(start.map(Int32.init)).reshaped(1, -1), memory: memory, caches: caches).0
            tokens = options.pipelinedDecode
                ? decodePipelined(promptLogits, budget: budget, bias: bias, memory: memory, caches: caches)
                : decodeSynchronous(promptLogits, budget: budget, bias: bias, memory: memory, caches: caches)
        }
        let text = tokenizer.decode(tokens).trimmingCharacters(in: .whitespacesAndNewlines)
        guard options.wordTimestamps, !tokens.isEmpty, !alignmentHeads.isEmpty else { return (text, [], code) }
        // Forced pass over the decoded tokens for the alignment heads' cross-attention.
        let forced = start + tokens + [tokenizer.eot]
        let caches = core.decoder.blocks.map { _ in WhisperLayerCache() }
        let (logits, crossQK) = core.decoder(
            MLXArray(forced.map(Int32.init)).reshaped(1, -1), memory: memory, caches: caches, wantQK: true, lastOnly: false)
        let frames = min(WhisperMLXAudio.contentFrames(sampleCount: samples.count), WhisperMLXAudio.windowFrames)
        let words = WhisperMLXAlignment.words(
            textTokens: tokens, crossQK: crossQK, logits: logits, alignmentHeads: alignmentHeads,
            contentFrames: frames, tokenizer: tokenizer, language: code, startLength: start.count
        ).map {
            WhisperMLXWord(word: $0.word, start: $0.start + offsetSeconds, end: $0.end + offsetSeconds, probability: $0.probability)
        }
        return (text, words, code)
    }

    private func detectLanguage(memory: MLXArray) -> String {
        let caches = core.decoder.blocks.map { _ in WhisperLayerCache() }
        let logits = core.decoder(MLXArray([Int32(tokenizer.sot)]).reshaped(1, 1), memory: memory, caches: caches).0
        let range = tokenizer.languageTokenRange
        let best = logits[0, 0, range.lowerBound ..< range.upperBound].argMax().item(Int.self)
        return WhisperMLXTokenizer.languages[best]
    }

    /// Additive logit bias: Whisper's suppressed symbols and special tokens (and the
    /// Literal punctuation); the first step also blocks a blank start and end-of-text.
    private func suppressionBias(_ characters: String?) -> (first: MLXArray, rest: MLXArray) {
        let key = characters ?? ""
        if let rest = maskCache[key], let first = maskCache[key + "|first"] { return (first, rest) }
        var suppressed = Set(tokenizer.defaultSuppressedTokens)
        suppressed.formUnion((tokenizer.eot + 1) ..< config.nVocab)
        if let characters, !characters.isEmpty { suppressed.formUnion(tokenizer.tokenIDs(matchingCharacters: characters)) }
        var values = [Float](repeating: 0, count: config.nVocab)
        for id in suppressed where id < config.nVocab { values[id] = -.infinity }
        let dtype = core.decoder.positionalEmbedding.dtype
        let rest = MLXArray(values).asType(dtype).reshaped(1, 1, -1)
        for id in tokenizer.encodePiece(" ") + [tokenizer.eot] { values[id] = -.infinity }
        let first = MLXArray(values).asType(dtype).reshaped(1, 1, -1)
        eval(first, rest)
        maskCache[key] = rest
        maskCache[key + "|first"] = first
        return (first, rest)
    }

    private func decodeSynchronous(
        _ promptLogits: MLXArray, budget: Int, bias: (first: MLXArray, rest: MLXArray),
        memory: MLXArray, caches: [WhisperLayerCache]
    ) -> [Int] {
        var logits = promptLogits
        var tokens: [Int] = []
        for step in 0 ..< budget {
            let token = (logits + (step == 0 ? bias.first : bias.rest)).argMax(axis: -1).item(Int.self)
            if token == tokenizer.eot { break }
            tokens.append(token)
            logits = core.decoder(MLXArray([Int32(token)]).reshaped(1, 1), memory: memory, caches: caches).0
        }
        return tokens
    }

    private func decodePipelined(
        _ promptLogits: MLXArray, budget: Int, bias: (first: MLXArray, rest: MLXArray),
        memory: MLXArray, caches: [WhisperLayerCache]
    ) -> [Int] {
        guard budget > 0 else { return [] }
        var current = (promptLogits + bias.first).argMax(axis: -1)
        asyncEval(current)
        var tokens: [Int] = []
        for step in 0 ..< budget {
            var next: MLXArray?
            if step + 1 < budget {
                let logits = core.decoder(current, memory: memory, caches: caches).0
                let queued = (logits + bias.rest).argMax(axis: -1)
                asyncEval(queued)
                next = queued
            }
            let token = current.item(Int.self)
            if token == tokenizer.eot { break }
            tokens.append(token)
            guard let next else { break }
            current = next
        }
        return tokens
    }

    /// ≤ 30 s chunks; a cut falls on the quietest 100 ms window in the chunk's last 5 s.
    static func chunkRanges(_ audio: [Float], sampleRate: Int = 16_000) -> [Range<Int>] {
        let chunk = 30 * sampleRate, search = 5 * sampleRate, window = 1_600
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
}
