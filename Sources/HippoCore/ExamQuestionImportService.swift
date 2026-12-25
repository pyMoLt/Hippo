import Foundation

// MARK: - Past Exam Question Importer & Model-free Coverage Diff

public enum ExamCoverageStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case covered = "covered"
    case partial = "partial"
    case gap = "gap"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .covered: return "Abgedeckt"
        case .partial: return "Teilweise"
        case .gap: return "Lücke"
        }
    }

    public var symbol: String {
        switch self {
        case .covered: return "checkmark.seal.fill"
        case .partial: return "circle.lefthalf.filled"
        case .gap: return "exclamationmark.triangle.fill"
        }
    }
}

public struct ImportedExamQuestion: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var number: Int
    public var question: String
    public var options: [String]
    public var sourceFileName: String

    public init(
        id: String = UUID().uuidString,
        number: Int,
        question: String,
        options: [String] = [],
        sourceFileName: String = ""
    ) {
        self.id = id
        self.number = number
        self.question = question
        self.options = options
        self.sourceFileName = sourceFileName
    }
}

public struct ExamEvidenceHit: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var documentID: String
    public var documentTitle: String
    public var pageNumber: Int
    public var breadcrumb: String
    public var excerpt: String
    public var score: Double

    public init(
        id: String = UUID().uuidString,
        documentID: String,
        documentTitle: String,
        pageNumber: Int,
        breadcrumb: String,
        excerpt: String,
        score: Double
    ) {
        self.id = id
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.pageNumber = pageNumber
        self.breadcrumb = breadcrumb
        self.excerpt = excerpt
        self.score = score
    }
}

public struct ExamQuestionCoverageItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String { question.id }
    public var question: ImportedExamQuestion
    public var status: ExamCoverageStatus
    public var termOverlap: Double // 0..1 lexical overlap between question keywords and top hits
    public var topScore: Double
    public var evidence: [ExamEvidenceHit]

    public init(
        question: ImportedExamQuestion,
        status: ExamCoverageStatus,
        termOverlap: Double,
        topScore: Double,
        evidence: [ExamEvidenceHit]
    ) {
        self.question = question
        self.status = status
        self.termOverlap = termOverlap
        self.topScore = topScore
        self.evidence = evidence
    }
}

public struct ExamCoverageReport: Codable, Equatable, Sendable {
    public var sourceLabel: String
    public var items: [ExamQuestionCoverageItem]
    public var durationMs: Double

    public init(sourceLabel: String, items: [ExamQuestionCoverageItem], durationMs: Double = 0) {
        self.sourceLabel = sourceLabel
        self.items = items
        self.durationMs = durationMs
    }

    public var totalCount: Int { items.count }
    public var coveredCount: Int { items.filter { $0.status == .covered }.count }
    public var partialCount: Int { items.filter { $0.status == .partial }.count }
    public var gapCount: Int { items.filter { $0.status == .gap }.count }

    public var coveragePercent: Int {
        guard !items.isEmpty else { return 0 }
        let weighted = Double(coveredCount) + Double(partialCount) * 0.5
        return Int((weighted / Double(items.count) * 100.0).rounded())
    }
}

/// Study coverage per document, without a language model: row for the Create Dashboard Heatmap.
public struct CollectionCoverageRow: Identifiable, Equatable, Sendable {
    public var id: String { collection.id }
    public var collection: LibraryCollection
    public var totalDocuments: Int
    public var touchedDocuments: Int
    public var cardCount: Int
    public var highlightDocCount: Int
    public var untouchedDocuments: [LibraryDocument]
    /// Read in the reader / checked off by the user.
    public var readDocuments: Int
    public var learnedDocuments: Int

    public init(
        collection: LibraryCollection,
        totalDocuments: Int,
        touchedDocuments: Int,
        cardCount: Int,
        highlightDocCount: Int,
        untouchedDocuments: [LibraryDocument],
        readDocuments: Int = 0,
        learnedDocuments: Int = 0
    ) {
        self.readDocuments = readDocuments
        self.learnedDocuments = learnedDocuments
        self.collection = collection
        self.totalDocuments = totalDocuments
        self.touchedDocuments = touchedDocuments
        self.cardCount = cardCount
        self.highlightDocCount = highlightDocCount
        self.untouchedDocuments = untouchedDocuments
    }

    public var coverageRatio: Double {
        guard totalDocuments > 0 else { return 0 }
        return min(1.0, Double(touchedDocuments) / Double(totalDocuments))
    }

    public var untouchedCount: Int { max(0, totalDocuments - touchedDocuments) }
}

/// Parses past exam questions from `.txt`, `.md`, `.csv`, `.json`, or extracted PDF text
/// and runs an instant coverage diff without a language model against Hippo's hybrid/FTS/Graph index.
public enum ExamQuestionImportService {

