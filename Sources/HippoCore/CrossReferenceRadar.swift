import Foundation
import NaturalLanguage

/// Finds the places in other documents that deal with the open page – without a language model. The stored passage
/// vectors say what is similar in meaning, the graph store (when built) which technical terms are shared.
public enum CrossReferenceRadar {
    public struct Reference: Identifiable, Equatable, Sendable {
        public var id: String { anchor.documentID }
        public var anchor: SourceAnchor
        /// Technical terms both places have in common, most specific first.
        public var sharedTerms: [String]
        /// 0…1
        public var score: Double
    }

    /// Similarity below which a passage is only the same subject area, not the same topic.
    static let minimumSimilarity: Float = 0.45
    static let vectorWeight = 0.7

    public static func references(db: HippoDatabase, documentID: String, page: Int, limit: Int = 5) throws -> [Reference] {
        let chunks = try chunks(db: db, documentID: documentID, page: page)
        guard !chunks.isEmpty else { return [] }
        let shared = try sharedEntities(db: db, chunkIDs: chunks.map(\.id), documentID: documentID)
        let similar = try similarPassages(db: db, chunkIDs: chunks.map(\.id), documentID: documentID)

        // One place per document: the passage that is closest, else the one with the most shared terms.
        var candidates: [String: (chunkID: String, similarity: Double, terms: [String], termScore: Double)] = [:]
        let strongest = shared.values.map(\.score).max() ?? 1
        for (document, entry) in shared {
            candidates[document] = (entry.chunkID, 0, entry.terms, entry.score / max(strongest, 0.001))
        }
        for (document, hit) in similar {
            let terms = candidates[document]
            candidates[document] = (hit.chunkID, Double(hit.score), terms?.terms ?? [], terms?.termScore ?? 0)
        }
        let hasGraph = !shared.isEmpty
        let ranked = candidates.map { document, c in
            (document: document, entry: c, score: hasGraph ? vectorWeight * c.similarity + (1 - vectorWeight) * c.termScore : c.similarity)
        }
        .filter { $0.entry.similarity > 0 || $0.entry.terms.count >= 2 }
        .sorted { ($0.score, $1.document) > ($1.score, $0.document) }
        .prefix(limit)

        let pageWords = specificWords(chunks.map(\.content).joined(separator: " "))
        return try ranked.compactMap { item in
            guard let place = try place(db: db, chunkID: item.entry.chunkID) else { return nil }
            var terms = item.entry.terms
            if terms.isEmpty {
                // Without a graph store the terms are read from the two texts.
                let other = Set(specificWords(place.content).map { $0.lowercased() })
                let common = pageWords.filter { other.contains($0.lowercased()) }
                let frequency = (try? db.documentFrequencies(of: common, cap: 400)) ?? [:]
                terms = common.sorted { (frequency[$0] ?? 1) < (frequency[$1] ?? 1) }
            }
            let anchor = SourceAnchor(
                documentID: item.document, documentTitle: HippoTextSanitizer.displayTitle(place.title), collectionID: place.collectionID,
                chunkID: item.entry.chunkID, pageNumber: place.page,
                timestampSeconds: DocumentFormats.isAudioOrVideo(place.path) ? SourceAnchor.seconds(fromTimecode: place.breadcrumb) : nil,
                sectionTitle: HippoTextSanitizer.displayTitle(place.breadcrumb.components(separatedBy: " > ").dropFirst().joined(separator: " › ")),
                excerpt: HippoTextSanitizer.cleanText(place.content)
            )
            return Reference(anchor: anchor, sharedTerms: Array(terms.prefix(4)), score: min(1, item.score))
        }
    }

    // MARK: Graph store

    private static func sharedEntities(db: HippoDatabase, chunkIDs: [String], documentID: String) throws
        -> [String: (chunkID: String, terms: [String], score: Double)] {
        let marks = Array(repeating: "?", count: chunkIDs.count).joined(separator: ",")
        // Terms that occur nearly everywhere ("Patient") say nothing about a page; rare ones count most.
        var terms: [String: [(chunk: String, term: String, weight: Double)]] = [:]
        try db.query("""
            SELECT other.document_id, other.chunk_id, e.display, e.doc_freq, MAX(other.weight)
            FROM graph_entities e
            JOIN graph_edges other ON other.entity_id = e.id AND other.document_id <> ?
            WHERE e.doc_freq BETWEEN 2 AND 60
              AND e.id IN (SELECT entity_id FROM graph_edges WHERE chunk_id IN (\(marks)))
            GROUP BY other.document_id, e.id
        """, [.text(documentID)] + chunkIDs.map(HippoDatabase.BindValue.text)) { stmt in
            let frequency = Double(max(2, db.colInt(stmt, 3)))
            terms[db.colText(stmt, 0), default: []].append((db.colText(stmt, 1), db.colText(stmt, 2), 1 / log2(frequency + 1)))
        }
        return terms.mapValues { entries in
            let sorted = entries.sorted { ($0.weight, $1.term) > ($1.weight, $0.term) }
            let chunk = Dictionary(grouping: entries, by: \.chunk).max { a, b in
                (a.value.reduce(0) { $0 + $1.weight }, b.key) < (b.value.reduce(0) { $0 + $1.weight }, a.key)
            }?.key ?? ""
            return (chunk, sorted.map(\.term), entries.reduce(0) { $0 + $1.weight })
        }
    }

    // MARK: Vectors

