import Foundation

/// The one way the whole app refers to a place in a document: citations in answers and study material, sources of cards,
/// reader jumps and study plans. Title and excerpt are snapshots, so a reference stays readable when its document is gone.
public struct SourceAnchor: Codable, Hashable, Identifiable, Sendable {
    public static let maxExcerptLength = 600

    public var id: String
    /// Citation number `[1]`, `[2]`, …; 0 when the anchor is not numbered.
    public var index: Int
    public var documentID: String
    public var documentTitle: String
    public var collectionID: String
    public var chunkID: String?
    /// 1-based.
    public var pageNumber: Int
    /// Position in a recording.
    public var timestampSeconds: Double?
    public var figureID: String?
    /// Area on the page (0…1, origin top left).
    public var bbox: NormalizedRect?
    public var sectionTitle: String
    /// Original wording, at most `maxExcerptLength` characters.
    public var excerpt: String
    /// The user has compared the statement with the source.
    public var verifiedByUser: Bool

    public init(
        id: String? = nil,
        index: Int = 0,
        documentID: String,
        documentTitle: String = "",
        collectionID: String = "",
        chunkID: String? = nil,
        pageNumber: Int = 1,
        timestampSeconds: Double? = nil,
        figureID: String? = nil,
        bbox: NormalizedRect? = nil,
        sectionTitle: String = "",
        excerpt: String = "",
        verifiedByUser: Bool = false
    ) {
        let page = max(1, pageNumber)
        self.id = id ?? "\(documentID):\(page):\(chunkID ?? figureID ?? "\(index)")"
        self.index = max(0, index)
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.collectionID = collectionID
        self.chunkID = chunkID
        self.pageNumber = page
        self.timestampSeconds = timestampSeconds
        self.figureID = figureID
        self.bbox = bbox
        self.sectionTitle = sectionTitle
        self.excerpt = Self.clip(excerpt)
        self.verifiedByUser = verifiedByUser
    }

