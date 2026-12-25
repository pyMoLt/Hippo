import Accelerate
import Foundation

// MARK: - Tree-Store (Engine 2: PageIndex Smart-TOC + Optional RAPTOR Cluster Tree)

public struct TreeNodeRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var parentID: String?
    public var documentID: String?
    public var collectionID: String?
    public var level: Int
    public var kind: String // toc | section | document | raptor_cluster
    public var title: String
    public var summary: String
    public var pageStart: Int
    public var pageEnd: Int
    public var chunkIDs: [String]

    public init(
        id: String,
        parentID: String? = nil,
        documentID: String? = nil,
        collectionID: String? = nil,
        level: Int,
        kind: String,
        title: String,
        summary: String,
        pageStart: Int = 0,
        pageEnd: Int = 0,
        chunkIDs: [String] = []
    ) {
        self.id = id
        self.parentID = parentID
        self.documentID = documentID
        self.collectionID = collectionID
        self.level = level
        self.kind = kind
        self.title = title
        self.summary = summary
        self.pageStart = pageStart
        self.pageEnd = pageEnd
        self.chunkIDs = chunkIDs
    }
}

public struct TreeSearchHit: Equatable, Sendable {
    public var chunkID: String
    public var score: Double
    public var treeContext: String

    public init(chunkID: String, score: Double, treeContext: String) {
        self.chunkID = chunkID
        self.score = score
        self.treeContext = treeContext
    }
}

public struct TreeBrowseMatch: Equatable, Identifiable, Sendable {
    public var id: String { node.id }
    public var node: TreeNodeRecord
    public var score: Double

    public init(node: TreeNodeRecord, score: Double) {
        self.node = node
        self.score = score
    }
}

/// Engine 2: Structural Document & Chapter Tree (PageIndex Smart-TOC) plus optional recursive RAPTOR thematic clusters.
/// All tree node embeddings are synthesized via L2-normalized centroid pooling of existing chunk vectors (0 extra embedding calls).
public final class TreeRAGStore: @unchecked Sendable {
    public static let shared = TreeRAGStore()

    private struct CachedTree {
        let dbPath: String
        let fingerprint: String
        let nodes: [TreeNodeRecord]
        let lowerTitles: [NSString]
        let lowerSummaries: [NSString]
        let dim: Int
        /// Packed Float16 node vectors (row * dim ..< (row+1)*dim); empty if node has no vector.
        let vectorsF16: [Float16]
        let hasVector: [Bool]
    }

    private let lock = NSLock()
    private var cache: CachedTree?
    private var cachedChunkRowMap: (fingerprint: String, map: [String: Int])?

    public init() {}

    public func clearCache() {
        lock.withLock {
            cache = nil
            cachedChunkRowMap = nil
        }
    }

    // MARK: - Build Smart-TOC + Optional RAPTOR Tree

