import Foundation

/// Builds the sources for a question in the reader. Pure text work, no search and no model: what a question is answered
/// from is always reproducible and visible.
public enum ReaderContextBuilder {
    /// What is open right now.
    public struct Passage: Equatable, Sendable {
        public var documentID: String
        public var documentTitle: String
        public var documentPath: String
        public var collectionID: String
        public var page: Int
        /// Chapter or slide title.
        public var section: String
        public var pageText: String
        public var previousText: String
        public var nextText: String
        /// Marked by the user; it is then the subject of the question and the page only its surroundings.
        public var selection: String
        /// Position in a recording; the texts are then the transcript around it.
        public var timestamp: Double?

        public init(documentID: String, documentTitle: String, documentPath: String, collectionID: String = "", page: Int, section: String = "",
                    pageText: String, previousText: String = "", nextText: String = "", selection: String = "", timestamp: Double? = nil) {
            self.documentID = documentID
            self.documentTitle = documentTitle
            self.documentPath = documentPath
            self.collectionID = collectionID
            self.page = page
            self.section = section
            self.pageText = pageText
            self.previousText = previousText
            self.nextText = nextText
            self.selection = selection
            self.timestamp = timestamp
        }
    }

    /// Characters for the open place; neighbours share what is left, at most a quarter each.
    public static let passageBudget = 9_000
    static let selectionLimit = 4_000
    /// Transcript before and after the current position.
    public static let recordingWindowSeconds = 90.0

    // MARK: Current place

    /// Sources in the order of their importance: selection, open page, neighbouring pages.
    public static func passageSources(_ p: Passage, budget: Int = passageBudget) -> [SearchResultItem] {
        var items: [SearchResultItem] = []
        var left = max(500, budget)
        func add(_ kind: String, _ text: String, page: Int, limit: Int, fromEnd: Bool = false) {
            let clean = HippoTextSanitizer.cleanText(text)
            guard !clean.isEmpty, limit > 80 else { return }
            let clipped = clip(clean, to: min(limit, left), fromEnd: fromEnd)
            left -= clipped.count
            items.append(source(p, id: "reader:\(p.documentID):\(page):\(kind)", page: page, text: clipped, rank: items.count + 1))
        }
        let selection = p.selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selection.isEmpty { add("selection:\(stableHash(selection))", selection, page: p.page, limit: selectionLimit) }
        let neighbour = max(0, budget / 4)
        let hasNeighbours = !p.previousText.isEmpty || !p.nextText.isEmpty
        add("page", p.pageText, page: p.page, limit: hasNeighbours ? max(budget / 2, left - 2 * neighbour) : left)
        // The end of the page before and the beginning of the page after are next to the open page.
        if p.page > 1 { add("page", p.previousText, page: p.page - 1, limit: min(neighbour, left), fromEnd: true) }
        add("page", p.nextText, page: p.page + 1, limit: min(neighbour, left))
        return items
    }

    /// Transcript around `time` as page text, with what comes before and after as neighbours.
    public static func recordingWindow(segments: [TranscriptSegment], at time: Double, seconds: Double = recordingWindowSeconds) -> String {
        segments.filter { $0.endSeconds >= time - seconds && $0.startSeconds <= time + seconds }
            .map { "[\($0.timeRangeLabel)] \($0.text)" }
            .joined(separator: "\n")
    }

    static func source(_ p: Passage, id: String, page: Int, text: String, rank: Int) -> SearchResultItem {
        let place = p.timestamp.map(SourceAnchor.timecode) ?? p.section
        return SearchResultItem(
            rank: rank, score: 1, vectorScore: 0, keywordScore: 0, chunkID: id, documentID: p.documentID, documentTitle: p.documentTitle,
            documentPath: p.documentPath, collectionID: p.collectionID, collectionName: "", moduleID: "", moduleName: "", pageNumber: page,
            breadcrumb: place.isEmpty ? p.documentTitle : "\(p.documentTitle) > \(place)",
            contextBefore: "", matchedContent: text, contextAfter: "", fullPageImagePath: "", figuresOnPage: []
        )
    }

    // MARK: Conversation

    /// Adds sources of a new question. Known ones keep their number, so earlier references stay valid.
    public static func merge(_ new: [SearchResultItem], into known: [SearchResultItem], limit: Int = 24) -> (sources: [SearchResultItem], added: Int) {
        var sources = known
        var ids = Set(known.map(\.chunkID))
        for item in new where sources.count < limit && ids.insert(item.chunkID).inserted { sources.append(item) }
        return (sources, sources.count - known.count)
    }

    /// Sources of a conversation after a new question. `firstVisible`: from here on the model still has the texts in front
    /// of it. When they grow beyond `budget`, the next round begins with the new sources only; numbers go on, so earlier
    /// references stay valid. A fixed upper limit would leave later questions without any source.
    public static func extend(_ known: [SearchResultItem], firstVisible: Int, with new: [SearchResultItem], budget: Int = 48_000)
        -> (sources: [SearchResultItem], added: Int, firstVisible: Int) {
        let visible = Array(known.dropFirst(firstVisible))
        let merged = merge(new, into: visible, limit: .max)
        let length = merged.sources.reduce(0) { $0 + $1.matchedContent.count }
        if length > budget, !visible.isEmpty {
            let fresh = merge(new, into: [], limit: .max)
            return (known + fresh.sources, fresh.added, known.count)
        }
        return (known.prefix(firstVisible) + merged.sources, merged.added, firstVisible)
    }