    private static func similarPassages(db: HippoDatabase, chunkIDs: [String], documentID: String) throws -> [String: (chunkID: String, score: Float)] {
        guard let index = try? db.vectorIndex(for: db.activeVectorSpace()) else { return [:] }
        let rows = chunkIDs.compactMap { index.row(ofChunk: $0) }
        guard !rows.isEmpty else { return [:] }
        // The mean of the page's passages stands for the page.
        var mean = [Float](repeating: 0, count: index.dimension)
        for row in rows { for (i, v) in index.vector(ofRow: row).enumerated() { mean[i] += v } }
        let length = mean.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return [:] }
        let scores = index.scores(query: mean.map { $0 / length })

        var best: [String: (chunkID: String, score: Float)] = [:]
        for (row, score) in scores.enumerated() where score >= minimumSimilarity {
            let document = index.documentID(ofRow: row)
            if document != documentID, score > best[document]?.score ?? 0 { best[document] = (index.chunkIDs[row], score) }
        }
        return best
    }

    // MARK: Text

    private struct Chunk { let id: String; let content: String }

    private static func chunks(db: HippoDatabase, documentID: String, page: Int) throws -> [Chunk] {
        var out: [Chunk] = []
        try db.query("SELECT id, content FROM chunks WHERE document_id = ? AND page_number = ? ORDER BY chunk_index",
                     [.text(documentID), .int(page)]) { stmt in
            out.append(Chunk(id: db.colText(stmt, 0), content: db.colText(stmt, 1)))
        }
        return out
    }

    private static func place(db: HippoDatabase, chunkID: String) throws
        -> (title: String, path: String, collectionID: String, page: Int, breadcrumb: String, content: String)? {
        var found: (String, String, String, Int, String, String)?
        try db.query("""
            SELECT d.title, d.file_path, d.collection_id, c.page_number, c.breadcrumb, c.content
            FROM chunks c JOIN documents d ON d.id = c.document_id WHERE c.id = ?
        """, [.text(chunkID)]) { stmt in
            found = (db.colText(stmt, 0), db.colText(stmt, 1), db.colText(stmt, 2), db.colInt(stmt, 3), db.colText(stmt, 4), db.colText(stmt, 5))
        }
        return found
    }

    /// Terms that are typical of a text: frequent in it, rare in the rest of the library. Words of page templates
    /// ("Lesezeit") and everyday words ("Meistens") occur everywhere and drop out.
    public static func characteristicTerms(db: HippoDatabase, texts: [String], limit: Int) -> [String] {
        let words = Array(specificWords(texts.joined(separator: " ")).prefix(90))
        let total = max(1, (try? db.countDocuments()) ?? 1)
        // Too few documents to tell what is common.
        guard total >= 12 else { return nouns(among: Array(words.prefix(limit * 2)), in: texts, limit: limit) }
        let cap = max(8, total / 5)
        let frequency = (try? db.documentFrequencies(of: words, cap: cap)) ?? [:]
        let ranked = words.enumerated()
            .compactMap { rank, word -> (word: String, score: Double)? in
                let documents = frequency[word] ?? 1
                guard documents < cap else { return nil }
                // `words` is sorted by frequency in the text.
                return (word, log(Double(total) / Double(max(1, documents))) / sqrt(Double(rank) + 4))
            }
            .sorted { ($0.score, $1.word) > ($1.score, $0.word) }
            .prefix(limit * 2).map(\.word)
        return nouns(among: ranked, in: texts, limit: limit)
    }

    /// Capitalised words also begin sentences and headings: without adjectives, verbs and first names
    /// ("Präterminale", "William"). Each word is judged where it first stands, not on its own.
    static func nouns(among words: [String], in texts: [String], limit: Int) -> [String] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .nameType])
        var result: [String] = []
        for word in words where result.count < limit {
            var isTerm = true
            for text in texts {
                guard let found = text.range(of: word) else { continue }
                let start = text.index(found.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(found.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
                let window = String(text[start..<end])
                guard let place = window.range(of: word) else { break }
                tagger.string = window
                let kind = tagger.tag(at: place.lowerBound, unit: .word, scheme: .lexicalClass).0
                let name = tagger.tag(at: place.lowerBound, unit: .word, scheme: .nameType).0
                isTerm = ![.adjective, .adverb, .verb, .determiner, .pronoun, .preposition].contains(kind) && name != .personalName
                break
            }
            if isTerm { result.append(word) }
        }
        return result
    }

    /// Long capitalised words (German nouns and proper names), most frequent first.
    public static func specificWords(_ text: String) -> [String] { wordCounts(text).map(\.word) }

    static func wordCounts(_ text: String) -> [(word: String, count: Int)] {
        let common: Set<String> = ["patienten", "patientinnen", "patientin", "therapie", "diagnose", "diagnostik", "behandlung", "erkrankung", "erkrankungen",
                                   "definition", "abbildung", "tabelle", "kapitel", "symptome", "ursachen", "beispiel", "auftreten", "semester", "vorlesung"]
        var counts: [String: (word: String, count: Int, first: Int)] = [:]
        for (i, raw) in text.split(whereSeparator: { !$0.isLetter && $0 != "-" }).enumerated() {
            let word = raw.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            guard word.count >= 7, word.first?.isUppercase == true, !common.contains(word.lowercased()) else { continue }
            let key = word.lowercased()
            // Page headers in capitals must not decide how a word is written.
            let known = counts[key]?.word
            let written = known == nil || known == known?.uppercased() ? word : known!
            counts[key] = (written, (counts[key]?.count ?? 0) + 1, counts[key]?.first ?? i)
        }
        return counts.values.sorted { ($0.count, $1.first) > ($1.count, $0.first) }.map { ($0.word, $0.count) }
    }
}
