import Foundation

/// One entry of a list in an exported document, with the list below it.
public struct StudyListItem: Equatable, Sendable {
    public var text: String
    /// Its number in the text; nil: a dot.
    public var number: Int?
    public var children: [StudyListItem] = []

    /// Reads the list that starts at `start`. Language models write "1. …", dots below it without indenting them, then "2. …":
    /// that is one numbered list with sublists, not five lists that all start at 1.
    static func parse(_ lines: [String], from start: Int) -> (items: [StudyListItem], end: Int) {
        struct Entry { var level: Int, indent: Int, number: Int?, text: String, isAfterGap: Bool, line: Int }
        var entries: [Entry] = [], i = start, isAfterGap = false
        while i < lines.count {
            let line = lines[i], trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                isAfterGap = true
                i += 1
                continue
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            if let (number, text) = marker(trimmed) {
                entries.append(Entry(level: 0, indent: indent, number: number, text: text, isAfterGap: isAfterGap, line: i))
            } else if !isAfterGap, indent >= 2, !entries.isEmpty, !["[ABB", "|", ">", "#", "```"].contains(where: trimmed.hasPrefix) {
                entries[entries.count - 1].text += " " + trimmed
            } else { break }
            isAfterGap = false
            i += 1
        }
        var end = entries.last.map { $0.line + 1 } ?? start
        while end < lines.count, end < i, !lines[end].trimmingCharacters(in: .whitespaces).isEmpty { end += 1 }

        var indents: [Int] = []
        for k in entries.indices {
            while let last = indents.last, last > entries[k].indent { indents.removeLast() }
            if indents.last.map({ $0 < entries[k].indent }) ?? true { indents.append(entries[k].indent) }
            entries[k].level = indents.count - 1
        }
        let isNumbered = entries.first?.number != nil
        var kept: [Entry] = [], shift = 0
        for (k, entry) in entries.enumerated() {
            var entry = entry
            if entry.level == 0 {
                shift = 0
                if (entry.number != nil) != isNumbered {
                    let goesOn = isNumbered && entries[(k + 1)...].contains { $0.level == 0 && $0.number != nil }
                    guard isNumbered, goesOn || !entry.isAfterGap else { end = entry.line; break }
                    shift = 1
                }
            }
            entry.level += shift
            kept.append(entry)
        }

        func tree(_ range: ArraySlice<Entry>, level: Int) -> [StudyListItem] {
            var result: [StudyListItem] = [], k = range.startIndex
            while k < range.endIndex {
                let next = range[(k + 1)...].firstIndex { $0.level <= level } ?? range.endIndex
                result.append(StudyListItem(text: range[k].text, number: range[k].number, children: tree(range[(k + 1)..<next], level: level + 1)))
                k = next
            }
            return result
        }
        return (tree(kept[...], level: 0), end)
    }

    static func isItem(_ trimmed: String) -> Bool { marker(trimmed) != nil }

    private static func marker(_ trimmed: String) -> (number: Int?, text: String)? {
        for dot in ["- ", "* ", "• "] where trimmed.hasPrefix(dot) { return (nil, String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)) }
        let digits = trimmed.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 3, trimmed.dropFirst(digits.count).hasPrefix(". "), let number = Int(digits) else { return nil }
        return (number, String(trimmed.dropFirst(digits.count + 2)).trimmingCharacters(in: .whitespaces))
    }

    // MARK: Output

    static func html(_ items: [StudyListItem], _ inline: (String) -> String) -> String {
        guard let first = items.first else { return "" }
        let tag = first.number == nil ? "ul" : "ol"
        return "<\(tag)>" + items.map { "<li\($0.number.map { " value=\"\($0)\"" } ?? "")>\(inline($0.text))\(html($0.children, inline))</li>" }.joined() + "</\(tag)>"
    }

    static func typst(_ items: [StudyListItem], level: Int = 0, _ inline: (String) -> String) -> String {
        items.map { String(repeating: "  ", count: level) + ($0.number.map { "\($0). " } ?? "- ") + inline($0.text) + "\n" + typst($0.children, level: level + 1, inline) }.joined()
    }

    static func latex(_ items: [StudyListItem], level: Int = 0, _ inline: (String) -> String) -> String {
        guard let first = items.first else { return "" }
        let kind = first.number == nil ? "itemize" : "enumerate", indent = String(repeating: "  ", count: level)
        // LaTeX nests four levels at most.
        guard level < 4 else { return "" }
        return "\(indent)\\begin{\(kind)}\n" + items.map { "\(indent)  \\item \(inline($0.text))\n" + latex($0.children, level: level + 1, inline) }.joined() + "\(indent)\\end{\(kind)}\n"
    }
}
