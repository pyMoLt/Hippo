import AppKit
import CoreText
import Foundation
import HippoCore
@preconcurrency import PDFKit

/// Lays out extracted slides and tables as PDF pages with Core Text (thread-safe, no interface).
enum OfficePDFRenderer {
    private static let slideWidth: CGFloat = 842
    private static let slideHeight: CGFloat = 474 // 16:9
    private static let margin: CGFloat = 44
    private static let accent = NSColor(calibratedRed: 0.20, green: 0.36, blue: 0.62, alpha: 1)
    private static let grid = NSColor(calibratedWhite: 0.80, alpha: 1)

    // MARK: Slides

    /// One page per slide. A page grows in height when a slide has more text or notes; it is never split, because its
    /// number is the slide number in every reference.
    static func render(slides: [NativeOfficeExtractor.Slide], to target: URL) throws {
        try write(to: target) { ctx in
            for (index, slide) in slides.enumerated() {
                let width = slideWidth - 2 * margin
                let title = attributed(slide.title.isEmpty ? "\(index + 1)" : slide.title, size: 24, bold: true, color: accent)
                let body = bodyText(slide.paragraphs)
                let titleHeight = height(title, width: width)
                let bodyHeight = body.length > 0 ? height(body, width: width) : 0
                let tables = slide.tables.map { TableLayout($0, width: width, fontSize: 11) }
                let tablesHeight = tables.reduce(0) { $0 + $1.height + 14 }
                let notes = slide.notes.isEmpty ? nil : attributed(slide.notes, size: 10.5)
                let content = margin + titleHeight + 16 + bodyHeight + (tables.isEmpty ? 0 : 14) + tablesHeight + 30
                let slideArea = max(slideHeight, content)
                let notesArea = notes.map { height($0, width: width) + 44 } ?? 0
                let page = CGRect(x: 0, y: 0, width: slideWidth, height: slideArea + notesArea)

                begin(ctx, page)
                var y = page.height - margin
                draw(title, in: CGRect(x: margin, y: y - titleHeight, width: width, height: titleHeight), ctx)
                y -= titleHeight + 16
                if body.length > 0 {
                    draw(body, in: CGRect(x: margin, y: y - bodyHeight, width: width, height: bodyHeight), ctx)
                    y -= bodyHeight + 14
                }
                for table in tables {
                    table.draw(rows: table.rows.indices, top: y, x: margin, ctx)
                    y -= table.height + 14
                }
                let number = attributed("\(index + 1)", size: 9, color: .gray)
                draw(number, in: CGRect(x: slideWidth - margin - 20, y: notesArea + 12, width: 30, height: 12), ctx)
                if let notes { drawNotes(notes, height: notesArea, ctx) }
                ctx.endPDFPage()
            }
        }
    }

    private static func drawNotes(_ notes: NSAttributedString, height area: CGFloat, _ ctx: CGContext) {
        ctx.setFillColor(CGColor(gray: 0.955, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: slideWidth, height: area))
        ctx.setFillColor(CGColor(gray: 0.80, alpha: 1))
        ctx.fill(CGRect(x: 0, y: area - 0.75, width: slideWidth, height: 0.75))
        let heading = attributed("Sprechernotizen".localizedText(), size: 9.5, bold: true, color: .darkGray)
        draw(heading, in: CGRect(x: margin, y: area - 24, width: 300, height: 13), ctx)
        draw(notes, in: CGRect(x: margin, y: 12, width: slideWidth - 2 * margin, height: area - 40), ctx)
    }

