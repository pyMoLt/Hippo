import Foundation

/// Last step for a text written by a language model: figures stand on lines of their own, and a source list the model
/// wrote itself is removed, because the app shows the checked one.
public enum StudyTextFinisher {
    public enum Part: Equatable, Sendable {
        case text(String)
        case figure(StudyFigureManifestEntry)
    }

    private static let tag = try! NSRegularExpression(pattern: #"\[ABB:([A-Za-z0-9_\-]+)\]"#)

    public static func finish(_ markdown: String, figures: [StudyFigureManifestEntry]) -> String {
        placeFigures(in: separatingLabels(removeSourceLists(markdown)), figures: figures)
    }

    /// "**Definition**" on a line of its own is a small heading. Without an empty line the text below would run into it.
    /// The model thinking aloud inside its answer ("Let's stick to the prompt", "Ich werde Option A so formulieren").
    /// It then doubts its own question, so the whole entry is worth nothing.
    static func isSelfTalk(_ text: String) -> Bool {
        let signs = [
            #"\b(?:the|this|my) prompt\b|\blet['’]s (?:try|stick|use|create|make|check|go|think|look|formulate|write|see)\b"#,
            #"\bI (?:will|must|should|need to|have to) (?:create|use|write|make|formulate|ensure|provide|include|check|stick)\b"#,
            #"\b(?:der|im|laut|den) Prompt\b|\blaut Aufgabenstellung\b|\bist die Frage (?:schlecht|falsch)\b"#,
            #"\bich (?:muss|werde|sollte|formuliere) (?:einen |eine |den |die |das |nun |jetzt )*(?:Distraktor|Frage|Option|Antwort)"#,
            #"\b(?:correctIndex|sourceIndex)\b"#,
        ]
        return signs.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// The instructions are written in German. Their fixed headings and labels get their English names here, because
    /// a model that writes in English often leaves them as they are.
    static func withEnglishLabels(_ markdown: String) -> String {
        let names = [
            "Definition/Konzept": "Definition", "Definition/Concept": "Definition", "Kernkonzept & Definition": "Definition",
            "Pathophysiologie/Mechanismus": "Mechanism", "Pathophysiology/Mechanism": "Mechanism", "Pathophysiologie / Mechanismen": "Mechanism",
            "Funktionsweise": "How it works", "Pathophysiologie": "Pathophysiology", "Therapie": "Treatment", "Diagnostik": "Diagnosis", "Diagnostik & Werte": "Diagnosis & values", "Diagnostik & Kriterien": "Diagnosis & criteria",
            "Kennwerte": "Key values", "Therapie/Management": "Treatment", "Therapie & Management": "Treatment", "Anwendung": "Use", "Grenzen": "Limits",
            "Prüfungsfallen & Merksätze": "Exam pitfalls", "Prüfungsfallen": "Exam pitfalls", "Prüfungsfalle": "Exam pitfall",
            "Merke": "Remember", "Merksatz": "Remember", "Merksätze": "Remember", "Klinik / Fall": "In the clinic", "Klinik": "In the clinic", "Leitlinie": "Guideline",
            "Übereinstimmungen": "Agreement", "Ergänzungen / Details": "Additions", "Ergänzungen": "Additions",
            "Abweichungen / Widersprüche": "Differences", "Abweichungen": "Differences", "Zusammenfassung": "Summary",
        ]
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^(#{1,6}\s+(?:\d+\.\s+)?)([^\n*]+?)[ \t]*$|(\*\*)([^*\n]+?)(:?\*\*)"#) else { return markdown }
        var text = markdown
        for match in regex.matches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown)).reversed() {
            for group in [2, 4] {
                guard let range = Range(match.range(at: group), in: text), let name = names[String(text[range])] else { continue }
                text.replaceSubrange(range, with: name)
            }
        }
        return text
    }

    static func separatingLabels(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: #"(?m)^(\*\*[^*\n]+\*\*:?)[ \t]*\n(?=[^\s\-*+|>#\d\[]|\*\*|\d+[^.)\d])"#, with: "$1\n\n", options: .regularExpression)
    }

    /// "Patient*innen … Ärzt*innen" in one paragraph is no emphasis; the stars would vanish and all between them turn italic.
    public static func replacingGenderStars(in text: String, with star: String) -> String {
        guard text.contains("*") else { return text }
        return text.replacingOccurrences(of: #"(?<=\p{L})\*(?=(?:innen|in|r|n|e|er|en)(?![\p{L}*]))"#, with: NSRegularExpression.escapedTemplate(for: star), options: .regularExpression)
    }

    // MARK: Figures

    /// Moves every figure tag behind its paragraph, list or table. Unknown and repeated figures are dropped.
    public static func placeFigures(in markdown: String, figures: [StudyFigureManifestEntry]) -> String {
        guard markdown.contains("[ABB:") else { return markdown }
        var known: [String: String] = [:]
        for figure in figures { known[figure.id] = figure.id; known[figure.figureID] = figure.id }
        var placed = Set<String>(), waiting: [String] = [], out: [String] = []
        func flush() {
            for id in waiting { out += [out.last?.isEmpty == false ? "\n[ABB:\(id)]" : "[ABB:\(id)]", ""] }
            waiting = []
        }
        for raw in markdown.components(separatedBy: "\n") {
            // Some models copy the whole entry of the list of figures: "[ABB:F1] | Titel, S. 6 | Bildunterschrift".
            let line = raw.replacingOccurrences(of: #"(\[ABB:[A-Za-z0-9_\-]+\])[*_\s]*\|\s.*$"#, with: "$1", options: .regularExpression)
            let ns = line as NSString
            let matches = tag.matches(in: line, range: NSRange(location: 0, length: ns.length))
            if matches.isEmpty {
                if line.trimmingCharacters(in: .whitespaces).isEmpty, !waiting.isEmpty { flush() } else { out.append(line) }
                continue
            }
            for match in matches {
                if let id = known[ns.substring(with: match.range(at: 1))], placed.insert(id).inserted { waiting.append(id) }
            }
            let rest = withoutTags(line)
            if rest.contains(where: { $0.isLetter || $0.isNumber }) { out.append(rest) }
        }
        flush()
        return out.joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    /// For places that cannot show pictures, such as a preview that is still being written.
    public static func withoutTags(_ text: String) -> String {
        guard text.contains("[ABB:") else { return text }
        return text
            // With the brackets or the emphasis around it, but only as a pair.
            .replacingOccurrences(of: #"\((?:(?:siehe|vgl\.|s\.|see)\s*)?\[ABB:[A-Za-z0-9_\-]+\]\)|(\*{1,2}|_|`)\[ABB:[A-Za-z0-9_\-]+\]\1:?|\[ABB:[A-Za-z0-9_\-]+\]:?"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"(?<=\S) {2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" +([.,;:])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
    }

    /// Text and figures in the order in which they are read.
    public static func parts(of markdown: String, figures: [StudyFigureManifestEntry]) -> [Part] {
        let byID = Dictionary(figures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var parts: [Part] = [], lines: [String] = []
        func flush() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !text.isEmpty { parts.append(.text(text)) }
            lines = []
        }
        for line in placeFigures(in: markdown, figures: figures).components(separatedBy: "\n") {
            if line.hasPrefix("[ABB:"), line.hasSuffix("]"), let figure = byID[String(line.dropFirst(5).dropLast())] {
                flush()
                parts.append(.figure(figure))
            } else {
                lines.append(line)
            }
        }
        flush()
        return parts
    }

    /// Markdown for other programs: a figure becomes a line that says where it is found.
    public static func readable(_ markdown: String, figures: [StudyFigureManifestEntry]) -> String {
        guard markdown.contains("[ABB:") else { return markdown }
        return parts(of: markdown, figures: figures).map { part in
            switch part {
            case .text(let text): text
            case .figure(let figure): "*\(figure.sourceLine)*"
            }
        }.joined(separator: "\n\n")
    }

    // MARK: Source lists

    private static let listTitle = #"(?i)^[#*_\s]*(quellen(verzeichnis|angaben|liste)?|literatur(verzeichnis)?|verwendete quellen|sources|references|bibliography)[*_:\s]*$"#
    private static let listEntry = #"^\s*(?:[-*•]\s*)?(?:\*\*)?(?:\[[VL]?\d{0,3}(?:\].*)?|\d{1,3}[.)]\s.*)$"#

    /// Only a title that is followed by nothing but numbered entries counts as a source list.
    static func removeSourceLists(_ markdown: String) -> String {
        var lines = markdown.components(separatedBy: "\n")
        func matches(_ line: String, _ pattern: String) -> Bool { line.range(of: pattern, options: .regularExpression) != nil }
        func isFiller(_ line: String) -> Bool { ["", "---", "***", "___"].contains(line.trimmingCharacters(in: .whitespaces)) }
        var i = 0
        while i < lines.count {
            guard matches(lines[i], listTitle) else { i += 1; continue }
            var end = i + 1, entries = 0
            while end < lines.count, isFiller(lines[end]) || matches(lines[end], listEntry) {
                if !isFiller(lines[end]) { entries += 1 }
                end += 1
            }
            guard entries > 0, end == lines.count || lines[end].hasPrefix("#") else { i += 1; continue }
            var start = i
            while start > 0, isFiller(lines[start - 1]) { start -= 1 }
            lines.replaceSubrange(start..<end, with: end == lines.count ? [] : [""])
            i = start + 1
        }
        return lines.joined(separator: "\n")
    }
}

extension StudyFigureManifestEntry {
    /// "Abb. S.7-1 · VL 04 Ersticken, S. 7"
    public var sourceLine: String {
        [label, "\(documentTitle), S. \(pageNumber)"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension StudyArtifact {
    /// Text and pictures for a document that joins several artifacts: every "F1" gets the lasting name of its picture.
    var illustratedMarkdown: (text: String, figures: [StudyFigureManifestEntry]) {
        let figures = StudyQualityReport.decode(from: payloadJSON)?.figures ?? []
        let text = StudyTextFinisher.parts(of: exportMarkdown, figures: figures).map { part in
            switch part {
            case .text(let text): text
            case .figure(let figure): "[ABB:\(figure.figureID)]"
            }
        }.joined(separator: "\n\n")
        return (MathNotation.renderDocument(text), figures)
    }

    /// Export text for places without pictures.
    public var readableMarkdown: String {
        MathNotation.renderDocument(StudyTextFinisher.readable(exportMarkdown, figures: StudyQualityReport.decode(from: payloadJSON)?.figures ?? []))
    }
}
