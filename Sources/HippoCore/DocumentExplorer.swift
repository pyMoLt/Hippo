import Foundation

/// Work with one long document: what stands for the whole text or a chapter, which chapter a question means, and the
/// ranking for files that are not in the library. No language model.
public enum DocumentExplorer {
    public struct Passage: Equatable, Identifiable, Sendable {
        public var id: String
        public var page: Int
        /// "Titel > Kapitel > Abschnitt"
        public var breadcrumb: String
        public var text: String

        public init(id: String, page: Int, breadcrumb: String, text: String) {
            self.id = id
            self.page = page
            self.breadcrumb = breadcrumb
            self.text = text
        }

        /// Chapter below the title of the document; "" for "Seite 12".
        public var chapter: String {
            let parts = breadcrumb.components(separatedBy: " > ").dropFirst()
            let name = HippoTextSanitizer.displayTitle(parts.first ?? "")
            return name.range(of: #"^(Seite|Page|S\.|Folie)\s*\d+$"#, options: .regularExpression) == nil ? name : ""
        }
    }

    // MARK: Passages

    public static func passages(db: HippoDatabase, documentID: String) throws -> [Passage] {
        try db.listChunks(documentID: documentID).map { Passage(id: $0.id, page: $0.pageNumber, breadcrumb: $0.breadcrumb, text: HippoTextSanitizer.cleanText($0.content)) }
    }

    /// Passages of a file that is not in the library.
    public static func passages(pages: [String], documentID: String, title: String) -> [Passage] {
        pages.enumerated().flatMap { i, page in
            ReaderContextBuilder.windowsOfText(HippoTextSanitizer.cleanText(page)).enumerated().map { part, text in
                Passage(id: "reader:\(documentID):\(i + 1):part\(part)", page: i + 1, breadcrumb: title, text: text)
            }
        }
    }

    /// Stored vectors of a document, by passage.
    public static func vectors(db: HippoDatabase, documentID: String) -> [String: [Float]] {
        guard let index = try? db.vectorIndex(for: db.activeVectorSpace()) else { return [:] }
        var found: [String: [Float]] = [:]
        for row in 0..<index.count where index.documentID(ofRow: row) == documentID { found[index.chunkIDs[row]] = index.vector(ofRow: row) }
        return found
    }

    // MARK: Overview

    /// Everything when it fits, else one passage for each equally long part of the text: the one closest to what its part
    /// is about. So the end of a long script counts as much as its beginning.
    public static func overview(_ passages: [Passage], vectors: [String: [Float]], limit: Int = 24, budget: Int = 22_000) -> [Passage] {
        let total = passages.reduce(0) { $0 + $1.text.count }
        guard total > budget || passages.count > limit + limit / 2 else { return passages }
        let partLength = Double(total) / Double(limit)
        var parts: [[Passage]] = Array(repeating: [], count: limit), position = 0
        for passage in passages {
            parts[min(limit - 1, Int(Double(position) / partLength))].append(passage)
            position += passage.text.count
        }
        return parts.compactMap { part -> Passage? in
            let readable = part.filter { $0.text.filter(\.isLetter).count >= 120 }
            guard var best = central(readable.isEmpty ? part : readable, vectors: vectors) else { return nil }
            best.text = ReaderContextBuilder.clip(best.text, to: max(200, budget / limit))
            return best
        }
    }

    /// Passages that stand for several documents, for study material without a topic. With more documents than `limit`
    /// every n-th one is asked.
    public static func overview(db: HippoDatabase, documentIDs: [String], limit: Int) -> [SearchResultItem] {
        guard !documentIDs.isEmpty, limit > 0 else { return [] }
        let step = max(1, Double(documentIDs.count) / Double(limit))
        let asked = stride(from: 0, to: Double(documentIDs.count), by: step).prefix(limit).map { documentIDs[Int($0)] }
        var chosen: [String] = []
        for (i, id) in asked.enumerated() {
            let share = (limit - chosen.count) / (asked.count - i)
            guard share > 0, let passages = try? passages(db: db, documentID: id), !passages.isEmpty else { continue }
            // One more than needed: the first part of a script is its title and table of contents.
            let parts = overview(passages, vectors: vectors(db: db, documentID: id), limit: share + 1, budget: 0)
            chosen += (parts.count > share ? Array(parts.suffix(share)) : parts).map(\.id)
        }
        return (try? db.materializeSearchResults(rankedChunks: chosen.map { ($0, 1) }, contextChunks: 1, includeFigures: false)) ?? []
    }

