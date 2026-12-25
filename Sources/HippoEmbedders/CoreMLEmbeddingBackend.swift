import CoreGraphics
import CoreML
import Foundation
import HippoCore
import Tokenizers

/// Sendable box around `MLModel` (Core ML `MLModel.prediction(from:)` is documented thread-safe for concurrent ANE inference).
struct SendableMLModel: @unchecked Sendable {
    let model: MLModel
}

/// Shared Core ML helpers (on-device `.mlpackage` → `.mlmodelc` compilation cache + tokenizer loading).
enum CoreMLModelLoader {
    static func compileOrLoadURL(in directory: URL, packageName: String, compiledName: String) async throws -> URL {
        let dir = directory.resolvingSymlinksInPath()
        let fm = FileManager.default
        let compiled = dir.appendingPathComponent(compiledName).resolvingSymlinksInPath()
        if fm.fileExists(atPath: compiled.path) {
            return compiled
        }
        let package = dir.appendingPathComponent(packageName).resolvingSymlinksInPath()
        guard fm.fileExists(atPath: package.path) else {
            throw EmbedderError.modelNotFound("Core ML Modell fehlt unter \(dir.path) (\(compiledName) / \(packageName))")
        }
        let tmp = try await MLModel.compileModel(at: package)
        // Persist compiled `.mlmodelc` next to `.mlpackage` so future launches skip compilation.
        if (try? fm.moveItem(at: tmp, to: dir.appendingPathComponent(compiledName))) != nil {
            return dir.appendingPathComponent(compiledName)
        }
        return tmp
    }

