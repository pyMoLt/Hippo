import CoreGraphics
import CoreText
import Foundation
import ImageIO

// A slide is a list of placed elements on 1280 × 720. Screen, PDF and PowerPoint all draw this list, so a deck looks the same everywhere.

public struct SlideColor: Equatable, Sendable {
    public var red, green, blue: Double

    public init(_ red: Double, _ green: Double, _ blue: Double) { (self.red, self.green, self.blue) = (red, green, blue) }

    public static let white = SlideColor(1, 1, 1)
    static let ink = SlideColor(0.114, 0.114, 0.122)
    static let gray = SlideColor(0.40, 0.40, 0.43)
    static let tile = SlideColor(0.955, 0.955, 0.968)

    var hex: String { [red, green, blue].map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined() }
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    func mixed(with other: SlideColor, _ share: Double) -> SlideColor {
        .init(red + (other.red - red) * share, green + (other.green - green) * share, blue + (other.blue - blue) * share)
    }

    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// Dark enough for text on white and for white text on it (contrast 4.5 : 1).
    var readable: SlideColor {
        var color = self
        while 1.05 / (color.luminance + 0.05) < 4.5 { color = color.mixed(with: .init(0, 0, 0), 0.06) }
        return color
    }
}

public struct SlideRun: Equatable, Sendable {
    var text: String
    var isBold = false
    /// Small and raised.
    var isCitation = false
    var color: SlideColor?

    /// "**Bold:** text [1, 2]" → runs
    static func parse(_ text: String, bold: Bool = false, color: SlideColor? = nil) -> [SlideRun] {
        var runs: [SlideRun] = []
        for (i, part) in text.components(separatedBy: "**").enumerated() where !part.isEmpty {
            let isBold = bold || i % 2 == 1
            // Citations come back between control characters that no text contains.
            for (j, piece) in CitationIndexing.rewrite(part, { "\u{1}\($0.map(String.init).joined(separator: ","))\u{1}" }).components(separatedBy: "\u{1}").enumerated() where !piece.isEmpty {
                if j % 2 == 1 {
                    // The number stands at the word, not after a gap.
                    if let last = runs.indices.last { runs[last].text = runs[last].text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
                    // Brackets, or it reads like an exponent; the space keeps it on the line of the word.
                    runs.append(.init(text: "\u{A0}[\(piece)]", isCitation: true, color: color ?? .gray))
                } else { runs.append(.init(text: piece, isBold: isBold, color: color)) }
            }
        }
        return runs.filter { !$0.text.isEmpty }
    }
}

public struct SlideText: Equatable, Sendable {
    public enum Role: Sendable { case title, body, other }
    public enum Alignment: Sendable { case left, center, right }

    var rect: CGRect
    var paragraphs: [[SlideRun]]
    var size: CGFloat
    var color: SlideColor = .ink
    var alignment: Alignment = .left
    /// Colour of the dots; nil: plain paragraphs.
    var bullets: SlideColor?
    /// Between paragraphs.
    var spacing: CGFloat = 0
    var isCentered = false
    var role: Role = .other

    static func lineHeight(_ size: CGFloat) -> CGFloat { (size * 1.24).rounded() }
    var indent: CGFloat { bullets == nil ? 0 : Self.indent(size) }
    static func indent(_ size: CGFloat) -> CGFloat { (size * 0.95).rounded() }

    public var plain: String { paragraphs.map { $0.filter { !$0.isCitation }.map(\.text).joined() }.joined(separator: "\n") }
}

public struct SlideTable: Equatable, Sendable {
    var origin: CGPoint
    var columnWidths: [CGFloat]
    var rowHeights: [CGFloat]
    /// First row = header.
    var cells: [[[SlideRun]]]
    var size: CGFloat
    var header: SlideColor
    static let padding = CGSize(width: 12, height: 8)

    var rect: CGRect { CGRect(origin: origin, size: CGSize(width: columnWidths.reduce(0, +), height: rowHeights.reduce(0, +))) }

    /// Fields with their place, for drawing.
    var fields: [(rect: CGRect, runs: [SlideRun], row: Int)] {
        var result: [(CGRect, [SlideRun], Int)] = [], y = origin.y
        for (r, height) in rowHeights.enumerated() {
            var x = origin.x
            for (c, width) in columnWidths.enumerated() {
                result.append((CGRect(x: x, y: y, width: width, height: height), cells[r][c], r))
                x += width
            }
            y += height
        }
        return result
    }

