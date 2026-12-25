import SwiftUI
import FlowUI
import HippoCore

/// Lightweight block-level Markdown renderer for LLM answers.
/// Supports headings, paragraphs, bullet/numbered lists (nested), block quotes, code blocks, tables,
/// horizontal rules and inline Markdown. Source references like `[1]` or `[1, 3]` become clickable badges.
///
/// Parsing goes through `MarkdownRenderCache`, and every block is its own `Equatable` view: scrolling costs no parsing,
/// and while an answer streams only its last block is drawn again. Use it with `.equatable()`.
struct MarkdownView: View, Equatable {
    let text: String
    var baseSize: CGFloat = 13.5
    /// Follow the text size chosen under Appearance, like `flowFont` does.
    var scalesWithTextSize = false
    /// The text is still growing: it is not selectable yet, because every new token would rebuild the selection.
    var isStreaming: Bool = false
    var accentKey: String = Theme.accentKey
    var onCitation: ((Int) -> Void)? = nil

    nonisolated static func == (lhs: MarkdownView, rhs: MarkdownView) -> Bool {
        lhs.baseSize == rhs.baseSize && lhs.scalesWithTextSize == rhs.scalesWithTextSize && lhs.isStreaming == rhs.isStreaming
            && lhs.accentKey == rhs.accentKey && lhs.text == rhs.text
    }

    @Environment(\.flowTheme) private var theme

    var body: some View {
        let baseSize = scalesWithTextSize ? (baseSize * theme.textScale).rounded(toNearest: 0.5) : baseSize
        let document = MarkdownRenderCache.shared.document(
            for: text, baseSize: baseSize, accentKey: accentKey, tint: Theme.accentText, isStreaming: isStreaming
        )
        VStack(alignment: .leading, spacing: 9) {
            ForEach(document.blocks) { block in
                MarkdownBlockView(block: block, baseSize: baseSize).equatable()
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "hippo-cite", let n = Int(url.host ?? "") {
                onCitation?(n)
                return .handled
            }
            return .systemAction
        })
        .modifier(SelectableWhenFinished(isStreaming: isStreaming))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension CGFloat {
    func rounded(toNearest step: CGFloat) -> CGFloat { (self / step).rounded() * step }
}

private struct SelectableWhenFinished: ViewModifier {
    let isStreaming: Bool

    func body(content: Content) -> some View {
        if isStreaming { content.textSelection(.disabled) } else { content.textSelection(.enabled) }
    }
}

/// One block of a Markdown text; drawn again only when its content, size or accent changes.
struct MarkdownBlockView: View, Equatable {
    let block: RenderedMarkdownBlock
    let baseSize: CGFloat

    nonisolated static func == (lhs: MarkdownBlockView, rhs: MarkdownBlockView) -> Bool {
        lhs.baseSize == rhs.baseSize && lhs.block == rhs.block
    }

    var body: some View {
        switch block.content {
        case .heading(let level, let content):
            Text(content)
                .font(.system(size: headingSize(level), weight: level <= 2 ? .bold : .semibold, design: .rounded))
                .padding(.top, level <= 2 ? 6 : 3)
        case .paragraph(let content):
            Text(content)
                .font(.system(size: baseSize))
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
        case .listItem(let ordered, let marker, let indent, let content):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Group {
                    if ordered {
                        Text(marker).font(.system(size: baseSize, weight: .semibold).monospacedDigit())
                    } else {
                        Circle().frame(width: 5, height: 5).offset(y: -2)
                    }
                }
                .foregroundStyle(Theme.accentText)
                .frame(minWidth: ordered ? 18 : 10, alignment: .trailing)
                Text(content)
                    .font(.system(size: baseSize))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 18)
        case .quote(let content):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Theme.accent.opacity(0.5)).frame(width: 3)
                Text(content)
                    .font(.system(size: baseSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: baseSize - 1.5, design: .monospaced))
                    .padding(10)
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .table(let header, let rows):
            table(header: header, rows: rows)
        case .rule:
            Divider().padding(.vertical, 2)
        }
    }

