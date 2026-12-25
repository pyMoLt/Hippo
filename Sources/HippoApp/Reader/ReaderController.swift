import AppKit
import HippoCore
import PDFKit
import SwiftUI

// MARK: - Controller (owns the PDFView, performs jumps and highlights)

@MainActor
@Observable
final class ReaderController {
    let pdfView = ReaderPDFView()
    var document: PDFDocument?
    var loadedPath: String?
    /// The file exists but is no readable PDF.
    var loadFailed = false
    var currentPage = 1 {
        didSet { if currentPage != oldValue { onPageChange?(currentPage) } }
    }
    var pageCount = 0
    var findResults: [PDFSelection] = []
    var findIndex = 0
    var twoPages = false
    var zoomPercent = 100
    @ObservationIgnored var fitsAutomatically = true
    var lastJumpMatchedExactly = true
    var selectedText = ""
    @ObservationIgnored var onPageChange: ((Int) -> Void)?
    /// Paper colour and the figures that keep their own colours; read by the pages while drawing.
    @ObservationIgnored let paper = ReaderPaper()
    var paperMode: ReaderPaperMode = .normal
    // Area selection (image cards, questions about a part of the page)
    var isSelectingArea = false
    var areas: [NormalizedRect] = []
    var areaPage = 0
    @ObservationIgnored var areaAnnotations: [(PDFPage, PDFAnnotation)] = []
    // Active recall: marked passages are covered until they are clicked
    var isRecalling = false
    var coveredCount = 0
    var uncoveredIDs: Set<String> = []
    @ObservationIgnored var covers: [RecallCover] = []
    @ObservationIgnored var speechAnnotations: [(PDFPage, PDFAnnotation)] = []
    /// Waits until the view has a size; scrolling to a place before that ends up somewhere else.
    @ObservationIgnored var whenReady: (() -> Void)?
    @ObservationIgnored private var highlightAnnotations: [(PDFPage, PDFAnnotation)] = []
    @ObservationIgnored var persistentAnnotations: [SavedMark] = []
    private var observer: NSObjectProtocol?
    private var scaleObserver: NSObjectProtocol?
    private var selectionObserver: NSObjectProtocol?