    // MARK: - Parsers (TXT / MD / CSV / JSON / Extracted PDF Text)

    /// Loads and parses questions from a `.txt`, `.md`, `.csv`, or `.json` file on disk.
    public static func parseFile(at url: URL) throws -> [ImportedExamQuestion] {
        let ext = url.pathExtension.lowercased()
        let data = try Data(contentsOf: url)
        let name = url.lastPathComponent
        switch ext {
        case "json":
            return parseJSON(data, sourceFileName: name)
        case "csv", "tsv":
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return parseCSV(text, delimiter: ext == "tsv" ? "\t" : nil, sourceFileName: name)
        default:
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return parsePlainText(text, sourceFileName: name)
        }
    }

    /// Parses JSON arrays of strings (`["Frage 1", ...]`) or objects (`[{"question"/"frage"/"stem": "...", "options": [...]}]`).
    public static func parseJSON(_ data: Data, sourceFileName: String = "") -> [ImportedExamQuestion] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let array: [Any]
        if let arr = obj as? [Any] {
            array = arr
        } else if let dict = obj as? [String: Any],
                  let nested = (dict["questions"] ?? dict["fragen"] ?? dict["items"]) as? [Any] {
            array = nested
        } else {
            return []
        }

        var out: [ImportedExamQuestion] = []
        var seen = Set<String>()
        for entry in array {
            var qText = ""
            var opts: [String] = []
            if let s = entry as? String {
                qText = s
            } else if let d = entry as? [String: Any] {
                qText = (d["question"] as? String)
                    ?? (d["frage"] as? String)
                    ?? (d["stem"] as? String)
                    ?? (d["text"] as? String)
                    ?? ""
                if let o = d["options"] as? [String] {
                    opts = o
                } else if let o = d["antworten"] as? [String] {
                    opts = o
                }
            }
            let clean = normalizeQuestionLine(qText)
            guard clean.count >= 12 else { continue }
            let key = StudySynthesisPipeline.normalizeForQuoteMatch(clean)
            guard seen.insert(key).inserted else { continue }
            out.append(ImportedExamQuestion(
                number: out.count + 1,
                question: clean,
                options: opts,
                sourceFileName: sourceFileName
            ))
        }
        return out
    }

    /// Parses CSV/TSV files (detects `,` vs `;` vs `\t`, auto-skips header row, uses `question`/`frage`/`stem` column or column 0).
    public static func parseCSV(_ text: String, delimiter: Character? = nil, sourceFileName: String = "") -> [ImportedExamQuestion] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return [] }

        let sep: Character = delimiter ?? {
            let first = lines[0]
            let semis = first.filter { $0 == ";" }.count
            let commas = first.filter { $0 == "," }.count
            let tabs = first.filter { $0 == "\t" }.count
            if tabs > semis && tabs > commas { return "\t" }
            return semis > commas ? ";" : ","
        }()

        let parsedRows = lines.map { splitCSVRow($0, separator: sep) }
        guard let firstRow = parsedRows.first else { return [] }

        // Detect header row
        let headerKeywords = ["question", "frage", "stem", "fragentext", "aufgabe", "prompt", "text"]
        var questionCol = 0
        var startIdx = 0
        if let matchIdx = firstRow.firstIndex(where: { cell in
            headerKeywords.contains(cell.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }) {
            questionCol = matchIdx
            startIdx = 1
        } else if firstRow.first?.trimmingCharacters(in: .whitespaces).lowercased() == "nr" ||
                  firstRow.first?.trimmingCharacters(in: .whitespaces).lowercased() == "id" {
            questionCol = min(1, firstRow.count - 1)
            startIdx = 1
        }

        var out: [ImportedExamQuestion] = []
        var seen = Set<String>()
        for row in parsedRows.dropFirst(startIdx) {
            guard questionCol < row.count else { continue }
            let clean = normalizeQuestionLine(row[questionCol])
            guard clean.count >= 12 else { continue }
            let key = StudySynthesisPipeline.normalizeForQuoteMatch(clean)
            guard seen.insert(key).inserted else { continue }
            out.append(ImportedExamQuestion(
                number: out.count + 1,
                question: clean,
                options: [],
                sourceFileName: sourceFileName
            ))
        }
        return out
    }

    /// Parses numbered exam lists (`1. ...`, `Frage 2: ...`, `Q3) ...`), A–E sub-options, or paragraph/line-separated questions.
    public static func parsePlainText(_ text: String, sourceFileName: String = "") -> [ImportedExamQuestion] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        let numberedRegex = try? NSRegularExpression(pattern: #"^(?:Frage\s+|Aufgabe\s+|Q)?(\d{1,3})\s*[.):\-]\s+(.+)$"#, options: [.caseInsensitive])
        let optionRegex = try? NSRegularExpression(pattern: #"^([A-E])[.):]\s+(.+)$"#)

        var blocks: [(stem: String, options: [String])] = []
        var currentStem = ""
        var currentOptions: [String] = []
        var sawNumbered = false

        func flushCurrent() {
            let clean = normalizeQuestionLine(currentStem)
            if clean.count >= 12 {
                blocks.append((clean, currentOptions))
            }
            currentStem = ""
            currentOptions = []
        }

        for rawLine in rawLines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !currentStem.isEmpty && (!sawNumbered || !currentOptions.isEmpty) {
                    flushCurrent()
                }
                continue
            }

            let ns = line as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let m = numberedRegex?.firstMatch(in: line, range: fullRange), m.numberOfRanges >= 3 {
                sawNumbered = true
                flushCurrent()
                currentStem = ns.substring(with: m.range(at: 2))
                continue
            }

            if let m = optionRegex?.firstMatch(in: line, range: fullRange), m.numberOfRanges >= 3, !currentStem.isEmpty {
                let letter = ns.substring(with: m.range(at: 1))
                let body = ns.substring(with: m.range(at: 2))
                currentOptions.append("\(letter) \(body)")
                continue
            }

            // Bullet-separated question line (`- Was ist ...?`)
            if (line.hasPrefix("- ") || line.hasPrefix("• ") || line.hasPrefix("* ")) && currentOptions.isEmpty {
                let body = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if body.count >= 12 {
                    flushCurrent()
                    currentStem = body
                    continue
                }
            }

            // Standalone question line ending with `?` when no numbered blocks detected
            if !sawNumbered && !currentStem.isEmpty && currentStem.hasSuffix("?") && currentOptions.isEmpty {
                flushCurrent()
                currentStem = line
                continue
            }

            if currentStem.isEmpty {
                currentStem = line
            } else if currentOptions.isEmpty {
                currentStem += " " + line
            } else {
                currentOptions[currentOptions.count - 1] += " " + line
            }
        }
        flushCurrent()

        var out: [ImportedExamQuestion] = []
        var seen = Set<String>()
        for b in blocks {
            let key = StudySynthesisPipeline.normalizeForQuoteMatch(b.stem)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            out.append(ImportedExamQuestion(
                number: out.count + 1,
                question: b.stem,
                options: b.options,
                sourceFileName: sourceFileName
            ))
        }
        return out
    }

    // MARK: - Model-free Coverage Matcher

    /// Evaluates each imported exam question against Hippo's local index (0 LLM calls).
    public static func analyzeCoverage(
        questions: [ImportedExamQuestion],
        sourceLabel: String,
        search: @Sendable (_ query: String) async -> [SearchResultItem]
    ) async -> ExamCoverageReport {
        let started = Date()
        var items: [ExamQuestionCoverageItem] = []
        items.reserveCapacity(questions.count)

        for q in questions {
            let queryText = ([q.question] + q.options.prefix(3)).joined(separator: " ")
            let hits = await search(String(queryText.prefix(420)))
            let evaluated = classifyQuestion(q, hits: hits)
            items.append(evaluated)
        }

        return ExamCoverageReport(
            sourceLabel: sourceLabel,
            items: items,
            durationMs: Date().timeIntervalSince(started) * 1000.0
        )
    }

    /// Pure deterministic classifier: combines top retrieval score + domain keyword overlap in the top hits.
    public static func classifyQuestion(
        _ question: ImportedExamQuestion,
        hits: [SearchResultItem]
    ) -> ExamQuestionCoverageItem {
        let topHits = Array(hits.prefix(3))
        let evidence = topHits.prefix(2).map { hit in
            ExamEvidenceHit(
                id: hit.chunkID,
                documentID: hit.documentID,
                documentTitle: HippoTextSanitizer.displayTitle(hit.documentTitle),
                pageNumber: hit.pageNumber,
                breadcrumb: hit.breadcrumb,
                excerpt: String(HippoTextSanitizer.cleanText(hit.matchedContent).prefix(220)),
                score: hit.score
            )
        }

        guard let best = topHits.first else {
            return ExamQuestionCoverageItem(
                question: question,
                status: .gap,
                termOverlap: 0,
                topScore: 0,
                evidence: []
            )
        }

        let qTokens = extractDomainKeywords(question.question)
        let combinedHitText = topHits.map { "\($0.documentTitle) \($0.breadcrumb) \($0.matchedContent)" }.joined(separator: " ")
        let hitNorm = StudySynthesisPipeline.normalizeForQuoteMatch(combinedHitText)
        let hitTokens = Set(hitNorm.split(separator: " ").map(String.init))

        let overlap: Double
        if qTokens.isEmpty {
            overlap = best.score >= 0.45 ? 0.6 : 0.2
        } else {
            let matched = qTokens.filter { tok in
                hitTokens.contains(tok) || (tok.count >= 6 && hitNorm.contains(String(tok.prefix(6))))
            }.count
            overlap = Double(matched) / Double(qTokens.count)
        }

        let status: ExamCoverageStatus
        if (overlap >= 0.55 && best.score >= 0.015) || (overlap >= 0.72) {
            status = .covered
        } else if overlap >= 0.25 && best.score >= 0.008 {
            status = .partial
        } else {
            status = .gap
        }

        return ExamQuestionCoverageItem(
            question: question,
            status: status,
            termOverlap: overlap,
            topScore: best.score,
            evidence: evidence
        )
    }

    // MARK: - Model-free Study Coverage Heatmap Builder

    public static func buildCoverageHeatmap(
        collections: [LibraryCollection],
        documents: [LibraryDocument],
        cards: [StudyCard],
        highlights: [(documentID: String, collectionID: String)],
        mistakes: [StudyMistakeEntry],
        progress: [String: DocumentProgress] = [:]
    ) -> [CollectionCoverageRow] {
        let docsByCol = Dictionary(grouping: documents, by: \.collectionID)
        let cardsByCol = Dictionary(grouping: cards, by: \.collectionID)

        var touchedDocIDs = Set<String>()
        for c in cards where !c.documentID.isEmpty { touchedDocIDs.insert(c.documentID) }
        var highlightDocIDsByCol: [String: Set<String>] = [:]
        for h in highlights where !h.documentID.isEmpty {
            touchedDocIDs.insert(h.documentID)
            highlightDocIDsByCol[h.collectionID, default: []].insert(h.documentID)
        }
        for m in mistakes where !m.documentID.isEmpty { touchedDocIDs.insert(m.documentID) }
        for p in progress.values where p.status != .unread { touchedDocIDs.insert(p.documentID) }

        return collections.compactMap { col -> CollectionCoverageRow? in
            let colDocs = docsByCol[col.id] ?? []
            guard !colDocs.isEmpty else { return nil }
            let untouched = colDocs.filter { !touchedDocIDs.contains($0.id) }
            let touched = colDocs.count - untouched.count
            return CollectionCoverageRow(
                collection: col,
                totalDocuments: colDocs.count,
                touchedDocuments: touched,
                cardCount: cardsByCol[col.id]?.count ?? 0,
                highlightDocCount: highlightDocIDsByCol[col.id]?.count ?? 0,
                untouchedDocuments: untouched,
                readDocuments: colDocs.filter { progress[$0.id]?.status == .read }.count,
                learnedDocuments: colDocs.filter { progress[$0.id]?.isLearned == true }.count
            )
        }
        .sorted { a, b in
            // Surface collections with the most untouched study gaps first
            if a.untouchedCount != b.untouchedCount { return a.untouchedCount > b.untouchedCount }
            return a.totalDocuments > b.totalDocuments
        }
    }

    // MARK: - Private Helpers

    private static func normalizeQuestionLine(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitCSVRow(_ line: String, separator: Character) -> [String] {
        var cols: [String] = []
        var cur = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == separator && !inQuotes {
                cols.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        cols.append(cur.trimmingCharacters(in: .whitespaces))
        return cols
    }

    private static func extractDomainKeywords(_ text: String) -> [String] {
        let stop: Set<String> = [
            "welche", "welcher", "welches", "welchem", "welchen", "aussage", "aussagen",
            "trifft", "treffen", "richtig", "falsch", "nicht", "am", "ehesten", "besten",
            "typisch", "typischerweise", "patient", "patientin", "jährigen", "jährige",
            "stellt", "sich", "vor", "wird", "werden", "kann", "können", "sollte", "muss",
            "beim", "beim", "eine", "einer", "eines", "einem", "einen", "oder", "und",
            "der", "die", "das", "den", "dem", "des", "mit", "von", "für", "bei", "aus",
            "nach", "über", "unter", "durch", "sind", "ist", "war", "hat", "haben",
            "what", "which", "following", "most", "likely", "true", "false", "except",
            "patient", "presents", "with", "from", "that", "this", "does", "best",
        ]
        let norm = StudySynthesisPipeline.normalizeForQuoteMatch(text)
        var seen = Set<String>()
        var out: [String] = []
        for raw in norm.split(separator: " ").map(String.init) {
            guard raw.count >= 4, !stop.contains(raw), seen.insert(raw).inserted else { continue }
            out.append(raw)
        }
        return out
    }
}
