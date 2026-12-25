import Foundation

/// What a search returns: passages and figures together (default), or only one kind.
public enum SearchContentMode: String, Codable, CaseIterable, Sendable {
    case all, text, figures, tables

    public var displayName: String {
        switch self {
        case .all: return "Alles"
        case .text: return "Text"
        case .figures: return "Bilder"
        case .tables: return "Tabellen"
        }
    }

    public var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .text: return "text.alignleft"
        case .figures: return "photo"
        case .tables: return "tablecells"
        }
    }
}

/// Merges text and figure hits by rank (reciprocal rank fusion). Raw scores of the two kinds are not
/// comparable: text-to-image similarities sit systematically lower than text-to-text. Ranks are.
public enum SearchFusion {
    /// - Parameters:
    ///   - minFigureScore: figures below this similarity do not take part (a figure list is never empty,
    ///     even when nothing fits; without this floor text and images would simply alternate).
    ///   - k: RRF constant; 60 is the common default.
    public static func fuse(
        text: [SearchResultItem],
        figures: [FigureResultItem],
        mode: SearchContentMode,
        topK: Int,
        minFigureScore: Double,
        k: Double = 60,
        allFiguresByPage: [String: [FigureResultItem]] = [:]
    ) -> [SearchResultItem] {
        switch mode {
        case .text:
            return renumber(Array(text.prefix(topK)))
        case .figures:
            return renumber(figures.prefix(topK).enumerated().map { i, f in
                let pageFigs = allFiguresByPage["\(f.documentID)#\(f.pageNumber)"]
                return SearchResultItem(figureHit: f, rank: i + 1, score: f.score, allFiguresOnPage: pageFigs)
            })
        case .tables:
            let tableFigs = figures.filter { isTableFigure(label: $0.label, caption: $0.caption) }
            let tableText = text.filter { isTablePassage(content: $0.matchedContent, breadcrumb: $0.breadcrumb) }
            if tableText.isEmpty {
                return renumber(tableFigs.prefix(topK).enumerated().map { i, f in
                    let pageFigs = allFiguresByPage["\(f.documentID)#\(f.pageNumber)"]
                    return SearchResultItem(figureHit: f, rank: i + 1, score: f.score, allFiguresOnPage: pageFigs)
                })
            }
            return fuseCombined(text: tableText, figures: tableFigs, topK: topK, minFigureScore: minFigureScore,
                                k: k, allFiguresByPage: allFiguresByPage)
        case .all:
            return fuseCombined(text: text, figures: figures, topK: topK, minFigureScore: minFigureScore,
                                k: k, allFiguresByPage: allFiguresByPage)
        }
    }

