import Foundation

/// Word-level timing inside a lecture/audio transcript.
public struct TranscriptWord: Codable, Equatable, Hashable, Sendable {
    public var word: String
    public var startSeconds: Double
    public var endSeconds: Double

    public init(word: String, startSeconds: Double, endSeconds: Double) {
        self.word = word
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// One searchable time-ranged passage of a recording (matches `DocumentChunk` 1-based `pageNumber`).
public struct TranscriptSegment: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var startSeconds: Double
    public var endSeconds: Double
    public var text: String

    public init(id: Int, startSeconds: Double, endSeconds: Double, text: String) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
    }

    public var timeRangeLabel: String {
        "\(TranscriptFormatting.timestamp(startSeconds))–\(TranscriptFormatting.timestamp(endSeconds))"
    }
}

/// Persisted transcript for an audio or video recording (stored in `HippoPaths.transcriptsDir` as JSON + Markdown).
public struct RecordingTranscript: Codable, Equatable, Sendable {
    public var documentID: String
    public var title: String
    public var sourcePath: String
    public var durationSeconds: Double
    public var language: String
    public var engineUsed: String
    public var createdAt: Double
    public var segments: [TranscriptSegment]
    public var words: [TranscriptWord]

    public init(
        documentID: String,
        title: String,
        sourcePath: String,
        durationSeconds: Double,
        language: String,
        engineUsed: String,
        createdAt: Double = Date().timeIntervalSince1970,
        segments: [TranscriptSegment],
        words: [TranscriptWord] = []
    ) {
        self.documentID = documentID
        self.title = title
        self.sourcePath = sourcePath
        self.durationSeconds = durationSeconds
        self.language = language
        self.engineUsed = engineUsed
        self.createdAt = createdAt
        self.segments = segments
        self.words = words
    }

    /// Clean Markdown document with timestamp headers for export, Finder inspection or study notes.
    public var markdown: String {
        var lines: [String] = [
            "# \(HippoTextSanitizer.displayTitle(title))",
            "",
            "- Quelle: `\(sourcePath)`",
            "- Dauer: \(TranscriptFormatting.timestamp(durationSeconds))",
            "- Sprache: \(language) · Transkription: \(engineUsed)",
            "",
        ]
        for seg in segments {
            lines.append("## [\(seg.timeRangeLabel)]")
            lines.append(seg.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

public enum TranscriptFormatting {
    /// Formats seconds as `MM:SS` or `H:MM:SS`.
    public static func timestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    /// Groups timed words (or fallback plain text) into searchable segments of roughly `targetDuration` seconds
    /// or `maxChars` characters, preferring sentence endings.
    public static func buildSegments(
        text: String,
        words: [TranscriptWord],
        durationSeconds: Double,
        targetDuration: Double = 60,
        maxChars: Int = 750
    ) -> [TranscriptSegment] {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty {
            guard !trimmedText.isEmpty else { return [] }
            let sentences = splitSentences(trimmedText)
            var chunks: [String] = []
            var current = ""
            for s in sentences {
                if !current.isEmpty && current.count + s.count + 1 > maxChars {
                    chunks.append(current)
                    current = s
                } else {
                    current = current.isEmpty ? s : current + " " + s
                }
            }
            if !current.isEmpty { chunks.append(current) }
            let totalChars = max(1, chunks.reduce(0) { $0 + $1.count })
            var cursor = 0.0
            return chunks.enumerated().map { idx, piece in
                let share = durationSeconds * Double(piece.count) / Double(totalChars)
                let start = cursor
                let end = idx == chunks.count - 1 ? durationSeconds : min(durationSeconds, cursor + share)
                cursor = end
                return TranscriptSegment(id: idx + 1, startSeconds: start, endSeconds: end, text: piece)
            }
        }

        var segments: [TranscriptSegment] = []
        var buf: [TranscriptWord] = []
        var charCount = 0

        func flush() {
            guard let first = buf.first, let last = buf.last else { return }
            let joined = joinWords(buf)
            guard !joined.isEmpty else { buf.removeAll(); charCount = 0; return }
            segments.append(TranscriptSegment(
                id: segments.count + 1,
                startSeconds: first.startSeconds,
                endSeconds: max(first.startSeconds, last.endSeconds),
                text: joined
            ))
            buf.removeAll(keepingCapacity: true)
            charCount = 0
        }

        for w in words {
            buf.append(w)
            charCount += w.word.count + 1
            let span = w.endSeconds - (buf.first?.startSeconds ?? w.startSeconds)
            let endsSentence = w.word.hasSuffix(".") || w.word.hasSuffix("?") || w.word.hasSuffix("!")
            if (span >= targetDuration && endsSentence) || span >= targetDuration * 1.45 || charCount >= maxChars {
                flush()
            }
        }
        flush()
        return segments
    }

    private static func joinWords(_ words: [TranscriptWord]) -> String {
        var out = ""
        for w in words {
            let piece = w.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if out.isEmpty {
                out = piece
            } else if let first = piece.first, ".,;:!?)]}".contains(first) {
                out += piece
            } else {
                out += " " + piece
            }
        }
        return out
    }

    private static func splitSentences(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { sub, _, _, _ in
            if let s = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                out.append(s)
            }
        }
        return out.isEmpty ? [text] : out
    }
}

/// Reads and writes transcripts (`<docID>.json` and `<docID>.md`) inside `HippoPaths.transcriptsDir`.
public enum TranscriptStore {
    public static func jsonURL(for documentID: String, dir: URL = HippoPaths.transcriptsDir) -> URL {
        dir.appendingPathComponent("\(documentID).json")
    }

    public static func markdownURL(for documentID: String, dir: URL = HippoPaths.transcriptsDir) -> URL {
        dir.appendingPathComponent("\(documentID).md")
    }

    public static func save(_ transcript: RecordingTranscript, dir: URL = HippoPaths.transcriptsDir) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(transcript)
        try jsonData.write(to: jsonURL(for: transcript.documentID, dir: dir), options: .atomic)
        try transcript.markdown.write(to: markdownURL(for: transcript.documentID, dir: dir), atomically: true, encoding: .utf8)
    }

    public static func load(documentID: String, dir: URL = HippoPaths.transcriptsDir) -> RecordingTranscript? {
        guard let data = try? Data(contentsOf: jsonURL(for: documentID, dir: dir)) else { return nil }
        return try? JSONDecoder().decode(RecordingTranscript.self, from: data)
    }

    public static func remove(documentID: String, dir: URL = HippoPaths.transcriptsDir) {
        try? FileManager.default.removeItem(at: jsonURL(for: documentID, dir: dir))
        try? FileManager.default.removeItem(at: markdownURL(for: documentID, dir: dir))
    }
}
