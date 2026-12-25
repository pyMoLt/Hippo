import Foundation

/// The numbers of the sources, to check what a language model writes. A large number or a bar is believed at once, so it is
/// shown only when it stands in the sources with the same unit.
public struct SourceNumbers: Sendable {
    private let tokens: Set<String>
    private let texts: [String]

    init(_ sources: [StudyStudioService.NumberedSource]) { self.init(texts: sources.map(\.hit.matchedContent)) }

    init(texts raw: [String]) {
        // "100 000" may be one number or two next to each other.
        tokens = Set(raw.flatMap { Self.tokens($0) + Self.tokens($0, joiningGroups: false) })
        texts = raw.map { Self.normalized($0) } + raw.map { Self.normalized($0, joiningGroups: false) }
    }

    /// "1.000 g, 7,5 mg, 100 000/µl" → ["1000", "7.5", "100000"]
    static func tokens(_ text: String, joiningGroups: Bool = true) -> [String] {
        let text = joiningGroups ? joiningGroupsOfThousands(text) : text
        return matches(#"\d+(?:[.,]\d+)*"#, in: text).compactMap { match in
            var token = match[0]
            if token.range(of: #"^\d{1,3}(\.\d{3})+$"#, options: .regularExpression) != nil { token = token.replacingOccurrences(of: ".", with: "") }
            return Double(token.replacingOccurrences(of: ",", with: ".")).map(string)
        }
    }

    /// Every number of the text stands in the sources, together with the unit behind it.
    func ground(_ text: String) -> Bool {
        let found = Self.numbersWithUnits(text)
        return !found.isEmpty && found.allSatisfy { contains($0.number, unit: $0.unit) }
    }

    func contains(_ value: Double, unit: String) -> Bool {
        // "mmHg systolisch" is written "140 mmHg" or "140/90 mmHg" in a source.
        contains(Self.string(value), unit: unit.split(separator: " ").first.map(String.init) ?? "")
    }

    private func contains(_ number: String, unit: String) -> Bool {
        guard tokens.contains(number) else { return false }
        let unit = Self.normalized(unit)
        guard !unit.isEmpty else { return true }
        let start = #"(?<![\d.])"# + NSRegularExpression.escapedPattern(for: number) + #"(?!\.?\d)"#
        // "15 mg/dl", "15–20 mg/dl", or without any unit in a table whose head names it. "565 µm" is no "565 mmHg".
        let range = #"(?:\s?(?:-|–|/|x|bis|und|oder)\s?[<>≥≤~]?\s?[\d.]+)?"#
        let patterns = [start + range + #"\s?"# + NSRegularExpression.escapedPattern(for: unit), start + #"\s*+(?![\p{L}%‰°])"#]
        return texts.contains { text in
            text.range(of: patterns[0], options: .regularExpression) != nil || (text.contains(unit) && text.range(of: patterns[1], options: .regularExpression) != nil)
        }
    }

    /// Numbers that stand in no source. Small whole numbers without a unit are counts ("3 Säulen") and stay unmentioned.
    func unknown(in texts: [String]) -> [String] {
        var found: [String] = []
        for text in texts {
            for (number, unit, shown) in Self.numbersWithUnits(CitationIndexing.rewrite(text) { _ in "" }) where !contains(number, unit: unit) {
                if unit.isEmpty, let count = Int(number), count <= 10 { continue }
                if !found.contains(shown) { found.append(shown) }
            }
        }
        return found
    }

    /// Numbers of a finished text that do not stand on the pages it cites, nor on the pages next to them. Checked when the text is
    /// shown, so that it also works for texts made earlier. Empty when a cited document is gone.
    public static func unverified(in artifact: StudyArtifact, db: HippoDatabase) -> [String] {
        let kinds: Set<StudyArtifactKind> = [.studySheet, .highYield, .comparisonTable, .dosageCheatSheet, .sourceDiff, .examFAQ, .timeline, .infographic]
        let anchors = artifact.anchors.filter { !$0.documentID.isEmpty }
        guard kinds.contains(artifact.kind), !anchors.isEmpty else { return [] }
        var texts: [String] = []
        for (document, places) in Dictionary(grouping: anchors, by: \.documentID) {
            guard let chunks = try? db.listChunks(documentID: document), !chunks.isEmpty else { return [] }
            let pages = Set(places.flatMap { [$0.pageNumber - 1, $0.pageNumber, $0.pageNumber + 1] })
            texts.append(chunks.filter { pages.contains($0.pageNumber) }.map(\.content).joined(separator: "\n"))
        }
        let lines = artifact.markdown.components(separatedBy: "\n").map { line in
            // Numbers of headings and lists, figure tags.
            line.replacingOccurrences(of: #"^\s*(#+\s*)?(\d+\.)+\s|\[ABB:[^\]]*\]"#, with: "", options: .regularExpression)
        }
        return SourceNumbers(texts: texts).unknown(in: lines)
    }

    // MARK: Reading

    private static func numbersWithUnits(_ text: String) -> [(number: String, unit: String, shown: String)] {
        let units = #"%|‰|°C|mg/dl|g/dl|mmol/l|µmol/l|mmHg|[µmkn]?g\b|[µmd]?l\b|mmol|µmol|[cmµ]?m\b|IE\b|Gy\b"#
        return matches(#"(\d+(?:[.,\u00A0\u2009\u202F ]\d+)*)\s?("# + units + ")?", in: joiningGroupsOfThousands(text)).flatMap { match -> [(String, String, String)] in
            // Two numbers next to each other: the unit belongs to the last one.
            let numbers = tokens(match[1])
            return numbers.enumerated().map { i, number in
                let isLast = i == numbers.count - 1
                return (number, isLast ? match[2] : "", numbers.count == 1 ? match[0].trimmingCharacters(in: .whitespaces) : isLast ? "\(number) \(match[2])".trimmingCharacters(in: .whitespaces) : number)
            }
        }
    }

    /// One way of writing for comparisons: lower case, "7.5", "1000", "%", "mg".
    private static func normalized(_ text: String, joiningGroups: Bool = true) -> String {
        var text = (joiningGroups ? joiningGroupsOfThousands(text) : text).lowercased()
        for (pattern, replacement) in [(#"(\d)\.(\d{3})(?![\d])"#, "$1$2"), (#"(\d),(\d)"#, "$1.$2"), (#"\s+"#, " "), ("prozent", "%"), ("milligramm", "mg"), ("mikrogramm", "µg"), ("kilogramm", "kg"), ("gramm", "g"),
                                       ("milliliter", "ml"), ("liter", "l"), ("μ", "µ"), (#"\s?/\s?"#, "/")] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }

    private static func joiningGroupsOfThousands(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?<![\d.,])(\d{1,3})[ \u00A0\u2009\u202F](?=\d{3}(?!\d))|(?<=\d{3})[ \u00A0\u2009\u202F](?=\d{3}(?!\d))"#, with: "$1", options: .regularExpression)
    }

    private static func string(_ value: Double) -> String { value == value.rounded() && abs(value) < 1e12 ? String(Int(value)) : String(value) }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) }
        }
    }
}
