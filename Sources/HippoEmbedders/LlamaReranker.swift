import Foundation
import CLlama
import HippoCore

/// Cross-encoder reranking with GGUF models via llama.cpp, in three ways:
/// - rank pooling (BGE v2-M3, Qwen3, Qwen3-VL): llama.cpp returns the score; prompt = the model's "rerank" chat
///   template if present, otherwise `<bos> query <eos><sep> document <eos>` (as llama-server does).
/// - mean pooling + linear head (Nemotron 3.5 Rerank) and last-token pooling + MLP (jina-reranker-m0): llama.cpp
///   returns the raw embedding, `RerankHead` turns it into the score.
public actor LlamaReranker: CrossEncoderReranking {
    public enum RerankError: Error, CustomStringConvertible {
        case modelNotFound(String), initFailed(String), processFailed(String)
        public var description: String {
            switch self {
            case .modelNotFound(let s), .initFailed(let s), .processFailed(let s): return s
            }
        }
    }

    public enum Mode: Sendable, Equatable {
        case rank, nemotron, jinaM0, jinaV3
    }

    public let modelURL: URL
    public let mode: Mode
    private let head: RerankHead?
    nonisolated(unsafe) private var model: OpaquePointer?
    nonisolated(unsafe) private var context: OpaquePointer?
    nonisolated(unsafe) private var vocab: OpaquePointer?
    nonisolated(unsafe) private var batch: OpaquePointer?
    private var template: String?
    private var embeddingSize = 0
    /// Energy mode: Max scores more pairs per pass (larger batch, more parallel sequences).
    private let maxBatchTokens: Int
    private let maxSequences: Int
    /// Documents are truncated to this many tokens (chunks are ~850 characters ≈ 250 tokens).
    private let maxDocTokens = 512

    /// Rank-pooling model from a file (kept for the benchmark and older call sites).
    public init(modelURL: URL, maxPerformance: Bool = false) {
        self.modelURL = modelURL
        self.mode = .rank
        self.head = nil
        let energy = PowerManager.shared.effectiveProfile()
        self.maxBatchTokens = maxPerformance ? 8192 : energy.rerankerBatchTokens
        self.maxSequences = maxPerformance ? 16 : energy.rerankerMaxSequences
    }

    /// Convenience init for Jina Reranker v3 listwise scoring with an explicit GGUF and `projector.safetensors`.
    public init(jinaV3ModelURL: URL, projectorURL: URL, maxPerformance: Bool = false) throws {
        self.modelURL = jinaV3ModelURL
        self.mode = .jinaV3
        self.head = try RerankHead.loadJinaV3Projector(from: projectorURL)
        self.maxBatchTokens = 8192
        self.maxSequences = 1
    }

    /// Catalogue reranker: mode and scoring head follow the model's pooling.
    public init(descriptor: ModelDescriptor, directory: URL? = nil, maxPerformance: Bool = false) throws {
        let dir = directory ?? ModelStore.directory(for: descriptor)
        guard let file = descriptor.files.first else { throw RerankError.modelNotFound(descriptor.id) }
        self.modelURL = dir.appendingPathComponent(file.fileName)
        switch descriptor.pooling {
        case .meanLinearHead: mode = .nemotron
        case .lastTokenMLP: mode = .jinaM0
        case .listwiseJinaV3: mode = .jinaV3
        default: mode = .rank
        }
        self.head = try RerankHead.load(for: descriptor, directory: dir)
        let energy = PowerManager.shared.effectiveProfile()
        if mode == .jinaV3 {
            self.maxBatchTokens = 8192
            self.maxSequences = 1
        } else {
            self.maxBatchTokens = maxPerformance ? 8192 : energy.rerankerBatchTokens
            self.maxSequences = maxPerformance ? 16 : energy.rerankerMaxSequences
        }
    }

    deinit {
        if let batch { llama_batch_ext_free(batch) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
    }

    public var isLoaded: Bool { context != nil }

    public func load() throws {
        guard context == nil else { return }
        let path = modelURL.resolvingSymlinksInPath().path
        guard FileManager.default.fileExists(atPath: path) else {
            throw RerankError.modelNotFound("Reranker-Modell fehlt: \(modelURL.path)")
        }
        LlamaCppMetalBackend.ensureBackendInitializedPublic()
        var mparams = llama_model_default_params()
        mparams.n_gpu_layers = 999
        guard let m = llama_model_load_from_file(path, mparams) else {
            throw RerankError.initFailed("llama_model_load_from_file fehlgeschlagen")
        }
        var cparams = llama_context_default_params()
        let energy = PowerManager.shared.effectiveProfile()
        cparams.n_ctx = UInt32(maxBatchTokens)
        cparams.n_batch = UInt32(maxBatchTokens)
        cparams.n_ubatch = UInt32(maxBatchTokens)
        cparams.n_seq_max = UInt32(maxSequences)
        cparams.n_threads = Int32(energy.llamaThreads)
        cparams.n_threads_batch = Int32(energy.llamaThreads)
        cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        cparams.offload_kqv = true
        cparams.kv_unified = true
        cparams.embeddings = true
        switch mode {
        case .rank: cparams.pooling_type = LLAMA_POOLING_TYPE_RANK
        case .nemotron: cparams.pooling_type = LLAMA_POOLING_TYPE_MEAN
        case .jinaM0: cparams.pooling_type = LLAMA_POOLING_TYPE_LAST
        case .jinaV3: cparams.pooling_type = LLAMA_POOLING_TYPE_NONE
        }
        guard let ctx = llama_init_from_model(m, cparams) else {
            llama_model_free(m)
            throw RerankError.initFailed("llama_init_from_model fehlgeschlagen")
        }
        model = m
        context = ctx
        vocab = llama_model_get_vocab(m)
        batch = llama_batch_ext_init(ctx)
        embeddingSize = Int(llama_model_n_embd(m))
        template = mode == .rank ? llama_model_chat_template(m, "rerank").map { String(cString: $0) } : nil
        if let head, head.inputSize != embeddingSize {
            unload()
            throw RerankError.initFailed("Bewertungskopf passt nicht zum Modell (\(head.inputSize) ≠ \(embeddingSize))")
        }
    }

    public func unload() {
        if let batch { llama_batch_ext_free(batch) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        batch = nil
        context = nil
        model = nil
        vocab = nil
    }

    /// Relevance score per document (higher = more relevant), in input order. Rank models return logits; the head
    /// models return their head's output (also logit-like). Length-sorted packing minimizes Metal ubatch waste.
    public func score(query: String, documents: [String]) throws -> [Float] {
        try load()
        guard let context, let batch else { throw RerankError.initFailed("Kontext fehlt") }
        if mode == .jinaV3 {
            return try scoreListwiseJinaV3(query: query, documents: documents, context: context, batch: batch)
        }
        let indexed = documents.enumerated().map { (idx: $0.offset, tokens: tokensFor(query: query, document: $0.element)) }
        let sorted = indexed.sorted { $0.tokens.count < $1.tokens.count }
        var scores = [Float](repeating: 0, count: documents.count)
        var embeddings = [[Float]](repeating: [], count: mode == .rank ? 0 : documents.count)
        var start = 0
        while start < sorted.count {
            llama_memory_clear(llama_get_memory(context), true)
            llama_batch_ext_clear(batch)
            var used = 0
            var seq: Int32 = 0
            var end = start
            while end < sorted.count, seq < Int32(maxSequences), used + sorted[end].tokens.count <= maxBatchTokens {
                for (pos, tok) in sorted[end].tokens.enumerated() {
                    let idx = llama_batch_ext_add_token(batch, seq, tok)
                    guard idx >= 0 else { throw RerankError.processFailed("Batch voll") }
                    var p: [llama_pos] = [llama_pos(pos), 0, 0, 0]
                    _ = llama_batch_ext_set_pos(batch, idx, &p)
                    _ = llama_batch_ext_set_output_embd(batch, idx, true)
                }
                used += sorted[end].tokens.count
                seq += 1
                end += 1
            }
            guard end > start else { throw RerankError.processFailed("Abschnitt zu lang für einen Batch") }
            let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            guard status == 0 else { throw RerankError.processFailed("llama_process Status \(status)") }
            for s in 0..<Int32(end - start) {
                guard let out = llama_get_embeddings_seq(context, s) else { continue }
                let origIdx = sorted[start + Int(s)].idx
                if mode == .rank {
                    scores[origIdx] = out[0]
                } else {
                    embeddings[origIdx] = Array(UnsafeBufferPointer(start: out, count: embeddingSize))
                }
            }
            start = end
        }
        if let head { scores = head.scores(embeddings) }
        return scores
    }

    /// Jina Reranker v3 listwise scoring: packs candidate passages into a single prompt, extracts per-token hidden
    /// states at `<|embed_token|>` (151670) and `<|rerank_token|>` (151671) via `llama_get_embeddings_ith`, projects
    /// through `projector.safetensors`, and returns calibrated cosine scores in input order.
    private func scoreListwiseJinaV3(
        query: String,
        documents: [String],
        context: OpaquePointer,
        batch: OpaquePointer
    ) throws -> [Float] {
        guard let head else { throw RerankError.initFailed("Jina-v3-Projektor fehlt") }
        let docTokenID: llama_token = 151670
        let queryTokenID: llama_token = 151671
        let maxWindowTokens = maxBatchTokens - 64
        // Trim individual passages moderately so up to ~12-20 passages fit into a single listwise window.
        let trimmed = documents.map { String($0.prefix(1100)) }
        var scores = [Float](repeating: 0, count: documents.count)

        var start = 0
        while start < trimmed.count {
            // Greedily pack as many passages into one listwise window as fit under `maxWindowTokens`.
            var end = start + 1
            var bestTokens: [llama_token] = []
            while end <= trimmed.count {
                let prompt = RerankPrompt.jinaV3(query: query, documents: Array(trimmed[start..<end]))
                let toks = tokenize(prompt, addSpecial: false, parseSpecial: true)
                if toks.count > maxWindowTokens {
                    if end == start + 1 {
                        // Single passage too long: clip harder so it always fits
                        let shortPrompt = RerankPrompt.jinaV3(query: query, documents: [String(trimmed[start].prefix(500))])
                        bestTokens = Array(tokenize(shortPrompt, addSpecial: false, parseSpecial: true).prefix(maxWindowTokens))
                        end = start + 1
                    } else {
                        end -= 1
                    }
                    break
                }
                bestTokens = toks
                if end == trimmed.count { break }
                end += 1
            }

            let windowCount = end - start
            var docPositions: [Int32] = []
            var queryPosition: Int32 = -1
            for (i, tok) in bestTokens.enumerated() {
                if tok == docTokenID { docPositions.append(Int32(i)) }
                else if tok == queryTokenID { queryPosition = Int32(i) }
            }
            guard queryPosition >= 0, docPositions.count >= windowCount else {
                throw RerankError.processFailed("Jina-v3 Spezial-Token nicht gefunden (\(docPositions.count)/\(windowCount), q=\(queryPosition))")
            }

            llama_memory_clear(llama_get_memory(context), true)
            llama_batch_ext_clear(batch)
            let outputSet = Set(docPositions.prefix(windowCount) + [queryPosition])
            for (pos, tok) in bestTokens.enumerated() {
                let idx = llama_batch_ext_add_token(batch, 0, tok)
                guard idx >= 0 else { throw RerankError.processFailed("Jina-v3 Batch voll") }
                var p: [llama_pos] = [llama_pos(pos), 0, 0, 0]
                _ = llama_batch_ext_set_pos(batch, idx, &p)
                _ = llama_batch_ext_set_output_embd(batch, idx, outputSet.contains(Int32(pos)))
            }
            let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            guard status == 0 else { throw RerankError.processFailed("Jina-v3 llama_process Status \(status)") }

            guard let qPtr = llama_get_embeddings_ith(context, queryPosition) else {
                throw RerankError.processFailed("Jina-v3 Query-Hidden-State fehlt")
            }
            let qHidden = Array(UnsafeBufferPointer(start: qPtr, count: embeddingSize))
            var dHiddens: [[Float]] = []
            dHiddens.reserveCapacity(windowCount)
            for pos in docPositions.prefix(windowCount) {
                guard let dPtr = llama_get_embeddings_ith(context, pos) else {
                    throw RerankError.processFailed("Jina-v3 Doc-Hidden-State fehlt")
                }
                dHiddens.append(Array(UnsafeBufferPointer(start: dPtr, count: embeddingSize)))
            }
            let windowScores = head.listwiseScores(queryHidden: qHidden, docHiddens: dHiddens)
            for (offset, s) in windowScores.enumerated() {
                scores[start + offset] = s
            }
            start = end
        }
        return scores
    }

    private func tokenize(_ text: String, addSpecial: Bool, parseSpecial: Bool) -> [llama_token] {
        let utf8 = Array(text.utf8CString)
        var out = [llama_token](repeating: 0, count: utf8.count + 8)
        var n = llama_tokenize(vocab, utf8, Int32(utf8.count - 1), &out, Int32(out.count), addSpecial, parseSpecial)
        if n < 0 {
            out = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, utf8, Int32(utf8.count - 1), &out, Int32(out.count), addSpecial, parseSpecial)
        }
        return Array(out.prefix(Int(max(n, 0))))
    }

    private func truncatedDoc(_ doc: String) -> String {
        // Character-level pre-cut keeps tokenization cheap; exact limit is enforced on tokens below.
        String(doc.prefix(maxDocTokens * 4))
    }

    /// Longest sequence one document may take, so every batch holds at least one.
    private var maxSequenceTokens: Int { maxBatchTokens / maxSequences * 2 }

    private func tokensFor(query: String, document: String) -> [llama_token] {
        let doc = truncatedDoc(document)
        switch mode {
        case .nemotron:
            // As llama-server's /v1/embeddings: special tokens added and parsed (the prompt escapes the document).
            return Array(tokenize(RerankPrompt.nemotron(query: query, document: doc), addSpecial: true, parseSpecial: true)
                .prefix(maxSequenceTokens))
        case .jinaM0:
            // Last-token pooling: the scoring token `<|box_end|>` must stay, so cut from the front of the document.
            return Array(tokenize(RerankPrompt.jinaM0(query: query, document: doc), addSpecial: true, parseSpecial: true)
                .suffix(maxSequenceTokens))
        case .rank, .jinaV3:
            break
        }
        if let template {
            let prompt = template.replacingOccurrences(of: "{query}", with: query).replacingOccurrences(of: "{document}", with: doc)
            return Array(tokenize(prompt, addSpecial: false, parseSpecial: true).suffix(maxSequenceTokens))
        }
        var out: [llama_token] = []
        var eos = llama_vocab_eos(vocab)
        if eos == LLAMA_TOKEN_NULL { eos = llama_vocab_sep(vocab) }
        if llama_vocab_get_add_bos(vocab) { out.append(llama_vocab_bos(vocab)) }
        out += tokenize(query, addSpecial: false, parseSpecial: false).prefix(128)
        if llama_vocab_get_add_eos(vocab) { out.append(eos) }
        if llama_vocab_get_add_sep(vocab) { out.append(llama_vocab_sep(vocab)) }
        out += tokenize(doc, addSpecial: false, parseSpecial: false).prefix(maxDocTokens)
        if llama_vocab_get_add_eos(vocab) { out.append(eos) }
        return out
    }
}