    private static func bodyText(_ paragraphs: [NativeOfficeExtractor.Paragraph]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (i, p) in paragraphs.enumerated() {
            let indent = CGFloat(min(p.level, 5)) * 18
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = indent
            style.headIndent = indent + 14
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 14)]
            style.paragraphSpacing = 5
            let line = NSMutableAttributedString(attributedString: attributed((p.level == 0 ? "•" : "–") + "\t" + p.text, size: p.level == 0 ? 14 : 12.5))
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            text.append(line)
            if i < paragraphs.count - 1 { text.append(NSAttributedString(string: "\n")) }
        }
        return text
    }

    // MARK: Tables

    /// Landscape pages; the first row is the header and repeats on each page.
    /// Returns the text of every page, one line for each row.
    @discardableResult
    static func render(sheets: [NativeOfficeExtractor.Sheet], to target: URL) throws -> [String] {
        var texts: [String] = []
        let filled = sheets.filter { !$0.rows.isEmpty }
        guard !filled.isEmpty else { throw NativeOfficeExtractor.ExtractionError(description: "Die Tabelle ist leer.".localizedText()) }
        let page = CGRect(x: 0, y: 0, width: 842, height: 595)
        try write(to: target) { ctx in
            for sheet in filled {
                let columns = sheet.rows.first?.count ?? 1
                let table = TableLayout(sheet.rows, width: page.width - 2 * margin, fontSize: columns > 14 ? 6 : (columns > 8 ? 7.5 : 9))
                let title = attributed(sheet.name, size: 15, bold: true, color: accent)
                var next = 1
                var isFirst = true
                repeat {
                    begin(ctx, page)
                    var top = page.height - margin
                    if isFirst {
                        draw(title, in: CGRect(x: margin, y: top - 20, width: page.width - 2 * margin, height: 20), ctx)
                        top -= 32
                    }
                    let header = table.heights[0]
                    var used = header
                    var last = next
                    while last < table.rows.count, used + table.heights[last] <= top - margin || last == next {
                        used += table.heights[last]
                        last += 1
                    }
                    table.draw(rows: 0..<1, top: top, x: margin, ctx)
                    if next < last { table.draw(rows: next..<last, top: top - header, x: margin, ctx) }
                    texts.append(([sheet.name, ""] + ([0] + Array(next..<max(next, last))).map { row in
                        "| " + sheet.rows[row].map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: " | ") + " |"
                    }).joined(separator: "\n"))
                    next = last
                    isFirst = false
                    ctx.endPDFPage()
                } while next < table.rows.count
            }
        }
        return texts
    }

    private struct TableLayout {
        let rows: [[NSAttributedString]]
        let widths: [CGFloat]
        let heights: [CGFloat]
        var height: CGFloat { heights.reduce(0, +) }

        init(_ source: [[String]], width: CGFloat, fontSize: CGFloat) {
            let columns = max(1, source.map(\.count).max() ?? 1)
            let cells = source.enumerated().map { r, row in
                (0..<columns).map { c in OfficePDFRenderer.attributed(c < row.count ? row[c] : "", size: fontSize, bold: r == 0) }
            }
            // Columns share the width by the length of their contents, within limits.
            let weights = (0..<columns).map { c in
                CGFloat(min(48, max(5, source.prefix(60).map { c < $0.count ? $0[c].count : 0 }.max() ?? 5)))
            }
            let total = weights.reduce(0, +)
            let widths = weights.map { $0 / total * width }
            rows = cells
            self.widths = widths
            heights = cells.map { row in
                min(420, (zip(row, widths).map { OfficePDFRenderer.height($0, width: max(8, $1 - 8)) }.max() ?? fontSize) + 7)
            }
        }

        func draw(rows range: Range<Int>, top: CGFloat, x: CGFloat, _ ctx: CGContext) {
            var y = top
            for r in range {
                let h = heights[r]
                var cx = x
                if r == 0 {
                    ctx.setFillColor(OfficePDFRenderer.accent.withAlphaComponent(0.10).cgColor)
                    ctx.fill(CGRect(x: x, y: y - h, width: widths.reduce(0, +), height: h))
                }
                for (cell, w) in zip(rows[r], widths) {
                    // Drawing text changes the colour for lines.
                    ctx.setStrokeColor(OfficePDFRenderer.grid.cgColor)
                    ctx.setLineWidth(0.5)
                    ctx.stroke(CGRect(x: cx, y: y - h, width: w, height: h))
                    OfficePDFRenderer.draw(cell, in: CGRect(x: cx + 4, y: y - h + 2, width: max(8, w - 8), height: h - 5), ctx)
                    cx += w
                }
                y -= h
            }
        }
    }

    // MARK: Notes under an existing PDF

    /// Adds the speaker notes below the slides of a PDF made by another program. The slide itself stays as it is.
    static func appendNotes(_ notes: [Int: String], to file: URL) throws {
        guard !notes.isEmpty, let source = CGPDFDocument(file as CFURL), source.numberOfPages > 0 else { return }
        let temporary = file.deletingLastPathComponent().appendingPathComponent("notes-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try write(to: temporary) { ctx in
            for number in 1...source.numberOfPages {
                guard let page = source.page(at: number) else { continue }
                let box = page.getBoxRect(.cropBox)
                let scale = box.width / slideWidth
                let text = notes[number].map { attributed($0, size: 10.5) }
                let area = text.map { (height($0, width: slideWidth - 2 * margin) + 44) * scale } ?? 0
                begin(ctx, CGRect(x: 0, y: 0, width: box.width, height: box.height + area))
                ctx.saveGState()
                ctx.translateBy(x: -box.minX, y: area - box.minY)
                ctx.drawPDFPage(page)
                ctx.restoreGState()
                if let text {
                    ctx.saveGState()
                    ctx.scaleBy(x: scale, y: scale)
                    drawNotes(text, height: area / scale, ctx)
                    ctx.restoreGState()
                }
                ctx.endPDFPage()
            }
        }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary)
    }

    // MARK: Core Text

    private static func write(to target: URL, _ body: (CGContext) throws -> Void) throws {
        var box = CGRect(x: 0, y: 0, width: slideWidth, height: slideHeight)
        guard let ctx = CGContext(target as CFURL, mediaBox: &box, nil) else {
            throw NativeOfficeExtractor.ExtractionError(description: "PDF konnte nicht angelegt werden.".localizedText())
        }
        try body(ctx)
        ctx.closePDF()
    }

    private static func begin(_ ctx: CGContext, _ page: CGRect) {
        var box = page
        let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
        ctx.beginPDFPage([kCGPDFContextMediaBox as String: data] as CFDictionary)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(page)
    }

    fileprivate static func attributed(_ text: String, size: CGFloat, bold: Bool = false, color: NSColor = .black) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size),
            .foregroundColor: color,
        ])
    }

    fileprivate static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        guard text.length > 0 else { return 0 }
        let setter = CTFramesetterCreateWithAttributedString(text)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return ceil(size.height) + 2
    }

    fileprivate static func draw(_ text: NSAttributedString, in rect: CGRect, _ ctx: CGContext) {
        guard text.length > 0, rect.width > 1, rect.height > 1 else { return }
        let setter = CTFramesetterCreateWithAttributedString(text)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, ctx)
    }
}
