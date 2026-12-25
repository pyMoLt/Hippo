import Accelerate
import Foundation

/// Scoring head of a reranker that llama.cpp runs as a plain embedding model:
/// - Nemotron 3.5 Rerank: mean-pooled embedding · linear head + bias, both stored in the GGUF metadata.
/// - jina-reranker-m0: last-token embedding → MLP (`mlp_weights.npz`) − logit bias.
/// Rank-pooling rerankers (BGE, Qwen3, Qwen3-VL) score inside llama.cpp and need no head.
public enum RerankHead: Sendable {
    case linear(weights: [Float], bias: Float)
    /// `w1` is input × hidden and `w2` hidden × 1, both row-major.
    case mlp(w1: [Float], b1: [Float], w2: [Float], b2: Float, logitBias: Float)
    /// Jina Reranker v3 listwise 2-layer MLP projector (`w0` [hidden, input], `w2` [out, hidden], ReLU between).
    case listwiseProjector(w0: [Float], w2: [Float], inputDim: Int, hiddenDim: Int, outputDim: Int)

    public enum LoadError: Error, CustomStringConvertible {
        case missing(String)
        public var description: String {
            switch self { case .missing(let s): return "Bewertungskopf fehlt: \(s)" }
        }
    }

    /// Embedding size the head expects.
    public var inputSize: Int {
        switch self {
        case .linear(let w, _): return w.count
        case .mlp(let w1, let b1, _, _, _): return b1.isEmpty ? 0 : w1.count / b1.count
        case .listwiseProjector(_, _, let inputDim, _, _): return inputDim
        }
    }

    /// Loads the head for a catalogue reranker; nil when the model scores by itself (rank pooling).
    public static func load(for model: ModelDescriptor, directory: URL? = nil) throws -> RerankHead? {
        let dir = directory ?? ModelStore.directory(for: model)
        switch model.pooling {
        case .meanLinearHead:
            guard let file = model.files.first else { throw LoadError.missing(model.id) }
            let meta = try GGUFMetadata(contentsOf: dir.appendingPathComponent(file.fileName).resolvingSymlinksInPath())
            guard let head = meta.floats("lscout.rerank.head"), let bias = meta.floats("lscout.rerank.bias")?.first
            else { throw LoadError.missing("lscout.rerank.head") }
            return .linear(weights: head, bias: bias)
        case .lastTokenMLP:
            guard let file = model.files.first(where: { $0.fileName.hasSuffix(".npz") }) else { throw LoadError.missing("npz") }
            let a = try NumpyArchive.read(dir.appendingPathComponent(file.fileName).resolvingSymlinksInPath())
            guard let w1 = a["W1"], let b1 = a["b1"], let w2 = a["W2"], let b2 = a["b2"]?.values.first,
                  let lb = a["logit_bias"]?.values.first else { throw LoadError.missing("W1/b1/W2/b2/logit_bias") }
            return .mlp(w1: w1.values, b1: b1.values, w2: w2.values, b2: b2, logitBias: lb)
        case .listwiseJinaV3:
            let fileName = model.files.first(where: { $0.fileName.hasSuffix(".safetensors") })?.fileName ?? "jina-reranker-v3-projector.safetensors"
            let url = dir.appendingPathComponent(fileName).resolvingSymlinksInPath()
            return try loadJinaV3Projector(from: url)
        default:
            return nil
        }
    }

    /// Loads `projector.0.weight` [hidden, input] and `projector.2.weight` [output, hidden] from Jina v3's safetensors file.
    public static func loadJinaV3Projector(from url: URL) throws -> RerankHead {
        let tensors = try SafetensorsFloatReader.read(url)
        guard let t0 = tensors["projector.0.weight"], t0.shape.count == 2,
              let t2 = tensors["projector.2.weight"], t2.shape.count == 2 else {
            throw LoadError.missing("projector.0.weight / projector.2.weight in \(url.lastPathComponent)")
        }
        return .listwiseProjector(
            w0: t0.values,
            w2: t2.values,
            inputDim: t0.shape[1],
            hiddenDim: t0.shape[0],
            outputDim: t2.shape[0]
        )
    }