    private func table(header: [AttributedString], rows: [[AttributedString]]) -> some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        func text(_ row: [AttributedString]) -> [String] { (0..<columns).map { $0 < row.count ? String(row[$0].characters) : "" } }
        let layout = TableRowLayout(shares: StudyDocumentExporter.columnShares(text(header), rows.map(text)))
        // Cells wrap instead of scrolling horizontally, so every column stays visible.
        return VStack(spacing: 0) {
            layout {
                ForEach(0..<columns, id: \.self) { c in
                    cell(c < header.count ? header[c] : AttributedString(), header: true, striped: false)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                Divider()
                layout {
                    ForEach(0..<columns, id: \.self) { c in
                        cell(c < row.count ? row[c] : AttributedString(), header: false, striped: idx % 2 == 1)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    }

    private func cell(_ content: AttributedString, header: Bool, striped: Bool) -> some View {
        Text(content)
            .font(.system(size: baseSize - 1, weight: header ? .semibold : .regular))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, header ? 6 : 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(header ? Theme.accent.opacity(0.10) : (striped ? Color.primary.opacity(0.03) : Color.clear))
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return baseSize + 6
        case 2: return baseSize + 3.5
        case 3: return baseSize + 1.5
        default: return baseSize
        }
    }
}

/// One row of a table: every column has its share of the width, all cells are as high as the tallest.
private struct TableRowLayout: Layout {
    let shares: [Double]

    private func width(_ proposal: ProposedViewSize) -> CGFloat { proposal.width.map { $0.isFinite ? $0 : 480 } ?? 480 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(proposal)
        let height = zip(subviews, shares).map { $0.sizeThatFits(ProposedViewSize(width: width * $1, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (cell, share) in zip(subviews, shares) {
            cell.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: bounds.width * share, height: bounds.height))
            x += bounds.width * share
        }
    }
}

// MARK: - Parser

enum MarkdownBlock: Equatable, Sendable {
    case heading(Int, String)
    case paragraph(String)
    case listItem(ordered: Bool, marker: String, indent: Int, content: String)
    case quote(String)
    case code(String)
    case table(header: [String], rows: [[String]])
    case rule
}

enum MarkdownParser {
    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var codeLines: [String]? = nil
        var tableLines: [String] = []

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }
        func flushTable() {
            guard !tableLines.isEmpty else { return }
            let rows = tableLines
                .filter { !isTableSeparator($0) }
                .map(splitTableRow)
            if let header = rows.first {
                blocks.append(.table(header: header, rows: Array(rows.dropFirst())))
            }
            tableLines.removeAll()
        }

        for rawLine in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if var code = codeLines {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(code.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    code.append(line)
                    codeLines = code
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flushParagraph(); flushTable()
                codeLines = []
                continue
            }
            if trimmed.hasPrefix("|") {
                flushParagraph()
                tableLines.append(trimmed)
                continue
            } else {
                flushTable()
            }
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.rule)
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if let item = parseListItem(line) {
                flushParagraph()
                blocks.append(item)
                continue
            }
            paragraph.append(trimmed)
        }
        if let code = codeLines { blocks.append(.code(code.joined(separator: "\n"))) }
        flushParagraph()
        flushTable()
        return blocks
    }

    private static func parseHeading(_ line: String) -> MarkdownBlock? {
        var level = 0
        for ch in line { if ch == "#" { level += 1 } else { break } }
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        return .heading(level, rest.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces))
    }

    private static func parseListItem(_ line: String) -> MarkdownBlock? {
        let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
        let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2
        let body = line.dropFirst(leading.count)
        for bullet in ["- ", "* ", "• ", "+ ", "– "] where body.hasPrefix(bullet) {
            return .listItem(ordered: false, marker: "•", indent: min(indent, 4),
                             content: body.dropFirst(bullet.count).trimmingCharacters(in: .whitespaces))
        }
        let digits = body.prefix(while: { $0.isNumber })
        if !digits.isEmpty, digits.count <= 3 {
            let after = body.dropFirst(digits.count)
            if after.hasPrefix(". ") || after.hasPrefix(") ") {
                return .listItem(ordered: true, marker: "\(digits).", indent: min(indent, 4),
                                 content: after.dropFirst(2).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        return !stripped.isEmpty && stripped.allSatisfy { "|-:".contains($0) }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: Inline

    /// Converts `[1]`, `[1, 2]`, `[2-4]` into links with the `hippo-cite://n` scheme.
    static func linkCitations(_ text: String) -> String {
        CitationIndexing.rewrite(text) { numbers in
            numbers.map { "[\($0)](hippo-cite://\($0))" }.joined(separator: "\u{2009}")
        }
    }

    /// Neighbours get a comma, also if the model wrote "[1][2]" or "[1], [2]": a raised "12" would be source twelve.
    private static func separatingNeighbours(_ linked: String) -> String {
        linked.replacingOccurrences(of: #"(\]\(hippo-cite://\d+\))[\s,;\u2009]*\[(\d+)(?=\]\(hippo-cite://)"#, with: "$1[,\u{2009}$2", options: .regularExpression)
    }

    static func inlineAttributed(_ raw: String, citationTint: Color) -> AttributedString {
        // LLMs often use HTML line breaks inside table cells.
        let breaks = raw.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        let linked = separatingNeighbours(linkCitations(StudyTextFinisher.replacingGenderStars(in: breaks, with: "\\*")))
        var attr = (try? AttributedString(
            markdown: linked,
            options: .init(allowsExtendedAttributes: true, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        )) ?? AttributedString(raw)

        for run in attr.runs {
            guard let url = run.link else { continue }
            if url.scheme == "hippo-cite" {
                attr[run.range].foregroundColor = citationTint
                attr[run.range].font = .system(size: 11, weight: .bold, design: .rounded)
                attr[run.range].baselineOffset = 3
                attr[run.range].underlineStyle = nil
            }
        }
        return attr
    }
}