    /// Fields added later must not make anchors stored by an earlier version unreadable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id),
            index: try c.decodeIfPresent(Int.self, forKey: .index) ?? 0,
            documentID: try c.decodeIfPresent(String.self, forKey: .documentID) ?? "",
            documentTitle: try c.decodeIfPresent(String.self, forKey: .documentTitle) ?? "",
            collectionID: try c.decodeIfPresent(String.self, forKey: .collectionID) ?? "",
            chunkID: try c.decodeIfPresent(String.self, forKey: .chunkID),
            pageNumber: try c.decodeIfPresent(Int.self, forKey: .pageNumber) ?? 1,
            timestampSeconds: try c.decodeIfPresent(Double.self, forKey: .timestampSeconds),
            figureID: try c.decodeIfPresent(String.self, forKey: .figureID),
            bbox: try c.decodeIfPresent(NormalizedRect.self, forKey: .bbox),
            sectionTitle: try c.decodeIfPresent(String.self, forKey: .sectionTitle) ?? "",
            excerpt: try c.decodeIfPresent(String.self, forKey: .excerpt) ?? "",
            verifiedByUser: try c.decodeIfPresent(Bool.self, forKey: .verifiedByUser) ?? false
        )
    }

    /// Anchor of a search hit (text passage, figure or a place in a recording).
    public init(hit: SearchResultItem, index: Int, verifiedByUser: Bool = false) {
        let parts = hit.breadcrumb.components(separatedBy: " > ")
        let isRecording = DocumentFormats.isAudioOrVideo(hit.documentPath)
        let section = parts.count > 1 ? parts.dropFirst().joined(separator: " › ") : ""
        self.init(
            index: index,
            documentID: hit.documentID,
            documentTitle: HippoTextSanitizer.displayTitle(hit.documentTitle),
            collectionID: hit.collectionID,
            chunkID: hit.isFigure ? nil : hit.chunkID,
            pageNumber: hit.pageNumber,
            timestampSeconds: isRecording ? parts.last.flatMap(Self.seconds(fromTimecode:)) : nil,
            figureID: hit.figure?.figureID,
            bbox: hit.figure?.bbox,
            sectionTitle: HippoTextSanitizer.displayTitle(section),
            excerpt: HippoTextSanitizer.cleanText(hit.matchedContent),
            verifiedByUser: verifiedByUser
        )
    }

    /// Anchor of an indexed passage.
    public init(chunk: HippoDatabase.ChunkLocator, document: LibraryDocument, index: Int) {
        let section = chunk.breadcrumb.components(separatedBy: " > ").dropFirst().joined(separator: " › ")
        self.init(
            index: index, documentID: document.id, documentTitle: HippoTextSanitizer.displayTitle(document.title),
            collectionID: document.collectionID, chunkID: chunk.id, pageNumber: chunk.pageNumber,
            timestampSeconds: DocumentFormats.isAudioOrVideo(document.filePath) ? Self.seconds(fromTimecode: section) : nil,
            sectionTitle: HippoTextSanitizer.displayTitle(section), excerpt: HippoTextSanitizer.cleanText(chunk.content)
        )
    }

    /// "S. 12" or, in a recording, "24:15".
    public var locationLabel: String {
        if let timestampSeconds { return Self.timecode(timestampSeconds) }
        return Self.pageLabel(pageNumber)
    }

    /// "S. 12"
    public static func pageLabel(_ page: Int) -> String { String(format: "S. %ld".localizedText(), page) }

    private static func clip(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxExcerptLength else { return trimmed }
        let cut = trimmed.prefix(maxExcerptLength - 1)
        // End at a word, unless the text has no usable gap near the end.
        let end = cut.lastIndex(where: \.isWhitespace).flatMap { cut.distance(from: $0, to: cut.endIndex) < 40 ? $0 : nil } ?? cut.endIndex
        return cut[..<end].trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    // MARK: Time codes

    /// "1:02:03", "24:15" or the start of a range such as "24:15 – 25:40".
    public static func seconds(fromTimecode text: String) -> Double? {
        guard let range = text.range(of: #"\d{1,2}(?::\d{2}){1,2}"#, options: .regularExpression) else { return nil }
        return text[range].split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
    }

    public static func timecode(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: Storage

    public static func decodeList(_ json: String) -> [SourceAnchor] {
        guard json.count > 2 else { return [] }
        return (try? JSONDecoder().decode([SourceAnchor].self, from: Data(json.utf8))) ?? []
    }

    public static func encodeList(_ anchors: [SourceAnchor]) -> String {
        guard !anchors.isEmpty else { return "[]" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(anchors)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
}

/// Reads and renumbers `[1]`, `[1, 3]`, `[2–4]` references in generated text.
public enum CitationIndexing {
    /// Also "[Quelle 5]", "[Bild 5]", "[Bild Quelle 5]" and "[Bild zu Quelle 5]": some models repeat the wording of the prompt.
    private static let pattern = try! NSRegularExpression(
        pattern: #"\[(?:(?:(?:Bild|Abbildung)(?: zu| aus)? |Image (?:(?:for|of) )?)?(?:Quellen?|Sources?)\s+|(?:Bild|Abbildung|Image|Figure)\s+)?(\d{1,3}(?:\s*[,;–-]\s*\d{1,3})*)\](?!\()"#)

    /// Numbers inside one bracket; short ranges ("2–4") are expanded.
    public static func numbers(inBracket inner: String) -> [Int] {
        var numbers: [Int] = []
        for part in inner.components(separatedBy: CharacterSet(charactersIn: ",;")) {
            let bounds = part.components(separatedBy: CharacterSet(charactersIn: "–-"))
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if bounds.count == 2, bounds[0] <= bounds[1], bounds[1] - bounds[0] < 10 {
                numbers.append(contentsOf: bounds[0]...bounds[1])
            } else if let n = bounds.first {
                numbers.append(n)
            }
        }
        return numbers
    }

    /// "(Quelle 1, 5)" → "[1, 5]"
    private static func bracketed(_ text: String) -> String {
        guard text.contains("(Quelle") || text.contains("(Source") else { return text }
        let ns = text as NSString
        var result = "", last = 0
        let worded = try! NSRegularExpression(pattern: #"\((?:Quellen?|Sources?)\s+(\d{1,3}(?:\s*(?:,|;|und|and|&)\s*(?:(?:Quellen?|Sources?)\s+)?\d{1,3})*)\)"#)
        for match in worded.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let numbers = ns.substring(with: match.range(at: 1)).split { !$0.isNumber }.joined(separator: ", ")
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last)) + "[\(numbers)]"
            last = match.range.location + match.range.length
        }
        return result + ns.substring(from: last)
    }

    /// Replaces every citation bracket by the result of `replacement`, which gets the numbers inside it.
    public static func rewrite(_ text: String, _ replacement: ([Int]) -> String) -> String {
        let text = bracketed(text)
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            result += replacement(numbers(inBracket: ns.substring(with: match.range(at: 1))))
            last = match.range.location + match.range.length
        }
        return result + ns.substring(from: last)
    }

    /// Cited numbers in the order of their first appearance.
    public static func cited(in text: String) -> [Int] {
        var seen = Set<Int>()
        var ordered: [Int] = []
        _ = rewrite(text) { numbers in
            for n in numbers where seen.insert(n).inserted { ordered.append(n) }
            return ""
        }
        return ordered
    }

    /// Renumbers a text to the numbers in `mapping`. Numbers without a source are removed, because a reference that
    /// leads nowhere would only pretend to be evidence.
    public static func renumber(_ text: String, mapping: [Int: Int]) -> String {
        rewrite(text) { numbers in
            var seen = Set<Int>()
            let mapped = numbers.compactMap { mapping[$0] }.filter { seen.insert($0).inserted }
            return mapped.isEmpty ? "" : "[" + mapped.map(String.init).joined(separator: ", ") + "]"
        }
    }

    /// Keeps the sources a long text really cites and numbers them 1…n in the order of appearance.
    /// Without any valid citation the first `fallbackLimit` sources stay as unnumbered-in-text evidence.
    public static func compact(text: String, anchors: [SourceAnchor], fallbackLimit: Int = 24) -> (text: String, anchors: [SourceAnchor]) {
        let byIndex = Dictionary(anchors.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        let used = cited(in: text).filter { byIndex[$0] != nil }
        guard !used.isEmpty else {
            let kept = anchors.prefix(fallbackLimit).enumerated().map { offset, anchor in anchor.numbered(offset + 1) }
            return (renumber(text, mapping: [:]), kept)
        }
        let mapping = Dictionary(uniqueKeysWithValues: used.enumerated().map { ($0.element, $0.offset + 1) })
        return (renumber(text, mapping: mapping), used.compactMap { n in byIndex[n].map { $0.numbered(mapping[n]!) } })
    }
}

extension SourceAnchor {
    public func withExcerpt(_ text: String) -> SourceAnchor {
        SourceAnchor(id: id, index: index, documentID: documentID, documentTitle: documentTitle, collectionID: collectionID, chunkID: chunkID,
                     pageNumber: pageNumber, timestampSeconds: timestampSeconds, figureID: figureID, bbox: bbox,
                     sectionTitle: sectionTitle, excerpt: text, verifiedByUser: verifiedByUser)
    }

    public func numbered(_ index: Int) -> SourceAnchor {
        var copy = self
        copy.index = index
        return copy
    }
}