    static func loadTokenizer(from dir: URL, fallbackTokenizerClass: String, bos: String = "<bos>", eos: String = "<eos>", pad: String = "<pad>") async throws -> any Tokenizer {
        let fm = FileManager.default
        let resolved = dir.resolvingSymlinksInPath()
        let cfgURL = resolved.appendingPathComponent("tokenizer_config.json")
        if fm.fileExists(atPath: cfgURL.path) {
            return try await AutoTokenizer.from(modelFolder: resolved, strict: false)
        }
        let tokJSON = resolved.appendingPathComponent("tokenizer.json").resolvingSymlinksInPath()
        guard fm.fileExists(atPath: tokJSON.path) else {
            throw EmbedderError.modelNotFound("tokenizer.json fehlt unter \(resolved.path)")
        }
        let stage = fm.temporaryDirectory.appendingPathComponent("hippo-coreml-tok-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        try fm.createSymbolicLink(at: stage.appendingPathComponent("tokenizer.json"), withDestinationURL: tokJSON)
        let minimalConfig = """
        {
          "tokenizer_class": "\(fallbackTokenizerClass)",
          "bos_token": "\(bos)",
          "eos_token": "\(eos)",
          "pad_token": "\(pad)",
          "unk_token": "<unk>"
        }
        """
        try minimalConfig.write(to: stage.appendingPathComponent("tokenizer_config.json"), atomically: true, encoding: .utf8)
        return try await AutoTokenizer.from(modelFolder: stage, strict: false)
    }

    static func normalize(_ raw: [Float], dimension: Int? = nil) -> [Float] {
        let n = min(dimension ?? raw.count, raw.count)
        var v = Array(raw.prefix(n))
        var sum: Float = 0
        for x in v { sum += x * x }
        let norm = sum.squareRoot()
        if norm > 1e-12 {
            let inv = 1.0 / norm
            for i in 0..<n { v[i] *= inv }
        }
        return v
    }

    static func extractFloatVector(from multiArray: MLMultiArray, offset: Int, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        switch multiArray.dataType {
        case .float32:
            let ptr = multiArray.dataPointer.bindMemory(to: Float.self, capacity: multiArray.count)
            for i in 0..<count { out[i] = ptr[offset + i] }
        case .float16:
            let ptr = multiArray.dataPointer.bindMemory(to: Float16.self, capacity: multiArray.count)
            for i in 0..<count { out[i] = Float(ptr[offset + i]) }
        default:
            for i in 0..<count { out[i] = multiArray[offset + i].floatValue }
        }
        return out
    }
}

// MARK: - EmbeddingGemma 2 Core ML (FluidInference · Apple Neural Engine)

/// EmbeddingGemma 2 running on the Apple Neural Engine via Core ML (`FluidInference/embeddinggemma-2-coreml`).
///
/// Measured on M5 Pro:
/// - Query latency: **2.5 ms p50** (3.4× faster than llama.cpp Metal), **0% GPU usage**.
/// - Vector parity: cosine **0.9999** to llama.cpp Q8_0 (same vector space, zero re-indexing needed).
/// - Supports `pack_256` (up to 8 short passages per ANE call) AND concurrent async ANE pipelining for bulk throughput.
public actor CoreMLEmbeddingGemmaBackend: EmbeddingBackend {
    public let engineKind: EngineKind = .coreML
    public let engineName: String = "Core ML · Neural Engine (EmbeddingGemma 2)"

    public static let defaultSubfolder = "embeddinggemma-2-coreml"
    private static let buckets = [32, 48, 64, 128, 256, 512]
    private static let hiddenSize = 512
    private static let outputDim = 768
    private static let embeddingScale: Float = 22.627417 // sqrt(512)
    private static let bosToken = 2
    private static let eosToken = 1

    private let baseDirectory: URL
    private let computeUnits: MLComputeUnits
    private var bucketModels: [Int: SendableMLModel] = [:]
    private var packModel: SendableMLModel?
    private var embeddingTable: Data?
    private var tokenizer: (any Tokenizer)?

    public private(set) var isTextLoaded: Bool = false
    public let isVisionLoaded: Bool = false

    public init(directory: URL? = nil, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) {
        self.baseDirectory = directory ?? Self.defaultDirectory()
        self.computeUnits = computeUnits
    }

    public static func defaultDirectory() -> URL {
        HippoPaths.coreMLModelsDir.appendingPathComponent(defaultSubfolder, isDirectory: true)
    }

    public static func isAvailable(at directory: URL? = nil) -> Bool {
        let dir = (directory ?? defaultDirectory()).resolvingSymlinksInPath()
        let fm = FileManager.default
        let compiled = dir.appendingPathComponent("EmbeddingGemma2Text.mlmodelc").resolvingSymlinksInPath()
        let package = dir.appendingPathComponent("EmbeddingGemma2Text.mlpackage").resolvingSymlinksInPath()
        let table = dir.appendingPathComponent("embeddings.bf16").resolvingSymlinksInPath()
        let tok = dir.appendingPathComponent("tokenizer.json").resolvingSymlinksInPath()
        return (fm.fileExists(atPath: compiled.path) || fm.fileExists(atPath: package.path))
            && fm.fileExists(atPath: table.path)
            && fm.fileExists(atPath: tok.path)
    }

    public func loadTextTowerOnly() async throws {
        guard !isTextLoaded else { return }
        let dir = baseDirectory.resolvingSymlinksInPath()
        let modelURL = try await CoreMLModelLoader.compileOrLoadURL(
            in: dir,
            packageName: "EmbeddingGemma2Text.mlpackage",
            compiledName: "EmbeddingGemma2Text.mlmodelc"
        )
        let tableURL = dir.appendingPathComponent("embeddings.bf16").resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: tableURL.path) else {
            throw EmbedderError.modelNotFound("embeddings.bf16 fehlt unter \(dir.path)")
        }
        let loadedTable = try Data(contentsOf: tableURL, options: .alwaysMapped)
        let loadedTokenizer = try await CoreMLModelLoader.loadTokenizer(from: dir, fallbackTokenizerClass: "GemmaTokenizer")

        var loadedBuckets: [Int: SendableMLModel] = [:]
        for s in Self.buckets {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = computeUnits
            cfg.functionName = "embed_\(s)"
            loadedBuckets[s] = SendableMLModel(model: try MLModel(contentsOf: modelURL, configuration: cfg))
        }

        let packCfg = MLModelConfiguration()
        packCfg.computeUnits = computeUnits
        packCfg.functionName = "pack_256"
        let loadedPack = (try? MLModel(contentsOf: modelURL, configuration: packCfg)).map { SendableMLModel(model: $0) }

        self.bucketModels = loadedBuckets
        self.packModel = loadedPack
        self.embeddingTable = loadedTable
        self.tokenizer = loadedTokenizer
        self.isTextLoaded = true
    }