    @discardableResult
    public func rebuild(
        db: HippoDatabase,
        scope: ScopeFilter = ScopeFilter(),
        includeRAPTOR: Bool = false,
        settings: HippoSettings = HippoSettingsManager.shared.settings,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> HippoDatabase.TreeStoreStats {
        let scopedDocIDs = try db.resolveScopedDocumentIDs(scope)
        let docs = try db.listDocuments().filter { doc in
            guard let allowed = scopedDocIDs else { return true }
            return allowed.contains(doc.id)
        }
        progress?("Erstelle Strukturbaum für %@ Dokumente …".localizedText("\(docs.count)"))
        if scopedDocIDs == nil {
            try db.clearTreeStore()
        } else {
            try db.clearTreeStore(documentIDs: docs.map(\.id))
        }

        let space = try db.activeVectorSpace()
        let vecIndex = try? db.vectorIndex(for: space)
        let rowByChunkID: [String: Int] = {
            guard let idx = vecIndex else { return [:] }
            var map: [String: Int] = [:]
            map.reserveCapacity(idx.count)
            for i in 0..<idx.count { map[idx.chunkIDs[i]] = i }
            return map
        }()

        func pooledVector(for chunkIDs: [String]) -> [Float] {
            guard let idx = vecIndex, idx.dimension > 0, !chunkIDs.isEmpty else { return [] }
            let dim = idx.dimension
            var acc = [Float](repeating: 0, count: dim)
            var used = 0
            // Subsample uniformly if a huge textbook has hundreds of chunks so pooling stays sub-millisecond.
            let step = max(1, chunkIDs.count / 48)
            for i in stride(from: 0, to: chunkIDs.count, by: step) {
                guard let row = rowByChunkID[chunkIDs[i]] else { continue }
                let v = idx.vector(ofRow: row)
                guard v.count == dim else { continue }
                vDSP_vadd(acc, 1, v, 1, &acc, 1, vDSP_Length(dim))
                used += 1
            }
            guard used > 0 else { return [] }
            var normSq: Float = 0
            vDSP_svesq(acc, 1, &normSq, vDSP_Length(dim))
            if normSq > 1e-12 {
                var inv = 1.0 / normSq.squareRoot()
                vDSP_vsmul(acc, 1, &inv, &acc, 1, vDSP_Length(dim))
            }
            return acc
        }

        let now = Date().timeIntervalSince1970
        let enc = JSONEncoder()
        var docNodesForRAPTOR: [(node: TreeNodeRecord, vector: [Float])] = []
        var processed = 0

        for doc in docs {
            try Task.checkCancellation()
            let chunks = try db.listChunks(documentID: doc.id)
            guard !chunks.isEmpty else {
                processed += 1
                continue
            }

            let cleanTitle = HippoTextSanitizer.displayTitle(doc.title)
            let docNodeID = "tree_doc_\(doc.id)"
            let allChunkIDs = chunks.map(\.id)
            let docSummary = Self.buildExtractiveSummary(
                preferred: doc.abstractSummary,
                chunks: chunks.prefix(4).map(\.content),
                maxChars: 420
            )
            let docNode = TreeNodeRecord(
                id: docNodeID,
                parentID: nil,
                documentID: doc.id,
                collectionID: doc.collectionID,
                level: 2,
                kind: "document",
                title: cleanTitle,
                summary: docSummary,
                pageStart: chunks.first?.pageNumber ?? 1,
                pageEnd: max(doc.pageCount, chunks.last?.pageNumber ?? 1),
                chunkIDs: allChunkIDs
            )
            let docVec = pooledVector(for: allChunkIDs)
            if !docVec.isEmpty {
                docNodesForRAPTOR.append((docNode, docVec))
            }

            // Build structural child nodes (PageIndex Smart-TOC or Breadcrumb sections)
            let children = Self.buildStructuralChildren(
                doc: doc,
                docNodeID: docNodeID,
                cleanTitle: cleanTitle,
                chunks: chunks
            )

            try db.transaction {
                try Self.insertNode(docNode, vector: docVec, updatedAt: now, encoder: enc, db: db)
                for child in children {
                    let cVec = pooledVector(for: child.chunkIDs)
                    try Self.insertNode(child, vector: cVec, updatedAt: now, encoder: enc, db: db)
                }
            }

            processed += 1
            if processed == docs.count || processed % 25 == 0 {
                progress?("Baum-Store: %@/%@ Dokumente strukturiert …".localizedText("\(processed)", "\(docs.count)"))
            }
        }

        // Optional Layer 3: RAPTOR Thematic Clustering + Summaries (bounded parallel via LLMWorkScheduler)
        if includeRAPTOR && docNodesForRAPTOR.count >= 4 {
            progress?("Themen von %@ Dokumenten werden zusammengefasst …".localizedText("\(docNodesForRAPTOR.count)"))
            let k = max(2, min(18, Int(sqrt(Double(docNodesForRAPTOR.count)).rounded())))
            let assignments = Self.sphericalKMeans(vectors: docNodesForRAPTOR.map(\.vector), k: k, iterations: 12)
            let grouped = Dictionary(grouping: docNodesForRAPTOR.indices) { assignments[$0] }

            struct PendingCluster: Sendable {
                let clusterIdx: Int
                let memberNodeIDs: [String]
                let firstCollectionID: String?
                let chunkIDs: [String]
                let centroid: [Float]
                let titles: [String]
                let excerpts: String
            }

            var pendingClusters: [PendingCluster] = []
            for (clusterIdx, memberIndices) in grouped.sorted(by: { $0.key < $1.key }) where !memberIndices.isEmpty {
                let members = memberIndices.map { docNodesForRAPTOR[$0] }
                let dim = members.first?.vector.count ?? 0
                var centroid = [Float](repeating: 0, count: dim)
                for m in members where m.vector.count == dim {
                    vDSP_vadd(centroid, 1, m.vector, 1, &centroid, 1, vDSP_Length(dim))
                }
                var normSq: Float = 0
                vDSP_svesq(centroid, 1, &normSq, vDSP_Length(dim))
                if normSq > 1e-12 {
                    var inv = 1.0 / normSq.squareRoot()
                    vDSP_vsmul(centroid, 1, &inv, &centroid, 1, vDSP_Length(dim))
                }
                let memberTitles = members.map(\.node.title)
                let memberExcerpts = members.prefix(8).map { "• \($0.node.title): \($0.node.summary.prefix(200))" }.joined(separator: "\n")
                let clusterChunkIDs = Array(members.flatMap { $0.node.chunkIDs.prefix(6) }.prefix(80))
                pendingClusters.append(PendingCluster(
                    clusterIdx: clusterIdx,
                    memberNodeIDs: members.map(\.node.id),
                    firstCollectionID: members.first?.node.collectionID,
                    chunkIDs: clusterChunkIDs,
                    centroid: centroid,
                    titles: memberTitles,
                    excerpts: memberExcerpts
                ))
            }

            let (concurrency, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .indexing, settings: settings)
            let summarized: [(PendingCluster, String, String)] = try await LLMWorkScheduler.shared.runBounded(
                items: pendingClusters,
                maxConcurrency: concurrency,
                isRemote: isRemote,
                settings: settings
            ) { item in
                let (title, summary) = await Self.summarizeRAPTORCluster(
                    clusterIndex: item.clusterIdx + 1,
                    titles: item.titles,
                    excerpts: item.excerpts,
                    settings: settings
                )
                return (item, title, summary)
            }

            for (item, clusterTitle, clusterSummary) in summarized {
                let clusterID = "tree_raptor_\(item.clusterIdx)"
                let clusterNode = TreeNodeRecord(
                    id: clusterID,
                    parentID: nil,
                    documentID: nil,
                    collectionID: item.firstCollectionID,
                    level: 3,
                    kind: "raptor_cluster",
                    title: clusterTitle,
                    summary: clusterSummary,
                    pageStart: 0,
                    pageEnd: 0,
                    chunkIDs: item.chunkIDs
                )
                try db.transaction {
                    try Self.insertNode(clusterNode, vector: item.centroid, updatedAt: now, encoder: enc, db: db)
                    for memberID in item.memberNodeIDs {
                        try db.run("UPDATE tree_nodes SET parent_id = ? WHERE id = ?", [.text(clusterID), .text(memberID)])
                    }
                }
            }
        }

        let stats = try db.treeStoreStats()
        clearCache()
        progress?("Baum-Store bereit: %@ Knoten, %@ Themengruppen.".localizedText("\(stats.nodeCount)", "\(stats.raptorClusterCount)"))
        return stats
    }

    // MARK: - Search & Tree Navigation

    private func loadOrReuseTree(db: HippoDatabase) throws -> CachedTree? {
        var fp = "0-0"
        try db.query("SELECT count(*), COALESCE(CAST(max(updated_at) AS INTEGER), 0) FROM tree_nodes") { stmt in
            fp = "\(db.colInt(stmt, 0))-\(db.colInt(stmt, 1))"
        }
        if fp.hasPrefix("0-") { return nil }
        if let existing = lock.withLock({ (cache?.dbPath == db.path && cache?.fingerprint == fp) ? cache : nil }) {
            return existing
        }

        let dec = JSONDecoder()
        var nodes: [TreeNodeRecord] = []
        var lowerTitles: [NSString] = []
        var lowerSummaries: [NSString] = []
        var rawVecs: [[Float]] = []
        var dim = 0

        try db.query("""
            SELECT id, parent_id, document_id, collection_id, level, kind, title, summary, page_start, page_end, chunk_ids_json, embedding
            FROM tree_nodes
        """) { stmt in
            let title = db.colText(stmt, 6)
            let summary = db.colText(stmt, 7)
            let cids = (try? dec.decode([String].self, from: Data(db.colText(stmt, 10).utf8))) ?? []
            let blob = db.colBlob(stmt, 11)
            let vec = blob.isEmpty ? [] : VectorMath.decodeFloat32Blob(blob)
            if dim == 0 && !vec.isEmpty { dim = vec.count }
            nodes.append(TreeNodeRecord(
                id: db.colText(stmt, 0),
                parentID: db.colOptionalText(stmt, 1),
                documentID: db.colOptionalText(stmt, 2),
                collectionID: db.colOptionalText(stmt, 3),
                level: db.colInt(stmt, 4),
                kind: db.colText(stmt, 5),
                title: title,
                summary: summary,
                pageStart: db.colInt(stmt, 8),
                pageEnd: db.colInt(stmt, 9),
                chunkIDs: cids
            ))
            lowerTitles.append(title.lowercased() as NSString)
            lowerSummaries.append(summary.lowercased() as NSString)
            rawVecs.append(vec)
        }

        var vectorsF16: [Float16] = []
        var hasVector = [Bool](repeating: false, count: nodes.count)
        if dim > 0 {
            vectorsF16.reserveCapacity(nodes.count * dim)
            for (i, v) in rawVecs.enumerated() {
                if v.count == dim {
                    hasVector[i] = true
                    var normSq: Float = 0
                    vDSP_svesq(v, 1, &normSq, vDSP_Length(dim))
                    let inv: Float = normSq > 1e-12 ? (1.0 / normSq.squareRoot()) : 0
                    for x in v { vectorsF16.append(Float16(x * inv)) }
                } else {
                    for _ in 0..<dim { vectorsF16.append(0) }
                }
            }
        }

        let built = CachedTree(
            dbPath: db.path, fingerprint: fp, nodes: nodes,
            lowerTitles: lowerTitles, lowerSummaries: lowerSummaries,
            dim: dim, vectorsF16: vectorsF16, hasVector: hasVector
        )
        lock.withLock { cache = built }
        return built
    }

    /// Scores structural tree nodes (RAPTOR clusters, documents, TOC chapters, sections) lexically + semantically using
    /// Accelerate Float16 matrix multiply (< 3 ms for 7 000 nodes).
    public func browseTree(
        db: HippoDatabase,
        query: String,
        queryVector: [Float] = [],
        scope: ScopeFilter = ScopeFilter(),
        limit: Int = 10
    ) throws -> [TreeBrowseMatch] {
        guard let tree = try loadOrReuseTree(db: db), !tree.nodes.isEmpty else { return [] }
        let allowedDocIDs = try db.resolveScopedDocumentIDs(scope)
        let stopWords = LanguageRules.current().stopWords
        let qTokens = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.lowercased() }
            .filter { $0.count >= 4 && !stopWords.contains($0) }

        // Vectorized Accelerate Float16 cosine similarity pass across all tree nodes
        let n = tree.nodes.count
        var semScores = [Float](repeating: 0, count: n)
        let useVectors = tree.dim > 0 && queryVector.count == tree.dim
        if useVectors {
            var q = queryVector
            var normSq: Float = 0
            vDSP_svesq(q, 1, &normSq, vDSP_Length(tree.dim))
            if normSq > 1e-12 {
                var inv = 1.0 / normSq.squareRoot()
                vDSP_vsmul(q, 1, &inv, &q, 1, vDSP_Length(tree.dim))
            }
            let block = 1024
            var scratch = [Float](repeating: 0, count: block * tree.dim)
            tree.vectorsF16.withUnsafeBufferPointer { half in
                scratch.withUnsafeMutableBufferPointer { full in
                    semScores.withUnsafeMutableBufferPointer { out in
                        var start = 0
                        while start < n {
                            let rows = min(block, n - start)
                            let elems = rows * tree.dim
                            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: half.baseAddress! + start * tree.dim),
                                                    height: 1, width: vImagePixelCount(elems), rowBytes: elems * 2)
                            var dst = vImage_Buffer(data: full.baseAddress!, height: 1, width: vImagePixelCount(elems), rowBytes: elems * 4)
                            vImageConvert_Planar16FtoPlanarF(&src, &dst, vImage_Flags(kvImageNoFlags))
                            vDSP_mmul(full.baseAddress!, 1, q, 1, out.baseAddress! + start, 1,
                                      vDSP_Length(rows), 1, vDSP_Length(tree.dim))
                            start += rows
                        }
                    }
                }
            }
        }

        // Normalize semantic distribution across nodes (fixes anisotropic models like EmbeddingGemma 2 whose baseline cosine sits near 0.57)
        var semFloor: Double = 0.0
        var semSpan: Double = 1.0
        if useVectors {
            var validSem: [Float] = []
            validSem.reserveCapacity(n)
            for i in 0..<n where tree.hasVector[i] { validSem.append(semScores[i]) }
            if validSem.count >= 4 {
                validSem.sort()
                let median = Double(validSem[validSem.count / 2])
                let peak = Double(validSem[validSem.count - 1])
                semFloor = median
                semSpan = max(0.02, peak - median)
            }
        }

        var matches: [TreeBrowseMatch] = []
        matches.reserveCapacity(min(n, limit * 4))
        for i in 0..<n {
            let node = tree.nodes[i]
            if let allowed = allowedDocIDs {
                if let docID = node.documentID, !allowed.contains(docID) { continue }
                if node.documentID == nil && node.kind != "raptor_cluster" { continue }
            }
            if let ps = scope.pageStart, node.pageEnd > 0, node.pageEnd < ps { continue }
            if let pe = scope.pageEnd, node.pageStart > 0, node.pageStart > pe { continue }

            let hasSem = tree.hasVector[i] && useVectors
            let rawSem = hasSem ? Double(semScores[i]) : 0.0
            let normSem = hasSem ? max(0.0, min(1.0, (rawSem - semFloor) / semSpan)) : 0.0

            var lexical = 0.0
            if !qTokens.isEmpty {
                let lt = tree.lowerTitles[i]
                let ls = tree.lowerSummaries[i]
                var hits = 0.0
                for tok in qTokens {
                    if lt.range(of: tok, options: .literal).location != NSNotFound { hits += 1.4 }
                    else if ls.range(of: tok, options: .literal).location != NSNotFound { hits += 0.8 }
                }
                lexical = min(1.0, hits / Double(qTokens.count))
            }

            let structuralBonus: Double = (node.kind == "toc" || node.kind == "raptor_cluster") ? 0.02 : 0.0
            let combined = hasSem ? (normSem * 0.78 + lexical * 0.22 + structuralBonus) : (lexical + structuralBonus)
            if combined > 0.05 || qTokens.isEmpty {
                matches.append(TreeBrowseMatch(node: node, score: combined))
            }
        }

        matches.sort { $0.score > $1.score }
        return Array(matches.prefix(max(1, limit)))
    }

    static func place(of node: TreeNodeRecord) -> String {
        if node.kind == "raptor_cluster" { return "Themencluster „%@“".localizedText(node.title) }
        guard node.pageStart > 0 else { return node.title }
        let pages = node.pageEnd > node.pageStart
            ? "Seiten %@–%@".localizedText("\(node.pageStart)", "\(node.pageEnd)") : "Seite %@".localizedText("\(node.pageStart)")
        return "\(node.title) (\(pages))"
    }

    /// Summary of a node without the counts of pages, passages and figures that head a document, and without
    /// the first lines of its first page: they say nothing about the passage that was found.
    static func contentOnly(_ summary: String) -> String {
        summary
            .replacingOccurrences(of: #"Dokument:[^(\n]*\([^)]*Text-Abschnitte[^)]*\)\.?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"Struktur / Kapitel:\s*…?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "(Keine explizite Kapitel-Gliederung)", with: "")
            .replacingOccurrences(of: #"(?s)(^|\n)\s*Vorschau:.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .:…\n"))
    }

    /// Resolves matching tree branches into ranked constituent chunks with their structural parent summary attached.
    public func search(
        db: HippoDatabase,
        query: String,
        queryVector: [Float],
        scope: ScopeFilter = ScopeFilter(),
        topK: Int = 12
    ) throws -> [TreeSearchHit] {
        let topNodes = try browseTree(db: db, query: query, queryVector: queryVector, scope: scope, limit: max(8, topK))
        guard !topNodes.isEmpty else { return [] }

        // Prefer section/TOC nodes first for precision, while carrying RAPTOR/document context along.
        let space = try db.activeVectorSpace()
        let vecIndex = try? db.vectorIndex(for: space)
        let rowByChunk: [String: Int] = {
            guard let idx = vecIndex else { return [:] }
            if let cached = lock.withLock({ cachedChunkRowMap?.fingerprint == idx.fingerprint ? cachedChunkRowMap?.map : nil }) {
                return cached
            }
            var map: [String: Int] = [:]
            map.reserveCapacity(idx.count)
            for i in 0..<idx.count { map[idx.chunkIDs[i]] = i }
            lock.withLock { cachedChunkRowMap = (idx.fingerprint, map) }
            return map
        }()

        // A cluster joins passages of several documents, a chapter those of several pages: each one is checked by itself.
        let inScope = try db.chunksInScope(topNodes.flatMap(\.node.chunkIDs), scope: scope)
        var bestByChunk: [String: TreeSearchHit] = [:]
        for match in topNodes {
            let n = match.node
            // The text of a chapter begins with its heading, which is already in front of it.
            let content = Self.contentOnly(n.summary), heading = n.title.components(separatedBy: " › ").last?.components(separatedBy: " > ").last ?? ""
            let summary = heading.count > 3 && content.hasPrefix(heading) ? String(content.dropFirst(heading.count)).trimmingCharacters(in: .whitespacesAndNewlines) : content
            let place = Self.place(of: n)
            // The name of the document alone is already the title of every hit.
            let header = summary.isEmpty ? (n.kind == "document" ? "" : place) : "\(place): \(summary)"
            let perNodeCap = n.level <= 1 ? 4 : 3
            var localScored: [(cid: String, sc: Double)] = []
            for cid in n.chunkIDs where inScope?.contains(cid) ?? true {
                var chunkSim = match.score
                if let idx = vecIndex, let row = rowByChunk[cid], !queryVector.isEmpty, idx.dimension == queryVector.count {
                    let v = idx.vector(ofRow: row)
                    let cos = max(0, Double(VectorMath.cosineSimilarity(queryVector, v)))
                    chunkSim = 0.55 * cos + 0.45 * match.score
                }
                localScored.append((cid, chunkSim))
            }
            localScored.sort { $0.sc > $1.sc }
            for entry in localScored.prefix(perNodeCap) {
                if let prev = bestByChunk[entry.cid], prev.score >= entry.sc { continue }
                bestByChunk[entry.cid] = TreeSearchHit(chunkID: entry.cid, score: entry.sc, treeContext: header)
            }
        }

        return bestByChunk.values
            .sorted { $0.score > $1.score }
            .prefix(max(1, topK))
            .map { $0 }
    }

    // MARK: - Internal Helpers (TOC Splitting, Extractive Summary, Spherical k-Means)

    static func buildStructuralChildren(
        doc: LibraryDocument,
        docNodeID: String,
        cleanTitle: String,
        chunks: [HippoDatabase.ChunkLocator]
    ) -> [TreeNodeRecord] {
        var nodes: [TreeNodeRecord] = []

        // 1. Prefer real PDF/document TOC entries (PageIndex structure)
        let meaningfulTOC = doc.toc.filter { !IndexTextPreparer.isGenericOutlineLabel($0.title) && $0.pageNumber > 0 }
        if meaningfulTOC.count >= 2 {
            let sortedTOC = meaningfulTOC.sorted { $0.pageNumber < $1.pageNumber }
            for (i, entry) in sortedTOC.enumerated() {
                let startPage = entry.pageNumber
                let endPage = (i + 1 < sortedTOC.count)
                    ? max(startPage, sortedTOC[i + 1].pageNumber - 1)
                    : max(startPage, doc.pageCount)
                let slice = chunks.filter { $0.pageNumber >= startPage && $0.pageNumber <= endPage }
                guard !slice.isEmpty else { continue }
                let summary = buildExtractiveSummary(preferred: "", chunks: slice.prefix(3).map(\.content), maxChars: 340)
                nodes.append(TreeNodeRecord(
                    id: "tree_toc_\(doc.id)_\(i)",
                    parentID: docNodeID,
                    documentID: doc.id,
                    collectionID: doc.collectionID,
                    level: 1,
                    kind: "toc",
                    title: "\(cleanTitle) › \(entry.title)",
                    summary: summary,
                    pageStart: startPage,
                    pageEnd: endPage,
                    chunkIDs: slice.map(\.id)
                ))
            }
            if !nodes.isEmpty { return nodes }
        }

        // 2. Fallback: group by unique breadcrumb sections or contiguous 4-page segments
        var groups: [(title: String, chunks: [HippoDatabase.ChunkLocator])] = []
        for ch in chunks {
            let label = ch.breadcrumb.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = label.isEmpty ? "\(cleanTitle) (S. \((ch.pageNumber - 1) / 4 * 4 + 1)–\((ch.pageNumber - 1) / 4 * 4 + 4))" : label
            if let last = groups.last, last.title == key {
                groups[groups.count - 1].chunks.append(ch)
            } else {
                groups.append((key, [ch]))
            }
        }
        // Cap excessively granular single-slide groups by merging tiny consecutive sections if > 40 sections
        if groups.count > 40 {
            var compact: [(title: String, chunks: [HippoDatabase.ChunkLocator])] = []
            let strideSize = max(2, groups.count / 24)
            for idx in stride(from: 0, to: groups.count, by: strideSize) {
                let batch = groups[idx..<min(groups.count, idx + strideSize)]
                let mergedChunks = batch.flatMap(\.chunks)
                let title = batch.first?.title ?? cleanTitle
                compact.append((title, mergedChunks))
            }
            groups = compact
        }

        for (i, grp) in groups.enumerated() where !grp.chunks.isEmpty {
            let pStart = grp.chunks.map(\.pageNumber).min() ?? 1
            let pEnd = grp.chunks.map(\.pageNumber).max() ?? pStart
            let summary = buildExtractiveSummary(preferred: "", chunks: grp.chunks.prefix(3).map(\.content), maxChars: 320)
            nodes.append(TreeNodeRecord(
                id: "tree_sec_\(doc.id)_\(i)",
                parentID: docNodeID,
                documentID: doc.id,
                collectionID: doc.collectionID,
                level: 1,
                kind: "section",
                title: HippoTextSanitizer.displayTitle(grp.title),
                summary: summary,
                pageStart: pStart,
                pageEnd: pEnd,
                chunkIDs: grp.chunks.map(\.id)
            ))
        }
        return nodes
    }

    static func buildExtractiveSummary(preferred: String, chunks: [String], maxChars: Int) -> String {
        let trimmedPref = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPref.count >= 60 {
            return String(trimmedPref.prefix(maxChars))
        }
        let joined = chunks.joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard joined.count > maxChars else { return joined }
        let prefix = String(joined.prefix(maxChars))
        if let dot = prefix.lastIndex(of: "."), prefix.distance(from: prefix.startIndex, to: dot) > maxChars / 2 {
            return String(prefix[...dot])
        }
        if let sp = prefix.lastIndex(of: " ") {
            return String(prefix[..<sp]) + " …"
        }
        return prefix + " …"
    }

    /// Deterministic spherical k-Means clustering over L2-normalized vectors (used for RAPTOR thematic clusters).
    public static func sphericalKMeans(vectors: [[Float]], k: Int, iterations: Int = 12) -> [Int] {
        let n = vectors.count
        guard n > 0 else { return [] }
        let clusters = max(1, min(k, n))
        let dim = vectors[0].count
        guard dim > 0 else { return Array(repeating: 0, count: n) }

        // Deterministic farthest-first (k-Means++ style) initialization for reproducible clusters
        var centroids: [[Float]] = [vectors[0]]
        while centroids.count < clusters {
            var bestIdx = 0
            var bestMinDist: Float = -1
            for i in 0..<n {
                var maxSim: Float = -1
                for c in centroids {
                    let sim = VectorMath.cosineSimilarity(vectors[i], c)
                    if sim > maxSim { maxSim = sim }
                }
                let dist = 1.0 - maxSim
                if dist > bestMinDist {
                    bestMinDist = dist
                    bestIdx = i
                }
            }
            centroids.append(vectors[bestIdx])
        }

        var assignments = Array(repeating: 0, count: n)
        for _ in 0..<max(1, iterations) {
            var changed = false
            for i in 0..<n {
                var bestC = 0
                var bestSim: Float = -.infinity
                for c in 0..<clusters {
                    let sim = VectorMath.cosineSimilarity(vectors[i], centroids[c])
                    if sim > bestSim {
                        bestSim = sim
                        bestC = c
                    }
                }
                if assignments[i] != bestC {
                    assignments[i] = bestC
                    changed = true
                }
            }
            if !changed { break }

            var sums = Array(repeating: [Float](repeating: 0, count: dim), count: clusters)
            var counts = Array(repeating: 0, count: clusters)
            for i in 0..<n {
                let c = assignments[i]
                vDSP_vadd(sums[c], 1, vectors[i], 1, &sums[c], 1, vDSP_Length(dim))
                counts[c] += 1
            }
            for c in 0..<clusters where counts[c] > 0 {
                var normSq: Float = 0
                vDSP_svesq(sums[c], 1, &normSq, vDSP_Length(dim))
                if normSq > 1e-12 {
                    var inv = 1.0 / normSq.squareRoot()
                    vDSP_vsmul(sums[c], 1, &inv, &sums[c], 1, vDSP_Length(dim))
                }
                centroids[c] = sums[c]
            }
        }
        return assignments
    }

    private static func summarizeRAPTORCluster(
        clusterIndex: Int,
        titles: [String],
        excerpts: String,
        settings: HippoSettings
    ) async -> (title: String, summary: String) {
        let fallbackTitle = titles.prefix(2).joined(separator: " · ")
        let fallbackSummary = "Themengruppe (\(titles.count) Dokumente): " + titles.prefix(6).joined(separator: ", ")

        let system = """
        Fasse die folgenden thematisch verwandten Dokumente zu einem kurzen Themencluster zusammen.
        Antworte in genau zwei Zeilen:
        TITEL: <kurzer prägnanter Themenname, max 6 Wörter>
        ZUSAMMENFASSUNG: <2–3 präzise Sätze über die gemeinsamen Inhalte und Zusammenhänge>
        """
        guard let raw = try? await HippoLLMService.shared.complete(
            task: .indexing, system: system, prompt: excerpts, settings: settings, maxTokens: 220
        ) else {
            return (fallbackTitle.isEmpty ? "Themencluster \(clusterIndex)" : fallbackTitle, fallbackSummary)
        }

        var parsedTitle = fallbackTitle
        var parsedSummary = ""
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.uppercased().hasPrefix("TITEL:") {
                let t = String(trimmed.dropFirst("TITEL:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { parsedTitle = t }
            } else if trimmed.uppercased().hasPrefix("ZUSAMMENFASSUNG:") {
                parsedSummary = String(trimmed.dropFirst("ZUSAMMENFASSUNG:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if !parsedSummary.isEmpty && !trimmed.isEmpty {
                parsedSummary += " " + trimmed
            }
        }
        return (parsedTitle.isEmpty ? "Themencluster \(clusterIndex)" : parsedTitle,
                parsedSummary.isEmpty ? fallbackSummary : parsedSummary)
    }

    private static func insertNode(
        _ node: TreeNodeRecord,
        vector: [Float],
        updatedAt: Double,
        encoder: JSONEncoder,
        db: HippoDatabase
    ) throws {
        let cidsJSON = String(data: (try? encoder.encode(node.chunkIDs)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        let blob = vector.isEmpty ? Data() : VectorMath.encodeFloat32Blob(vector)
        try db.run("""
            INSERT INTO tree_nodes (
                id, parent_id, document_id, collection_id, level, kind, title, summary,
                page_start, page_end, chunk_ids_json, embedding, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                parent_id = excluded.parent_id,
                level = excluded.level,
                kind = excluded.kind,
                title = excluded.title,
                summary = excluded.summary,
                page_start = excluded.page_start,
                page_end = excluded.page_end,
                chunk_ids_json = excluded.chunk_ids_json,
                embedding = excluded.embedding,
                updated_at = excluded.updated_at
        """, [
            .text(node.id),
            node.parentID.map { .text($0) } ?? .null,
            node.documentID.map { .text($0) } ?? .null,
            node.collectionID.map { .text($0) } ?? .null,
            .int(node.level),
            .text(node.kind),
            .text(node.title),
            .text(node.summary),
            .int(node.pageStart),
            .int(node.pageEnd),
            .text(cidsJSON),
            .blob(blob),
            .double(updatedAt)
        ])
    }
}
