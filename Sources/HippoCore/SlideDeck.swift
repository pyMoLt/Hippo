import Foundation

// Slides made of sources: content and generation. How a slide looks is in SlideLayout.swift, the PowerPoint file in PowerPointExporter.swift.

/// What a deck is for: few words with notes to speak from, or slides that explain themselves.
public enum SlideDeckStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case presenting, reading

    public var id: String { rawValue }
    public var displayName: String { self == .presenting ? "Zum Vortragen" : "Zum Nachlesen" }
}

public struct SlideDeckPayload: Codable, Equatable, Sendable {
    public struct Column: Codable, Equatable, Sendable {
        public var heading: String
        public var points: [String]
    }

    public struct Bar: Codable, Equatable, Sendable {
        public var label: String
        public var value: Double
    }

    public struct KeyFigure: Codable, Equatable, Sendable {
        public var value: String
        public var label: String
    }

    public struct Step: Codable, Equatable, Sendable {
        public var title: String
        public var detail: String
    }

    /// What stands below the title. Text carries its citations as `[n]`.
    public enum Body: Codable, Equatable, Sendable {
        case points([String])
        case figures([KeyFigure], points: [String])
        case columns([Column])
        case table(header: [String], rows: [[String]])
        case steps([Step])
        case chart(unit: String, bars: [Bar])
        /// What to remember; the last slide.
        case summary([String])

        var texts: [String] {
            switch self {
            case .points(let points), .summary(let points): return points
            case .figures(let figures, let points): return figures.flatMap { [$0.value, $0.label] } + points
            case .columns(let columns): return columns.flatMap { [$0.heading] + $0.points }
            case .table(let header, let rows): return header + rows.flatMap { $0 }
            case .steps(let steps): return steps.flatMap { [$0.title, $0.detail] }
            case .chart(let unit, let bars): return bars.map { "\($0.label): \(InfographicPayload.number($0.value)) \(unit)" }
            }
        }
    }

    public struct Slide: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID().uuidString
        public var title: String
        public var body: Body
        /// Picture from the sources, next to the points.
        public var picture: StudyFigureManifestEntry?
        /// What to say; not on the slide.
        public var notes: String
        /// Numbers on the slide that stand in no source, as a hint to check them.
        public var unverifiedNumbers: [String] = []

