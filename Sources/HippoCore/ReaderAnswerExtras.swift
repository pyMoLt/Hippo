import Foundation

/// What a model may add to an answer in the reader: questions that lead on, and the wish to look into the rest of the library.
public enum ReaderAnswerExtras {
    static let questionsTag = "FRAGEN:"
    static let libraryTag = "BIBLIOTHEK:"

    /// Asked by the button "Frag mich dazu ab".
    public static let quizPrompt = "Stelle mir eine Frage dazu und warte auf meine Antwort"

    public enum Turn: Equatable, Sendable {
        case question
        /// The model asks, the reader answers next.
        case quiz
        /// The reader has answered the question of the model.
        case quizAnswer
    }

    /// The reader answers unless a new question comes instead.
    public static func turn(_ text: String, previousQuestion: String?, quizPrompt: String = quizPrompt) -> Turn {
        if text == quizPrompt { return .quiz }
        return previousQuestion == quizPrompt && !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ? .quizAnswer : .question
    }

    /// `asked`: the question of the model that the reader answers now.
    public static func instruction(_ turn: Turn, suggestsQuestions: Bool, mayAskLibrary: Bool, asked: String = "") -> String {
        switch turn {
        case .quiz:
            return " Stelle genau eine kurze Verständnisfrage zum zuletzt Besprochenen, sonst zur offenen Stelle. Nenne die Lösung nicht und schreibe nichts weiter."
        case .quizAnswer:
            return " Der Nutzer beantwortet gerade deine letzte Frage\(asked.isEmpty ? "" : " („\(asked.suffix(400))“)"). Bewerte die Antwort genau daran, nicht an früheren Fragen: Sage im ersten Satz, ob das stimmt, ergänze knapp und mit Beleg, was fehlt oder falsch ist, und stelle keine neue Frage."
        case .question:
            return (mayAskLibrary ? " Beantworten die Quellen die Frage nicht, schreibe nur eine einzige Zeile: \(libraryTag) und dahinter zwei bis sechs Suchbegriffe. Dann wird in den übrigen Unterlagen des Nutzers gesucht." : "")
                + (suggestsQuestions ? " Schreibe nach der Antwort eine letzte Zeile: \(questionsTag) und dahinter zwei kurze Fragen des Lesers (je höchstens 9 Wörter), die beim Durcharbeiten als Nächstes weiterhelfen und sich aus dem Dokument beantworten lassen, getrennt durch |" : "")
        }
    }

    /// Second request, after the search the model has asked for.
    public static func libraryInstruction(title: String, suggestsQuestions: Bool) -> String {
        "Das geöffnete Dokument „\(title)“ beantwortet das nicht. Die ergänzenden Quellen stammen aus weiteren Unterlagen des Nutzers. Sage das zuerst in einem kurzen Satz und beantworte die Frage dann aus ihnen mit [n]; nenne ihre Titel. Passen auch sie nicht zur Frage, sage nur, dass in den Unterlagen dazu nichts steht."
            + instruction(.question, suggestsQuestions: suggestsQuestions, mayAskLibrary: false)
    }

    public struct Parts: Equatable, Sendable {
        public var text: String
        public var questions: [String] = []
        public var librarySearch: String?
    }

    /// Separates the additions from the answer; also works while the answer is still being written.
    public static func split(_ raw: String) -> Parts {
        let marks = CharacterSet(charactersIn: " *_#>`-•\t")
        func isTag(_ line: String, _ tag: String) -> Bool {
            let start = line.trimmingCharacters(in: marks).uppercased()
            // The beginning of a tag that is just being written.
            return !start.isEmpty && (start.hasPrefix(tag) || start.hasPrefix(String(tag.dropLast())) || (start.count >= 2 && tag.hasPrefix(start)))
        }
        func rest(_ line: String, _ tag: String) -> String {
            guard let colon = line.range(of: ":") else { return "" }
            return String(line[colon.upperBound...]).trimmingCharacters(in: marks)
        }
        var lines = raw.components(separatedBy: "\n")
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), isTag(lines[first], libraryTag) {
            return Parts(text: "", librarySearch: rest(lines[first], libraryTag))
        }
        var parts = Parts(text: raw)
        // A tag in the middle of an answer was not meant as a search.
        lines.removeAll { $0.trimmingCharacters(in: marks).uppercased().hasPrefix(libraryTag) }
        if let start = lines.lastIndex(where: { isTag($0, questionsTag) }), start > 0, lines.count - start <= 6 {
            let listed = ([rest(lines[start], questionsTag)] + lines[(start + 1)...]).joined(separator: "|")
            parts.questions = listed.components(separatedBy: "|")
                .map { $0.replacingOccurrences(of: #"^[\s\-*•\d.)„"]+|[\s*“”"]+$"#, with: "", options: .regularExpression) }
                .map { CitationIndexing.rewrite($0) { _ in "" }.replacingOccurrences(of: #"\s+(?=[?.,])"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
                .filter { (8...120).contains($0.count) }
            parts.questions = Array(parts.questions.prefix(3))
            lines.removeSubrange(start...)
        }
        parts.text = lines.joined(separator: "\n").replacingOccurrences(of: #"\s*(\n\s*(-{3,}|\*{3,}))?\s*$"#, with: "", options: .regularExpression)
        return parts
    }
}
