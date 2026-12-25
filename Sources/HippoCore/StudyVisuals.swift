import Foundation

// Pictures made of sources: an infographic on one page, and a mind map whose branches are named by a language model.

public struct InfographicPayload: Codable, Equatable, Sendable {
    /// One number that sums something up.
    public struct KeyFigure: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID().uuidString
        public var value: String
        public var label: String
        public var citationIndices: [Int]
    }

    /// Short points under a heading; every point carries its citations as `[n]`.
    public struct Panel: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID().uuidString
        public var icon: String
        public var heading: String
        public var points: [String]
    }

    public struct Step: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID().uuidString
        public var title: String
        public var detail: String
        public var citationIndices: [Int]
    }

    /// Values of one unit, drawn as bars.
    public struct Comparison: Codable, Equatable, Sendable {
        public struct Bar: Codable, Equatable, Identifiable, Sendable {
            public var id = UUID().uuidString
            public var label: String
            public var value: Double
            public var citationIndices: [Int]
        }
        public var title: String
        public var unit: String
        public var bars: [Bar]
    }

    public var summary: String
    public var keyFigures: [KeyFigure]
    public var panels: [Panel]
    public var steps: [Step]
    public var comparison: Comparison?
    public var takeaway: String

    /// Icon names a model may choose from.
    public static let icons = ["definition", "cause", "mechanism", "symptom", "diagnosis", "lab", "imaging", "therapy", "drug", "surgery", "warning", "time",
                               "risk", "prevention", "frequency", "prognosis", "idea"]

    public static func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }

    public func toMarkdown(title: String) -> String {
        func cited(_ indices: [Int]) -> String { indices.isEmpty ? "" : " " + indices.map { "[\($0)]" }.joined(separator: " ") }
        var lines = ["# \(title)", ""]
        if !summary.isEmpty { lines += [summary, ""] }
        if !keyFigures.isEmpty { lines += ["## " + "Kennzahlen".localizedText(), ""] + keyFigures.map { "- **\($0.value)** – \($0.label)\(cited($0.citationIndices))" } + [""] }
        for panel in panels { lines += ["## \(panel.heading)", ""] + panel.points.map { "- \($0)" } + [""] }
        if let comparison {
            lines += ["## \(comparison.title)", "", "| \("Merkmal".localizedText()) | \("Wert".localizedText()) | \("Beleg".localizedText()) |", "| --- | --- | --- |"]
            lines += comparison.bars.map { "| \($0.label) | \(Self.number($0.value)) \(comparison.unit) |\(cited($0.citationIndices)) |" } + [""]
        }
        if !steps.isEmpty { lines += ["## " + "Ablauf".localizedText(), ""] + steps.enumerated().map { "\($0 + 1). **\($1.title)**\($1.detail.isEmpty ? "" : ": \($1.detail)")\(cited($1.citationIndices))" } + [""] }
        if !takeaway.isEmpty { lines += ["> **\("Merke:".localizedText())** \(takeaway)", ""] }
        return lines.joined(separator: "\n")
    }
}

extension StudyStudioService {

    // MARK: Infographic

