import Foundation

/// Markdown tables as CSV that Excel and Numbers open directly: UTF-8 with byte order mark (umlauts), CRLF line ends,
/// and the separator the target region expects (German Excel splits at semicolons).
public enum TableCSVExporter {
    public enum Separator: String, Sendable {
        case semicolon = ";"
        case comma = ","
        case tab = "\t"
    }

    public struct Table: Equatable, Sendable {
        /// Heading above the table.
        public var title: String
        public var header: [String]
        public var rows: [[String]]

        public init(title: String, header: [String], rows: [[String]]) {
            self.title = title
            self.header = header
            self.rows = rows
        }
    }

    public static func containsTable(_ markdown: String) -> Bool { !tables(in: markdown).isEmpty }

    /// All tables of a Markdown text, outside of code blocks.
    public static func tables(in markdown: String) -> [Table] {
        var tables: [Table] = []
        var heading = ""
        var block: [[String]] = []
        var hasSeparator = false
        var inCode = false

        func flush() {
            // A header line needs its separator line; otherwise it is ordinary text with vertical bars.
            if hasSeparator, let header = block.first {
                let width = max(header.count, block.map(\.count).max() ?? 0)
                let padded = block.map { $0 + Array(repeating: "", count: width - $0.count) }
                tables.append(Table(title: heading, header: padded[0], rows: Array(padded.dropFirst())))
            }
            block = []
            hasSeparator = false
        }

        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { flush(); inCode.toggle(); continue }
            if inCode { continue }
            guard line.hasPrefix("|") else {
                flush()
                if line.hasPrefix("#") { heading = plainText(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)) }
                continue
            }
            let cells = splitRow(line)
            if block.count == 1, cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) {
                hasSeparator = true
            } else {
                block.append(cells.map(plainText))
            }
        }
        flush()
        return tables
    }

    /// Several tables are separated by an empty line and preceded by their heading.
    public static func csv(from markdown: String, separator: Separator = .semicolon) -> String? {
        let tables = tables(in: markdown)
        guard !tables.isEmpty else { return nil }
        let blocks = tables.map { table -> String in
            var lines: [String] = []
            if tables.count > 1, !table.title.isEmpty { lines.append(field(table.title, separator)) }
            lines += ([table.header] + table.rows).map { $0.map { field($0, separator) }.joined(separator: separator.rawValue) }
            return lines.joined(separator: "\r\n")
        }
        return blocks.joined(separator: "\r\n\r\n") + "\r\n"
    }

    public static func csvData(from markdown: String, separator: Separator = .semicolon) -> Data? {
        csv(from: markdown, separator: separator).map { Data([0xEF, 0xBB, 0xBF]) + Data($0.utf8) }
    }

    /// Semicolon where the comma is the decimal separator, as Excel does.
    public static func preferredSeparator(for locale: Locale = .current) -> Separator {
        locale.decimalSeparator == "," ? .semicolon : .comma
    }

    private static func splitRow(_ line: String) -> [String] {
        var text = line.dropFirst()
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text = text.dropLast() }
        // "\|" is a literal bar inside a cell.
        return text.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    /// Cell text without Markdown marks; citations stay readable as "[1]".
    private static func plainText(_ cell: some StringProtocol) -> String {
        var text = String(cell).replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"\*\*(.+?)\*\*|__(.+?)__"#, with: "$1$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "`", with: "")
        return MathNotation.render(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func field(_ value: String, _ separator: Separator) -> String {
        var text = value
        // A cell starting with "=", "+", "-" or "@" would run as a formula. Numbers such as "-3,5" stay numbers.
        if let first = text.first, "=+-@".contains(first), Double(text.replacingOccurrences(of: ",", with: ".")) == nil {
            text = "'" + text
        }
        guard text.contains(separator.rawValue) || text.contains("\"") || text.contains("\n") || text.contains("\r") else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
