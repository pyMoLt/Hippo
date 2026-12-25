import Foundation
import NaturalLanguage

/// Language-dependent word lists for the rule-based parts of Hippo (the embeddings themselves are multilingual).
/// `ContentLanguage.mixed` combines German and English.
public struct LanguageRules: Sendable {
    public let questionStarts: [String]
    public let questionCues: [String]
    public let stopWords: Set<String>
    public let numericCues: [String]
    public let numericUnits: [String]
    public let followUpInstructionWords: Set<String>
    public let ellipticStarts: [String]

    /// Rough language guess from function words ("the/and/how" vs. "der/und/wie"). Returns nil when unclear.
    /// Language of a question; nil when it could be either ("Consensus").
    public static func detectLanguage(_ text: String) -> ContentLanguage? {
        let words = text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        // Only words that exist in one of the two languages; "in", "so" or "was" stand in both.
        let en: Set<String> = ["the", "and", "how", "what", "which", "why", "is", "are", "of", "for", "with", "does", "do", "to", "treated", "treatment", "explain",
                               "summarize", "summarise", "between", "difference", "from", "this", "that", "these", "can", "should", "when", "where", "who", "it", "me",
                               "please", "list", "compare", "about", "there", "have", "has"]
        let de: Set<String> = ["der", "die", "das", "und", "wie", "welche", "welcher", "welches", "warum", "ist", "sind", "von", "für", "mit", "bei", "wird", "werden", "zu",
                               "den", "dem", "des", "ein", "eine", "einer", "einem", "einen", "ich", "man", "nicht", "auf", "im", "zur", "zum", "alle", "fasse", "erkläre",
                               "zusammen", "unterschied", "zwischen", "wann", "woran", "wer", "kann", "muss", "soll", "bitte", "nenne", "vergleiche", "gibt", "es", "dazu",
                               "davon", "hier", "diese", "dieser", "dieses", "aus", "nach", "über", "oder", "auch", "noch", "sich", "wo", "wozu", "wieso", "weshalb"]
        let e = words.filter { en.contains($0) }.count
        let d = words.filter { de.contains($0) }.count + (text.range(of: "[äöüß]", options: [.regularExpression, .caseInsensitive]) != nil ? 1 : 0)
        if e != d { return e > d ? .english : .german }
        // No clear word, but a whole sentence: ask the system, and believe it only when it is sure.
        guard words.count >= 3 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.german, .english]
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value > 0.8 else { return nil }
        return best.key == .german ? .german : .english
    }

    public static func current() -> LanguageRules { Self.for(HippoSettingsManager.shared.settings.contentLanguage) }

    public static func `for`(_ language: ContentLanguage) -> LanguageRules {
        switch language {
        case .german: return .german
        case .english: return .english
        case .mixed: return .german.merged(with: .english)
        }
    }

    private func merged(with o: LanguageRules) -> LanguageRules {
        LanguageRules(
            questionStarts: questionStarts + o.questionStarts,
            questionCues: questionCues + o.questionCues,
            stopWords: stopWords.union(o.stopWords),
            numericCues: numericCues + o.numericCues,
            numericUnits: numericUnits + o.numericUnits,
            followUpInstructionWords: followUpInstructionWords.union(o.followUpInstructionWords),
            ellipticStarts: ellipticStarts + o.ellipticStarts
        )
    }

    public static let german = LanguageRules(
        questionStarts: ["wie ", "was ", "welche", "warum ", "weshalb ", "wieso ", "wann ", "wo ", "wer ", "gibt es", "ist ", "sind ", "kann ", "können ", "muss ", "soll "],
        questionCues: ["dosierung", "therapie", "behandlung", "unterschied", "erkläre", "zusammenfassung", "ursache", "symptome", "diagnose"],
        stopWords: ["der", "die", "das", "und", "oder", "in", "im", "von", "zu", "mit", "auf", "für", "ist", "sind", "bei", "ein", "eine",
                    "einer", "einem", "den", "dem", "des", "wie", "was", "wann", "welche", "welcher", "welches", "wird", "werden", "nicht"],
        numericCues: ["dosierung", "dosis", "wie viel", "grenzwert", "dauer", "spiegel", "menge"],
        numericUnits: ["mg", "ml", "µg", "mmol", "tag", "täglich", "woche", "max", "initial", "dosis", "%"],
        followUpInstructionWords: [
            "bitte", "kurz", "kürzer", "kurze", "zusammen", "zusammenfassen", "fasse", "erkläre", "erklär", "erklären", "genauer",
            "ausführlicher", "einfacher", "nochmal", "noch", "mal", "tabelle", "liste", "stichpunkte", "beispiel", "beispiele",
            "warum", "wieso", "weshalb", "welche", "welcher", "welches", "meinst", "bedeutet", "heißt", "unterschied", "mehr",
            "details", "dazu", "davon", "darüber", "diese", "dieser", "dieses", "deine", "antwort", "quelle", "quellen", "punkt",
            "zweiten", "ersten", "dritten", "letzten", "satz", "sätzen", "wort", "wörtern", "form", "format", "mach", "mache",
            "schreibe", "schreib", "gibt", "gib", "auch", "also", "eher", "sehr", "wirklich", "genau", "richtig", "bezug", "über",
            "englisch", "deutsch", "übersetze"
        ],
        ellipticStarts: ["und ", "aber ", "bei ", "auch ", "was ist mit", "wie ist es", "wie sieht es", "und was", "oder "]
    )

    public static let english = LanguageRules(
        questionStarts: ["how ", "what ", "which", "why ", "when ", "where ", "who ", "is ", "are ", "can ", "does ", "do ", "should ", "is there"],
        questionCues: ["dose", "dosage", "treatment", "therapy", "difference", "explain", "summary", "cause", "symptoms", "diagnosis"],
        stopWords: ["the", "and", "for", "with", "of", "in", "on", "to", "a", "an", "is", "are", "be", "by", "or", "at", "as", "it",
                    "how", "what", "which", "when", "why", "does", "do", "this", "that", "not"],
        numericCues: ["dose", "dosage", "how much", "threshold", "duration", "level", "amount"],
        numericUnits: ["mg", "ml", "µg", "mmol", "daily", "per day", "week", "max", "initial", "%"],
        followUpInstructionWords: [
            "please", "short", "shorter", "summarize", "summarise", "summary", "explain", "simpler", "detail", "details", "more",
            "again", "table", "list", "bullet", "bullets", "example", "examples", "why", "which", "mean", "means", "difference",
            "this", "that", "these", "your", "answer", "source", "sources", "point", "first", "second", "third", "last",
            "sentence", "sentences", "word", "words", "format", "make", "write", "give", "also", "really", "exactly", "about",
            "german", "english", "translate"
        ],
        ellipticStarts: ["and ", "but ", "what about", "how about", "also ", "or ", "and what", "in "]
    )
}
