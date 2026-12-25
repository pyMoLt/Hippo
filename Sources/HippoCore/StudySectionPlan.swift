import Foundation

/// Divides the documents of a scope into the sections of a thorough study sheet. Every document takes part, and no
/// section holds more than its writer reads: what does not fit is left out here, evenly, and never cut off silently.
enum StudySectionPlan {
    /// Characters one section writer gets to read, as many as in the focus mode.
    static let sectionLength = 14_000
    /// More sections make a sheet nobody reads, and take a local model more than a few minutes.
    static let maxSections = 24
    /// Less than this says too little about a document.
    static let minimumShare = 3_500
    static let maxDocuments = maxSections * (sectionLength / minimumShare)

    typealias Chunk = HippoDatabase.ChunkLocator

    /// A chunk as it stands in the source text, with its number and place in front.
    static func length(_ chunk: Chunk) -> Int { chunk.content.count + chunk.breadcrumb.count + 16 }
    static func length(_ chunks: [Chunk]) -> Int { chunks.reduce(0) { $0 + length($1) } }

    /// Most text of one document that still keeps the sheet within `maxSections`. Shorter documents are read whole.
    static func share(lengths: [Int]) -> Int {
        var share = lengths.max() ?? 0
        while share > minimumShare, sectionCount(lengths.map { min($0, share) }) > maxSections { share = max(minimumShare, share * 9 / 10) }
        return share
    }

    /// Sections needed when neighbours share one as long as both fit.
    static func sectionCount(_ lengths: [Int]) -> Int {
        var count = 0, room = 0
        for length in lengths {
            let parts = max(1, Int((Double(length) / Double(sectionLength)).rounded(.up)))
            for _ in 0..<parts {
                let part = length / parts
                if part <= room { room -= part } else { (count, room) = (count + 1, sectionLength - part) }
            }
        }
        return count
    }

    /// The chunks to read when a document is longer than its share: around the hits, else from every part of it.
    static func chosen(_ chunks: [Chunk], hits: [String], vectors: @autoclosure () -> [String: [Float]], budget: Int) -> [Chunk] {
        let total = length(chunks)
        guard total > budget, !chunks.isEmpty else { return chunks }
        let passages = chunks.map { DocumentExplorer.Passage(id: $0.id, page: $0.pageNumber, breadcrumb: $0.breadcrumb, text: $0.content) }
        let known = Set(chunks.map(\.id))
        func picked(_ part: [DocumentExplorer.Passage]) -> [Chunk] {
            let ids = Set(part.map(\.id))
            return chunks.filter { ids.contains($0.id) }
        }
        if hits.contains(where: known.contains) {
            return picked(DocumentExplorer.pick(passages, around: hits, vectors: [:], budget: budget * chunks.reduce(0) { $0 + $1.content.count } / total))
        }
        let vectors = vectors()
        var limit = max(1, budget * chunks.count / total)
        while true {
            let result = picked(DocumentExplorer.overview(passages, vectors: vectors, limit: limit, budget: 0))
            if limit == 1 || length(result) <= budget { return result }
            limit -= 1
        }
    }

    /// Even parts that one writer can read.
    static func parts(_ chunks: [Chunk]) -> [[Chunk]] {
        let total = length(chunks)
        guard total > sectionLength else { return chunks.isEmpty ? [] : [chunks] }
        // A chunk on the border may reach half its length into the next part.
        let room = max(1, sectionLength - (chunks.map(length).max() ?? 0) / 2)
        let count = Int((Double(total) / Double(room)).rounded(.up)), target = Double(total) / Double(count)
        var parts: [[Chunk]] = Array(repeating: [], count: count), position = 0
        for chunk in chunks {
            let next = length(chunk)
            parts[min(count - 1, Int((Double(position) + Double(next) / 2) / target))].append(chunk)
            position += next
        }
        return parts.filter { !$0.isEmpty }
    }

    /// Whether a text names one of the words of the topic.
    static func names(_ topic: String, in text: String) -> Bool {
        let text = StudySynthesisPipeline.normalizeForQuoteMatch(text)
        return StudySynthesisPipeline.normalizeForQuoteMatch(topic).split(separator: " ").contains { $0.count >= 5 && text.contains($0) }
    }