        /// Sources of the slide in the order of their appearance.
        public var citations: [Int] {
            CitationIndexing.cited(in: (body.texts + [notes]).joined(separator: "\n"))
        }
    }

    public var style: SlideDeckStyle
    public var subtitle: String
    public var slides: [Slide]

    /// Slides of the finished deck: title, contents, sources.
    public var pageCount: Int { slides.count + 2 }

    public var pictures: [StudyFigureManifestEntry] { slides.compactMap(\.picture) }

    public func toMarkdown(title: String) -> String {
        func cell(_ text: String) -> String { text.replacingOccurrences(of: "|", with: "\\|") }
        func row(_ cells: [String]) -> String { "| " + cells.map(cell).joined(separator: " | ") + " |" }
        var lines = ["# \(title)", ""]
        if !subtitle.isEmpty { lines += [subtitle, ""] }
        for (i, slide) in slides.enumerated() {
            lines += ["## \(i + 1). \(slide.title)", ""]
            switch slide.body {
            case .points(let points), .summary(let points): lines += points.map { "- \($0)" }
            case .figures(let figures, let points): lines += figures.map { "- **\($0.value)** – \($0.label)" } + points.map { "- \($0)" }
            case .columns(let columns): for column in columns { lines += ["**\(column.heading)**", ""] + column.points.map { "- \($0)" } + [""] }
            case .table(let header, let rows): lines += [row(header), row(header.map { _ in "---" })] + rows.map(row)
            case .steps(let steps): lines += steps.enumerated().map { "\($0 + 1). **\($1.title)**\($1.detail.isEmpty ? "" : ": \($1.detail)")" }
            case .chart(let unit, let bars):
                lines += [row(["Merkmal".localizedText(), "Wert".localizedText()]), "| --- | --- |"] + bars.map { row([$0.label, "\(InfographicPayload.number($0.value)) \(unit)"]) }
            }
            if let picture = slide.picture {
                lines += ["", "*\("Abbildung".localizedText()): \(picture.slideCaption)*"]
            }
            if !slide.notes.isEmpty { lines += ["", "> **\("Notizen:".localizedText())** \(slide.notes)"] }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

extension StudyFigureManifestEntry {
    /// Title and origin below a picture.
    var slideCaption: String {
        let origin = "\(documentTitle), \(SourceAnchor.pageLabel(pageNumber))"
        return caption.isEmpty ? origin : "\(caption) (\(origin))"
    }

    var hasNumberedCaption: Bool { caption.range(of: #"^(Abb|Tab|Fig)[\p{L}.]*\s?\d"#, options: .regularExpression) != nil }
}

extension StudyStudioService {

    /// Content slides for a depth; title and sources come on top.
    public static func slideCount(_ depth: StudyGenerationDepth) -> Int {
        switch depth {
        case .highYield: return 6
        case .focus: return 9
        case .thorough: return 14
        }
    }

    /// Pictures on the pages a text is written from, then others of the documents that belong to the topic. `path` gives the file of a
    /// figure and makes it if necessary.
    public static func pictures(db: HippoDatabase, topic: String, passages: [SearchResultItem], documentIDs: [String]? = nil, limit: Int, path: (FigureResultItem) -> String) -> [StudyFigureManifestEntry] {
        let ids = documentIDs ?? Array(Set(passages.map(\.documentID)).filter { !$0.isEmpty })
        guard !ids.isEmpty, let figures = try? db.listFigures(documentIDs: ids, tablesOnly: false, filterText: "", limit: 4_000) else { return [] }
        var found: [StudyFigureManifestEntry] = []
        for figure in StudySynthesisPipeline.fittingFigures(figures, topic: topic, passages: passages, onlyFromPassages: false).prefix(limit * 4) where found.count < limit {
            let file = path(figure)
            guard SlideDrawing.showsPicture(file) else { continue }
            found.append(StudyFigureManifestEntry(id: "F\(found.count + 1)", figureID: figure.id, documentID: figure.documentID, documentTitle: HippoTextSanitizer.displayTitle(figure.documentTitle),
                                                  pageNumber: figure.pageNumber, label: figure.label, caption: figure.caption, imagePath: file))
        }
        return found
    }

    /// Pictures with a title that says what they show. The library mostly knows only the text next to a picture, which easily is
    /// about something else, so a model that sees names them. Without one, only numbered captions ("Abb. 3") count as a title.
    public static func titled(_ pictures: [StudyFigureManifestEntry], settings: HippoSettings) async -> [StudyFigureManifestEntry] {
        guard !pictures.isEmpty, HippoLLMService.seesPictures(settings) else { return pictures.filter(\.hasNumberedCaption) }
        let (slots, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .imageDescription, settings: settings)
        let named = try? await LLMWorkScheduler.shared.runBounded(items: pictures, maxConcurrency: min(slots, pictures.count), isRemote: isRemote, settings: settings) { picture -> StudyFigureManifestEntry? in
            guard let title = try? await HippoLLMService.shared.pictureTitle(picture.imagePath, settings: settings) as String?? else { return picture.hasNumberedCaption ? picture : nil }
            guard let title else { return nil }
            var picture = picture
            picture.caption = title
            return picture
        }
        return (named ?? []).compactMap { $0 }
    }

    /// Nil when the model gave nothing usable.
    public static func generateSlideDeck(
        topic: String, style: SlideDeckStyle, depth: StudyGenerationDepth, passages: [SearchResultItem], pictures: [StudyFigureManifestEntry],
        settings: HippoSettings, focus: String = "", completer: StudyLLMCompleter? = nil
    ) async throws -> SlideDeckPayload? {
        let block = formatNumberedSources(numbered(passages), maxChars: depth == .thorough ? 26_000 : 14_000)
        let count = slideCount(depth)
        let wording = style == .presenting
            ? "Die Folien werden VORGETRAGEN: höchstens 4 Punkte je Folie, jeder Punkt höchstens 9 Wörter. „notes“ ist der Sprechtext mit 3 bis 5 Sätzen, der die Folie erklärt."
            : "Die Folien werden ohne Vortrag GELESEN: 3 bis 5 Punkte je Folie, jeder Punkt ein kurzer, verständlicher Satz mit höchstens 20 Wörtern. „notes“ ergänzt 1 bis 2 Sätze Hintergrund."
        let pictureRule = pictures.isEmpty ? "" : """

        - „picture“: 1 bis 4 Folien der Art „points“ bekommen eine Abbildung, z. B. "picture":"F2". Sie muss genau zum Inhalt der Folie passen, sonst weglassen. Verfügbar:
        \(pictures.map { "  \($0.id): \(String(($0.caption.isEmpty ? $0.label : $0.caption).prefix(150))) (\($0.documentTitle), S. \($0.pageNumber))" }.joined(separator: "\n"))
        """
        let system = """
        Du erstellst einen Foliensatz mit genau \(count) Folien, ausschließlich aus den gelieferten Quellen. \(wording)
        - Roter Faden: Einordnung, Hauptteil in sinnvoller Reihenfolge, zuletzt eine Folie „summary“ mit 3 bis 4 Kernaussagen. Keine Titelfolie und keine Quellenfolie, die entstehen von selbst. Keine Folie wiederholt eine andere.
        - „title“ ist die Aussage der Folie in höchstens 9 Wörtern („Phototherapie senkt Bilirubin ohne Eingriff“), nicht nur ein Stichwort. Ohne Beleg.
        - Jeder Punkt, jede Tabellenzelle mit einer Zahl und jeder Schritt endet mit dem Beleg der Quelle wie [1]. Zahlen und Einheiten genau wie in der Quelle.
        - Wähle „layout“ nach dem Inhalt und wechsle ab. Wenigstens die Hälfte der Folien nutzt etwas anderes als „points“:
          "points": Punkte, wichtige Begriffe mit **fett**.
          "numbers": 2 bis 4 Kennzahlen; „value“ ist kurz mit Einheit (z. B. „> 15 mg/dl“), „label“ höchstens 8 Wörter mit Beleg.
          "columns": 2 bis 3 Gruppen im Vergleich mit je 2 bis 4 Punkten.
          "table": 2 bis 4 Spalten, 3 bis 6 Zeilen, Zellen mit höchstens 8 Wörtern.
          "steps": 3 bis 5 Schritte eines Ablaufs; „title“ 1 bis 3 Wörter, „detail“ höchstens 12 Wörter.
          "chart": 3 bis 6 Werte derselben Messgröße als Balken (z. B. ein Grenzwert je Altersgruppe), nie Stufen oder Rangfolgen; „value“ ist eine reine Zahl aus der Quelle.
          "summary": Kernaussagen als kurze Sätze.
        - Formelzeichen als Zeichen (β, ≥, µg, CO₂), kein LaTeX.\(pictureRule)
        „subtitle“ sagt in höchstens 12 Wörtern, was der Foliensatz zeigt, ohne das Thema zu wiederholen.
        Antworte NUR mit gültigem JSON ohne Markdown-Fences:
        {"subtitle":"…","slides":[{"layout":"points","title":"…","points":["**Begriff:** Aussage [1]"],"notes":"…"},{"layout":"numbers","title":"…","numbers":[{"value":"60 %","label":"der Neugeborenen [2]"}],"points":[],"notes":"…"},{"layout":"columns","title":"…","columns":[{"heading":"…","points":["… [1]"]}],"notes":"…"},{"layout":"table","title":"…","header":["…","…"],"rows":[["…","… [3]"]],"notes":"…"},{"layout":"steps","title":"…","steps":[{"title":"…","detail":"… [2]"}],"notes":"…"},{"layout":"chart","title":"…","unit":"mg/dl","bars":[{"label":"… [2]","value":15}],"notes":"…"},{"layout":"summary","title":"…","points":["… [1]"],"notes":"…"}]}
        """
        let user = "Thema: \(topic)\(focusInstruction(focus))\n\nQuellen:\n\(block.text)"
        let maxTokens = 900 + count * (style == .presenting ? 420 : 460)
        // A deck that broke off early is only taken when the second try is no better.
        var best: SlideDeckPayload?
        _ = try await structuredAnswer({ try await complete(system, user, maxTokens, settings, completer) }, parse: { raw -> Bool? in
            guard let deck = parseSlideDeck(raw: raw, style: style, limit: count + 2, sources: block.used, pictures: pictures) else { return nil }
            if deck.slides.count > best?.slides.count ?? 0 { best = deck }
            return deck.slides.count * 3 >= count * 2 ? true : nil
        })
        return best.map { illustrated($0, topic: topic, pictures: pictures) }
    }

    /// Models often forget the pictures. A slide with points gets one whose title names the same thing as its own, beyond the topic.
    static func illustrated(_ deck: SlideDeckPayload, topic: String, pictures: [StudyFigureManifestEntry]) -> SlideDeckPayload {
        func words(_ text: String) -> Set<String> { Set(text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 5 }) }
        var deck = deck
        let common = words(topic), used = Set(deck.pictures.map(\.id))
        var free = pictures.filter { !used.contains($0.id) }
        for i in deck.slides.indices where deck.pictures.count < 3 && deck.slides[i].picture == nil {
            guard case .points = deck.slides[i].body else { continue }
            let title = words(deck.slides[i].title).subtracting(common)
            if let match = free.firstIndex(where: { !words($0.caption).isDisjoint(with: title) }) { deck.slides[i].picture = free.remove(at: match) }
        }
        return deck
    }

    static func parseSlideDeck(raw: String, style: SlideDeckStyle, limit: Int = 16, sources: [NumberedSource], pictures: [StudyFigureManifestEntry]) -> SlideDeckPayload? {
        guard let data = extractJSONObjectData(from: raw), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["slides"] as? [[String: Any]] else { return nil }
        let known = SourceNumbers(sources)
        func string(_ value: Any?) -> String {
            let text = (value as? String) ?? (value as? NSNumber).map { InfographicPayload.number($0.doubleValue) } ?? ""
            return MathNotation.render(text).replacingOccurrences(of: "\n", with: " ")
                // "**Ursache:**Text" lost its space.
                .replacingOccurrences(of: #"(\S\*\*)(?=[\p{Lu}\d])|(:\*\*)(?=\p{L})"#, with: "$1$2 ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func sourced(_ value: Any?) -> String { keepingValidCitations(string(value), sources: sources).trimmingCharacters(in: .whitespaces) }
        func plain(_ value: Any?) -> String {
            CitationIndexing.rewrite(string(value)) { _ in "" }.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        }
        func sourcedList(_ value: Any?, _ limit: Int) -> [String] {
            Array((value as? [Any] ?? []).map { sourced($0) }.filter { $0.contains(where: \.isLetter) }.prefix(limit))
        }
        func objects(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

        var freePictures = pictures
        var slides: [SlideDeckPayload.Slide] = []
        for item in items.prefix(limit) {
            let title = plain(item["title"])
            let points = sourcedList(item["points"], 6)
            guard !title.isEmpty, let body = slideBody(item, points: points, known: known, sourced: sourced, plain: plain, list: sourcedList, objects: objects) else { continue }
            var picture: StudyFigureManifestEntry?
            if case .points = body, let i = freePictures.firstIndex(where: { $0.id == string(item["picture"]) }) { picture = freePictures.remove(at: i) }
            slides.append(.init(title: title, body: body, picture: picture, notes: sourced(item["notes"]), unverifiedNumbers: known.unknown(in: [title] + body.texts)))
        }
        return slides.count >= 3 ? SlideDeckPayload(style: style, subtitle: plain(root["subtitle"]), slides: slides) : nil
    }

    /// A layout that got no usable content falls back to its points.
    private static func slideBody(
        _ item: [String: Any], points: [String], known: SourceNumbers, sourced: (Any?) -> String, plain: (Any?) -> String, list: (Any?, Int) -> [String], objects: (Any?) -> [[String: Any]]
    ) -> SlideDeckPayload.Body? {
        switch item["layout"] as? String {
        case "numbers":
            let figures = objects(item["numbers"]).compactMap { entry -> SlideDeckPayload.KeyFigure? in
                let value = plain(entry["value"]), label = sourced(entry["label"])
                return label.isEmpty || value.count > 28 || !known.ground(value) ? nil : .init(value: value, label: label)
            }
            if figures.count >= 2 { return .figures(Array(figures.prefix(4)), points: Array(points.prefix(3))) }
            let rest = figures.map { "**\($0.value)** – \($0.label)" } + points
            return rest.isEmpty ? nil : .points(rest)
        case "columns":
            let columns = objects(item["columns"]).compactMap { entry -> SlideDeckPayload.Column? in
                let heading = plain(entry["heading"]), points = list(entry["points"], 5)
                return heading.isEmpty || points.isEmpty ? nil : .init(heading: heading, points: points)
            }
            if columns.count >= 2 { return .columns(Array(columns.prefix(3))) }
            if let only = columns.first { return .points(only.points + points) }
        case "table":
            let header = (item["header"] as? [Any] ?? []).prefix(4).map { plain($0) }
            let rows = (item["rows"] as? [[Any]] ?? []).prefix(7).map { row in (0..<header.count).map { $0 < row.count ? sourced(row[$0]) : "" } }
                .filter { $0.contains { !$0.isEmpty } }
            if header.count >= 2, rows.count >= 2 { return .table(header: Array(header), rows: Array(rows)) }
        case "steps":
            let steps = objects(item["steps"]).compactMap { entry -> SlideDeckPayload.Step? in
                let title = plain(entry["title"])
                return title.isEmpty ? nil : .init(title: title, detail: sourced(entry["detail"]))
            }
            if steps.count >= 2 { return .steps(Array(steps.prefix(5))) }
        case "chart":
            let unit = plain(item["unit"])
            let bars = objects(item["bars"]).compactMap { entry -> SlideDeckPayload.Bar? in
                let value = (entry["value"] as? NSNumber)?.doubleValue ?? Double(plain(entry["value"]).replacingOccurrences(of: ",", with: "."))
                guard let value, value > 0, known.contains(value, unit: unit), !plain(entry["label"]).isEmpty else { return nil }
                return .init(label: sourced(entry["label"]), value: value)
            }
            // Steps numbered 1, 2, 3 measure nothing.
            if Set(bars.map(\.value)) == Set((1...max(1, bars.count)).map(Double.init)) { return .points(points.isEmpty ? bars.map(\.label) : points) }
            // Two values are read faster as numbers, and bars that are all the same length show nothing.
            if bars.count == 2 { return .figures(bars.map { .init(value: "\(InfographicPayload.number($0.value)) \(unit)".trimmingCharacters(in: .whitespaces), label: $0.label) }, points: Array(points.prefix(3))) }
            if bars.count >= 3, Set(bars.map(\.value)).count >= 2 { return .chart(unit: unit, bars: Array(bars.prefix(6))) }
        case "summary":
            if !points.isEmpty { return .summary(Array(points.prefix(5))) }
        default: break
        }
        return points.isEmpty ? nil : .points(points)
    }
}