    /// True when a figure label or caption denotes a table (Tab. / Tabelle / Table).
    public static func isTableFigure(label: String, caption: String) -> Bool {
        // "Tab. C-1.2" at the beginning; further back, or in the middle of a sentence ("Tab. 5.1 aufgeführten Erreger"),
        // the word only refers to a table somewhere else.
        if caption.range(of: #"^\s*([Tt]ab\.?|[Tt]abelle|[Tt]able)\s*([A-Za-z]-?)?\d[\w.\-]*,?\s+\p{Ll}"#, options: .regularExpression) != nil { return false }
        // Text recognition reads "Table 1:" as "Table l..".
        return [label, caption].contains { $0.range(of: #"^\s*(tab\.?|tabelle|table)\s*(([a-z]-?)?\d|[li](?=[.:\s]|$))"#, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// True when a passage references or formats a table (Tab. / Tabelle / Table / Markdown table lines).
    public static func isTablePassage(content: String, breadcrumb: String) -> Bool {
        let s = (breadcrumb + " " + content).lowercased()
        if s.contains("tab.") || s.contains("tabelle") || s.contains("table ") { return true }
        let pipeLines = content.split(separator: "\n").filter { $0.filter({ $0 == "|" }).count >= 2 }.count
        return pipeLines >= 2
    }

    private static func fuseCombined(
        text: [SearchResultItem],
        figures: [FigureResultItem],
        topK: Int,
        minFigureScore: Double,
        k: Double,
        allFiguresByPage: [String: [FigureResultItem]]
    ) -> [SearchResultItem] {
        let eligible = figures.filter { $0.score >= minFigureScore }
        var scored: [(item: SearchResultItem, rrf: Double)] = text.enumerated().map { i, t in (t, 1 / (k + Double(i + 1))) }
        var figureRank = 0
        for f in eligible {
            // The page is already a text hit: its card shows the page's figures, a second card would repeat it.
            if text.contains(where: { $0.documentID == f.documentID && $0.pageNumber == f.pageNumber }) { continue }
            figureRank += 1
            let pageFigs = allFiguresByPage["\(f.documentID)#\(f.pageNumber)"]
            let hit = SearchResultItem(figureHit: f, rank: 0, score: f.score, allFiguresOnPage: pageFigs)
            scored.append((hit, 1 / (k + Double(figureRank))))
        }
        // Stable: on equal fusion score the text hit stays first.
        let ordered = scored.enumerated().sorted { a, b in
            a.element.rrf != b.element.rrf ? a.element.rrf > b.element.rrf : a.offset < b.offset
        }.map(\.element.item)
        return renumber(Array(ordered.prefix(topK)))
    }

    private static func renumber(_ items: [SearchResultItem]) -> [SearchResultItem] {
        items.enumerated().map { i, item in
            var c = item
            c.rank = i + 1
            return c
        }
    }
}

/// How much each ranking counts in the passage search (weighted reciprocal rank fusion, k = 60). The vector ranking
/// always counts 1. Equal or word-heavy fusion lowers every good model;
/// the best models do best on vectors alone, weaker ones gain from the trigram (compound-word) list. An "exact"
/// list – passages containing all query words – is neutral for paraphrased questions and
/// lifts searches for exact terms.
public struct SearchWeights: Codable, Equatable, Sendable {
    /// Any query word, BM25.
    public var word: Double
    /// All query words (stop words dropped), BM25.
    public var exact: Double
    /// Word stems as substrings (trigram index): parts of German compounds, typos.
    public var trigram: Double

    public init(word: Double, exact: Double, trigram: Double) {
        self.word = word
        self.exact = exact
        self.trigram = trigram
    }

    /// Lab-tuned default for a text model: ★★★ models vectors + exact; others also the trigram list.
    public static func recommended(for modelID: String) -> SearchWeights {
        let stars = ModelCatalog.model(id: modelID)?.accuracyStars ?? 2
        return SearchWeights(word: 0, exact: 0.25, trigram: stars >= 3 ? 0 : 0.25)
    }

    /// Weighted RRF over ranked id lists; the first list is the vector ranking (weight 1).
    public static func fuse(vector: [String], word: [String], exact: [String], trigram: [String],
                            weights: SearchWeights, k: Double = 60) -> [String: Double] {
        var scores: [String: Double] = [:]
        func add(_ list: [String], _ w: Double) {
            guard w > 0 else { return }
            for (r, id) in list.enumerated() { scores[id, default: 0] += w / (k + Double(r + 1)) }
        }
        add(vector, 1)
        add(word, weights.word)
        add(exact, weights.exact)
        add(trigram, weights.trigram)
        return scores
    }
}

/// Parent-Document / Auto-Merging Retrieval: when multiple hits come from the same parent section
/// (identical document + breadcrumb, or adjacent chunk indices on consecutive pages), merges them
/// into one contiguous passage block so small/medium LLMs receive coherent context without repetition.
public enum ParentSectionMerger {
    public static func merge(
        _ items: [SearchResultItem],
        maxMergedChars: Int = 2600,
        fetchBridgeChunk: ((_ documentID: String, _ chunkIndex: Int) -> String?)? = nil
    ) -> [SearchResultItem] {
        guard items.count > 1 else { return items }
        var consumed = Set<Int>()
        var merged: [SearchResultItem] = []

        for i in items.indices {
            if consumed.contains(i) { continue }
            let anchor = items[i]
            // Figure-only hits stay standalone.
            if anchor.isFigure {
                merged.append(anchor)
                consumed.insert(i)
                continue
            }

            var groupIndices = [i]
            for j in (i + 1)..<items.count where !consumed.contains(j) {
                let cand = items[j]
                guard !cand.isFigure, cand.documentID == anchor.documentID else { continue }
                let sameSection = !anchor.breadcrumb.isEmpty && anchor.breadcrumb == cand.breadcrumb
                    && abs(anchor.pageNumber - cand.pageNumber) <= 2
                let adjacentChunks: Bool
                if let aIdx = anchor.chunkIndex, let cIdx = cand.chunkIndex {
                    adjacentChunks = abs(aIdx - cIdx) <= 2 && abs(anchor.pageNumber - cand.pageNumber) <= 1
                } else {
                    adjacentChunks = false
                }
                if sameSection || adjacentChunks {
                    groupIndices.append(j)
                }
            }

            if groupIndices.count == 1 {
                merged.append(anchor)
                consumed.insert(i)
                continue
            }

            for idx in groupIndices { consumed.insert(idx) }
            let ordered = groupIndices.map { items[$0] }.sorted {
                let lIdx = $0.chunkIndex ?? Int.max
                let rIdx = $1.chunkIndex ?? Int.max
                return lIdx != rIdx ? lIdx < rIdx : $0.pageNumber < $1.pageNumber
            }

            var combinedText = ""
            var combinedFigs: [FigureResultItem] = []
            var seenFigIDs = Set<String>()
            var lastChunkIndex: Int? = nil

            for piece in ordered {
                // If there is a single skipped chunk between two hits in the same section, bridge it cleanly.
                if let prevIdx = lastChunkIndex, let curIdx = piece.chunkIndex, curIdx == prevIdx + 2,
                   let bridge = fetchBridgeChunk?(anchor.documentID, prevIdx + 1),
                   combinedText.count + bridge.count < maxMergedChars {
                    combinedText = appendDeduplicated(combinedText, bridge)
                }
                if combinedText.count < maxMergedChars {
                    let room = maxMergedChars - combinedText.count
                    let textToAdd = piece.matchedContent.count > room
                        ? String(piece.matchedContent.prefix(room)) + " …"
                        : piece.matchedContent
                    combinedText = appendDeduplicated(combinedText, textToAdd)
                }
                for fig in piece.figuresOnPage where seenFigIDs.insert(fig.id).inserted {
                    combinedFigs.append(fig)
                }
                if let curIdx = piece.chunkIndex {
                    lastChunkIndex = curIdx
                }
            }

            var out = anchor
            out.matchedContent = combinedText
            out.contextBefore = ordered.first?.contextBefore ?? anchor.contextBefore
            out.contextAfter = ordered.last?.contextAfter ?? anchor.contextAfter
            out.figuresOnPage = combinedFigs
            out.score = ordered.map(\.score).max() ?? anchor.score
            out.mergedNeighborCount = (anchor.mergedNeighborCount ?? 0) + (groupIndices.count - 1)
            merged.append(out)
        }

        return merged.enumerated().map { idx, item in
            var copy = item
            copy.rank = idx + 1
            return copy
        }
    }

    /// Concatenates `next` onto `base`, trimming any overlapping suffix/prefix created by chunk overlap.
    static func appendDeduplicated(_ base: String, _ next: String) -> String {
        let a = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        if a.contains(b) { return a }

        let maxCheck = min(220, a.count, b.count)
        if maxCheck >= 24 {
            let aSuffix = String(a.suffix(maxCheck))
            let bPrefix = String(b.prefix(maxCheck))
            for len in stride(from: maxCheck, through: 24, by: -1) {
                if aSuffix.suffix(len) == bPrefix.prefix(len) {
                    let remainder = String(b.dropFirst(len)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return remainder.isEmpty ? a : a + "\n" + remainder
                }
            }
        }
        return a + "\n\n" + b
    }
}