    /// Passage whose vector is closest to the mean of all; without vectors the longest one.
    private static func central(_ passages: [Passage], vectors: [String: [Float]]) -> Passage? {
        let known = passages.compactMap { passage in vectors[passage.id].map { (passage, $0) } }
        guard known.count > 2, let dimension = known.first?.1.count else { return passages.max { $0.text.count < $1.text.count } }
        var mean = [Float](repeating: 0, count: dimension)
        for (_, vector) in known where vector.count == dimension { for i in 0..<dimension { mean[i] += vector[i] } }
        func closeness(_ v: [Float]) -> Float { zip(v, mean).reduce(0) { $0 + $1.0 * $1.1 } }
        return known.max { closeness($0.1) < closeness($1.1) }?.0
    }

    /// Passages for a long text about `hits`: these and what stands right before and after them, in reading order.
    /// Without hits the overview.
    public static func pick(_ passages: [Passage], around hits: [String], vectors: @autoclosure () -> [String: [Float]], budget: Int) -> [Passage] {
        guard passages.reduce(0, { $0 + $1.text.count }) > budget else { return passages }
        let position = Dictionary(passages.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let places = hits.compactMap { position[$0] }
        guard !places.isEmpty else { return overview(passages, vectors: vectors(), limit: max(8, budget / 900), budget: budget) }
        var chosen = Set<Int>(), length = 0
        for distance in 0...3 {
            for place in places {
                for i in Set([place - distance, place + distance]) where passages.indices.contains(i) && !chosen.contains(i) {
                    guard length + passages[i].text.count <= budget else { continue }
                    chosen.insert(i)
                    length += passages[i].text.count
                }
            }
        }
        return chosen.sorted().map { passages[$0] }
    }

    // MARK: Chapters

    /// Passages of a chapter, up to the next one of the same or a higher level.
    public static func passages(of chapter: TOCItem, in passages: [Passage], outline: [TOCItem]) -> [Passage] {
        let next = outline.firstIndex(of: chapter).flatMap { i in outline[(i + 1)...].first { $0.level <= chapter.level } }
        let title = chapter.title.lowercased()
        return passages.filter { passage in
            guard passage.page >= chapter.pageNumber else { return false }
            guard let next else { return true }
            // Both chapters can share a page.
            return passage.page < next.pageNumber || (passage.page == next.pageNumber && passage.breadcrumb.lowercased().contains(title))
        }
    }

    private static let chapterWish = #"(?i)\b(fass|fasse|zusammenfass\w*|kapitel|abschnitt|überblick|kernpunkte|prüfungsfragen|summari\w+|chapter|section|overview)\b"#

    /// Chapter a question names: "Fasse das Kapitel Thanatologie zusammen".
    public static func chapter(namedIn question: String, outline: [TOCItem]) -> TOCItem? {
        guard question.range(of: chapterWish, options: .regularExpression) != nil else { return nil }
        let asked = StudySynthesisPipeline.normalizeForQuoteMatch(question)
        return outline.map { ($0, StudySynthesisPipeline.normalizeForQuoteMatch($0.title)) }
            .filter { $0.1.count >= 5 && asked.contains($0.1) }
            .max { ($0.1.count, $1.0.level) < ($1.1.count, $0.0.level) }?.0
    }

    /// Words that ask about a text as a whole and name no subject.
    private static let wholeWords: Set<String> = Set("""
        dokument dokuments dokumente skript skripts buch buches text textes datei vorlesung aufnahme präsentation folien seiten kapitel inhalt inhalte
        punkte punkten kernpunkte kernaussagen hauptaussagen aussagen themen hauptthemen thema fakten zahlen grenzwerte werte überblick übersicht
        zusammenfassung zusammen fasse fass fassen zusammenfassen gesamt gesamte gesamten ganze ganzen ganzes wichtig wichtige wichtigen wichtigste
        wichtigsten prüfungsrelevant relevant relevante klausur prüfung prüfungsfragen fragen kennen wissen lernen merken verwechselt verwechseln häufig
        häufigsten worum geht welche welcher welches was wird werden hier dieses diesem diese dieser muss müssen sollte soll kann können sind stehen steht
        drei fünf zehn stichpunkte stichpunkten stichworte kurz gib gibt mach mache erstelle nenne liste sage erkläre alle alles davon daraus darin nach mich
        über einen eine einem einer auch noch bitte
        document script book text lecture chapter content contents points main topics facts numbers values overview summary summarize summarise whole entire
        important most exam relevant questions know learn confused often about what which this that does should need there with from give make list
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// "Worum geht es?", "Fasse das Skript in 10 Punkten zusammen": a search for such words finds nothing useful, the
    /// answer needs passages from the whole document.
    public static func asksAboutWhole(_ question: String) -> Bool {
        let words = question.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 4 }
        return words.allSatisfy(wholeWords.contains)
    }

    /// "Welche Grenzwerte muss ich kennen?": the answer stands where the numbers are, whatever the words around them.
    public static func asksForNumbers(_ question: String) -> Bool {
        question.range(of: #"(?i)\b(zahlen|zahlenwerte|grenzwerte?n?|normwerte?n?|normalwerte?n?|referenzwerte?n?|richtwerte?n?|laborwerte?n?|zielwerte?n?|schwellenwerte?n?|cut-?offs?|dosis|dosen|dosierung(en)?|prozent(e|zahlen)?|häufigkeit(en)?|numbers|figures|thresholds?|limits|dos(e|es|age|ages)|values|percentages?)\b"#,
                       options: .regularExpression) != nil
    }

    private static let measured = try! NSRegularExpression(
        pattern: #"\d(?:[\d.,\s–-]*\d)?\s*(?:%|‰|°C|(?:[µmnkd]?g|[µmd]?l|mmol|[µnp]mol|mval|IE|I\.E\.|U|kU|mmHg|kPa|cmH2O|[cm]?m|[µn]m|ms|s|min|h|Hz|SSW|Jahre?n?|Monate?n?|Wochen?|Tage?n?|Stunden?|Minuten?|Punkte?|/\s*(?:min|[µn]l|h))(?:\s*/\s*[\p{L}µ²³0-9]+)?(?![\p{L}]))"#)

    /// Numbers with a unit in a text.
    static func measuredValues(in text: String) -> Int { measured.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) }

    /// From passages ordered by how well they fit a question about numbers, those that also contain some, in the order of the document.
    public static func richInNumbers<T>(_ ranked: [T], limit: Int, text: (T) -> String, page: (T) -> Int) -> [T] {
        let count = Double(max(1, ranked.count))
        return ranked.enumerated()
            .map { (item: $0.element, score: 1 - Double($0.offset) / count + 1.2 * min(1, Double(measuredValues(in: text($0.element))) / 5)) }
            .sorted { $0.score > $1.score }.prefix(limit).map(\.item).sorted { page($0) < page($1) }
    }

    /// "Was steht dazu in meinen anderen Unterlagen?" only makes sense together with the open page.
    public static func refersToPlace(_ question: String) -> Bool {
        asksAboutWhole(question) || question.range(
            of: #"(?i)\b(hier|dies(e[mnrs]?)?|dazu|davon|dafür|darüber|dabei|daran|daraus|damit|widerspricht|seite|stelle|abbildung|this|here|that|these|page|contradicts?)\b"#,
            options: .regularExpression) != nil
    }

    /// "Und was steht dazu in den anderen?" right after another question means that question, not the page. A page turned
    /// in between, "hier" or "diese Seite" mean the page, and "das ganze Skript" means the text.
    public static func continuesConversation(_ question: String, previousPage: Int?, page: Int) -> Bool {
        guard previousPage == page, refersToPlace(question) else { return false }
        return question.range(of: #"(?i)\b(hier|here|seite|page|stelle|abschnitt|kapitel|abbildung|tabelle|dokument|skript|buch|text|datei|vorlesung|aufnahme|fasse?|überblick|übersicht|themen|worum|document|script|book|summari\w+|overview|topics)\b|zusammenfass"#,
                              options: .regularExpression) == nil
    }

    /// Chapters with pages as a text the model can cite; the levels that still fit.
    public static func outlineText(_ outline: [TOCItem], limit: Int = 60) -> String {
        guard outline.count >= 2 else { return "" }
        let deepest = (1...6).last { level in outline.filter { $0.level <= level }.count <= limit } ?? 1
        return outline.filter { $0.level <= max(deepest, outline.map(\.level).min() ?? 1) }.prefix(limit)
            .map { String(repeating: "  ", count: max(0, $0.level - 1)) + "- \($0.title) (S. \($0.pageNumber))" }.joined(separator: "\n")
    }

    // MARK: Search

    /// Order of a file without an index: by meaning when `queryVector` is there, joined with the words of the question.
    public static func rank(_ passages: [Passage], query: String, queryVector: [Float]?, vectors: [[Float]], limit: Int) -> [Passage] {
        let byWords = ReaderContextBuilder.wordScores(passages.map(\.text), query: query)
        var score = [Double](repeating: 0, count: passages.count)
        for (rank, i) in byWords.indices.filter({ byWords[$0] > 0 }).sorted(by: { byWords[$0] > byWords[$1] }).prefix(60).enumerated() { score[i] += 1 / Double(60 + rank) }
        if let queryVector, vectors.count == passages.count {
            let similar = vectors.map { zip($0, queryVector).reduce(Float(0)) { $0 + $1.0 * $1.1 } }
            for (rank, i) in similar.indices.sorted(by: { similar[$0] > similar[$1] }).prefix(60).enumerated() { score[i] += 1.4 / Double(60 + rank) }
        }
        return score.indices.filter { score[$0] > 0 }.sorted { (score[$0], $1) > (score[$1], $0) }.prefix(limit).map { passages[$0] }
    }

    /// The part of a passage that answers a query best, for a list of hits.
    public static func excerpt(_ text: String, query: String, limit: Int = 170) -> String {
        let clean = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard clean.count > limit else { return clean }
        // The beginnings of the words: "wegdrückbare" also means "Wegdrückbarkeit".
        func stems(_ text: String) -> Set<Substring> { Set(ReaderContextBuilder.searchWords(text).map { $0.prefix(7) }) }
        let words = Set(stems(query).filter { !wholeWords.contains(String($0)) })
        var best = (start: clean.startIndex, count: 0), start = clean.startIndex
        func matches(_ end: String.Index) -> Int { stems(String(clean[start..<end])).intersection(words).count }
        // Every sentence that says something about the query is a possible beginning.
        while start < clean.endIndex {
            let next = clean.range(of: #"[.;:!?•]\s+"#, options: .regularExpression, range: start..<clean.endIndex)?.upperBound
            if matches(next ?? clean.endIndex) > 0 {
                let count = matches(clean.index(start, offsetBy: limit, limitedBy: clean.endIndex) ?? clean.endIndex)
                if count > best.count { best = (start, count) }
            }
            guard let next else { break }
            start = next
        }
        return (best.start == clean.startIndex ? "" : "…") + ReaderContextBuilder.clip(String(clean[best.start...]), to: limit)
    }
}

extension ReaderContextBuilder {
    /// Sources of an answer from passages of the open document; the numbers follow the reading order.
    public static func sources(_ passages: [DocumentExplorer.Passage], of place: Passage, outline: String = "") -> [SearchResultItem] {
        var items: [SearchResultItem] = []
        if !outline.isEmpty {
            var whole = place
            (whole.section, whole.timestamp) = ("Gliederung", nil)
            items.append(source(whole, id: "reader:\(place.documentID):1:outline", page: 1, text: outline, rank: 1))
        }
        return items + passages.enumerated().map { i, passage in
            var item = source(place, id: passage.id, page: passage.page, text: passage.text, rank: items.count + i + 1)
            item.breadcrumb = passage.breadcrumb
            return item
        }
    }
}
