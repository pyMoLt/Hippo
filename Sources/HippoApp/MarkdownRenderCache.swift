import SwiftUI
import AppKit
import HippoCore

/// A Markdown block whose inline text (emphasis, links, citation badges) is already converted for display.
struct RenderedMarkdownBlock: Equatable, Identifiable, Sendable {
    enum Content: Sendable {
        case heading(Int, AttributedString)
        case paragraph(AttributedString)
        case listItem(ordered: Bool, marker: String, indent: Int, content: AttributedString)
        case quote(AttributedString)
        case code(String)
        case table(header: [AttributedString], rows: [[AttributedString]])
        case rule
    }

    /// Position in the document. Finished blocks never move while text is appended, so the position is a stable
    /// identity; whether a block has to be drawn again is decided by `==` on its source.
    let id: Int
    let source: MarkdownBlock
    let accentKey: String
    let content: Content

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.accentKey == rhs.accentKey && lhs.source == rhs.source
    }
}

/// Parsed and converted Markdown text, ready to be laid out.
final class ParsedMarkdownDocument: Sendable {
    let text: String
    let blocks: [RenderedMarkdownBlock]

    init(text: String, blocks: [RenderedMarkdownBlock]) {
        self.text = text
        self.blocks = blocks
    }
}

/// Keeps parsed answers so that scrolling, hovering or unrelated state changes never parse Markdown again.
///
/// - Finished texts are cached by content, base size and accent colour (at most 120 texts).
/// - A text that is still streaming only parses what follows its last finished block; the blocks before it are reused.
final class MarkdownRenderCache: @unchecked Sendable {
    static let shared = MarkdownRenderCache()
    static let documentLimit = 120

    struct Statistics: Equatable, Sendable {
        var hits = 0
        var misses = 0
        /// Streaming updates that reused the finished blocks of the previous update.
        var streamedPrefixHits = 0
    }

    /// Finished beginning of a streaming text (ends at a blank line outside of code and formulas).
    private struct StreamPrefix {
        let text: String
        let accentKey: String
        let blocks: [RenderedMarkdownBlock]
    }

    private let documents = NSCache<NSString, ParsedMarkdownDocument>()
    private let lock = NSLock()
    private var prefixes: [StreamPrefix] = []
    private var stats = Statistics()

    init(countLimit: Int = MarkdownRenderCache.documentLimit) {
        documents.countLimit = countLimit
    }

    var statistics: Statistics { lock.withLock { stats } }

    func removeAll() {
        documents.removeAllObjects()
        lock.withLock { prefixes = []; stats = Statistics() }
    }

    func document(for text: String, baseSize: CGFloat, accentKey: String, tint: Color, isStreaming: Bool = false) -> ParsedMarkdownDocument {
        if isStreaming { return streamingDocument(for: text, accentKey: accentKey, tint: tint) }
        let key = "\(text.hashValue)|\(text.utf8.count)|\(baseSize)|\(accentKey)" as NSString
        if let hit = documents.object(forKey: key), hit.text == text {
            lock.withLock { stats.hits += 1 }
            return hit
        }
        lock.withLock { stats.misses += 1 }
        let document = ParsedMarkdownDocument(text: text, blocks: Self.render(text, startingAt: 0, accentKey: accentKey, tint: tint))
        documents.setObject(document, forKey: key)
        return document
    }

    // MARK: Streaming