    func fill(row: Int) -> SlideColor { row == 0 ? header : (row % 2 == 0 ? .tile : .white) }
}

public enum SlideElement: Equatable, Sendable {
    case box(CGRect, radius: CGFloat, SlideColor)
    case text(SlideText)
    case picture(path: String, CGRect, description: String)
    case table(SlideTable)

    var rect: CGRect {
        switch self {
        case .box(let rect, _, _), .picture(_, let rect, _): return rect
        case .text(let text): return text.rect
        case .table(let table): return table.rect
        }
    }

    func moved(by y: CGFloat) -> SlideElement {
        switch self {
        case .box(let rect, let radius, let color): return .box(rect.offsetBy(dx: 0, dy: y), radius: radius, color)
        case .picture(let path, let rect, let description): return .picture(path: path, rect.offsetBy(dx: 0, dy: y), description: description)
        case .text(var text):
            text.rect = text.rect.offsetBy(dx: 0, dy: y)
            return .text(text)
        case .table(var table):
            table.origin.y += y
            return .table(table)
        }
    }
}

public struct SlidePage: Equatable, Sendable {
    public var title: String
    public var background: SlideColor
    public var elements: [SlideElement]
    public var notes: String

    /// Everything written on the page, for VoiceOver.
    public var spokenText: String {
        elements.compactMap { element -> String? in
            switch element {
            case .text(let text): return text.plain
            case .table(let table): return table.cells.map { $0.map { $0.filter { !$0.isCitation }.map(\.text).joined() }.joined(separator: ", ") }.joined(separator: "\n")
            case .picture(_, _, let description): return description
            case .box: return nil
            }
        }.joined(separator: "\n")
    }
}

public enum SlideLayout {
    public static let size = CGSize(width: 1280, height: 720)
    static let area = CGRect(x: 64, y: 152, width: 1152, height: 492)

    // MARK: Pages