    /// Every n-th document when there are more than a sheet can hold.
    static func spread<T>(_ items: [T], limit: Int) -> [T] {
        guard items.count > limit, limit > 0 else { return items }
        return (0..<limit).map { items[$0 * items.count / limit] }
    }
}

extension StudySynthesisPipeline {
    /// How much of the scope a thorough sheet was written from.
    public struct ScopeReading: Codable, Equatable, Sendable {
        public var documentsRead: Int
        public var documentsInScope: Int
        /// Share of the text of all documents in the scope.
        public var textPercent: Int
        public var isComplete: Bool { documentsRead >= documentsInScope && textPercent >= 100 }

        public init(documentsRead: Int, documentsInScope: Int, textPercent: Int) {
            self.documentsRead = documentsRead
            self.documentsInScope = documentsInScope
            self.textPercent = textPercent
        }
    }

    /// Neighbouring groups share a section as long as its writer can read both.
    static func packed(_ groups: [SourceSectionGroup]) -> [SourceSectionGroup] {
        var result: [[SourceSectionGroup]] = [], size = 0
        for group in groups {
            let length = group.text.count + group.title.count + 6
            if result.isEmpty || size + length > StudySectionPlan.sectionLength {
                result.append([group])
                size = length
            } else {
                result[result.count - 1].append(group)
                size += length
            }
        }
        return result.map { slice in
            guard slice.count > 1 else { return slice[0] }
            var ids: [String] = []
            for id in slice.flatMap(\.documentIDs) where !ids.contains(id) { ids.append(id) }
            var headers: [String] = []
            for header in slice.map(\.citationHeader) where !headers.contains(header) { headers.append(header) }
            return SourceSectionGroup(
                title: joinedTitle(slice.map(\.title)),
                documentIDs: ids,
                citationHeader: headers.joined(separator: "; "),
                text: slice.map { "### \($0.title)\n\($0.text)" }.joined(separator: "\n\n"),
                pageStart: slice.map(\.pageStart).min() ?? 1,
                pageEnd: slice.map(\.pageEnd).max() ?? 1,
                figures: Array(slice.flatMap(\.figures).prefix(4)),
                parts: ids.count > 1 ? slice : []
            )
        }
    }

    /// Parts of a section, one per document, that the written text cites nowhere. Models like to drop the second subject.
    static func droppedParts(of group: SourceSectionGroup, in text: String) -> [SourceSectionGroup] {
        let cited = Set(CitationIndexing.cited(in: text))
        // Without any citation nothing can be told.
        guard !cited.isEmpty else { return [] }
        return group.parts.filter { cited.isDisjoint(with: passageNumbers(in: $0.text)) }
    }

    static func passageNumbers(in text: String) -> Set<Int> {
        let ns = text as NSString
        let label = try! NSRegularExpression(pattern: #"(?m)^\[(\d{1,4})\] S\. "#)
        return Set(label.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { Int(ns.substring(with: $0.range(at: 1))) })
    }

    /// A text that ran into the length limit ends with its last whole sentence, not in the middle of a word.
    static func withoutBrokenEnd(_ raw: String) -> String {
        var lines = raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        while let last = lines.last?.trimmingCharacters(in: .whitespaces) {
            // Headings, rules and labels without anything below them, and broken lines, go one after the other.
            let isEmptyShell = last.isEmpty || last.hasPrefix("#") || last.allSatisfy { "-*_".contains($0) }
            let isTableRow = last.hasPrefix("|")
            if !isEmptyShell, isTableRow ? last.hasSuffix("|") : (last.last.map { ".!?…])“\"*|`".contains($0) } ?? false) { break }
            if !isEmptyShell, !isTableRow, let end = last.range(of: #"^.*[.!?\]](?=\s)"#, options: .regularExpression), last.distance(from: last.startIndex, to: end.upperBound) >= 40 {
                lines[lines.count - 1] = String(last[end])
                break
            }
            // Short bullets without a full stop are common; only the very last line of a cut text is broken.
            if !isEmptyShell, !isTableRow, last.count < 90, last.range(of: #"^([-*•]|\d+\.)\s"#, options: .regularExpression) != nil, last.last?.isLetter == true, lines.count > 1,
               lines[lines.count - 2].trimmingCharacters(in: .whitespaces).last?.isLetter == true { break }
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