    private func streamingDocument(for text: String, accentKey: String, tint: Color) -> ParsedMarkdownDocument {
        let known = lock.withLock {
            let match = prefixes.filter { $0.accentKey == accentKey && text.hasPrefix($0.text) }
                .max { $0.text.utf8.count < $1.text.utf8.count }
            if match != nil { stats.streamedPrefixHits += 1 }
            return match
        }
        var finished = known?.blocks ?? []
        var tail = text[text.utf8.index(text.startIndex, offsetBy: known?.text.utf8.count ?? 0)...]
        // The known beginning is complete in itself, so only the text after it has to be examined.
        if let boundary = Self.stableBoundary(in: tail) {
            finished += Self.render(String(tail[..<boundary]), startingAt: finished.count, accentKey: accentKey, tint: tint)
            tail = tail[boundary...]
            let prefix = StreamPrefix(text: String(text[..<boundary]), accentKey: accentKey, blocks: finished)
            lock.withLock {
                // One entry per running text: the shorter beginning of the same text is replaced.
                prefixes.removeAll { $0.accentKey == accentKey && prefix.text.hasPrefix($0.text) }
                prefixes.append(prefix)
                if prefixes.count > 4 { prefixes.removeFirst(prefixes.count - 4) }
            }
        }
        let live = Self.render(String(tail), startingAt: finished.count, accentKey: accentKey, tint: tint)
        return ParsedMarkdownDocument(text: text, blocks: finished + live)
    }

    /// End of the last blank line that separates finished blocks from the text still being written; nil while a code
    /// fence or a formula is open, because its blank lines do not end a block.
    static func stableBoundary(in text: Substring) -> String.Index? {
        guard let blank = text.range(of: "\n\n", options: .backwards) else { return nil }
        let prefix = text[..<blank.upperBound]
        let fences = prefix.split(separator: "\n").reduce(0) { count, line in
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            return trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") ? count + 1 : count
        }
        guard fences.isMultiple(of: 2),
              prefix.components(separatedBy: "$$").count % 2 == 1,
              prefix.components(separatedBy: "\\[").count == prefix.components(separatedBy: "\\]").count else { return nil }
        return blank.upperBound
    }

    // MARK: Rendering

    static func render(_ text: String, startingAt offset: Int, accentKey: String, tint: Color) -> [RenderedMarkdownBlock] {
        MarkdownParser.parse(MathNotation.renderDocument(text)).enumerated().map { index, block in
            RenderedMarkdownBlock(id: offset + index, source: block, accentKey: accentKey, content: content(of: block, tint: tint))
        }
    }

    private static func content(of block: MarkdownBlock, tint: Color) -> RenderedMarkdownBlock.Content {
        func inline(_ raw: String) -> AttributedString { MarkdownParser.inlineAttributed(raw, citationTint: tint) }
        switch block {
        case .heading(let level, let text): return .heading(level, inline(text))
        case .paragraph(let text): return .paragraph(inline(text))
        case .listItem(let ordered, let marker, let indent, let text):
            return .listItem(ordered: ordered, marker: marker, indent: indent, content: inline(text))
        case .quote(let text): return .quote(inline(text))
        case .code(let code): return .code(code)
        case .table(let header, let rows): return .table(header: header.map(inline), rows: rows.map { $0.map(inline) })
        case .rule: return .rule
        }
    }
}

/// Decides when a streamed state reaches the interface: at most one update per interval (~28 per second), always with
/// the newest state. Start and end of an answer are shown at once.
struct StreamCoalescer<State> {
    enum Action: Equatable {
        /// Show the submitted state now.
        case apply
        /// Call `flush` after this delay.
        case schedule(TimeInterval)
        /// A flush is already pending; it will pick up the newest state.
        case merged
    }

    static var defaultInterval: TimeInterval { 0.035 }

    let interval: TimeInterval
    private(set) var pending: State?
    private var lastUpdate = -Double.infinity

    init(interval: TimeInterval = StreamCoalescer.defaultInterval) { self.interval = interval }

    mutating func submit(_ state: State, isBoundary: Bool, now: TimeInterval) -> Action {
        if isBoundary || now - lastUpdate >= interval {
            pending = nil
            lastUpdate = now
            return .apply
        }
        let waiting = pending != nil
        pending = state
        return waiting ? .merged : .schedule(max(0, interval - (now - lastUpdate)))
    }

    /// Newest state that has not been shown yet.
    mutating func flush(now: TimeInterval) -> State? {
        guard let state = pending else { return nil }
        pending = nil
        lastUpdate = now
        return state
    }

    mutating func cancel() { pending = nil }
}