    /// First question of a stored conversation with the excerpts of its sources, so that the model knows them again.
    public static func restoredPrompt(_ question: String, _ anchors: [SourceAnchor]) -> String {
        let blocks = anchors.map { "[\($0.index)] \($0.documentTitle) | \($0.locationLabel)\n\($0.excerpt)" }
        return "Quellen dieses Gesprächs:\n\(blocks.joined(separator: "\n---\n"))\n\nFrage: \(question)"
    }

    /// Scope of the search for the two modes that search; the current place needs none.
    public static func searchScope(_ mode: ReaderContextMode, documentID: String, libraryScope: ScopeFilter?) -> ScopeFilter? {
        switch mode {
        case .passage: return nil
        case .document: return ScopeFilter(documentIDs: [documentID], useUISelection: false)
        case .library: return libraryScope ?? ScopeFilter(useUISelection: false)
        }
    }

    /// Extra instruction: the model knows what the user is looking at.
    public static func instruction(_ mode: ReaderContextMode, title: String, page: Int, timestamp: Double? = nil, hasSelection: Bool, aboutPlace: Bool = true, extras: String = "") -> String {
        let place = timestamp.map { "an der Zeitmarke \(SourceAnchor.timecode($0))" } ?? "auf Seite \(page)"
        var text = aboutPlace || mode == .passage
            ? "Der Nutzer liest gerade „\(title)“ \(place) und fragt dazu nach." : "Der Nutzer arbeitet mit dem Dokument „\(title)“ und hat dazu eine Frage."
        text += " Antworte kurz und verständlich, belege Aussagen mit [n]."
        switch mode {
        case .passage:
            text += hasSelection
                ? " Quelle [1] der neuesten Frage ist die von ihm markierte Stelle; beziehe dich vor allem darauf."
                : " Beziehe dich vor allem auf die geöffnete Seite."
        case .document:
            text += " Alle Quellen stammen aus diesem Dokument, sind aber nur die passendsten Stellen daraus. Behaupte nie, etwas komme im Dokument nicht vor."
            if !extras.contains(ReaderAnswerExtras.libraryTag) { text += " Fehlt etwas in den Quellen, sage „in den gefundenen Stellen steht dazu nichts“." }
        case .library:
            text += " Alle Quellen mit dem Titel „\(title)“ gehören zum geöffneten Dokument, gleich von welcher Seite; die übrigen stammen aus weiteren Unterlagen."
                + " Sage zuerst, was das geöffnete Dokument dazu schreibt. Erkläre danach unter der Überschrift „Ergänzend aus anderen Unterlagen“, was diese zusätzlich"
                + " beitragen, und nenne dabei ihre Titel. Weise ausdrücklich darauf hin, wenn sie dem geöffneten Dokument widersprechen."
        }
        return text + extras
    }

    // MARK: Vision

    /// The page picture can only be offered when the model that answers understands pictures.
    public static func visionIsAvailable(settings: HippoSettings) -> Bool {
        let provider = settings.provider(for: .answers)
        guard !AnswerProviderID.isBuiltIn(provider) else { return false }
        let model = settings.llmSelectedModel
        guard !model.isEmpty, !HippoLLMService.isTextOnlyModel(model) else { return false }
        return settings.modelProfile(for: model).visionEnabled ?? DiscoveredLLMModel.seesImages(model)
    }

    /// Suggestion for the switch: on when the text layer cannot carry the page (slides, scans, figures) or an area was
    /// marked, off for ordinary text pages, which are faster and cheaper as text.
    public static func recommendsPicture(pageText: String, hasFigures: Bool, hasMarkedArea: Bool) -> Bool {
        if hasMarkedArea { return true }
        let letters = pageText.filter(\.isLetter).count
        return letters < 250 || (hasFigures && letters < 900)
    }

    // MARK: Helpers

    static func clip(_ text: String, to limit: Int, fromEnd: Bool = false) -> String {
        guard text.count > limit else { return text }
        guard limit > 1 else { return "" }
        if fromEnd {
            let part = text.suffix(limit - 1)
            return "…" + part[(part.firstIndex(where: \.isWhitespace) ?? part.startIndex)...]
        }
        let part = text.prefix(limit - 1)
        return part[..<(part.lastIndex(where: \.isWhitespace) ?? part.endIndex)] + "…"
    }

    /// Same number in every run (Swift's `hashValue` changes with each launch).
    static func stableHash(_ text: String) -> String {
        String(text.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }, radix: 36)
    }
}

// MARK: - Files that are not in the library