    /// Title, contents and sources.
    public static func pages(_ deck: SlideDeckPayload, title: String, anchors: [SourceAnchor], accent: SlideColor) -> [SlidePage] {
        let accent = accent.readable
        let byIndex = Dictionary(anchors.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        let used = Set(deck.slides.flatMap(\.citations)).union(deck.pictures.compactMap { picture in
            anchors.first { $0.documentID == picture.documentID && $0.pageNumber == picture.pageNumber }?.index
        })
        let sources = anchors.filter { used.contains($0.index) }
        var pages = [cover(title: title, subtitle: deck.subtitle, sources: sources, accent: accent)]
        for (i, slide) in deck.slides.enumerated() { pages.append(page(slide, number: i + 2, byIndex: byIndex, style: deck.style, accent: accent)) }
        pages.append(sourcePage(sources, number: deck.slides.count + 2, accent: accent))
        return pages
    }

    private static func cover(title: String, subtitle: String, sources: [SourceAnchor], accent: SlideColor) -> SlidePage {
        let light = accent.mixed(with: .white, 0.10), lighter = accent.mixed(with: .white, 0.18), soft = accent.mixed(with: .white, 0.82)
        let titleRuns = [[SlideRun(text: title, isBold: true)]]
        let titleSize = fit(titleRuns, width: 860, height: 250, from: 60, to: 28)
        let height = measure(titleRuns, size: titleSize, width: 860)
        let top = 400 - height
        var elements: [SlideElement] = [
            .box(CGRect(x: 900, y: -150, width: 620, height: 620), radius: 310, light),
            .box(CGRect(x: 1040, y: 330, width: 340, height: 340), radius: 170, lighter),
            .text(.init(rect: CGRect(x: 84, y: top, width: 860, height: height), paragraphs: titleRuns, size: titleSize, color: .white, role: .title)),
        ]
        if !subtitle.isEmpty {
            let runs = [[SlideRun(text: subtitle)]]
            let size = fit(runs, width: 860, height: 100, from: 26, to: 16)
            elements.append(.text(.init(rect: CGRect(x: 84, y: 424, width: 860, height: measure(runs, size: size, width: 860)), paragraphs: runs, size: size, color: soft)))
        }
        let documents = Set(sources.map(\.documentID)).count
        let origin = [documents == 1 ? "Aus 1 Dokument".localizedText() : documents > 1 ? "Aus %@ Dokumenten".localizedText("\(documents)") : "",
                      Date().formatted(date: .long, time: .omitted)].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        elements.append(.text(.init(rect: CGRect(x: 84, y: 620, width: 860, height: 24), paragraphs: [[SlideRun(text: origin)]], size: 16, color: soft)))
        return SlidePage(title: title, background: accent, elements: elements, notes: "")
    }

    private static func page(_ slide: SlideDeckPayload.Slide, number: Int, byIndex: [Int: SourceAnchor], style: SlideDeckStyle, accent: SlideColor) -> SlidePage {
        var isSummary = false
        if case .summary = slide.body { isSummary = true }
        var elements = frame(title: slide.title, number: number, accent: accent)
        elements += content(slide, style: style, accent: accent)
        let cited = CitationIndexing.cited(in: slide.body.texts.joined(separator: "\n")).compactMap { byIndex[$0] }
        if !cited.isEmpty { elements.append(footer(cited)) }
        return SlidePage(title: slide.title, background: isSummary ? accent.mixed(with: .white, 0.93) : .white, elements: elements,
                         notes: CitationIndexing.rewrite(slide.notes) { _ in "" }.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: #"\s+([.,;:])"#, with: "$1", options: .regularExpression))
    }

    private static func frame(title: String, number: Int, accent: SlideColor) -> [SlideElement] {
        let runs = [[SlideRun(text: title, isBold: true)]]
        // One line, a little smaller if need be; two lines leave little room above the contents.
        let oneLine = stride(from: CGFloat(36), through: 29, by: -1).first { lineWidth(runs[0], size: $0) <= area.width }
        return [
            .box(CGRect(x: 0, y: 0, width: 12, height: size.height), radius: 0, accent),
            .text(.init(rect: CGRect(x: area.minX, y: 46, width: area.width, height: 90), paragraphs: runs, size: oneLine ?? fit(runs, width: area.width, height: 84, from: 32, to: 22), role: .title)),
            .text(.init(rect: CGRect(x: 1136, y: 676, width: 80, height: 18), paragraphs: [[SlideRun(text: "\(number)")]], size: 13, color: .gray, alignment: .right)),
        ]
    }

    /// Where the slide comes from, in one line: with titles if they fit.
    private static func footer(_ anchors: [SourceAnchor]) -> SlideElement {
        let width: CGFloat = 1040, size: CGFloat = 12
        var byDocument: [(title: String, places: [String])] = []
        for anchor in anchors {
            let place = "[\(anchor.index)] \(anchor.locationLabel)"
            if let i = byDocument.firstIndex(where: { $0.title == anchor.documentTitle }) { byDocument[i].places.append(place) } else { byDocument.append((anchor.documentTitle, [place])) }
        }
        let long = byDocument.map { "\($0.title): \($0.places.joined(separator: ", "))" }.joined(separator: "  ·  ")
        let short = anchors.map { "[\($0.index)] \($0.locationLabel)" }.joined(separator: " · ")
        let text = [long, short].first { lineWidth([SlideRun(text: $0)], size: size) <= width } ?? anchors.map { "[\($0.index)]" }.joined(separator: " ")
        return .text(.init(rect: CGRect(x: area.minX, y: 677, width: width, height: 18), paragraphs: [[SlideRun(text: text)]], size: size, color: .gray))
    }

    private static func sourcePage(_ sources: [SourceAnchor], number: Int, accent: SlideColor) -> SlidePage {
        var documents: [(title: String, places: [String])] = []
        for source in sources {
            let place = "[\(source.index)] \(source.locationLabel)"
            if let i = documents.firstIndex(where: { $0.title == source.documentTitle }) { documents[i].places.append(place) } else { documents.append((source.documentTitle, [place])) }
        }
        let title = "Quellen".localizedText()
        let paragraphs = documents.map { [SlideRun(text: $0.title + "  ", isBold: true), SlideRun(text: $0.places.joined(separator: "  ·  "), color: .gray)] }
        let textSize = fit(paragraphs, width: area.width, height: area.height, from: 20, to: 9, spacing: 0.5)
        var elements = frame(title: title, number: number, accent: accent)
        if !paragraphs.isEmpty { elements.append(.text(.init(rect: area, paragraphs: paragraphs, size: textSize, spacing: textSize * 0.5, role: .body))) }
        return SlidePage(title: title, background: .white, elements: elements, notes: "")
    }

    // MARK: Contents

    private static func content(_ slide: SlideDeckPayload.Slide, style: SlideDeckStyle, accent: SlideColor) -> [SlideElement] {
        let largest: CGFloat = style == .presenting ? 34 : 26
        switch slide.body {
        case .points(let points):
            guard let picture = slide.picture, let pixels = pictureSize(picture.imagePath) else { return [bulletList(points, in: area, from: largest, accent: accent)] }
            let field = CGRect(x: 676, y: area.minY, width: 540, height: 432)
            let scale = min((field.width - 28) / pixels.width, (field.height - 28) / pixels.height)
            let drawn = CGSize(width: pixels.width * scale, height: pixels.height * scale)
            let card = CGRect(x: field.minX, y: field.minY, width: field.width, height: drawn.height + 28)
            let caption = picture.slideCaption
            return [
                bulletList(points, in: CGRect(x: area.minX, y: area.minY, width: 572, height: area.height), from: largest, accent: accent),
                .box(card, radius: 12, .tile),
                .picture(path: picture.imagePath, CGRect(x: card.midX - drawn.width / 2, y: card.minY + 14, width: drawn.width, height: drawn.height), description: caption),
                .text(.init(rect: CGRect(x: field.minX, y: card.maxY + 8, width: field.width, height: 45), paragraphs: [shortened(caption, size: 12, width: field.width, height: 45)], size: 12, color: .gray)),
            ]
        case .figures(let figures, let points): return lowered(tiles(figures, points: points, from: largest, accent: accent))
        case .columns(let columns): return lowered(cards(columns, from: largest - 4, accent: accent))
        case .table(let header, let rows): return lowered([.table(table(header: header, rows: rows, accent: accent))])
        case .steps(let steps): return lowered(process(steps, accent: accent))
        case .chart(let unit, let bars): return chart(unit: unit, bars: bars, accent: accent)
        case .summary(let points): return statements(points, from: largest, accent: accent)
        }
    }

    /// Content that does not fill the slide stands a little above the middle instead of at the top.
    private static func lowered(_ elements: [SlideElement]) -> [SlideElement] {
        let bottom = elements.map(\.rect.maxY).max() ?? area.maxY
        let shift = max(0, (area.maxY - bottom) * 0.36).rounded()
        return elements.map { $0.moved(by: shift) }
    }

    /// Few points stand further apart, so that the slide does not look empty below them.
    private static func bulletList(_ points: [String], in rect: CGRect, from largest: CGFloat, accent: SlideColor) -> SlideElement {
        let paragraphs = points.map { SlideRun.parse($0) }
        let size = fit(paragraphs, width: rect.width, height: rect.height, from: largest, to: 13, spacing: 0.5, isBulleted: true)
        let free = rect.height * 0.86 - measure(paragraphs, size: size, width: rect.width - SlideText.indent(size))
        let spacing = min(size * 1.5, max(size * 0.5, free / CGFloat(max(1, paragraphs.count))))
        return .text(.init(rect: rect, paragraphs: paragraphs, size: size, bullets: accent, spacing: spacing.rounded(.down), role: .body))
    }

    private static func tiles(_ figures: [SlideDeckPayload.KeyFigure], points: [String], from largest: CGFloat, accent: SlideColor) -> [SlideElement] {
        let gap: CGFloat = 20, inset: CGFloat = 24, width = (area.width - gap * CGFloat(figures.count - 1)) / CGFloat(figures.count), inner = width - 2 * inset
        let labels = figures.map { [SlideRun.parse($0.label)] }
        // One size for all numbers and one for all labels.
        let values = figures.map { [[SlideRun(text: $0.value, isBold: true)]] }
        let oneLine = values.map { value in stride(from: CGFloat(points.isEmpty ? 68 : 56), through: 30, by: -1).first { lineWidth(value[0], size: $0) <= inner } ?? 0 }.min() ?? 0
        // A long value takes two lines rather than small type.
        let valueSize = oneLine > 0 ? oneLine : values.map { fit($0, width: inner, height: 100, from: 40, to: 16) }.min() ?? 30
        let valueHeight = values.map { measure($0, size: valueSize, width: inner) }.max() ?? 0
        let labelSize = labels.map { fit($0, width: inner, height: points.isEmpty ? 170 : 110, from: points.isEmpty ? 26 : 21, to: 12) }.min() ?? 16
        let labelHeight = labels.map { measure($0, size: labelSize, width: inner) }.max() ?? 0
        let height = max(points.isEmpty ? 270 : 170, valueHeight + 10 + labelHeight + 2 * inset)
        let top = area.minY
        var elements: [SlideElement] = []
        for i in figures.indices {
            let x = area.minX + CGFloat(i) * (width + gap)
            elements.append(.box(CGRect(x: x, y: top, width: width, height: height), radius: 14, accent.mixed(with: .white, 0.91)))
            elements.append(.text(.init(rect: CGRect(x: x + inset, y: top + inset, width: inner, height: valueHeight),
                                        paragraphs: values[i], size: valueSize, color: accent)))
            elements.append(.text(.init(rect: CGRect(x: x + inset, y: top + inset + valueHeight + 10, width: inner, height: labelHeight), paragraphs: labels[i], size: labelSize)))
        }
        if !points.isEmpty {
            let y = top + height + 34
            elements.append(bulletList(points, in: CGRect(x: area.minX, y: y, width: area.width, height: area.maxY - y), from: largest - 8, accent: accent))
        }
        return elements
    }

    private static func cards(_ columns: [SlideDeckPayload.Column], from largest: CGFloat, accent: SlideColor) -> [SlideElement] {
        let gap: CGFloat = 20, inset: CGFloat = 24, width = (area.width - gap * CGFloat(columns.count - 1)) / CGFloat(columns.count), inner = width - 2 * inset
        let headings = columns.map { [[SlideRun(text: $0.heading, isBold: true)]] }
        let headingSize = headings.map { fit($0, width: inner, height: 66, from: 26, to: 14) }.min() ?? 20
        let headingHeight = headings.map { measure($0, size: headingSize, width: inner) }.max() ?? 0
        let room = area.height - 2 * inset - headingHeight - 16
        let lists = columns.map { $0.points.map { SlideRun.parse($0) } }
        let size = lists.map { fit($0, width: inner, height: room, from: largest, to: 11, spacing: 0.5, isBulleted: true) }.min() ?? 16
        let listHeight = lists.map { measure($0, size: size, width: inner - SlideText.indent(size)) + CGFloat($0.count - 1) * (size * 0.5).rounded() }.max() ?? 0
        let height = min(area.height, max(280, listHeight + headingHeight + 16 + 2 * inset))
        return columns.indices.flatMap { i -> [SlideElement] in
            let x = area.minX + CGFloat(i) * (width + gap)
            return [
                .box(CGRect(x: x, y: area.minY, width: width, height: height), radius: 14, .tile),
                .text(.init(rect: CGRect(x: x + inset, y: area.minY + inset, width: inner, height: headingHeight), paragraphs: headings[i], size: headingSize, color: accent)),
                .text(.init(rect: CGRect(x: x + inset, y: area.minY + inset + headingHeight + 16, width: inner, height: height - 2 * inset - headingHeight - 16),
                            paragraphs: lists[i], size: size, bullets: accent, spacing: (size * 0.5).rounded())),
            ]
        }
    }

    private static func table(header: [String], rows: [[String]], accent: SlideColor) -> SlideTable {
        let cells = [header.map { SlideRun.parse($0, bold: true, color: .white) }]
            + rows.map { row in row.enumerated().map { SlideRun.parse($0.element, bold: $0.offset == 0) } }
        let padding = SlideTable.padding
        // Wide columns for much text, but none so narrow that words break.
        let need = header.indices.map { c in min(44, max(10, CGFloat(cells.map { $0[c].map(\.text).joined().count }.max() ?? 10))) }
        let widths = need.map { ($0 / need.reduce(0, +) * area.width).rounded(.down) }
        func heights(_ size: CGFloat) -> [CGFloat] {
            cells.map { row in (row.enumerated().map { measure([$0.element], size: size, width: widths[$0.offset] - 2 * padding.width) }.max() ?? 0) + 2 * padding.height }
        }
        func fits(_ size: CGFloat) -> Bool {
            heights(size).reduce(0, +) <= area.height && cells.allSatisfy { row in row.enumerated().allSatisfy { longestWord([$0.element], size: size) <= widths[$0.offset] - 2 * padding.width } }
        }
        let size = stride(from: CGFloat(23), through: 10, by: -1).first(where: fits) ?? 10
        // A short table gets taller rows instead of an empty half slide.
        var rowHeights = heights(size)
        let extra = min(22, max(0, (area.height * 0.84 - rowHeights.reduce(0, +)) / CGFloat(rowHeights.count))).rounded(.down)
        rowHeights = rowHeights.map { $0 + extra }
        return SlideTable(origin: area.origin, columnWidths: widths, rowHeights: rowHeights, cells: cells, size: size, header: accent)
    }

    private static func process(_ steps: [SlideDeckPayload.Step], accent: SlideColor) -> [SlideElement] {
        let gap: CGFloat = 18, inset: CGFloat = 18, circle: CGFloat = 52
        let width = (area.width - gap * CGFloat(steps.count - 1)) / CGFloat(steps.count), inner = width - 2 * inset
        let titles = steps.map { [[SlideRun(text: $0.title, isBold: true)]] }, details = steps.map { [SlideRun.parse($0.detail)] }
        let titleSize = titles.map { fit($0, width: inner, height: 84, from: 28, to: 12) }.min() ?? 18
        let titleHeight = titles.map { measure($0, size: titleSize, width: inner) }.max() ?? 0
        let detailSize = details.map { fit($0, width: inner, height: 250, from: 23, to: 11) }.min() ?? 16
        let detailHeight = details.map { measure($0, size: detailSize, width: inner) }.max() ?? 0
        let top = area.minY, cardTop = top + circle + 22, height = max(230, titleHeight + 10 + detailHeight + 2 * inset)
        var elements: [SlideElement] = [.box(CGRect(x: area.minX + circle / 2, y: top + circle / 2 - 2, width: CGFloat(steps.count - 1) * (width + gap), height: 4), radius: 0, accent.mixed(with: .white, 0.7))]
        for i in steps.indices {
            let x = area.minX + CGFloat(i) * (width + gap)
            elements += [
                .box(CGRect(x: x, y: top, width: circle, height: circle), radius: circle / 2, accent),
                .text(.init(rect: CGRect(x: x, y: top, width: circle, height: circle), paragraphs: [[SlideRun(text: "\(i + 1)", isBold: true)]], size: 24, color: .white, alignment: .center, isCentered: true)),
                .box(CGRect(x: x, y: cardTop, width: width, height: height), radius: 14, .tile),
                .text(.init(rect: CGRect(x: x + inset, y: cardTop + inset, width: inner, height: titleHeight), paragraphs: titles[i], size: titleSize)),
            ]
            if !steps[i].detail.isEmpty {
                elements.append(.text(.init(rect: CGRect(x: x + inset, y: cardTop + inset + titleHeight + 10, width: inner, height: detailHeight), paragraphs: details[i], size: detailSize)))
            }
        }
        return elements
    }

    private static func chart(unit: String, bars: [SlideDeckPayload.Bar], accent: SlideColor) -> [SlideElement] {
        let labelWidth: CGFloat = 360, gap: CGFloat = 20, valueWidth: CGFloat = 170
        let row = min(84, area.height / CGFloat(bars.count)), largest = bars.map(\.value).max() ?? 1
        let labels = bars.map { [SlideRun.parse($0.label)] }
        let labelSize = labels.map { fit($0, width: labelWidth, height: row - 8, from: 23, to: 11) }.min() ?? 16
        let top = area.minY + max(0, (area.height * 0.86 - row * CGFloat(bars.count)) / 2)
        return bars.enumerated().flatMap { i, bar -> [SlideElement] in
            let y = top + CGFloat(i) * row, height = min(38, row * 0.56)
            let width = max(4, (area.width - labelWidth - gap - valueWidth) * bar.value / largest), x = area.minX + labelWidth + gap
            return [
                .text(.init(rect: CGRect(x: area.minX, y: y, width: labelWidth, height: row), paragraphs: labels[i], size: labelSize, isCentered: true)),
                .box(CGRect(x: x, y: y + (row - height) / 2, width: width, height: height), radius: min(4, width / 2), accent),
                .text(.init(rect: CGRect(x: x + width + 12, y: y, width: valueWidth - 12, height: row),
                            paragraphs: [[SlideRun(text: InfographicPayload.number(bar.value), isBold: true), SlideRun(text: unit.isEmpty ? "" : " " + unit, color: .gray)]], size: 20, isCentered: true)),
            ]
        }
    }

    private static func statements(_ points: [String], from largest: CGFloat, accent: SlideColor) -> [SlideElement] {
        let paragraphs = points.map { [SlideRun.parse($0)] }, gap: CGFloat = 14
        let row = min(118, (area.height - gap * CGFloat(points.count - 1)) / CGFloat(points.count)), width = area.width - 116
        let size = paragraphs.map { fit($0, width: width, height: row - 20, from: largest - 4, to: 12) }.min() ?? 18
        return points.indices.flatMap { i -> [SlideElement] in
            let y = area.minY + CGFloat(i) * (row + gap)
            return [
                .box(CGRect(x: area.minX, y: y, width: area.width, height: row), radius: 14, .white),
                .text(.init(rect: CGRect(x: area.minX + 20, y: y, width: 56, height: row), paragraphs: [[SlideRun(text: "\(i + 1)", isBold: true)]], size: 36, color: accent, isCentered: true)),
                .text(.init(rect: CGRect(x: area.minX + 88, y: y, width: width, height: row), paragraphs: paragraphs[i], size: size, isCentered: true)),
            ]
        }
    }

    // MARK: Measuring

    /// Largest size at which the text fits and no word is wider than its field.
    static func fit(_ paragraphs: [[SlideRun]], width: CGFloat, height: CGFloat, from largest: CGFloat, to smallest: CGFloat, spacing: CGFloat = 0, isBulleted: Bool = false) -> CGFloat {
        stride(from: largest, to: smallest, by: -1).first { size in
            let inner = isBulleted ? width - SlideText.indent(size) : width
            return longestWord(paragraphs, size: size) <= inner && measure(paragraphs, size: size, width: inner) + CGFloat(max(0, paragraphs.count - 1)) * size * spacing <= height
        } ?? smallest
    }

    static func measure(_ paragraphs: [[SlideRun]], size: CGFloat, width: CGFloat) -> CGFloat {
        paragraphs.reduce(0) { sum, runs in
            let setter = CTFramesetterCreateWithAttributedString(SlideDrawing.attributed(runs, size: size, color: .ink))
            let height = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil).height
            return sum + max(SlideText.lineHeight(size), height.rounded(.up))
        }
    }

    static func lineWidth(_ runs: [SlideRun], size: CGFloat) -> CGFloat {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(SlideDrawing.attributed(runs, size: size, color: .ink)), nil, nil, nil)
    }