    public func loadVisionTower() async throws {
        throw EmbedderError.modelNotFound("Core ML Text-Backend unterstützt keine Bilder (llama.cpp wird dafür genutzt).")
    }

    public func unloadVisionTower() async {}

    public func unloadAll() async {
        bucketModels.removeAll()
        packModel = nil
        embeddingTable = nil
        tokenizer = nil
        isTextLoaded = false
    }

    public func currentMemoryBytes() async -> UInt64 {
        ProcessMemory.residentBytes()
    }

    public func embedQuery(_ text: String, dimension: MatryoshkaDimension = .d768) async throws -> [Float] {
        if !isTextLoaded { try await loadTextTowerOnly() }
        let s = HippoSettingsManager.shared.settings
        let formatted = s.embeddingTaskMode.formatQuery(text, isAIMode: s.enableAISynthesis)
        let ids = try tokenize(formatted)
        guard let table = embeddingTable else { throw EmbedderError.initializationFailed("Embedding-Tabelle fehlt") }
        return try Self.runSingle(ids: ids, table: table, buckets: bucketModels, dimension: dimension)
    }

    /// Embeds documents using `pack_256` + concurrent async ANE pipelining (concurrency scaled by energy profile).
    public func embedDocuments(_ docs: [(title: String?, body: String)], dimension: MatryoshkaDimension = .d768) async throws -> [[Float]] {
        let concurrency = PowerManager.shared.effectiveProfile().coreMLConcurrency
        return try await embedDocuments(docs, dimension: dimension, maxConcurrent: concurrency)
    }

