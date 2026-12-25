import AppKit
import SwiftUI
import Testing
@testable import FlowUI
@testable import HippoApp
@testable import HippoCore

@Suite("Markdown cache, stream coalescing & scroll chaining")
struct ScrollAndMarkdownTests {
    private func document(_ cache: MarkdownRenderCache, _ text: String, size: CGFloat = 13.5, accent: String = "indigo",
                          streaming: Bool = false) -> ParsedMarkdownDocument {
        cache.document(for: text, baseSize: size, accentKey: accent, tint: .blue, isStreaming: streaming)
    }

    // MARK: Cache

    @Test("The same answer is parsed once; text, size and accent changes are parsed again")
    @MainActor func cacheHitsAndInvalidation() {
        let cache = MarkdownRenderCache()
        let text = DebugChatBenchmark.answer(round: 0)
        let first = document(cache, text)
        #expect(document(cache, text) === first)
        #expect(cache.statistics == .init(hits: 1, misses: 1))

        #expect(document(cache, text + "\n\nNachtrag [5]") !== first)
        #expect(document(cache, text, size: 12.5) !== first)
        #expect(document(cache, text, accent: "teal") !== first)
        #expect(cache.statistics.misses == 4)
        #expect(document(cache, text) === first)
    }

    @Test("Cached blocks carry citations as links and keep tables, lists and code")
    @MainActor func renderedContent() throws {
        let blocks = document(MarkdownRenderCache(), DebugChatBenchmark.answer(round: 0)).blocks
        #expect(blocks.map(\.id) == Array(0..<blocks.count))
        #expect(blocks.contains { if case .table(let header, let rows) = $0.content { header.count == 4 && rows.count == 4 } else { false } })
        #expect(blocks.contains { if case .code = $0.content { true } else { false } })
        let links = blocks.flatMap { block -> [URL] in
            if case .paragraph(let text) = block.content { text.runs.compactMap(\.link) } else { [] }
        }
        #expect(links.contains(URL(string: "hippo-cite://1")!))
        #expect(links.contains(URL(string: "hippo-cite://3")!))
    }

    @Test("A streamed answer ends with exactly the blocks of the finished text and reuses its beginning")
    @MainActor func streamingMatchesFullParse() {
        let cache = MarkdownRenderCache()
        let full = DebugChatBenchmark.answer(round: 1)
            + "\n\n```\nerste Zeile\n\nzweite Zeile nach Leerzeile\n```\n\n$$\na + b\n\n= c\n$$\n\nSchluss [2]"
        var text = ""
        var steps = 0
        for piece in full.split(separator: " ", omittingEmptySubsequences: false) {
            text += (steps == 0 ? "" : " ") + piece
            steps += 1
            let live = document(cache, text, streaming: true).blocks
            let reference = MarkdownRenderCache.render(text, startingAt: 0, accentKey: "indigo", tint: .blue)
            #expect(live == reference, "Streaming differs after \(steps) words")
        }
        #expect(cache.statistics.streamedPrefixHits > steps / 2)
        // Growing texts never enter the cache of finished answers.
        #expect(cache.statistics.hits == 0 && cache.statistics.misses == 0)
    }

    @Test("A cache hit is at least 20 times faster than parsing and takes less than 0.2 ms")
    @MainActor func cacheSpeedup() {
        let cache = MarkdownRenderCache()
        let text = (0..<6).map { DebugChatBenchmark.answer(round: $0) }.joined(separator: "\n\n")
        _ = document(cache, text)
        let clock = ContinuousClock()
        let uncached = clock.measure {
            for _ in 0..<20 { _ = MarkdownRenderCache.render(text, startingAt: 0, accentKey: "indigo", tint: .blue) }
        } / 20
        let cached = clock.measure { for _ in 0..<100 { _ = document(cache, text) } } / 100
        print("MarkdownRenderCache: parse \(uncached), hit \(cached), speedup \(Int(uncached / cached))x")
        #expect(cached < .microseconds(200))
        #expect(uncached / cached > 20)
    }

    @Test("Equal answers are equal views; a finished answer differs from the same text while streaming")
    @MainActor func viewEquality() {
        let a = MarkdownView(text: "Text [1]", accentKey: "indigo") { _ in }
        let b = MarkdownView(text: "Text [1]", accentKey: "indigo") { _ in }
        #expect(a == b)
        #expect(a != MarkdownView(text: "Text [1]", isStreaming: true, accentKey: "indigo"))
        #expect(a != MarkdownView(text: "Text [1] mehr", accentKey: "indigo"))
        #expect(a != MarkdownView(text: "Text [1]", accentKey: "teal"))
    }