    static func longestWord(_ paragraphs: [[SlideRun]], size: CGFloat) -> CGFloat {
        // A word goes on in the next run: "**Bold**text", and a citation belongs to the word before it.
        var words: [[SlideRun]] = []
        for paragraph in paragraphs {
            var word: [SlideRun] = []
            for run in paragraph {
                for character in run.text {
                    if character != "\u{A0}", character.isWhitespace { words.append(word); word = []; continue }
                    if let last = word.indices.last, word[last].isBold == run.isBold, word[last].isCitation == run.isCitation { word[last].text.append(character) }
                    else { word.append(SlideRun(text: String(character), isBold: run.isBold, isCitation: run.isCitation)) }
                    if "-–/".contains(character) { words.append(word); word = [] }
                }
            }
            words.append(word)
        }
        // The widest one is among the longest.
        func count(_ word: [SlideRun]) -> Int { word.reduce(0) { $0 + $1.text.count } }
        return words.sorted { count($0) > count($1) }.prefix(3).map { lineWidth($0, size: size) }.max() ?? 0
    }

    /// Ends at a word when there is no room for all.
    private static func shortened(_ text: String, size: CGFloat, width: CGFloat, height: CGFloat) -> [SlideRun] {
        func run() -> [SlideRun] { [SlideRun(text: words.joined(separator: " ") + (isCut ? " …" : ""))] }
        var words = text.split(separator: " ").map(String.init), isCut = false
        while words.count > 1, measure([run()], size: size, width: width) > height { words.removeLast(); isCut = true }
        return run()
    }

