import Foundation
import NaturalLanguage

/// Splits the text of a PDF page into sentences and keeps their exact position, so that each can be marked on the page.
/// PDF text has a line break at the end of every printed line; those inside a sentence must not end it.
public enum SentenceSegmenter {
    public struct Sentence: Equatable, Sendable {
        public var text: String
        /// UTF-16 range in the page text.
        public var range: NSRange
    }

    static let maximumLength = 340

    public static func sentences(in page: String, from location: Int = 0) -> [Sentence] {
        let source = page as NSString
        guard source.length > 0 else { return [] }
        let joined = joiningLines(page)
        let ns = joined as NSString
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = joined

        var ranges: [NSRange] = []
        tokenizer.enumerateTokens(in: joined.startIndex..<joined.endIndex) { range, _ in
            // Hard breaks (headings, list items) stay in the text and end a sentence as well.
            var piece = NSRange(range, in: joined)
            while piece.length > 0 {
                let line = ns.range(of: "\n", options: [], range: piece)
                let end = line.location == NSNotFound ? NSMaxRange(piece) : line.location
                ranges.append(NSRange(location: piece.location, length: end - piece.location))
                let next = min(NSMaxRange(piece), end + 1)
                piece = NSRange(location: next, length: NSMaxRange(piece) - next)
            }
            return true
        }

        var result: [Sentence] = []
        for range in mergingAbbreviations(ranges, in: ns).flatMap({ splittingLong($0, in: ns) }) {
            let trimmed = trim(range, in: ns)
            guard NSMaxRange(trimmed) > location else { continue }
            let text = ns.substring(with: trimmed).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            // Page numbers, rules and lone symbols are not read aloud.
            guard text.filter(\.isLetter).count >= 3 else { continue }
            result.append(Sentence(text: text, range: trimmed))
        }
        return result
    }

    /// Same length as the input: line ends inside a sentence become spaces, the others stay.
    static func joiningLines(_ page: String) -> String {
        let lines = page.replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        let longest = lines.map(\.count).max() ?? 0
        var out = ""
        for (i, line) in lines.enumerated() {
            out += line
            guard i < lines.count - 1 else { break }
            let current = line.trimmingCharacters(in: .whitespaces)
            let next = lines[i + 1].trimmingCharacters(in: .whitespaces)
            out += endsBlock(current, next: next, longest: longest) ? "\n" : " "
        }
        return out
    }

    private static func endsBlock(_ line: String, next: String, longest: Int) -> Bool {
        guard let last = line.last, let first = next.first else { return true }
        if "•▪–-*◦‣■□●○".contains(first), next.dropFirst().first?.isWhitespace == true { return true }
        if next.range(of: #"^\d{1,2}[.)]\s"#, options: .regularExpression) != nil { return true }
        if last.isPunctuation, ".!?:".contains(last) { return false } // The tokenizer decides.
        if first.isLowercase || "-–,;(/".contains(last) { return false }
        // A short line followed by a capital letter is a heading or a list entry, a long one just wrapped.
        return line.count < max(12, longest * 6 / 10)
    }

    private static let abbreviations: Set<String> = [
        "z", "b", "ca", "bzw", "vgl", "abb", "tab", "min", "std", "sek", "dr", "prof", "ggf", "inkl", "exkl", "max", "u", "a", "d", "h", "s", "i", "v",
        "m", "o", "c", "p", "nr", "st", "evtl", "sog", "usw", "etc", "bspw", "fig", "e", "g", "vs", "al", "ssw", "insb", "kap",
    ]

    /// "z. B.", "Abb. 3" and "20. SSW" do not end a sentence.
    private static func mergingAbbreviations(_ ranges: [NSRange], in text: NSString) -> [NSRange] {
        var out: [NSRange] = []
        for range in ranges where range.length > 0 {
            if let previous = out.last, NSMaxRange(previous) == range.location {
                let before = text.substring(with: previous).trimmingCharacters(in: .whitespaces)
                let lastWord = before.dropLast().split { !$0.isLetter && !$0.isNumber }.last.map { $0.lowercased() } ?? ""
                if before.hasSuffix("."), abbreviations.contains(lastWord) || (!lastWord.isEmpty && lastWord.count <= 2 && lastWord.allSatisfy(\.isNumber)) {
                    out[out.count - 1] = NSRange(location: previous.location, length: previous.length + range.length)
                    continue
                }
            }
            out.append(range)
        }
        return out
    }

    /// Very long sentences are read in parts, so that the first one starts without a long wait.
    private static func splittingLong(_ range: NSRange, in text: NSString) -> [NSRange] {
        guard range.length > maximumLength else { return [range] }
        let half = NSRange(location: range.location + range.length / 3, length: range.length / 3)
        for separators in [";:", ",", " "] {
            let cut = text.rangeOfCharacter(from: CharacterSet(charactersIn: separators), options: .backwards, range: half)
            if cut.location != NSNotFound {
                let first = NSRange(location: range.location, length: cut.location + 1 - range.location)
                let rest = NSRange(location: cut.location + 1, length: NSMaxRange(range) - cut.location - 1)
                return splittingLong(first, in: text) + splittingLong(rest, in: text)
            }
        }
        return [range]
    }

    private static func trim(_ range: NSRange, in text: NSString) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        func isBullet(_ i: Int) -> Bool { Unicode.Scalar(text.character(at: i)).map { "•▪◦‣■□●○".unicodeScalars.contains($0) } ?? false }
        func isBlank(_ i: Int) -> Bool { Unicode.Scalar(text.character(at: i)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false }
        // Bullets belong neither to the spoken sentence nor to its mark.
        while start < end, isBlank(start) || isBullet(start) { start += 1 }
        while end > start, isBlank(end - 1) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    /// "de" or "en", for the voice.
    public static func language(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.german, .english]
        recognizer.processString(String(text.prefix(1500)))
        return recognizer.dominantLanguage == .english ? "en" : "de"
    }
}