    // MARK: Stream coalescing

    @Test("Tokens are bundled to one update per 35 ms and the newest state wins")
    func coalescing() {
        var coalescer = StreamCoalescer<Int>()
        #expect(coalescer.submit(0, isBoundary: true, now: 10) == .apply)
        #expect(coalescer.submit(1, isBoundary: false, now: 10.010) == .schedule(0.035 - (10.010 - 10)))
        #expect(coalescer.submit(2, isBoundary: false, now: 10.020) == .merged)
        #expect(coalescer.flush(now: 10.035) == 2)
        #expect(coalescer.flush(now: 10.036) == nil)
        #expect(coalescer.submit(3, isBoundary: false, now: 10.080) == .apply)
        // The end of an answer is shown at once and drops what was still waiting.
        #expect(coalescer.submit(4, isBoundary: false, now: 10.085) != .apply)
        #expect(coalescer.submit(5, isBoundary: true, now: 10.086) == .apply)
        #expect(coalescer.flush(now: 10.2) == nil)
    }

    @Test("100 tokens per second reach the interface at most ~28 times per second")
    func coalescingRate() {
        var coalescer = StreamCoalescer<Int>()
        var updates = 0
        var due: Double?
        for tick in 0..<1000 {
            let now = Double(tick) * 0.001
            if let at = due, now >= at { due = nil; if coalescer.flush(now: now) != nil { updates += 1 } }
            guard tick % 10 == 0 else { continue }
            switch coalescer.submit(tick, isBoundary: tick == 0, now: now) {
            case .apply: updates += 1
            case .schedule(let delay): due = now + delay
            case .merged: break
            }
        }
        #expect((20...30).contains(updates), "\(updates) updates per second")
    }

    // MARK: Scroll chaining

    @Test("One axis: at the edge the gesture is passed on, in between it is kept")
    func canMoveOnOneAxis() {
        func move(_ offset: CGFloat, _ delta: CGFloat, flipped: Bool = true, content: CGFloat = 500) -> Bool {
            FlowScrollChaining.canMove(offset: offset, visible: 100, content: 0...content, delta: delta, flipped: flipped)
        }
        // Flipped (SwiftUI): the top is 0, a positive delta moves up.
        #expect(!move(0, 5) && move(0, -5))
        #expect(move(400, 5) && !move(400, -5))
        #expect(move(200, 5) && move(200, -5))
        // Not flipped (AppKit default): the top is the largest coordinate.
        #expect(!move(400, 5, flipped: false) && move(400, -5, flipped: false))
        #expect(move(0, 5, flipped: false) && !move(0, -5, flipped: false))
        // Content that fits, no movement, and offsets that are only rounding errors away from the edge.
        #expect(!move(0, -5, content: 80) && !move(200, 0))
        #expect(!move(0.3, 5) && !move(399.8, -5))
    }

    @MainActor private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    @Test("A code block that only scrolls sideways hands vertical gestures to the page")
    @MainActor func receiverInNestedScrollViews() {
        func scrollView(_ frame: NSRect, content: NSSize) -> NSScrollView {
            let scroll = NSScrollView(frame: frame)
            scroll.documentView = FlippedView(frame: NSRect(origin: .zero, size: content))
            return scroll
        }
        let page = scrollView(NSRect(x: 0, y: 0, width: 400, height: 300), content: NSSize(width: 400, height: 2000))
        let code = scrollView(NSRect(x: 0, y: 0, width: 300, height: 60), content: NSSize(width: 900, height: 60))
        page.documentView?.addSubview(code)

        #expect(FlowScrollChaining.canScroll(code, deltaX: -8, deltaY: 1))
        #expect(!FlowScrollChaining.canScroll(code, deltaX: 0, deltaY: -8))
        #expect(FlowScrollChaining.receiver(startingAt: code, deltaX: 0, deltaY: -8) === page)
        #expect(FlowScrollChaining.receiver(startingAt: code, deltaX: -8, deltaY: 0) === code)
        // Both are at their beginning: nobody can use the gesture, so the inner view keeps it (rubber band).
        #expect(FlowScrollChaining.receiver(startingAt: code, deltaX: 0, deltaY: 8) == nil)

        code.contentView.scroll(to: NSPoint(x: 600, y: 0))
        #expect(!FlowScrollChaining.canScroll(code, deltaX: -8, deltaY: 0))
        #expect(FlowScrollChaining.canScroll(code, deltaX: 8, deltaY: 0))
    }
}