    /// Nil when the model gave nothing usable.
    public static func generateInfographic(
        topic: String, passages: [SearchResultItem], settings: HippoSettings, focus: String = "", completer: StudyLLMCompleter? = nil
    ) async throws -> InfographicPayload? {
        let block = formatNumberedSources(numbered(passages), maxChars: 14_000)
        let system = """
        Du gestaltest den Inhalt einer Infografik auf einer Seite: wenig Text, klare Zahlen, ausschließlich aus den gelieferten Quellen. Keine ganzen Absätze.
        - „summary“: ein Satz, worum es geht, mit Beleg wie [1].
        - „keyFigures“: 3 bis 4 wichtige Kennzahlen. „value“ ist kurz und enthält die Zahl mit Einheit genau wie in der Quelle (z. B. „> 15 mg/dl“, „60 %“), „label“ höchstens 8 Wörter.
        - „panels“: 4 oder 6 Themenfelder mit je 2 bis 4 Punkten von höchstens 12 Wörtern, jeder Punkt mit Beleg am Ende. „icon“ ist eines von: \(InfographicPayload.icons.joined(separator: ", ")).
        - „comparison“: 3 bis 6 Werte DERSELBEN Einheit, die man sinnvoll nebeneinander als Balken sieht (z. B. Grenzwerte je Gruppe); „value“ ist eine reine Zahl aus der Quelle. Gibt es das nicht, dann null.
        - „steps“: 3 bis 5 Schritte eines Ablaufs (Diagnostik, Therapie, Verlauf) mit sehr kurzem „title“ und „detail“ von höchstens 12 Wörtern. Gibt es keinen Ablauf, eine leere Liste.
        - „takeaway“: ein Merksatz mit Beleg.
        „citationIndices“ enthält die Nummern der verwendeten Quellen.
        Antworte NUR mit gültigem JSON ohne Markdown-Fences:
        {"summary":"Satz [1].","keyFigures":[{"value":"> 15 mg/dl","label":"Beschriftung","citationIndices":[2]}],"panels":[{"icon":"cause","heading":"Ursachen","points":["Punkt [1]"]}],"comparison":{"title":"Titel","unit":"mg/dl","bars":[{"label":"Gruppe","value":15,"citationIndices":[2]}]},"steps":[{"title":"Schritt","detail":"Was geschieht","citationIndices":[3]}],"takeaway":"Merksatz [1]."}
        """
        let user = "Thema: \(topic)\(focusInstruction(focus))\n\nQuellen:\n\(block.text)"
        return try await structuredAnswer({ try await complete(system, user, 2600, settings, completer) }, parse: { parseInfographic(raw: $0, sources: block.used) }).value
    }

    static func complete(_ system: String, _ user: String, _ maxTokens: Int, _ settings: HippoSettings, _ completer: StudyLLMCompleter?) async throws -> String {
        if let completer { return try await completer(system, user, maxTokens) }
        return try await completeStudyPrompt(system: system, user: user, settings: settings, maxTokens: maxTokens)
    }