    static func pictureSize(_ path: String) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? CGFloat, let height = info[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}

// MARK: - Drawing

public enum SlideDrawing {
    /// Helvetica has the widths of Arial, the font of the PowerPoint file: lines break at the same words.
    static func font(_ size: CGFloat, bold: Bool) -> CTFont { CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil) }

    static func attributed(_ runs: [SlideRun], size: CGFloat, color: SlideColor, alignment: SlideText.Alignment = .left, bullet: SlideColor? = nil, spacing: CGFloat = 0) -> NSAttributedString {
        var lineHeight = SlideText.lineHeight(size), after = spacing, first: CGFloat = 0, rest = bullet == nil ? 0 : SlideText.indent(size)
        var align: CTTextAlignment = alignment == .left ? .left : alignment == .center ? .center : .right
        var tabs = [CTTextTabCreate(.left, Double(max(1, rest)), nil)] as CFArray
        let style = withUnsafePointer(to: &tabs) { tabs in
            let settings = [
                CTParagraphStyleSetting(spec: .minimumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: &lineHeight),
                CTParagraphStyleSetting(spec: .maximumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: &lineHeight),
                CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: MemoryLayout<CGFloat>.size, value: &after),
                CTParagraphStyleSetting(spec: .firstLineHeadIndent, valueSize: MemoryLayout<CGFloat>.size, value: &first),
                CTParagraphStyleSetting(spec: .headIndent, valueSize: MemoryLayout<CGFloat>.size, value: &rest),
                CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: &align),
                CTParagraphStyleSetting(spec: .tabStops, valueSize: MemoryLayout<CFArray>.size, value: tabs),
            ]
            return CTParagraphStyleCreate(settings, settings.count)
        }
        func key(_ name: CFString) -> NSAttributedString.Key { .init(name as String) }
        func piece(_ text: String, _ font: CTFont, _ color: SlideColor, raised: CGFloat = 0) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [key(kCTFontAttributeName): font, key(kCTForegroundColorAttributeName): color.cgColor,
                                                          key(kCTParagraphStyleAttributeName): style, key(kCTBaselineOffsetAttributeName): raised])
        }
        let result = NSMutableAttributedString()
        if let bullet { result.append(piece("•\t", font(size, bold: true), bullet)) }
        for run in runs {
            result.append(run.isCitation ? piece(run.text, font(size * 0.62, bold: false), run.color ?? color, raised: size * 0.32)
                : piece(run.text, font(size, bold: run.isBold), run.color ?? color))
        }
        return result
    }

    /// Draws a page into a context whose origin is at the top left and whose unit is one point of the 1280 × 720 slide.
    public static func draw(_ page: SlidePage, in context: CGContext, image: (String) -> CGImage?) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(origin: .zero, size: SlideLayout.size))
        context.setFillColor(page.background.cgColor)
        context.fill(CGRect(origin: .zero, size: SlideLayout.size))
        for element in page.elements {
            switch element {
            case .box(let rect, let radius, let color):
                context.setFillColor(color.cgColor)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil))
                context.fillPath()
            case .text(let text): draw(text, in: context)
            case .picture(let path, let rect, _):
                guard let image = image(path) else { continue }
                context.saveGState()
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(origin: .zero, size: rect.size))
                context.restoreGState()
            case .table(let table):
                for field in table.fields {
                    context.setFillColor(table.fill(row: field.row).cgColor)
                    context.fill(field.rect)
                    draw(SlideText(rect: field.rect.insetBy(dx: SlideTable.padding.width, dy: SlideTable.padding.height), paragraphs: [field.runs], size: table.size, isCentered: true), in: context)
                }
            }
        }
    }

    private static func draw(_ text: SlideText, in context: CGContext) {
        let whole = NSMutableAttributedString()
        for (i, runs) in text.paragraphs.enumerated() {
            whole.append(attributed(runs + (i < text.paragraphs.count - 1 ? [SlideRun(text: "\n")] : []), size: text.size, color: text.color, alignment: text.alignment, bullet: text.bullets, spacing: text.spacing))
        }
        let setter = CTFramesetterCreateWithAttributedString(whole)
        var top = text.rect.minY
        if text.isCentered {
            let height = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: text.rect.width, height: .greatestFiniteMagnitude), nil).height
            top += max(0, (text.rect.height - height) / 2)
        }
        // Room below the field: a line that is one point too low must not disappear.
        let field = CGRect(x: text.rect.minX, y: top, width: text.rect.width, height: max(text.rect.maxY - top, 0) + 40)
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: field.minX, y: field.maxY)
        context.scaleBy(x: 1, y: -1)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(origin: .zero, size: field.size), transform: nil), nil), context)
        context.restoreGState()
    }

    /// Colour or dark areas, as in photos, scans and drawings. Text boxes and page headers, which also count as figures, are thin
    /// dark lines on white. Measured on the library: above a tenth of the area there are nearly only pictures.
    static func showsPicture(_ path: String) -> Bool {
        let side = 48
        guard let image = loadImage(path, maxPixels: 480), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        let filled = (0..<side * side).count { i in
            let r = Double(data[i * 4]) / 255, g = Double(data[i * 4 + 1]) / 255, b = Double(data[i * 4 + 2]) / 255
            return max(r, g, b) - min(r, g, b) > 0.16 || 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.55
        }
        return filled * 10 >= side * side
    }

    /// Picture in at most `maxPixels` on its longer side.
    public static func loadImage(_ path: String, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                              kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary)
    }

    /// One slide per page, with real text.
    public static func writePDF(_ pages: [SlidePage], title: String, to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 960, height: 540)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: title, kCGPDFContextCreator: "Hippo"] as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
        for page in pages {
            context.beginPDFPage(nil)
            context.translateBy(x: 0, y: box.height)
            context.scaleBy(x: 0.75, y: -0.75)
            draw(page, in: context) { loadImage($0, maxPixels: 2_000) }
            context.endPDFPage()
        }
        context.closePDF()
    }
}