    init() {
        pdfView.tools = self
        // The view's own automatic scaling stops working after the first change of the zoom.
        pdfView.autoScales = false
        pdfView.minScaleFactor = 0.3
        pdfView.maxScaleFactor = 6.0
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.pageShadowsEnabled = true
        pdfView.backgroundColor = .underPageBackgroundColor
        observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
            // Deferred: PDFKit posts this during its own layout pass; updating SwiftUI state synchronously
            // re-entered the sidebar's table view.
            DispatchQueue.main.async {
                guard let self, let page = self.pdfView.currentPage, let doc = self.pdfView.document else { return }
                let n = doc.index(for: page) + 1
                if self.currentPage != n { self.currentPage = n }
            }
        }
        scaleObserver = NotificationCenter.default.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateZoom() }
        }
        selectionObserver = NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: .main) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let raw = self.pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if self.selectedText != raw { self.selectedText = raw }
            }
        }
    }

    func load(path: String) {
        guard loadedPath != path else { return }
        clearHighlights()
        // Word, PowerPoint & co. are shown through their cached PDF rendition.
        guard let doc = PDFDocument(url: URL(fileURLWithPath: DocumentFormats.readablePDFPath(for: path))) else {
            // Without this the previous document would stay on screen under the new name.
            pdfView.document = nil
            document = nil
            loadedPath = nil
            loadFailed = true
            pageCount = 0
            currentPage = 1
            findResults = []
            return
        }
        // Before the first page is touched: the pages draw their paper colour themselves.
        paper.attach(to: doc)
        paper.figures = [:]
        clearAreas()
        isSelectingArea = false
        stopRecall()
        speechAnnotations = []
        persistentAnnotations = []
        fitsAutomatically = true
        document = doc
        loadedPath = path
        loadFailed = false
        pageCount = doc.pageCount
        pdfView.document = doc
        findResults = []
    }

    func go(toPage number: Int) {
        guard let doc = document, let page = doc.page(at: max(0, min(doc.pageCount - 1, number - 1))) else { return }
        pdfView.go(to: page)
        currentPage = doc.index(for: page) + 1
    }

    /// Jumps to `page` and marks the passage `text` (a chunk) as precisely as possible.
    /// `exactly`: without the approximate search, which marks single words of a short text all over the page.
    func jump(page number: Int, text: String?, exactly: Bool = false) {
        clearHighlights()
        go(toPage: number)
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let doc = document, let page = doc.page(at: max(0, number - 1)) else {
            lastJumpMatchedExactly = true
            return
        }
        // Image-only slide (no text layer, text came from OCR): the whole slide is the passage.
        if (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count < 80 {
            lastJumpMatchedExactly = true
            return
        }
        if let selection = Self.selection(of: text, on: page) ?? (exactly ? nil : Self.fuzzySelection(of: text, in: doc, preferring: page)) {
            highlight(selection)
            if ProcessInfo.processInfo.environment["HIPPO_DEBUG_DIR"] != nil {
                fputs("reader-highlight: \(highlightAnnotations.count) lines, \(selection.string?.count ?? 0) chars\n", stderr)
            }
            lastJumpMatchedExactly = true
        } else {
            lastJumpMatchedExactly = false
        }
    }

    /// Frames a figure (normalized top-left bbox from indexing) on its page.
    func highlightFigure(bbox: NormalizedRect, page number: Int) {
        guard let doc = document, let page = doc.page(at: max(0, number - 1)) else { return }
        lastJumpMatchedExactly = true
        highlight(rect: Self.rect(bbox, on: page), on: page)
        currentPage = number
    }

    func highlight(rect: CGRect, on page: PDFPage) {
        clearHighlights()
        let ann = PDFAnnotation(bounds: rect.insetBy(dx: -4, dy: -4), forType: .square, withProperties: nil)
        ann.color = NSColor.systemTeal
        let border = PDFBorder()
        border.lineWidth = 2.5
        ann.border = border
        ann.interiorColor = NSColor.systemTeal.withAlphaComponent(0.08)
        page.addAnnotation(ann)
        highlightAnnotations.append((page, ann))
        pdfView.go(to: rect.insetBy(dx: 0, dy: -60), on: page)
    }

    private func highlight(_ selection: PDFSelection) {
        var firstRect: (PDFPage, CGRect)?
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard bounds.width > 1 else { continue }
                let ann = PDFAnnotation(bounds: bounds.insetBy(dx: -1.5, dy: -1), forType: .highlight, withProperties: nil)
                ann.color = NSColor.systemYellow.withAlphaComponent(0.45)
                page.addAnnotation(ann)
                highlightAnnotations.append((page, ann))
                if firstRect == nil { firstRect = (page, bounds) }
            }
        }
        if let (page, rect) = firstRect {
            // Scroll so that the first highlighted line sits in the upper third of the view.
            pdfView.go(to: CGRect(x: rect.minX, y: rect.minY - 260, width: rect.width, height: rect.height + 300), on: page)
        }
    }

    func clearHighlights() {
        for (page, ann) in highlightAnnotations { page.removeAnnotation(ann) }
        highlightAnnotations.removeAll()
    }

    func clearPersistentAnnotations() {
        for mark in persistentAnnotations { mark.page.removeAnnotation(mark.annotation) }
        persistentAnnotations.removeAll()
    }

    /// Renders saved user highlights & notes onto the open PDF document in their semantic colours.
    func renderSavedAnnotations(_ list: [ReaderAnnotation]) {
        clearPersistentAnnotations()
        guard let doc = document else { return }
        for item in list where item.kind == .highlight || (item.kind == .note && !item.selectedText.isEmpty) {
            guard let page = doc.page(at: max(0, min(doc.pageCount - 1, item.pageNumber - 1))) else { continue }
            let nsColor = item.color.nsColor.withAlphaComponent(0.32)
            if !item.selectedText.isEmpty,
               let sel = Self.selection(of: item.selectedText, on: page) ?? Self.fuzzySelection(of: item.selectedText, in: doc, preferring: page) {
                for line in sel.selectionsByLine() {
                    for p in line.pages {
                        let b = line.bounds(for: p)
                        guard b.width > 1 else { continue }
                        let ann = PDFAnnotation(bounds: b.insetBy(dx: -1, dy: -0.5), forType: .highlight, withProperties: nil)
                        ann.color = nsColor
                        p.addAnnotation(ann)
                        persistentAnnotations.append(SavedMark(id: item.id, isHighlight: item.kind == .highlight, page: p, annotation: ann))
                    }
                }
            } else if let bbox = item.bbox {
                let ann = PDFAnnotation(bounds: Self.rect(bbox, on: page), forType: .highlight, withProperties: nil)
                ann.color = nsColor
                page.addAnnotation(ann)
                persistentAnnotations.append(SavedMark(id: item.id, isHighlight: item.kind == .highlight, page: page, annotation: ann))
            }
        }
        if isRecalling { coverMarks() }
    }

    /// Normalized top-left bounding box of the active selection on its page (for reliable highlight rendering).
    func currentSelectionBBox() -> NormalizedRect? {
        guard let sel = pdfView.currentSelection, let page = sel.pages.first else { return nil }
        let mb = page.bounds(for: .mediaBox)
        guard mb.width > 0, mb.height > 0 else { return nil }
        let b = sel.bounds(for: page)
        let nx = max(0, min(1, Double((b.minX - mb.minX) / mb.width)))
        let nw = max(0.01, min(1 - nx, Double(b.width / mb.width)))
        let nyTop = max(0, min(1, Double((mb.maxY - b.maxY) / mb.height)))
        let nh = max(0.01, min(1 - nyTop, Double(b.height / mb.height)))
        return NormalizedRect(x: nx, y: nyTop, width: nw, height: nh)
    }

    func find(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let doc = document, q.count >= 2 else {
            findResults = []
            pdfView.highlightedSelections = nil
            return
        }
        findResults = Array(doc.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive]).prefix(300))
        for sel in findResults { sel.color = NSColor.systemYellow.withAlphaComponent(0.35) }
        // All matches stay marked; the current one is selected and scrolled into view.
        pdfView.highlightedSelections = findResults
        findIndex = 0
        if let first = findResults.first { focus(first) }
    }

    func stepFind(_ delta: Int) {
        guard !findResults.isEmpty else { return }
        findIndex = (findIndex + delta + findResults.count) % findResults.count
        focus(findResults[findIndex])
    }

    private func focus(_ sel: PDFSelection) {
        pdfView.setCurrentSelection(sel, animate: true)
        pdfView.scrollSelectionToVisible(nil)
        if let page = sel.pages.first, let doc = document { currentPage = doc.index(for: page) + 1 }
    }

    func clearFind() {
        findResults = []
        pdfView.highlightedSelections = nil
        pdfView.clearSelection()
    }

    func toggleTwoPages() {
        setTwoPages(!twoPages)
    }

    func setTwoPages(_ on: Bool) {
        guard twoPages != on else { return }
        twoPages = on
        pdfView.displayMode = twoPages ? .twoUpContinuous : .singlePageContinuous
        pdfView.displaysAsBook = twoPages
        fitWidth()
    }

    func updateZoom() {
        zoomPercent = Int((pdfView.scaleFactor * 100).rounded())
    }

    func show(_ selection: PDFSelection) {
        clearHighlights()
        highlight(selection)
        if let page = selection.pages.first, let doc = document { currentPage = doc.index(for: page) + 1 }
    }

    func zoom(_ delta: CGFloat) {
        fitsAutomatically = false
        pdfView.scaleFactor = max(0.3, min(4.0, pdfView.scaleFactor * (1 + delta)))
        updateZoom()
    }

    /// Fits the page to the view, now and whenever the view changes its size.
    func fitWidth() {
        fitsAutomatically = true
        refit()
    }

    /// Upright pages fill the width up to a comfortable size; slides are shown as a whole.
    func refit() {
        // Right after a change the view still names a page of the document before.
        let shown = pdfView.currentPage.flatMap { $0.document === document ? $0 : nil }
        guard fitsAutomatically, let page = shown ?? document?.page(at: 0) else { return }
        let box = page.bounds(for: .cropBox)
        let sideways = page.rotation % 180 != 0
        let width = sideways ? box.height : box.width, height = sideways ? box.width : box.height
        let view = pdfView.bounds.size
        guard width > 10, height > 10, view.width > 120, view.height > 120 else { return }
        var scale = (twoPages ? (view.width - 40) / 2 : view.width - 26) / width
        if width > height { scale = min(scale, max(scale * 0.6, (view.height - 90) / height)) } else { scale = min(scale, 1080 / width) }
        // Two pages beside a second document are small, but whole.
        scale = max(twoPages ? 0.15 : 0.3, min(4, scale))
        guard abs(pdfView.scaleFactor - scale) > 0.004 else { return }
        let place = pdfView.currentDestination
        pdfView.scaleFactor = scale
        if let place { pdfView.go(to: place) }
        updateZoom()
    }

    // MARK: Text matching

    /// Locates an indexed chunk on its page. Chunks are cleaned before indexing (joined lines, footers removed, slide
    /// title moved to the front, figure text added), so the match works on words: several 4-word anchors spread over
    /// the chunk are looked up in the page's words, and the span between the outermost matching anchors is selected.
    static func selection(of text: String, on page: PDFPage) -> PDFSelection? {
        guard let pageString = page.string, !pageString.isEmpty,
              let range = matchRange(of: text, in: pageString) else { return nil }
        return page.selection(for: range)
    }

    /// Word-anchored match of `text` inside `pageString` (UTF-16 range of the page string), or nil.
    /// Handles hyphenated PDF line breaks and ligatures, retrying with 3-word anchors if 4-word anchors miss.
    nonisolated static func matchRange(of text: String, in pageString: String) -> NSRange? {
        let pageWords = words(in: pageString)
        let chunkWords = words(in: text).map(\.word)
        guard chunkWords.count >= 2 else { return nil }
        for anchorLen in [4, 3] {
            let n = min(anchorLen, chunkWords.count)
            guard pageWords.count >= n else { continue }
            var index: [String: [Int]] = [:]
            for i in 0...(pageWords.count - n) {
                index[pageWords[i..<(i + n)].map(\.word).joined(separator: " "), default: []].append(i)
            }
            let step = max(1, (chunkWords.count - n) / 14)
            var hits: [(page: Int, chunk: Int)] = []
            for c in stride(from: 0, through: chunkWords.count - n, by: step) {
                let key = chunkWords[c..<(c + n)].joined(separator: " ")
                if let positions = index[key] {
                    let expected = hits.last.map { $0.page + (c - $0.chunk) }
                    let best = expected.map { e in positions.min { abs($0 - e) < abs($1 - e) }! } ?? positions[0]
                    hits.append((best, c))
                }
            }
            guard !hits.isEmpty else { continue }
            let sorted = hits.sorted { $0.page < $1.page }
            var bestCluster: ArraySlice<(page: Int, chunk: Int)> = sorted[0..<1]
            var start = 0
            for i in 1..<sorted.count {
                if sorted[i].page - sorted[i - 1].page > max(40, chunkWords.count) { start = i }
                if i - start + 1 > bestCluster.count { bestCluster = sorted[start...i] }
            }
            if bestCluster.count == 1 && chunkWords.count > 12 && hits.count == 1 { continue }
            let first = bestCluster.first!.page
            let last = min(pageWords.count - 1, bestCluster.last!.page + n - 1)
            let lo = pageWords[first].range.location
            var hi = pageWords[last].range.location + pageWords[last].range.length
            let ns = pageString as NSString
            while hi < ns.length, let sc = Unicode.Scalar(ns.character(at: hi)), ".,;:!?)»“\"%".unicodeScalars.contains(sc) { hi += 1 }
            return NSRange(location: lo, length: hi - lo)
        }
        return nil
    }

    /// Lowercased, diacritic- and ligature-folded words with their exact UTF-16 ranges in `s`.
    /// Rejoins PDF hyphenated line breaks (`"Schwangerschafts-\nhypertonie"` → `"schwangerschaftshypertonie"`)
    /// so cleaned chunks match the raw PDF text layer accurately.
    nonisolated static func words(in s: String) -> [(word: String, range: NSRange)] {
        let ns = s as NSString
        var out: [(String, NSRange)] = []
        var i = 0
        func normalize(_ raw: String) -> String {
            raw
                .replacingOccurrences(of: "ﬁ", with: "fi")
                .replacingOccurrences(of: "ﬂ", with: "fl")
                .replacingOccurrences(of: "ﬀ", with: "ff")
                .replacingOccurrences(of: "ﬃ", with: "ffi")
                .replacingOccurrences(of: "ﬄ", with: "ffl")
                .replacingOccurrences(of: "\u{00AD}", with: "")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        while i < ns.length {
            let c = ns.character(at: i)
            guard let scalar = Unicode.Scalar(c), CharacterSet.alphanumerics.contains(scalar) else { i += 1; continue }
            var j = i
            while j < ns.length, let sc = Unicode.Scalar(ns.character(at: j)), CharacterSet.alphanumerics.contains(sc) { j += 1 }
            var combined = normalize(ns.substring(with: NSRange(location: i, length: j - i)))
            var end = j
            // Check for hyphenated line break immediately following this word (e.g. "Prä-\neklampsie").
            if end < ns.length, let hyp = Unicode.Scalar(ns.character(at: end)), hyp == "-" || hyp == "\u{00AD}" || hyp == "\u{2010}" {
                var k = end + 1
                var sawNewline = false
                while k < ns.length, let ws = Unicode.Scalar(ns.character(at: k)), CharacterSet.whitespacesAndNewlines.contains(ws) {
                    if CharacterSet.newlines.contains(ws) { sawNewline = true }
                    k += 1
                }
                if sawNewline, k < ns.length, let nextSc = Unicode.Scalar(ns.character(at: k)), CharacterSet.letters.contains(nextSc) {
                    var kEnd = k
                    while kEnd < ns.length, let sc = Unicode.Scalar(ns.character(at: kEnd)), CharacterSet.alphanumerics.contains(sc) { kEnd += 1 }
                    combined += normalize(ns.substring(with: NSRange(location: k, length: kEnd - k)))
                    end = kEnd
                }
            }
            out.append((combined, NSRange(location: i, length: end - i)))
            i = end
        }
        return out
    }

    /// Fallback: find the first words of the chunk anywhere, preferring the target page.
    static func fuzzySelection(of text: String, in doc: PDFDocument, preferring page: PDFPage) -> PDFSelection? {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { $0.count > 1 }
        for n in [8, 5, 3] where words.count >= n {
            let probe = words.prefix(n).joined(separator: " ")
            let matches = doc.findString(probe, withOptions: [.caseInsensitive])
            if let m = matches.first(where: { $0.pages.contains(page) }) ?? (n == 8 ? matches.first : nil) {
                return m
            }
        }
        return nil
    }

}