    static func parseInfographic(raw: String, sources: [NumberedSource]) -> InfographicPayload? {
        guard let data = extractJSONObjectData(from: raw), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let known = Set(sources.map(\.number))
        let numbers = SourceNumbers(sources)
        func string(_ value: Any?) -> String { (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func plain(_ value: Any?) -> String {
            CitationIndexing.rewrite(string(value)) { _ in "" }.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        }
        // A dropped citation leaves its space behind.
        func sourced(_ value: Any?) -> String { keepingValidCitations(string(value), sources: sources).trimmingCharacters(in: .whitespaces) }
        func list(_ key: String) -> [[String: Any]] { root[key] as? [[String: Any]] ?? [] }
        func cited(_ item: [String: Any]) -> [Int] { citationNumbers(item["citationIndices"]).filter(known.contains) }

        let figures = list("keyFigures").compactMap { item -> InfographicPayload.KeyFigure? in
            let value = plain(item["value"]), label = plain(item["label"])
            guard !label.isEmpty, value.count <= 28, numbers.ground(value) else { return nil }
            return .init(value: value, label: label, citationIndices: cited(item))
        }
        let panels = list("panels").compactMap { item -> InfographicPayload.Panel? in
            let points = (item["points"] as? [Any] ?? []).map { sourced($0) }.filter { $0.filter(\.isLetter).count >= 3 }
            guard !plain(item["heading"]).isEmpty, !points.isEmpty else { return nil }
            return .init(icon: string(item["icon"]).lowercased(), heading: plain(item["heading"]), points: Array(points.prefix(5)))
        }
        let steps = list("steps").compactMap { item -> InfographicPayload.Step? in
            guard !plain(item["title"]).isEmpty else { return nil }
            return .init(title: plain(item["title"]), detail: plain(item["detail"]), citationIndices: cited(item))
        }
        var comparison: InfographicPayload.Comparison?
        if let raw = root["comparison"] as? [String: Any] {
            let unit = plain(raw["unit"])
            let bars = (raw["bars"] as? [[String: Any]] ?? []).compactMap { item -> InfographicPayload.Comparison.Bar? in
                let value = (item["value"] as? NSNumber)?.doubleValue ?? Double(string(item["value"]).replacingOccurrences(of: ",", with: "."))
                guard let value, value > 0, !plain(item["label"]).isEmpty, numbers.contains(value, unit: unit) else { return nil }
                return .init(label: plain(item["label"]), value: value, citationIndices: cited(item))
            }
            // Bars that are all the same length show nothing.
            if bars.count >= 2, Set(bars.map(\.value)).count >= 2 { comparison = .init(title: plain(raw["title"]), unit: unit, bars: Array(bars.prefix(6))) }
        }
        guard panels.count >= 2 else { return nil }
        return InfographicPayload(summary: sourced(root["summary"]), keyFigures: Array(figures.prefix(4)),
                                  panels: Array(panels.prefix(6)), steps: Array(steps.prefix(6)), comparison: comparison,
                                  takeaway: sourced(root["takeaway"]))
    }

    private static func citationNumbers(_ value: Any?) -> [Int] {
        (value as? [Any] ?? []).compactMap { ($0 as? Int) ?? ($0 as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) } }
    }

    // MARK: Mind map

    /// Branches and details named by the language model, each with the page it comes from. Nil when the answer is unusable.
    public static func generateMindMap(
        topic: String, passages: [SearchResultItem], settings: HippoSettings, completer: StudyLLMCompleter? = nil
    ) async throws -> MindMapGraph? {
        let block = formatNumberedSources(numbered(passages), maxChars: 14_000)
        let system = """
        Du gliederst ein Thema als Mindmap, ausschließlich nach den gelieferten Quellen.
        5 bis 8 Hauptäste, die zusammen das Thema abdecken (z. B. Definition, Ursachen, Klinik, Diagnostik, Therapie, Komplikationen), jeder mit 2 bis 4 Unterpunkten.
        Ein Ast hat 1 bis 3 Wörter. Ein Unterpunkt hat 2 bis 6 Wörter und sagt etwas Konkretes (Wert, Merkmal, Wirkstoff). Nichts steht doppelt.
        „source“ ist die Nummer der Quelle, aus der es stammt.
        Antworte NUR mit gültigem JSON ohne Markdown-Fences:
        {"branches":[{"label":"Ursachen","source":2,"children":[{"label":"Unreife Glukuronidierung","source":2}]}]}
        """
        let user = "Thema: \(topic)\n\nQuellen:\n\(block.text)"
        return try await structuredAnswer({ try await complete(system, user, 1800, settings, completer) }, parse: { parseMindMap(raw: $0, topic: topic, sources: block.used) }).value
    }

    static func parseMindMap(raw: String, topic: String, sources: [NumberedSource]) -> MindMapGraph? {
        guard let data = extractJSONObjectData(from: raw), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let branches = root["branches"] as? [[String: Any]] else { return nil }
        let byNumber = Dictionary(sources.map { ($0.number, $0.hit) }, uniquingKeysWith: { a, _ in a })
        var used = Set<String>()
        func label(_ item: [String: Any]) -> String? {
            let text = CitationIndexing.rewrite(item["label"] as? String ?? "") { _ in "" }.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2, text.count <= 90, used.insert(text.lowercased()).inserted else { return nil }
            return text
        }
        func source(_ item: [String: Any]) -> SearchResultItem? {
            ((item["source"] as? Int) ?? (item["source"] as? String).flatMap { Int($0.filter(\.isNumber)) }).flatMap { byNumber[$0] }
        }
        var nodes = [MindMapNode(id: "root", label: topic, subtitle: String.documentCount(Set(sources.map(\.hit.documentID)).count), level: 0)]
        for (i, branch) in branches.prefix(8).enumerated() {
            let children = branch["children"] as? [[String: Any]] ?? []
            // A detail without a source of its own belongs to the source of its branch, and the other way round.
            guard let title = label(branch), let own = source(branch) ?? children.lazy.compactMap(source).first else { continue }
            nodes.append(MindMapNode(id: "b_\(i)", label: title, subtitle: SourceAnchor.pageLabel(own.pageNumber) + " · " + HippoTextSanitizer.displayTitle(own.documentTitle), level: 1,
                                     parentID: "root", documentID: own.documentID, pageNumber: own.pageNumber))
            for (j, child) in children.prefix(4).enumerated() {
                guard let text = label(child) else { continue }
                let hit = source(child) ?? own
                nodes.append(MindMapNode(id: "l_\(i)_\(j)", label: text, subtitle: SourceAnchor.pageLabel(hit.pageNumber), level: 2, parentID: "b_\(i)",
                                         documentID: hit.documentID, pageNumber: hit.pageNumber))
            }
        }
        return nodes.filter { $0.level == 1 }.count >= 3 ? MindMapGraph(title: topic, nodes: nodes) : nil
    }
}
