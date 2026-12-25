import AppKit
import HippoCore
import PDFKit
import SwiftUI

/// Saved highlight as drawn on a page.
struct SavedMark {
    let id: String
    let isHighlight: Bool
    let page: PDFPage
    let annotation: PDFAnnotation
}

struct RecallCover {
    let id: String
    let page: PDFPage
    let annotation: PDFAnnotation
}

// MARK: - PDF view

/// PDF view with the reader's own mouse and key actions: area selection, uncovering marks, reading from a sentence.
final class ReaderPDFView: PDFView {
    weak var tools: ReaderController?
    /// Keys without a modifier ("o", "r"); returns true when it was used.
    var onKey: ((String) -> Bool)?
    /// ⌥ double-click on the page: number and UTF-16 position in its text.
    var onReadFrom: ((_ page: Int, _ position: Int) -> Void)?
    private var fittedWidth: CGFloat = 0

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let tools, let page = page(for: convert(event.locationInWindow, from: nil), nearest: false) else { return super.mouseDown(with: event) }
        let point = convert(convert(event.locationInWindow, from: nil), to: page)
        if tools.isSelectingArea { return tools.trackArea(from: event, on: page) }
        if event.modifierFlags.contains(.shift), event.clickCount == 1,
           window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 0.4), inMode: .eventTracking, dequeue: false)?.type == .leftMouseDragged {
            return tools.trackArea(from: event, on: page)
        }
        if tools.isRecalling, tools.toggleCover(at: point, on: page) { return }
        if event.modifierFlags.contains(.option), event.clickCount == 2, let onReadFrom, let document {
            return onReadFrom(document.index(for: page) + 1, max(0, page.characterIndex(at: point)))
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        if plain, let key = event.keyCode == 53 ? "esc" : event.charactersIgnoringModifiers?.lowercased(), onKey?(key) == true { return }
        super.keyDown(with: event)
    }

    /// Back in a window with the same size macOS sees no reason for a new layout, but a document may be waiting for one.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard window != nil, bounds.width > 120, let tools else { return }
        if bounds.width != fittedWidth {
            fittedWidth = bounds.width
            DispatchQueue.main.async { tools.refit() }
        }
        guard let ready = tools.whenReady else { return }
        tools.whenReady = nil
        // After this pass, once the pages have their places.
        DispatchQueue.main.async(execute: ready)
    }
}

/// Hosts the one PDF view of a reader. The view is handed over when the reader moves between the tab and its own window.
struct PDFKitHost: NSViewRepresentable {
    let pdfView: PDFView

    final class Container: NSView {
        weak var content: PDFView?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { adopt() }
        }
        func adopt() {
            guard let content, content.superview !== self else { return }
            content.removeFromSuperview()
            content.frame = bounds
            content.autoresizingMask = [.width, .height]
            addSubview(content)
        }
    }

    func makeNSView(context: Context) -> Container {
        if let scroll = pdfView.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView {
            scroll.allowsMagnification = true
            scroll.minMagnification = 0.4
            scroll.maxMagnification = 5.0
        }
        let container = Container()
        container.content = pdfView
        return container
    }

    func updateNSView(_ container: Container, context: Context) {
        // Only for another view: the host that is about to disappear must not take the view back from the new one.
        guard container.content !== pdfView else { return }
        container.content?.removeFromSuperview()
        container.content = pdfView
        if container.window != nil { container.adopt() }
    }
}

// MARK: - Paper

/// Paper colour of an open document. PDFKit draws pages on its own threads, so access is locked.
final class ReaderPaper: NSObject, PDFDocumentDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var storedMode = ReaderPaperMode.normal
    private var storedFigures: [Int: [NormalizedRect]] = [:]

    var mode: ReaderPaperMode {
        get { lock.withLock { storedMode } }
        set { lock.withLock { storedMode = newValue } }
    }
    /// Figures by page index; they keep their colours on dark paper.
    var figures: [Int: [NormalizedRect]] {
        get { lock.withLock { storedFigures } }
        set { lock.withLock { storedFigures = newValue } }
    }

    func classForPage() -> AnyClass { ReaderPDFPage.self }

    nonisolated(unsafe) private static var attachment: UInt8 = 0

    /// Draws the pages of `document` and stays with it. PDFKit holds its delegate only weakly but asks it for every page it
    /// loads later: for accessibility it keeps a document longer than the view that showed it, and without a delegate it
    /// raises an exception.
    func attach(to document: PDFDocument) {
        document.delegate = self
        objc_setAssociatedObject(document, &Self.attachment, self, .OBJC_ASSOCIATION_RETAIN)
    }

    static let sepia = CGColor(srgbRed: 0.976, green: 0.929, blue: 0.835, alpha: 1)
    /// White minus this grey is the background of dark paper.
    static let invert = CGColor(srgbRed: 0.88, green: 0.87, blue: 0.85, alpha: 1)
    static let dimmed = CGColor(srgbRed: 0.82, green: 0.82, blue: 0.82, alpha: 1)
}