    /// Projects a hidden state and scores documents by cosine similarity against the query embedding (Jina v3 listwise).
    public func listwiseScores(queryHidden: [Float], docHiddens: [[Float]]) -> [Float] {
        guard case .listwiseProjector(let w0, let w2, let inDim, let hidDim, let outDim) = self else { return [] }
        func project(_ x: [Float]) -> [Float] {
            var h = [Float](repeating: 0, count: hidDim)
            for r in 0..<hidDim {
                var dot: Float = 0
                let base = r * inDim
                w0.withUnsafeBufferPointer { wp in
                    x.withUnsafeBufferPointer { xp in
                        vDSP_dotpr(xp.baseAddress!, 1, wp.baseAddress! + base, 1, &dot, vDSP_Length(min(inDim, x.count)))
                    }
                }
                h[r] = max(0, dot)
            }
            var y = [Float](repeating: 0, count: outDim)
            for r in 0..<outDim {
                var dot: Float = 0
                let base = r * hidDim
                w2.withUnsafeBufferPointer { wp in
                    h.withUnsafeBufferPointer { hp in
                        vDSP_dotpr(hp.baseAddress!, 1, wp.baseAddress! + base, 1, &dot, vDSP_Length(hidDim))
                    }
                }
                y[r] = dot
            }
            var normSq: Float = 0
            vDSP_dotpr(y, 1, y, 1, &normSq, vDSP_Length(outDim))
            let inv = normSq > 1e-12 ? (1.0 / normSq.squareRoot()) : 0
            for i in 0..<outDim { y[i] *= inv }
            return y
        }

        let qVec = project(queryHidden)
        return docHiddens.map { dh in
            let dVec = project(dh)
            var cos: Float = 0
            vDSP_dotpr(qVec, 1, dVec, 1, &cos, vDSP_Length(outDim))
            // Scale cosine [-1, 1] into logit-like range (~[-6, +6]) so sigmoid score display stays well-calibrated.
            return cos * 6.0
        }
    }

    /// Scores for a batch of raw (unnormalised) embeddings, one per document.
    public func scores(_ embeddings: [[Float]]) -> [Float] {
        switch self {
        case .linear(let w, let bias):
            return embeddings.map { x in
                var dot: Float = 0
                vDSP_dotpr(x, 1, w, 1, &dot, vDSP_Length(min(x.count, w.count)))
                return dot + bias
            }
        case .mlp(let w1, let b1, let w2, let b2, let lb):
            let hidden = b1.count
            guard hidden > 0, !embeddings.isEmpty else { return [] }
            let input = w1.count / hidden
            let n = embeddings.count
            // H = relu(X · W1 + b1), score = H · W2 + b2 − logit bias.
            var x = [Float](repeating: 0, count: n * input)
            for (i, e) in embeddings.enumerated() { for j in 0..<min(input, e.count) { x[i * input + j] = e[j] } }
            var h = [Float](repeating: 0, count: n * hidden)
            vDSP_mmul(x, 1, w1, 1, &h, 1, vDSP_Length(n), vDSP_Length(hidden), vDSP_Length(input))
            for i in 0..<n {
                for j in 0..<hidden { h[i * hidden + j] = max(0, h[i * hidden + j] + b1[j]) }
            }
            var out = [Float](repeating: 0, count: n)
            vDSP_mmul(h, 1, w2, 1, &out, 1, vDSP_Length(n), 1, vDSP_Length(hidden))
            return out.map { $0 + b2 - lb }
        case .listwiseProjector:
            return []
        }
    }
}

/// Minimal Safetensors reader for small FP32/FP16/BF16 projection heads (e.g. Jina Reranker v3 `projector.safetensors`).
public enum SafetensorsFloatReader {
    public struct Tensor: Sendable {
        public let shape: [Int]
        public let values: [Float]
    }