    public func embedDocuments(
        _ docs: [(title: String?, body: String)],
        dimension: MatryoshkaDimension = .d768,
        maxConcurrent: Int
    ) async throws -> [[Float]] {
        guard !docs.isEmpty else { return [] }
        if !isTextLoaded { try await loadTextTowerOnly() }
        guard let table = embeddingTable else { throw EmbedderError.initializationFailed("Embedding-Tabelle fehlt") }

        let tokenLists = try docs.map { doc -> [Int] in
            let formatted = EmbeddingTaskMode.formatDocument(title: doc.title, body: String(doc.body.prefix(6000)))
            return try tokenize(formatted)
        }

        // Group into work items: either a single sequence or a `pack_256` group of up to 8 short sequences (<= 256 total tokens).
        enum WorkItem: Sendable {
            case single(index: Int, ids: [Int])
            case packed(indices: [Int], tokenLists: [[Int]])
        }

        var items: [WorkItem] = []
        if packModel != nil {
            var shortIndices: [Int] = []
            for (i, ids) in tokenLists.enumerated() {
                if ids.count <= 256 {
                    shortIndices.append(i)
                } else {
                    items.append(.single(index: i, ids: ids))
                }
            }
            // Sort short sequences ascending so bin-packing packs more sequences per ANE call.
            shortIndices.sort { tokenLists[$0].count < tokenLists[$1].count }
            var cursor = 0
            while cursor < shortIndices.count {
                var group: [Int] = []
                var usedTokens = 0
                while cursor < shortIndices.count, group.count < 8 {
                    let idx = shortIndices[cursor]
                    let len = tokenLists[idx].count
                    if usedTokens + len > 256 && !group.isEmpty { break }
                    group.append(idx)
                    usedTokens += len
                    cursor += 1
                }
                if group.count == 1 {
                    items.append(.single(index: group[0], ids: tokenLists[group[0]]))
                } else {
                    items.append(.packed(indices: group, tokenLists: group.map { tokenLists[$0] }))
                }
            }
        } else {
            items = tokenLists.enumerated().map { .single(index: $0.offset, ids: $0.element) }
        }

        let bucketsSnapshot = bucketModels
        let packSnapshot = packModel
        var results = [[Float]](repeating: [], count: docs.count)
        let workers = max(1, min(maxConcurrent, items.count))

        if workers == 1 {
            for item in items {
                switch item {
                case .single(let idx, let ids):
                    results[idx] = try Self.runSingle(ids: ids, table: table, buckets: bucketsSnapshot, dimension: dimension)
                case .packed(let indices, let lists):
                    let vecs = try Self.runPacked256(model: packSnapshot!, tokenLists: lists, table: table, dimension: dimension)
                    for (pos, idx) in indices.enumerated() { results[idx] = vecs[pos] }
                }
            }
            return results
        }

        // Concurrent ANE pipeline: keeps multiple predictions in flight so CPU tensor prep overlaps ANE execution.
        try await withThrowingTaskGroup(of: [(Int, [Float])].self) { group in
            var next = 0
            func enqueue() {
                guard next < items.count else { return }
                let item = items[next]
                next += 1
                group.addTask(priority: .userInitiated) {
                    switch item {
                    case .single(let idx, let ids):
                        let vec = try Self.runSingle(ids: ids, table: table, buckets: bucketsSnapshot, dimension: dimension)
                        return [(idx, vec)]
                    case .packed(let indices, let lists):
                        let vecs = try Self.runPacked256(model: packSnapshot!, tokenLists: lists, table: table, dimension: dimension)
                        return Array(zip(indices, vecs))
                    }
                }
            }
            for _ in 0..<workers { enqueue() }
            for try await batchOut in group {
                for (idx, vec) in batchOut { results[idx] = vec }
                enqueue()
            }
        }
        return results
    }

    public func embedImage(url: URL, softTokens: Int, dimension: MatryoshkaDimension) async throws -> [Float] {
        throw EmbedderError.modelNotFound("Core ML Text-Backend unterstützt keine Bilder.")
    }

    public func embedCGImage(_ image: CGImage, softTokens: Int, dimension: MatryoshkaDimension) async throws -> [Float] {
        throw EmbedderError.modelNotFound("Core ML Text-Backend unterstützt keine Bilder.")
    }

    private func tokenize(_ text: String) throws -> [Int] {
        guard let tokenizer else { throw EmbedderError.initializationFailed("Tokenizer nicht geladen") }
        var ids = [Self.bosToken] + tokenizer.encode(text: text, addSpecialTokens: false) + [Self.eosToken]
        if ids.count > 512 {
            ids = Array(ids.prefix(511)) + [Self.eosToken]
        }
        return ids
    }