/// Draws the page and then its paper colour over it. The result is cached by PDFKit, so scrolling costs nothing extra.
final class ReaderPDFPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        guard let document, let paper = document.delegate as? ReaderPaper, paper.mode != .normal else { return super.draw(with: box, to: context) }
        if paper.mode == .softDark { return drawDark(document, paper, with: box, to: context) }
        super.draw(with: box, to: context)
        context.saveGState()
        defer { context.restoreGState() }
        transform(context, for: box)
        context.setBlendMode(.multiply)
        context.setFillColor(ReaderPaper.sepia)
        context.fill(bounds(for: box))
    }

    /// Light text on dark paper; figures keep their colours, marks are laid over the result.
    private func drawDark(_ document: PDFDocument, _ paper: ReaderPaper, with box: PDFDisplayBox, to context: CGContext) {
        guard let content = pageRef else { return super.draw(with: box, to: context) }
        context.saveGState()
        defer { context.restoreGState() }
        transform(context, for: box)
        let page = bounds(for: box)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(page)
        context.saveGState()
        context.drawPDFPage(content)
        context.restoreGState()

        let figures = (paper.figures[document.index(for: self)] ?? []).map { ReaderController.rect($0, on: self) }
        context.saveGState()
        if !figures.isEmpty {
            context.addRect(page)
            figures.forEach { context.addRect($0) }
            context.clip(using: .evenOdd)
        }
        context.setBlendMode(.difference)
        context.setFillColor(ReaderPaper.invert)
        context.fill(page)
        context.restoreGState()
        context.saveGState()
        context.setBlendMode(.multiply)
        context.setFillColor(ReaderPaper.dimmed)
        figures.forEach { context.fill($0) }
        context.restoreGState()

        for mark in annotations where mark.shouldDisplay {
            if mark.type == "Highlight" {
                // Marks are made for white paper, where they are multiplied; on dark paper they would vanish.
                context.setFillColor(mark.color.withAlphaComponent(0.34).cgColor)
                context.fill(mark.bounds)
            } else {
                mark.draw(with: box, in: context)
            }
        }
    }
}

// MARK: - Controller tools

extension ReaderController {
    /// Page rectangle of a stored one (origin at the top left, 0…1).
    nonisolated static func rect(_ r: NormalizedRect, on page: PDFPage) -> CGRect {
        let mb = page.bounds(for: .mediaBox)
        return CGRect(x: mb.minX + r.x * mb.width, y: mb.minY + (1 - r.y - r.height) * mb.height, width: r.width * mb.width, height: r.height * mb.height)
    }

    nonisolated static func normalized(_ rect: CGRect, on page: PDFPage) -> NormalizedRect {
        let mb = page.bounds(for: .mediaBox)
        let r = rect.intersection(mb)
        guard mb.width > 0, mb.height > 0, !r.isNull else { return NormalizedRect(x: 0, y: 0, width: 0, height: 0) }
        return NormalizedRect(x: (r.minX - mb.minX) / mb.width, y: (mb.maxY - r.maxY) / mb.height, width: r.width / mb.width, height: r.height / mb.height)
    }

    /// Runs `action` as soon as the view is in a window and has a size.
    func ready(_ action: @escaping () -> Void) {
        if pdfView.window != nil, pdfView.bounds.width > 120 { DispatchQueue.main.async(execute: action) } else { whenReady = action }
    }

    func setPaper(_ mode: ReaderPaperMode) {
        guard paperMode != mode || paper.mode != mode else { return }
        paperMode = mode
        paper.mode = mode
        pdfView.backgroundColor = switch mode {
        case .normal: .underPageBackgroundColor
        case .sepia: NSColor(srgbRed: 0.90, green: 0.85, blue: 0.75, alpha: 1)
        case .softDark: NSColor(srgbRed: 0.07, green: 0.07, blue: 0.075, alpha: 1)
        }
        guard let document else { return }
        // Drawn pages are cached; showing the document again draws them new.
        let place = pdfView.currentDestination, scale = pdfView.scaleFactor
        pdfView.document = nil
        pdfView.document = document
        pdfView.scaleFactor = scale
        if let place { pdfView.go(to: place) }
    }

