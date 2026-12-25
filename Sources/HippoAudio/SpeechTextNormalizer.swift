import Foundation

// MARK: - Speech Text Normalizer, Streaming Sentence Splitter & Glossary Corrector

/// Prepares medical & academic text (Markdown, citations, lab units, abbreviations) for natural
/// neural TTS synthesis in German and English.
public enum SpeechTextNormalizer {

    public static func normalize(_ raw: String, language: String = "de") -> String {
        var s = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: " ")

        // 1. Strip fenced code blocks and inline markdown formatting
        s = replaceRegex(s, pattern: #"```[\s\S]*?```"#, with: " ")
        s = replaceRegex(s, pattern: #"\[ABB:[A-Za-z0-9_\-]+\]"#, with: "")
        s = replaceRegex(s, pattern: #"\[(?:[VL]?\d+(?:\s*,\s*[VL]?\d+)*)\]"#, with: "")
        s = replaceRegex(s, pattern: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1")
        s = replaceRegex(s, pattern: #"(?m)^#{1,6}\s*"#, with: "")
        s = replaceRegex(s, pattern: #"(?m)^>\s*"#, with: "")
        s = replaceRegex(s, pattern: #"(?m)^\s*[-*•]\s+"#, with: "")
        s = s
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")

        let isGerman = !language.lowercased().hasPrefix("en")

        // 2. Medical & scientific units / operators
        if isGerman {
            let replacements: [(String, String)] = [
                (#"\bmg/24\s*h\b"#, "Milligramm pro vierundzwanzig Stunden"),
                (#"\bmg/dl\b"#, "Milligramm pro Deziliter"),
                (#"\bmg/dL\b"#, "Milligramm pro Deziliter"),
                (#"\bg/dl\b"#, "Gramm pro Deziliter"),
                (#"\bg/dL\b"#, "Gramm pro Deziliter"),
                (#"\bmmol/l\b"#, "Millimol pro Liter"),
                (#"\bmmol/L\b"#, "Millimol pro Liter"),
                (#"\bmg/kg\b"#, "Milligramm pro Kilogramm"),
                (#"\bµg/kg\b"#, "Mikrogramm pro Kilogramm"),
                (#"\bmmHg\b"#, "Millimeter Quecksilbersäule"),
                (#"\bU/l\b"#, "Units pro Liter"),
                (#"\bU/L\b"#, "Units pro Liter"),
                (#"\bml/min\b"#, "Milliliter pro Minute"),
                (#"\bmL/min\b"#, "Milliliter pro Minute"),
                (#"\b/min\b"#, " pro Minute"),
                (#"\b/h\b"#, " pro Stunde"),
                (#"\bi\.\s*v\."#, "intravenös"),
                (#"\bi\.\s*m\."#, "intramuskulär"),
                (#"\bs\.\s*c\."#, "subkutan"),
                (#"\bp\.\s*o\."#, "per os"),
                (#"\bz\.\s*B\."#, "zum Beispiel"),
                (#"\bu\.\s*a\."#, "unter anderem"),
                (#"\bd\.\s*h\."#, "das heißt"),
                (#"\bbzw\."#, "beziehungsweise"),
                (#"\bca\."#, "zirka"),
                (#"\bvgl\."#, "vergleiche"),
                (#"\bggf\."#, "gegebenenfalls"),
                (#"\binkl\."#, "inklusive"),
                (#"\bMin\."#, "Minuten"),
                (#"\bSSW\b"#, "Schwangerschaftswoche"),
                (#"\bDD\b"#, "Differenzialdiagnose"),
                (#"≥|>= "#, "größer gleich "),
                (#"≤|<= "#, "kleiner gleich "),
                (#"%"#, " Prozent"),
                (#"µg"#, "Mikrogramm"),
                (#"µl"#, "Mikroliter"),
                (#"→"#, " führt zu "),
                (#"↔"#, " im Vergleich zu "),
            ]
            for (pat, rep) in replacements {
                s = replaceRegex(s, pattern: pat, with: rep)
            }
        } else {
            let replacements: [(String, String)] = [
                (#"\bmg/dL\b|\bmg/dl\b"#, "milligrams per deciliter"),
                (#"\bmmol/L\b|\bmmol/l\b"#, "millimoles per liter"),
                (#"\bmmHg\b"#, "millimeters of mercury"),
                (#"\bmg/kg\b"#, "milligrams per kilogram"),
                (#"\bi\.\s*v\."#, "intravenous"),
                (#"\bi\.\s*m\."#, "intramuscular"),
                (#"\bs\.\s*c\."#, "subcutaneous"),
                (#"\be\.\s*g\."#, "for example"),
                (#"\bi\.\s*e\."#, "that is"),
                (#"≥|>="#, "greater than or equal to "),
                (#"≤|<="#, "less than or equal to "),
                (#"%"#, " percent"),
                (#"→"#, " leads to "),
            ]
            for (pat, rep) in replacements {
                s = replaceRegex(s, pattern: pat, with: rep)
            }
        }

        // 3. Collapse newlines and excess whitespace cleanly
        s = replaceRegex(s, pattern: #"\n{2,}"#, with: ". ")
        s = s.replacingOccurrences(of: "\n", with: " ")
        s = replaceRegex(s, pattern: #"\s{2,}"#, with: " ")
        s = replaceRegex(s, pattern: #"\.\s*\."#, with: ".")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replaceRegex(_ text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }
}

/// Streaming sentence splitter:
/// Buffers streamed LLM tokens and emits speakable sentences as early as possible
/// (first chunk at >= 4 chars on a boundary so neural TTS starts in < 1 s, then >= 15 chars).
public struct StreamingSentenceSplitter: Sendable {
    private var buffer: String = ""
    private var emittedFirst: Bool = false
    public let minFirstChars: Int
    public let minNextChars: Int

    public init(minFirstChars: Int = 4, minNextChars: Int = 15) {
        self.minFirstChars = max(2, minFirstChars)
        self.minNextChars = max(6, minNextChars)
    }

    /// Feeds the next streamed token/chunk and returns any complete speakable clauses ready for TTS.
    public mutating func push(_ chunk: String) -> [String] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var emitted: [String] = []
        while let cut = nextSplitIndex(in: buffer, minChars: emittedFirst ? minNextChars : minFirstChars) {
            let head = String(buffer[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = String(buffer[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty {
                emitted.append(head)
                emittedFirst = true
            }
        }
        return emitted
    }

    /// Flushes any remaining buffered text when the LLM stream finishes.
    public mutating func flush() -> [String] {
        let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        return rest.isEmpty ? [] : [rest]
    }

    private func nextSplitIndex(in text: String, minChars: Int) -> String.Index? {
        let chars = Array(text)
        guard chars.count >= minChars else { return nil }
        for i in (minChars - 1)..<chars.count {
            let ch = chars[i]
            let isStrongStop = (ch == "." || ch == "!" || ch == "?" || ch == "\n")
            let isClauseStop = (ch == ";" || ch == ":") || (ch == "," && i >= 65)
            guard isStrongStop || isClauseStop else { continue }

            // Avoid splitting decimals like "1,5" or "3.5" or abbreviations like "z.B." / "S. 12"
            if ch == "." || ch == "," {
                let prevIsDigit = i > 0 && chars[i - 1].isNumber
                let nextIsDigit = (i + 1) < chars.count && chars[i + 1].isNumber
                if prevIsDigit && nextIsDigit { continue }
                if ch == "." {
                    let prevWord = precedingWord(chars: chars, before: i).lowercased()
                    if ["z", "b", "u", "a", "d", "h", "s", "ca", "vgl", "bzw", "dr", "prof", "st", "min", "nr"].contains(prevWord) {
                        continue
                    }
                    // Ordinals like "20. SSW" or "1. Schritt"
                    if prevIsDigit && (i + 2) < chars.count && chars[i + 1] == " " {
                        continue
                    }
                }
            }

            // Require whitespace or end-of-line after punctuation so we don't cut mid-token
            if ch != "\n" && (i + 1) < chars.count && !chars[i + 1].isWhitespace {
                continue
            }
            let cutPos = min(chars.count, i + 1)
            return text.index(text.startIndex, offsetBy: cutPos)
        }
        return nil
    }

    private func precedingWord(chars: [Character], before index: Int) -> String {
        var j = index - 1
        while j >= 0 && chars[j].isLetter { j -= 1 }
        return String(chars[(j + 1)..<index])
    }
}

/// Model-free domain glossary corrector for spoken voice queries ("Einwerfen & Nachfragen").
/// Matches slightly mis-transcribed medical terms in short ASR transcripts against Hippo's Graph-Store lexicon.
public enum TranscriptGlossaryCorrector {

    public static func correct(_ transcript: String, glossaryTerms: [String]) -> String {
        guard !transcript.isEmpty, !glossaryTerms.isEmpty else { return transcript }
        let candidates = glossaryTerms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 6 && !$0.contains(" ") }
        guard !candidates.isEmpty else { return transcript }

        let lowerToDisplay = Dictionary(candidates.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let lowerCandidates = Array(lowerToDisplay.keys)

        let words = transcript.components(separatedBy: .whitespaces)
        let corrected: [String] = words.map { token in
            let trimmed = token.trimmingCharacters(in: .punctuationCharacters)
            guard trimmed.count >= 6 else { return token }
            let lower = trimmed.lowercased()
            if lowerToDisplay[lower] != nil { return token } // Already exact

            let maxDist = trimmed.count >= 10 ? 2 : 1
            var bestMatch: String?
            var bestDist = maxDist + 1
            for cand in lowerCandidates {
                if abs(cand.count - lower.count) > maxDist { continue }
                if cand.first != lower.first { continue }
                let d = levenshtein(lower, cand, maxLimit: maxDist)
                if d < bestDist {
                    bestDist = d
                    bestMatch = lowerToDisplay[cand]
                }
            }
            guard let match = bestMatch else { return token }
            return token.replacingOccurrences(of: trimmed, with: match)
        }
        return corrected.joined(separator: " ")
    }

    private static func levenshtein(_ a: String, _ b: String, maxLimit: Int) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        let n = aChars.count, m = bChars.count
        if abs(n - m) > maxLimit { return maxLimit + 1 }
        var prev = Array(0...m)
        var curr = Array(repeating: 0, count: m + 1)
        for i in 1...n {
            curr[0] = i
            var rowMin = i
            for j in 1...m {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                if curr[j] < rowMin { rowMin = curr[j] }
            }
            if rowMin > maxLimit { return maxLimit + 1 }
            swap(&prev, &curr)
        }
        return prev[m]
    }
}