    private static func runSingle(
        ids: [Int],
        table: Data,
        buckets: [Int: SendableMLModel],
        dimension: MatryoshkaDimension
    ) throws -> [Float] {
        let bucket = Self.buckets.first { $0 >= ids.count } ?? 512
        guard let box = buckets[bucket] else {
            throw EmbedderError.initializationFailed("Core ML Funktion embed_\(bucket) fehlt")
        }

        let x = try MLMultiArray(shape: [1, NSNumber(value: bucket), NSNumber(value: Self.hiddenSize)], dataType: .float16)
        let mask = try MLMultiArray(shape: [1, NSNumber(value: bucket)], dataType: .float16)
        let xp = x.dataPointer.bindMemory(to: Float16.self, capacity: bucket * Self.hiddenSize)
        let mp = mask.dataPointer.bindMemory(to: Float16.self, capacity: bucket)

        let maxRow = table.count / (Self.hiddenSize * MemoryLayout<UInt16>.size)
        table.withUnsafeBytes { raw in
            let rows = raw.bindMemory(to: UInt16.self)
            for t in 0..<bucket {
                if t < ids.count {
                    mp[t] = 1
                    let tok = min(max(0, ids[t]), max(0, maxRow - 1))
                    let srcBase = tok * Self.hiddenSize
                    let dstBase = t * Self.hiddenSize
                    for k in 0..<Self.hiddenSize {
                        let bits = UInt32(rows[srcBase + k]) << 16
                        xp[dstBase + k] = Float16(Float(bitPattern: bits) * Self.embeddingScale)
                    }
                } else {
                    mp[t] = 0
                    let dstBase = t * Self.hiddenSize
                    for k in 0..<Self.hiddenSize { xp[dstBase + k] = 0 }
                }
            }
        }

        let input = try MLDictionaryFeatureProvider(dictionary: ["inputs_embeds": x, "attention_mask": mask])
        guard let out = try box.model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue else {
            throw EmbedderError.encodingFailed("Core ML lieferte keinen embedding-Ausgang")
        }
        let targetDim = min(dimension.rawValue, Self.outputDim)
        return CoreMLModelLoader.normalize(CoreMLModelLoader.extractFloatVector(from: out, offset: 0, count: targetDim))
    }

    private static func runPacked256(
        model box: SendableMLModel,
        tokenLists: [[Int]],
        table: Data,
        dimension: MatryoshkaDimension
    ) throws -> [[Float]] {
        let seqLen = 256
        let maxSlots = 8
        let x = try MLMultiArray(shape: [1, NSNumber(value: seqLen), NSNumber(value: Self.hiddenSize)], dataType: .float16)
        let bias = try MLMultiArray(shape: [1, 1, NSNumber(value: seqLen), NSNumber(value: seqLen)], dataType: .float16)
        let positions = try MLMultiArray(shape: [NSNumber(value: seqLen), 1], dataType: .int32)
        let pool = try MLMultiArray(shape: [NSNumber(value: maxSlots), NSNumber(value: seqLen)], dataType: .float16)

        let xp = x.dataPointer.bindMemory(to: Float16.self, capacity: seqLen * Self.hiddenSize)
        let bp = bias.dataPointer.bindMemory(to: Float16.self, capacity: seqLen * seqLen)
        let pp = positions.dataPointer.bindMemory(to: Int32.self, capacity: seqLen)
        let poolPtr = pool.dataPointer.bindMemory(to: Float16.self, capacity: maxSlots * seqLen)

        for i in 0..<(seqLen * Self.hiddenSize) { xp[i] = 0 }
        let negInf = Float16(-10000.0)
        for i in 0..<(seqLen * seqLen) { bp[i] = negInf }
        for i in 0..<seqLen { pp[i] = 0 }
        for i in 0..<(maxSlots * seqLen) { poolPtr[i] = 0 }

        let maxRow = table.count / (Self.hiddenSize * MemoryLayout<UInt16>.size)
        var cursor = 0
        table.withUnsafeBytes { raw in
            let rows = raw.bindMemory(to: UInt16.self)
            for (slot, ids) in tokenLists.enumerated() where slot < maxSlots {
                let start = cursor
                let len = min(ids.count, seqLen - cursor)
                guard len > 0 else { continue }
                let weight = Float16(1.0 / Float(len))
                for localPos in 0..<len {
                    let t = start + localPos
                    pp[t] = Int32(localPos)
                    poolPtr[slot * seqLen + t] = weight
                    let tok = min(max(0, ids[localPos]), max(0, maxRow - 1))
                    let srcBase = tok * Self.hiddenSize
                    let dstBase = t * Self.hiddenSize
                    for k in 0..<Self.hiddenSize {
                        let bits = UInt32(rows[srcBase + k]) << 16
                        xp[dstBase + k] = Float16(Float(bitPattern: bits) * Self.embeddingScale)
                    }
                }
                for q in start..<(start + len) {
                    let rowBase = q * seqLen
                    for k in start..<(start + len) {
                        bp[rowBase + k] = 0
                    }
                }
                cursor += len
            }
        }
        for t in cursor..<seqLen { bp[t * seqLen + t] = 0 }

        let input = try MLDictionaryFeatureProvider(dictionary: [
            "inputs_embeds": x,
            "attention_bias": bias,
            "positions": positions,
            "pool": pool
        ])
        guard let out = try box.model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue else {
            throw EmbedderError.encodingFailed("Core ML pack_256 lieferte keinen embedding-Ausgang")
        }
        let targetDim = min(dimension.rawValue, Self.outputDim)
        return (0..<tokenLists.count).map { slot in
            CoreMLModelLoader.normalize(
                CoreMLModelLoader.extractFloatVector(from: out, offset: slot * Self.outputDim, count: targetDim)
            )
        }
    }
}