extension ReaderContextBuilder {
    /// Best passages of a file that has no index: words of the question are weighted by how rare they are in the file.
    public static func unindexedSources(pages: [String], query: String, passage: Passage, limit: Int = 6) -> [SearchResultItem] {
        let windows = DocumentExplorer.passages(pages: pages, documentID: passage.documentID, title: passage.documentTitle)
        guard !windows.isEmpty else { return [] }
        let scores = wordScores(windows.map(\.text), query: query)
        let ranked = scores.indices.filter { scores[$0] > 0 }.sorted { (scores[$0], $1) > (scores[$1], $0) }
        // Without a matching word ("Worum geht es?") passages from the whole file answer best.
        let chosen = ranked.isEmpty ? DocumentExplorer.overview(windows, vectors: [:], limit: limit, budget: limit * 1_200) : ranked.prefix(limit).map { windows[$0] }
        var place = passage
        (place.section, place.timestamp) = ("", nil)
        return sources(chosen, of: place)
    }

    /// How well each text fits the words of a question; a word counts more the rarer it is in these texts.
    static func wordScores(_ texts: [String], query: String) -> [Double] {
        let words = Set(searchWords(query))
        let counted = texts.map { text -> (words: [String: Int], length: Int) in
            let all = searchWords(text)
            return (Dictionary(all.map { ($0, 1) }, uniquingKeysWith: +), all.count)
        }
        let average = Double(counted.reduce(0) { $0 + $1.length }) / Double(max(1, counted.count))
        var frequency: [String: Int] = [:]
        for word in words { frequency[word] = counted.filter { $0.words[word] != nil }.count }
        return counted.map { text in
            words.reduce(0.0) { sum, word in
                guard let count = text.words[word], let n = frequency[word] else { return sum }
                let rarity = log(1 + (Double(counted.count - n) + 0.5) / (Double(n) + 0.5))
                let tf = Double(count) * 2.2 / (Double(count) + 1.2 * (0.25 + 0.75 * Double(text.length) / max(1, average)))
                return sum + rarity * tf
            }
        }
    }

    static func searchWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 }
    }

    static func windowsOfText(_ text: String, size: Int = 1200) -> [String] {
        var rest = Substring(text)
        var out: [String] = []
        while rest.count > size {
            let part = rest.prefix(size)
            let end = part.lastIndex(where: { ".\n".contains($0) }).map { part.index(after: $0) } ?? part.endIndex
            let cut = part.distance(from: part.startIndex, to: end) > size / 3 ? end : part.endIndex
            out.append(String(rest[..<cut]))
            rest = rest[cut...]
        }
        if rest.contains(where: \.isLetter) { out.append(String(rest)) }
        return out
    }

    /// Identifies a chapter by its title and place, so that its check mark survives re-indexing.
    public static func sectionID(title: String, page: Int, level: Int) -> String { stableHash("\(level)|\(page)|\(title.lowercased())") }
}

/// Which part of a page becomes the picture of an image card, and where its covered areas lie in it.
public enum ReaderRegion {
    /// The figures that contain the areas, else the area with its surroundings.
    public static func crop(areas: [NormalizedRect], figures: [NormalizedRect]) -> NormalizedRect {
        guard var box = union(areas) else { return NormalizedRect(x: 0, y: 0, width: 1, height: 1) }
        let hit = figures.filter { figure in areas.contains { overlap($0, figure) > 0.5 } }
        if let figure = union(hit) {
            box = union([box, figure])!
            return padded(box, x: 0.01, y: 0.01)
        }
        return padded(box, x: 0.12, y: 0.08)
    }

    public static func union(_ rects: [NormalizedRect]) -> NormalizedRect? {
        guard let first = rects.first else { return nil }
        var minX = first.x, minY = first.y, maxX = first.x + first.width, maxY = first.y + first.height
        for r in rects.dropFirst() {
            minX = min(minX, r.x)
            minY = min(minY, r.y)
            maxX = max(maxX, r.x + r.width)
            maxY = max(maxY, r.y + r.height)
        }
        return NormalizedRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public static func masks(_ areas: [NormalizedRect], in crop: NormalizedRect) -> [OcclusionMask] {
        guard crop.width > 0, crop.height > 0 else { return [] }
        return areas.map {
            OcclusionMask(x: ($0.x - crop.x) / crop.width, y: ($0.y - crop.y) / crop.height, width: $0.width / crop.width, height: $0.height / crop.height)
        }
    }

    private static func padded(_ r: NormalizedRect, x: Double, y: Double) -> NormalizedRect {
        let left = max(0, r.x - x), top = max(0, r.y - y)
        return NormalizedRect(x: left, y: top, width: min(1, r.x + r.width + x) - left, height: min(1, r.y + r.height + y) - top)
    }

    /// Part of `a` that lies in `b`.
    private static func overlap(_ a: NormalizedRect, _ b: NormalizedRect) -> Double {
        let w = min(a.x + a.width, b.x + b.width) - max(a.x, b.x), h = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
        return w > 0 && h > 0 && a.width * a.height > 0 ? w * h / (a.width * a.height) : 0
    }
}