    /// Visible page numbers, for both pages of a double page.
    var visiblePages: [Int] {
        guard twoPages, let document else { return [currentPage] }
        let numbers = pdfView.visiblePages.map { document.index(for: $0) + 1 }
        return numbers.filter { abs($0 - currentPage) <= 1 }
    }

    func pageText(_ number: Int) -> String {
        guard number >= 1, let page = document?.page(at: number - 1) else { return "" }
        return page.string ?? ""
    }

    /// Page text whose running header and footer are blank; every other character keeps its place.
    func pageTextWithoutRunningLines(_ number: Int) -> String {
        let pages = max(1, number - 4)...max(1, min(pageCount, number + 4))
        return RunningLines.blanked(pageText(number), neighbours: pages.filter { $0 != number }.map(pageText))
    }

    /// Full range of the words that a range touches. A mark that ends within a word could not be found again later.
    nonisolated static func wholeWords(_ range: NSRange, in text: NSString) -> NSRange {
        func isWord(_ i: Int) -> Bool { Unicode.Scalar(text.character(at: i)).map(CharacterSet.alphanumerics.contains) ?? false }
        var start = min(range.location, text.length), end = min(NSMaxRange(range), text.length)
        while start > 0, start < end, isWord(start), isWord(start - 1) { start -= 1 }
        while end > start, end < text.length, isWord(end - 1), isWord(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// The current hit of the search is selected as well, but nobody has marked it.
    var selectionIsSearchHit: Bool {
        findResults.indices.contains(findIndex) && findResults[findIndex].string?.trimmingCharacters(in: .whitespacesAndNewlines) == selectedText
    }

    func expandSelectionToWords() {
        guard let selection = pdfView.currentSelection, selection.pages.count == 1, let page = selection.pages.first, selection.numberOfTextRanges(on: page) == 1,
              let text = page.string as NSString? else { return }
        let range = selection.range(at: 0, on: page), whole = Self.wholeWords(range, in: text)
        guard whole != range, let expanded = page.selection(for: whole) else { return }
        pdfView.setCurrentSelection(expanded, animate: false)
        selectedText = expanded.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? selectedText
    }

    // MARK: Areas

    func trackArea(from event: NSEvent, on page: PDFPage) {
        guard let window = pdfView.window, let document else { return }
        let start = pdfView.convert(event.locationInWindow, from: nil)
        let limits = pdfView.convert(page.bounds(for: .cropBox), from: page)
        let band = CAShapeLayer()
        band.fillColor = NSColor(Theme.accent).withAlphaComponent(0.18).cgColor
        band.strokeColor = NSColor(Theme.accent).cgColor
        band.lineWidth = 1.5
        pdfView.wantsLayer = true
        pdfView.layer?.addSublayer(band)
        defer { band.removeFromSuperlayer() }

        var rect = CGRect.zero
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = pdfView.convert(next.locationInWindow, from: nil)
            rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(limits)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.path = rect.isNull ? nil : CGPath(rect: rect, transform: nil)
            CATransaction.commit()
            if next.type == .leftMouseUp { break }
        }
        guard !rect.isNull, rect.width > 6, rect.height > 6 else { return }
        addArea(Self.normalized(pdfView.convert(rect, to: page), on: page), page: document.index(for: page) + 1)
    }

    func addArea(_ area: NormalizedRect, page number: Int) {
        guard let page = document?.page(at: number - 1) else { return }
        // Areas of one card lie on one page.
        if areaPage != number { clearAreas() }
        areaPage = number
        areas.append(area)
        let mark = PDFAnnotation(bounds: Self.rect(area, on: page), forType: .square, withProperties: nil)
        mark.color = NSColor(Theme.accent)
        mark.interiorColor = NSColor(Theme.accent).withAlphaComponent(0.28)
        let border = PDFBorder()
        border.lineWidth = 1.5
        mark.border = border
        page.addAnnotation(mark)
        areaAnnotations.append((page, mark))
    }

    func clearAreas() {
        for (page, mark) in areaAnnotations { page.removeAnnotation(mark) }
        areaAnnotations = []
        areas = []
    }

    /// Picture of a part of a page without the reader's own marks.
    func image(of region: NormalizedRect?, page number: Int, dpi: CGFloat) -> CGImage? {
        guard let page = document?.page(at: number - 1) else { return nil }
        return Self.render(page: page, region: region, dpi: dpi)
    }

    static func render(page: PDFPage, region: NormalizedRect?, dpi: CGFloat) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        let part = region.map { rect($0, on: page) } ?? box
        guard part.width > 1, part.height > 1 else { return nil }
        // Posters and photographed slides can have huge page sizes.
        let scale = min(dpi / 72, 3600 / max(part.width, part.height))
        guard let ctx = CGContext(data: nil, width: Int(part.width * scale), height: Int(part.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -part.minX, y: -part.minY)
        // The PDF page itself: neither marks nor paper colour.
        guard let content = page.pageRef else { return nil }
        ctx.drawPDFPage(content)
        return ctx.makeImage().flatMap { rotated($0, by: page.rotation) }
    }

    /// Pages scanned sideways carry a rotation that raw page drawing does not apply.
    private static func rotated(_ image: CGImage, by degrees: Int) -> CGImage? {
        let turns = ((degrees / 90) % 4 + 4) % 4
        guard turns != 0 else { return image }
        let width = turns % 2 == 0 ? image.width : image.height, height = turns % 2 == 0 ? image.height : image.width
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        ctx.rotate(by: -CGFloat(turns) * .pi / 2)
        ctx.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2, width: CGFloat(image.width), height: CGFloat(image.height)))
        return ctx.makeImage()
    }

    // MARK: Active recall

    func startRecall() {
        isRecalling = true
        uncoveredIDs = []
        coverMarks()
    }

    func stopRecall() {
        for cover in covers { cover.page.removeAnnotation(cover.annotation) }
        covers = []
        coveredCount = 0
        uncoveredIDs = []
        isRecalling = false
    }

    func coverMarks() {
        for cover in covers { cover.page.removeAnnotation(cover.annotation) }
        covers = []
        let marks = persistentAnnotations.filter(\.isHighlight)
        coveredCount = Set(marks.map(\.id)).count
        for mark in marks where !uncoveredIDs.contains(mark.id) {
            let cover = PDFAnnotation(bounds: mark.annotation.bounds.insetBy(dx: -1.5, dy: -1), forType: .square, withProperties: nil)
            // PDFKit draws a border in any case, so it gets the colour of the area.
            let colour = NSColor(Theme.accent).blended(withFraction: 0.25, of: .gray) ?? .gray
            cover.color = colour
            cover.interiorColor = colour
            mark.page.addAnnotation(cover)
            covers.append(RecallCover(id: mark.id, page: mark.page, annotation: cover))
        }
    }

    /// Uncovers the mark at this place, or covers it again.
    func toggleCover(at point: CGPoint, on page: PDFPage) -> Bool {
        guard let mark = persistentAnnotations.first(where: { $0.isHighlight && $0.page === page && $0.annotation.bounds.insetBy(dx: -2, dy: -2).contains(point) }) else {
            return false
        }
        if uncoveredIDs.remove(mark.id) == nil { uncoveredIDs.insert(mark.id) }
        coverMarks()
        return true
    }

    func uncoverAll(_ uncover: Bool) {
        uncoveredIDs = uncover ? Set(persistentAnnotations.filter(\.isHighlight).map(\.id)) : []
        coverMarks()
    }

    // MARK: Reading aloud

    func markSpoken(page number: Int, range: NSRange, follow: Bool) {
        clearSpoken()
        guard let page = document?.page(at: number - 1), let selection = page.selection(for: range) else { return }
        var first: CGRect?
        for line in selection.selectionsByLine() {
            let bounds = line.bounds(for: page)
            guard bounds.width > 1 else { continue }
            let mark = PDFAnnotation(bounds: bounds.insetBy(dx: -1.5, dy: -1), forType: .highlight, withProperties: nil)
            mark.color = NSColor(Theme.accent).withAlphaComponent(0.30)
            page.addAnnotation(mark)
            speechAnnotations.append((page, mark))
            if first == nil { first = bounds }
        }
        guard follow, let first else { return }
        let place = pdfView.convert(first, from: page)
        // Scroll only when the sentence leaves the comfortable part of the view.
        if place.minY < pdfView.bounds.height * 0.18 || place.maxY > pdfView.bounds.height * 0.92 || !pdfView.visiblePages.contains(page) {
            pdfView.go(to: CGRect(x: first.minX, y: first.minY - 300, width: first.width, height: first.height + 330), on: page)
        }
    }

    func clearSpoken() {
        for (page, mark) in speechAnnotations { page.removeAnnotation(mark) }
        speechAnnotations = []
    }
}