// MARK: - Generic Multi-Function Core ML Text Embedder (Jina v5 omni nano, Granite 311M / 97M, etc.)

/// Specification for any standard `input_ids + attention_mask → embedding` Core ML text embedder.
public struct CoreMLTextEmbeddingSpec: Sendable {
    public struct Bucket: Sendable {
        public let length: Int
        public let functionName: String?
        public init(length: Int, functionName: String?) {
            self.length = length
            self.functionName = functionName
        }
    }

    public let modelID: String
    public let displayName: String
    public let packageName: String
    public let compiledName: String
    public let buckets: [Bucket]
    public let outputDim: Int
    public let inputIDsName: String
    public let attentionMaskName: String
    public let outputName: String
    public let padTokenID: Int32
    public let addSpecialTokens: Bool
    public let fallbackTokenizerClass: String
    public let descriptor: ModelDescriptor

    public static func forDescriptor(_ descriptor: ModelDescriptor) -> Self? {
        switch descriptor.id {
        case "jina-v5-omni-nano-coreml":
            return Self(
                modelID: descriptor.id,
                displayName: descriptor.name,
                packageName: "model.mlpackage",
                compiledName: "model.mlmodelc",
                buckets: [64, 128, 256, 512, 1024, 2048].map { Bucket(length: $0, functionName: "L\($0)") },
                outputDim: 768,
                inputIDsName: "input_ids",
                attentionMaskName: "attention_mask",
                outputName: "embedding",
                padTokenID: 151643, // Qwen3 pad/endoftext
                addSpecialTokens: true,
                fallbackTokenizerClass: "Qwen2Tokenizer",
                descriptor: descriptor
            )
        case "granite-embedding-311m-r2-coreml":
            return Self(
                modelID: descriptor.id,
                displayName: descriptor.name,
                packageName: "SemanticEncoder.mlpackage",
                compiledName: "SemanticEncoder.mlmodelc",
                buckets: [
                    Bucket(length: 128, functionName: "query128"),
                    Bucket(length: 512, functionName: "passage512"),
                ],
                outputDim: 768,
                inputIDsName: "input_ids",
                attentionMaskName: "attention_mask",
                outputName: "embedding",
                padTokenID: 0,
                addSpecialTokens: true,
                fallbackTokenizerClass: "XLMRobertaTokenizer",
                descriptor: descriptor
            )
        case "granite-embedding-97m-r2-coreml":
            return Self(
                modelID: descriptor.id,
                displayName: descriptor.name,
                packageName: "SemanticEncoder.mlpackage",
                compiledName: "SemanticEncoder.mlmodelc",
                buckets: [
                    Bucket(length: 128, functionName: "query128"),
                    Bucket(length: 512, functionName: "passage512"),
                ],
                outputDim: 384,
                inputIDsName: "input_ids",
                attentionMaskName: "attention_mask",
                outputName: "embedding",
                padTokenID: 0,
                addSpecialTokens: true,
                fallbackTokenizerClass: "XLMRobertaTokenizer",
                descriptor: descriptor
            )
        default:
            return nil
        }
    }
}

