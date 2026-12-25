import CoreML
import Foundation
import HippoCore
import Tokenizers

/// Shared protocol for local cross-encoder rerankers (llama.cpp Metal GGUF and Core ML Apple Neural Engine).
public protocol CrossEncoderReranking: Actor {
    var isLoaded: Bool { get }
    func load() async throws
    func unload() async
    func score(query: String, documents: [String]) async throws -> [Float]
}

/// Core ML Apple Neural Engine cross-encoder reranker supporting:
/// - **BGE Reranker v2-M3 INT8** (`ozymandias211/bge-reranker-v2-m3-coreml-int8`): XLM-R pair `[1, 512]` → logit
/// - **Qwen3-Reranker 0.6B INT8** (`OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8`): 9 ANE buckets `L128..L768`,
///   left-padded `input_ids` + fp16 `mask` → `logits [1, 2]` (`[no, yes]`) → `yes - no`.
///
/// Uses concurrent async ANE pipelining (scaled by energy tier) so 20 candidate passages score at 0% GPU load.
public actor CoreMLReranker: CrossEncoderReranking {
    public enum Kind: Sendable, Equatable {
        case bgeV2M3
        case qwen3Reranker06B
    }

    public let kind: Kind
    public let baseDirectory: URL
    private let computeUnits: MLComputeUnits
    private var singleModel: SendableMLModel?
    private var bucketModels: [Int: SendableMLModel] = [:]
    private var tokenizer: (any Tokenizer)?

    // Qwen3-Reranker-0.6B OpenInfinity buckets & prompt framing (from config.json)
    private static let qwenBuckets = [128, 160, 192, 224, 256, 320, 384, 512, 768]
    private static let qwenPadToken: Int32 = 151643
    private static let qwenPrefix = "<|im_start|>system\nJudge whether the Document meets the requirements based on the Query and the Instruct provided. Note that the answer can only be \"yes\" or \"no\".<|im_end|>\n<|im_start|>user\n"
    private static let qwenSuffix = "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
    private static let qwenDefaultInstruction = "Given a web search query, retrieve relevant passages that answer the query"

    public var isLoaded: Bool {
        singleModel != nil || !bucketModels.isEmpty
    }

    public init(kind: Kind, directory: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) {
        self.kind = kind
        self.baseDirectory = directory
        self.computeUnits = computeUnits
    }

    public init?(descriptor: ModelDescriptor, directory: URL? = nil, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) {
        let dir = directory ?? ModelStore.directory(for: descriptor)
        switch descriptor.id {
        case "bge-reranker-v2-m3-coreml":
            self.kind = .bgeV2M3
        case "qwen3-reranker-0.6b-coreml":
            self.kind = .qwen3Reranker06B
        default:
            return nil
        }
        self.baseDirectory = dir
        self.computeUnits = computeUnits
    }

    public func load() async throws {
        guard !isLoaded else { return }
        let dir = baseDirectory.resolvingSymlinksInPath()
        switch kind {
        case .bgeV2M3:
            let modelURL = try await CoreMLModelLoader.compileOrLoadURL(
                in: dir,
                packageName: "reranker.mlpackage",
                compiledName: "reranker.mlmodelc"
            )
            let tok = try await CoreMLModelLoader.loadTokenizer(
                from: dir,
                fallbackTokenizerClass: "XLMRobertaTokenizer",
                bos: "<s>",
                eos: "</s>",
                pad: "<pad>"
            )
            let cfg = MLModelConfiguration()
            cfg.computeUnits = computeUnits
            singleModel = SendableMLModel(model: try MLModel(contentsOf: modelURL, configuration: cfg))
            tokenizer = tok

        case .qwen3Reranker06B:
            let modelURL = try await CoreMLModelLoader.compileOrLoadURL(
                in: dir,
                packageName: "Qwen3Reranker.mlpackage",
                compiledName: "Qwen3Reranker.mlmodelc"
            )
            let tok = try await CoreMLModelLoader.loadTokenizer(
                from: dir,
                fallbackTokenizerClass: "Qwen2Tokenizer",
                bos: "<|endoftext|>",
                eos: "<|endoftext|>",
                pad: "<|endoftext|>"
            )
            var loaded: [Int: SendableMLModel] = [:]
            for len in Self.qwenBuckets {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = computeUnits
                cfg.functionName = "L\(len)"
                loaded[len] = SendableMLModel(model: try MLModel(contentsOf: modelURL, configuration: cfg))
            }
            bucketModels = loaded
            tokenizer = tok
        }
    }

    public func unload() async {
        singleModel = nil
        bucketModels.removeAll()
        tokenizer = nil
    }

    public func score(query: String, documents: [String]) async throws -> [Float] {
        let concurrency = PowerManager.shared.effectiveProfile().coreMLConcurrency
        return try await score(query: query, documents: documents, maxConcurrent: concurrency)
    }

    public func score(query: String, documents: [String], maxConcurrent: Int) async throws -> [Float] {
        guard !documents.isEmpty else { return [] }
        try await load()
        guard let tokenizer else { throw EmbedderError.initializationFailed("Reranker-Tokenizer nicht geladen") }

        let prepared: [[Int]]
        switch kind {
        case .bgeV2M3:
            let qIDs = Array(tokenizer.encode(text: query, addSpecialTokens: false).prefix(128))
            prepared = documents.map { doc in
                let maxDoc = max(32, 512 - qIDs.count - 4)
                let dIDs = Array(tokenizer.encode(text: String(doc.prefix(2400)), addSpecialTokens: false).prefix(maxDoc))
                // XLM-R cross-encoder pair: <s> (0) query </s> (2) </s> (2) doc </s> (2)
                return [0] + qIDs + [2, 2] + dIDs + [2]
            }
        case .qwen3Reranker06B:
            let prefixIDs = tokenizer.encode(text: Self.qwenPrefix, addSpecialTokens: false)
            let suffixIDs = tokenizer.encode(text: Self.qwenSuffix, addSpecialTokens: false)
            let header = "<Instruct>: \(Self.qwenDefaultInstruction)\n<Query>: \(query)\n<Document>: "
            let headerIDs = tokenizer.encode(text: header, addSpecialTokens: false)
            let maxDoc = max(32, 768 - prefixIDs.count - suffixIDs.count - headerIDs.count)
            prepared = documents.map { doc in
                let dIDs = Array(tokenizer.encode(text: String(doc.prefix(3000)), addSpecialTokens: false).prefix(maxDoc))
                return prefixIDs + headerIDs + dIDs + suffixIDs
            }
        }

        let kindCopy = kind
        let singleSnap = singleModel
        let bucketsSnap = bucketModels
        var scores = [Float](repeating: 0, count: documents.count)
        let workers = max(1, min(maxConcurrent, prepared.count))

        if workers == 1 {
            for (i, ids) in prepared.enumerated() {
                scores[i] = try Self.scoreOne(ids: ids, kind: kindCopy, single: singleSnap, buckets: bucketsSnap)
            }
            return scores
        }

        try await withThrowingTaskGroup(of: (Int, Float).self) { group in
            var next = 0
            func enqueue() {
                guard next < prepared.count else { return }
                let idx = next
                let ids = prepared[idx]
                next += 1
                group.addTask(priority: .userInitiated) {
                    let s = try Self.scoreOne(ids: ids, kind: kindCopy, single: singleSnap, buckets: bucketsSnap)
                    return (idx, s)
                }
            }
            for _ in 0..<workers { enqueue() }
            for try await (idx, val) in group {
                scores[idx] = val
                enqueue()
            }
        }
        return scores
    }

    private static func scoreOne(
        ids: [Int],
        kind: Kind,
        single: SendableMLModel?,
        buckets: [Int: SendableMLModel]
    ) throws -> Float {
        switch kind {
        case .bgeV2M3:
            guard let box = single else { throw EmbedderError.initializationFailed("BGE Core ML Modell nicht geladen") }
            let seqLen = 512
            let inputIDs = try MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32)
            let attnMask = try MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32)
            let idPtr = inputIDs.dataPointer.bindMemory(to: Int32.self, capacity: seqLen)
            let maskPtr = attnMask.dataPointer.bindMemory(to: Int32.self, capacity: seqLen)
            let count = min(ids.count, seqLen)
            for i in 0..<count {
                idPtr[i] = Int32(ids[i])
                maskPtr[i] = 1
            }
            for i in count..<seqLen {
                idPtr[i] = 1 // XLM-R <pad> = 1
                maskPtr[i] = 0
            }
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "input_ids": inputIDs,
                "attention_mask": attnMask,
            ])
            let out = try box.model.prediction(from: input)
            let arr = out.featureValue(for: "logits")?.multiArrayValue
                ?? out.featureValue(for: "var_1787")?.multiArrayValue
                ?? out.featureNames.compactMap({ out.featureValue(for: $0)?.multiArrayValue }).first
            guard let arr, arr.count >= 1 else {
                throw EmbedderError.encodingFailed("BGE Core ML lieferte keinen Logit-Ausgang")
            }
            return CoreMLModelLoader.extractFloatVector(from: arr, offset: 0, count: 1)[0]

        case .qwen3Reranker06B:
            let bucket = Self.qwenBuckets.first { $0 >= ids.count } ?? 768
            guard let box = buckets[bucket] else {
                throw EmbedderError.initializationFailed("Qwen3-Reranker Core ML Bucket L\(bucket) fehlt")
            }
            let inputIDs = try MLMultiArray(shape: [1, NSNumber(value: bucket)], dataType: .int32)
            let mask = try MLMultiArray(shape: [1, NSNumber(value: bucket)], dataType: .float16)
            let idPtr = inputIDs.dataPointer.bindMemory(to: Int32.self, capacity: bucket)
            let maskPtr = mask.dataPointer.bindMemory(to: Float16.self, capacity: bucket)
            let count = min(ids.count, bucket)
            let padLeft = bucket - count
            // Left-padded with 151643 so the final position always holds the assistant reply logit.
            for i in 0..<padLeft {
                idPtr[i] = Self.qwenPadToken
                maskPtr[i] = 0
            }
            for i in 0..<count {
                idPtr[padLeft + i] = Int32(ids[i])
                maskPtr[padLeft + i] = 1
            }
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "input_ids": inputIDs,
                "mask": mask,
            ])
            let out = try box.model.prediction(from: input)
            guard let arr = out.featureValue(for: "logits")?.multiArrayValue, arr.count >= 2 else {
                throw EmbedderError.encodingFailed("Qwen3-Reranker Core ML lieferte keine [no, yes]-Logits")
            }
            let vals = CoreMLModelLoader.extractFloatVector(from: arr, offset: 0, count: 2)
            // Order is [no, yes]; returning (yes - no) matches llama.cpp logit scale & preserves exact sigmoid ordering.
            return vals[1] - vals[0]
        }
    }
}