    public static func read(_ url: URL) throws -> [String: Tensor] {
        let data = try Data(contentsOf: url)
        guard data.count >= 8 else { throw RerankHead.LoadError.missing("Leere Safetensors-Datei") }
        let headerLen = data.withUnsafeBytes { $0.load(as: UInt64.self) }
        let headerEnd = 8 + Int(headerLen)
        guard headerEnd <= data.count else { throw RerankHead.LoadError.missing("Ungültiger Safetensors-Header") }
        let headerData = data.subdata(in: 8..<headerEnd)
        guard let json = try JSONSerialization.jsonObject(with: headerData) as? [String: Any] else {
            throw RerankHead.LoadError.missing("Safetensors-JSON ungültig")
        }
        var out: [String: Tensor] = [:]
        for (key, rawVal) in json where key != "__metadata__" {
            guard let entry = rawVal as? [String: Any],
                  let dtype = entry["dtype"] as? String,
                  let shape = entry["shape"] as? [Int],
                  let offsets = entry["data_offsets"] as? [Int], offsets.count == 2 else { continue }
            let start = headerEnd + offsets[0]
            let end = headerEnd + offsets[1]
            guard start >= headerEnd, end <= data.count, end >= start else { continue }
            let count = shape.reduce(1, *)
            var floats = [Float](repeating: 0, count: count)
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.advanced(by: start) else { return }
                switch dtype {
                case "F32":
                    let ptr = base.assumingMemoryBound(to: Float.self)
                    for i in 0..<count { floats[i] = ptr[i] }
                case "F16":
                    let ptr = base.assumingMemoryBound(to: Float16.self)
                    for i in 0..<count { floats[i] = Float(ptr[i]) }
                case "BF16":
                    let ptr = base.assumingMemoryBound(to: UInt16.self)
                    for i in 0..<count { floats[i] = Float(bitPattern: UInt32(ptr[i]) << 16) }
                default:
                    break
                }
            }
            out[key] = Tensor(shape: shape, values: floats)
        }
        return out
    }
}

/// Input text of rerankers that run as embedding models.
public enum RerankPrompt {
    public static let jinaV3DocToken = "<|embed_token|>"
    public static let jinaV3QueryToken = "<|rerank_token|>"

    /// Jina Reranker v3 official listwise prompt (matches `jinaai/jina-reranker-v3-GGUF/rerank.py`).
    public static func jinaV3(query: String, documents: [String]) -> String {
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: jinaV3DocToken, with: "")
             .replacingOccurrences(of: jinaV3QueryToken, with: "")
        }
        let q = clean(query)
        let prefix = "<|im_start|>system\nYou are a search relevance expert who can determine a ranking of the passages based on how relevant they are to the query. If the query is a question, how relevant a passage is depends on how well it answers the question. If not, try to analyze the intent of the query and assess how well each passage satisfies the intent. If an instruction is provided, you should follow the instruction when determining the ranking.<|im_end|>\n<|im_start|>user\n"
        var body = "I will provide you with \(documents.count) passages, each indicated by a numerical identifier. Rank the passages based on their relevance to query: \(q)\n"
        for (idx, doc) in documents.enumerated() {
            body += "<passage id=\"\(idx)\">\n\(clean(doc))\(jinaV3DocToken)\n</passage>\n"
        }
        body += "<query>\n\(q)\(jinaV3QueryToken)\n</query>"
        return prefix + body + "<|im_end|>\n<|im_start|>assistant\n"
    }
    /// Nemotron: brackets and angle brackets get a zero-width non-joiner so document text never forms special tokens.
    public static func nemotron(query: String, document: String) -> String {
        "query: \(escape(query))\n\npassage: \(escape(document))"
    }

    /// jina-reranker-m0 text-only prompt; `<|box_end|>` marks the scoring token.
    public static func jinaM0(query: String, document: String) -> String {
        "**Document**:\n\(document)\n**Query**:\n\(query)<|box_end|>"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "[", with: "[\u{200C}").replacingOccurrences(of: "<", with: "<\u{200C}")
    }

    /// A figure as text for rerankers that only read text: document, label and caption, then the text around it.
    public static func figurePassage(title: String, label: String, caption: String, context: String) -> String {
        let head = [label, caption].filter { !$0.isEmpty }.joined(separator: ": ")
        return passage(title: title, breadcrumb: head.isEmpty ? "Abbildung" : "Abbildung " + head, content: context)
    }

    /// Passage text handed to every reranker (lab: title, breadcrumb and content, at most 2000 characters).
    public static func passage(title: String, breadcrumb: String, content: String) -> String {
        String((title + "\n" + breadcrumb + "\n" + content).prefix(2000))
    }
}