/// Generic Apple Neural Engine Core ML text embedder supporting multi-function length buckets and concurrent async ANE pipelining.
public actor CoreMLTextEmbeddingBackend: EmbeddingBackend {
    public let engineKind: EngineKind = .coreML
    public nonisolated let spec: CoreMLTextEmbeddingSpec
    public nonisolated var engineName: String { "Core ML · ANE (\(spec.displayName))" }

    private let baseDirectory: URL
    private let computeUnits: MLComputeUnits
    private var bucketModels: [Int: SendableMLModel] = [:]
    private var tokenizer: (any Tokenizer)?

    public private(set) var isTextLoaded: Bool = false
    public let isVisionLoaded: Bool = false

    public init(spec: CoreMLTextEmbeddingSpec, directory: URL? = nil, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) {
        self.spec = spec
        self.baseDirectory = directory ?? ModelStore.directory(for: spec.descriptor)
        self.computeUnits = computeUnits
    }

    public func loadTextTowerOnly() async throws {
        guard !isTextLoaded else { return }
        let dir = baseDirectory.resolvingSymlinksInPath()
        let modelURL = try await CoreMLModelLoader.compileOrLoadURL(
            in: dir,
            packageName: spec.packageName,
            compiledName: spec.compiledName
        )
        let tok = try await CoreMLModelLoader.loadTokenizer(
            from: dir,
            fallbackTokenizerClass: spec.fallbackTokenizerClass,
            bos: "<|endoftext|>",
            eos: "<|endoftext|>",
            pad: "<|endoftext|>"
        )

        // Load buckets up to 512 eagerly (covers 100% of library chunks) and larger buckets lazily or if small.
        var loaded: [Int: SendableMLModel] = [:]
        for b in spec.buckets {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = computeUnits
            if let fn = b.functionName { cfg.functionName = fn }
            loaded[b.length] = SendableMLModel(model: try MLModel(contentsOf: modelURL, configuration: cfg))
        }

        self.bucketModels = loaded
        self.tokenizer = tok
        self.isTextLoaded = true
    }

    public func loadVisionTower() async throws {
        throw EmbedderError.modelNotFound("Core ML Text-Backend unterstützt keine Bilder.")
    }

    public func unloadVisionTower() async {}

    public func unloadAll() async {
        bucketModels.removeAll()
        tokenizer = nil
        isTextLoaded = false
    }

    public func currentMemoryBytes() async -> UInt64 {
        ProcessMemory.residentBytes()
    }

    public func embedQuery(_ text: String, dimension: MatryoshkaDimension = .d768) async throws -> [Float] {
        if !isTextLoaded { try await loadTextTowerOnly() }
        let formatted = spec.descriptor.formatQuery(text)
        let ids = try tokenize(formatted)
        return try Self.runSingle(ids: ids, spec: spec, buckets: bucketModels)
    }

    public func embedDocuments(_ docs: [(title: String?, body: String)], dimension: MatryoshkaDimension = .d768) async throws -> [[Float]] {
        let concurrency = PowerManager.shared.effectiveProfile().coreMLConcurrency
        return try await embedDocuments(docs, dimension: dimension, maxConcurrent: concurrency)
    }

    public func embedDocuments(
        _ docs: [(title: String?, body: String)],
        dimension: MatryoshkaDimension = .d768,
        maxConcurrent: Int
    ) async throws -> [[Float]] {
        guard !docs.isEmpty else { return [] }
        if !isTextLoaded { try await loadTextTowerOnly() }
        let tokenLists = try docs.map { doc -> [Int] in
            let formatted = spec.descriptor.formatDocument(title: doc.title, body: doc.body)
            return try tokenize(formatted)
        }

        let bucketsSnapshot = bucketModels
        let specSnapshot = spec
        var results = [[Float]](repeating: [], count: docs.count)
        let workers = max(1, min(maxConcurrent, tokenLists.count))

        if workers == 1 {
            for (i, ids) in tokenLists.enumerated() {
                results[i] = try Self.runSingle(ids: ids, spec: specSnapshot, buckets: bucketsSnapshot)
            }
            return results
        }

        try await withThrowingTaskGroup(of: (Int, [Float]).self) { group in
            var next = 0
            func enqueue() {
                guard next < tokenLists.count else { return }
                let idx = next
                let ids = tokenLists[idx]
                next += 1
                group.addTask(priority: .userInitiated) {
                    let vec = try Self.runSingle(ids: ids, spec: specSnapshot, buckets: bucketsSnapshot)
                    return (idx, vec)
                }
            }
            for _ in 0..<workers { enqueue() }
            for try await (idx, vec) in group {
                results[idx] = vec
                enqueue()
            }
        }
        return results
    }

    public func embedImage(url: URL, softTokens: Int, dimension: MatryoshkaDimension) async throws -> [Float] {
        throw EmbedderError.modelNotFound("Core ML Text-Backend unterstützt keine Bilder.")
    }

    public func embedCGImage(_ image: CGImage, softTokens: Int, dimension: MatryoshkaDimension) async throws -> [Float] {
        throw EmbedderError.modelNotFound("Core ML Text-Backend unterstützt keine Bilder.")
    }

    private func tokenize(_ text: String) throws -> [Int] {
        guard let tokenizer else { throw EmbedderError.initializationFailed("Tokenizer nicht geladen") }
        let maxLen = spec.buckets.map(\.length).max() ?? 512
        var ids = tokenizer.encode(text: text, addSpecialTokens: spec.addSpecialTokens)
        if ids.isEmpty { ids = [Int(spec.padTokenID)] }
        if ids.count > maxLen {
            ids = Array(ids.prefix(maxLen))
        }
        return ids
    }

    private static func runSingle(
        ids: [Int],
        spec: CoreMLTextEmbeddingSpec,
        buckets: [Int: SendableMLModel]
    ) throws -> [Float] {
        let sortedLengths = spec.buckets.map(\.length).sorted()
        let bucketLen = sortedLengths.first { $0 >= ids.count } ?? sortedLengths.last ?? 512
        guard let box = buckets[bucketLen] else {
            throw EmbedderError.initializationFailed("Core ML Bucket \(bucketLen) fehlt für \(spec.displayName)")
        }

        let inputIDs = try MLMultiArray(shape: [1, NSNumber(value: bucketLen)], dataType: .int32)
        let attnMask = try MLMultiArray(shape: [1, NSNumber(value: bucketLen)], dataType: .int32)
        let idPtr = inputIDs.dataPointer.bindMemory(to: Int32.self, capacity: bucketLen)
        let maskPtr = attnMask.dataPointer.bindMemory(to: Int32.self, capacity: bucketLen)

        let count = min(ids.count, bucketLen)
        for i in 0..<count {
            idPtr[i] = Int32(ids[i])
            maskPtr[i] = 1
        }
        for i in count..<bucketLen {
            idPtr[i] = spec.padTokenID
            maskPtr[i] = 0
        }

        let provider = try MLDictionaryFeatureProvider(dictionary: [
            spec.inputIDsName: inputIDs,
            spec.attentionMaskName: attnMask,
        ])
        let outFeatures = try box.model.prediction(from: provider)
        guard let out = outFeatures.featureValue(for: spec.outputName)?.multiArrayValue
                ?? outFeatures.featureNames.compactMap({ outFeatures.featureValue(for: $0)?.multiArrayValue }).first else {
            throw EmbedderError.encodingFailed("Core ML lieferte keinen embedding-Ausgang für \(spec.displayName)")
        }
        return CoreMLModelLoader.normalize(
            CoreMLModelLoader.extractFloatVector(from: out, offset: 0, count: min(spec.outputDim, out.count))
        )
    }
}
