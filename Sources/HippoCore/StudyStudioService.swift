import CryptoKit
import Foundation

// MARK: - Structured Models

public struct MCQuestion: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var stem: String
    public var options: [String] // A..E
    public var correctIndex: Int
    public var explanation: String
    public var sourceDocumentID: String
    public var sourceTitle: String
    public var pageNumber: Int
    /// Number of the main source `[n]` in the artifact's list; 0 when unknown.
    public var citationIndex: Int

    public init(
        id: String = UUID().uuidString,
        stem: String,
        options: [String],
        correctIndex: Int,
        explanation: String,
        sourceDocumentID: String = "",
        sourceTitle: String = "",
        pageNumber: Int = 1,
        citationIndex: Int = 0
    ) {
        self.id = id
        self.stem = stem
        self.options = options
        self.correctIndex = max(0, min(max(0, options.count - 1), correctIndex))
        self.explanation = explanation
        self.sourceDocumentID = sourceDocumentID
        self.sourceTitle = sourceTitle
        self.pageNumber = pageNumber
        self.citationIndex = citationIndex
    }

    public static func letter(_ index: Int) -> String { String(Array("ABCDEFGH")[min(max(0, index), 7)]) }

    /// The explanation for places that show neither the answers nor the sources (cards, mistake log): letters become the
    /// wording of the answer, `[3]` goes.
    public var standaloneExplanation: String {
        let named = StudyStudioService.rewritingLetters(in: explanation) { letter in
            guard let index = Array("ABCDEFGH").firstIndex(of: letter), options.indices.contains(index) else { return String(letter) }
            return "„\(options[index].trimmingCharacters(in: CharacterSet(charactersIn: ". ")))“"
        } ?? explanation
        return CitationIndexing.rewrite(named) { _ in "" }
            .replacingOccurrences(of: #" +(?=[.,;:!?)])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

public struct ClinicalCaseStep: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var stageTitle: String
    public var prompt: String
    public var question: String
    public var idealAnswer: String
    public var keyPoints: [String]

    public init(
        id: String = UUID().uuidString,
        stageTitle: String,
        prompt: String,
        question: String,
        idealAnswer: String,
        keyPoints: [String] = []
    ) {
        self.id = id
        self.stageTitle = stageTitle
        self.prompt = prompt
        self.question = question
        self.idealAnswer = idealAnswer
        self.keyPoints = keyPoints
    }
}

public struct ClinicalCase: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var vignette: String
    public var steps: [ClinicalCaseStep]
    public var takeHome: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        vignette: String,
        steps: [ClinicalCaseStep],
        takeHome: String
    ) {
        self.id = id
        self.title = title
        self.vignette = vignette
        self.steps = steps
        self.takeHome = takeHome
    }
}

public struct FeynmanEvaluation: Codable, Equatable, Sendable {
    public var score: Int // 0..100
    public var correct: [String]
    public var missing: [String]
    public var contradictions: [String]
    public var summary: String
    public var followUpQuestion: String

    public init(
        score: Int,
        correct: [String],
        missing: [String],
        contradictions: [String],
        summary: String,
        followUpQuestion: String
    ) {
        self.score = max(0, min(100, score))
        self.correct = correct
        self.missing = missing
        self.contradictions = contradictions
        self.summary = summary
        self.followUpQuestion = followUpQuestion
    }
}

extension LexiconEntry {
    public var typeName: String {
        switch entityType {
        case "condition": return "Krankheitsbild"
        case "procedure": return "Verfahren"
        case "drug": return "Wirkstoff"
        case "lab": return "Laborwert"
        default: return "Begriff"
        }
    }
}

public struct LexiconEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var term: String
    public var entityType: String
    public var docFreq: Int
    public var sampleDocumentID: String
    public var sampleTitle: String
    public var samplePage: Int
    public var sampleExcerpt: String
    public var relatedTerms: [String]

    public init(
        id: String,
        term: String,
        entityType: String,
        docFreq: Int,
        sampleDocumentID: String,
        sampleTitle: String,
        samplePage: Int,
        sampleExcerpt: String,
        relatedTerms: [String] = []
    ) {
        self.id = id
        self.term = term
        self.entityType = entityType
        self.docFreq = docFreq
        self.sampleDocumentID = sampleDocumentID
        self.sampleTitle = sampleTitle
        self.samplePage = samplePage
        self.sampleExcerpt = sampleExcerpt
        self.relatedTerms = relatedTerms
    }
}

public struct MindMapNode: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var subtitle: String
    public var level: Int // 0=root, 1=branch, 2=leaf
    public var parentID: String?
    public var documentID: String
    public var pageNumber: Int
    /// Number of the source in the artifact's list.
    public var citationIndex: Int?

    public init(
        id: String = UUID().uuidString,
        label: String,
        subtitle: String = "",
        level: Int,
        parentID: String? = nil,
        documentID: String = "",
        pageNumber: Int = 1
    ) {
        self.id = id
        self.label = label
        self.subtitle = subtitle
        self.level = level
        self.parentID = parentID
        self.documentID = documentID
        self.pageNumber = pageNumber
    }
}

public struct MindMapGraph: Codable, Equatable, Sendable {
    public var title: String
    public var nodes: [MindMapNode]

    public init(title: String, nodes: [MindMapNode]) {
        self.title = title
        self.nodes = nodes
    }

    /// Nested list with the numbers of the sources.
    public func toMarkdown() -> String {
        func lines(below parent: String, depth: Int) -> [String] {
            nodes.filter { $0.parentID == parent }.flatMap { node in
                [String(repeating: "  ", count: depth) + "- " + node.label + (node.citationIndex.map { " [\($0)]" } ?? "")]
                    + lines(below: node.id, depth: depth + 1)
            }
        }
        guard let root = nodes.first(where: { $0.level == 0 }) else { return "# \(title)" }
        return (["# \(title)", ""] + lines(below: root.id, depth: 0)).joined(separator: "\n")
    }
}

public enum PodcastStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case briefing = "briefing"
    case deepDive = "deep_dive"
    case examDrill = "exam_drill"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .briefing: return "Kompakt-Briefing"
        case .deepDive: return "2-Sprecher-Deep-Dive"
        case .examDrill: return "Prüfungs-Abfrage"
        }
    }

    public var subtitle: String {
        switch self {
        case .briefing: return "3–5 Min. prägnante Zusammenfassung der wichtigsten Fakten"
        case .deepDive: return "Lebhafter Dialog zwischen zwei Hosts mit Quellenbezug"
        case .examDrill: return "Frage-Antwort-Runde zu häufigen Prüfungsfallen"
        }
    }
}

public struct PodcastTurn: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var speaker: String // "Host A" | "Host B"
    public var section: String
    public var text: String
    public var citationIndices: [Int]

    public init(
        id: String = UUID().uuidString,
        speaker: String,
        section: String = "",
        text: String,
        citationIndices: [Int] = []
    ) {
        self.id = id
        self.speaker = speaker
        self.section = section
        self.text = text
        self.citationIndices = citationIndices
    }
}

public struct PodcastScript: Codable, Equatable, Sendable {
    public var title: String
    public var style: PodcastStyle
    public var turns: [PodcastTurn]

    public init(title: String, style: PodcastStyle, turns: [PodcastTurn]) {
        self.title = title
        self.style = style
        self.turns = turns
    }

    public func toMarkdown() -> String {
        var lines = ["# \(title)", "", "_Stil: \(style.displayName)_", ""]
        var lastSection = ""
        for turn in turns {
            if !turn.section.isEmpty && turn.section != lastSection {
                lines.append("## \(turn.section)")
                lines.append("")
                lastSection = turn.section
            }
            let cites = turn.citationIndices.isEmpty ? "" : " " + turn.citationIndices.map { "[\($0)]" }.joined()
            lines.append("**\(turn.speaker):** \(turn.text)\(cites)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    public func toPlainScript() -> String {
        turns.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n\n")
    }
}

// MARK: - Study Studio Service

public enum StudyStudioService {

    /// A passage with its number `[n]` in the artifact's source list. Work split into batches keeps these numbers, so a
    /// reference means the same source everywhere.
    public struct NumberedSource: Sendable {
        public let number: Int
        public let hit: SearchResultItem

        public init(number: Int, hit: SearchResultItem) {
            self.number = number
            self.hit = hit
        }

        public var anchor: SourceAnchor { SourceAnchor(hit: hit, index: number) }
    }

    public static func numbered(_ items: [SearchResultItem]) -> [NumberedSource] {
        items.enumerated().map { NumberedSource(number: $0.offset + 1, hit: $0.element) }
    }

    /// Builds a grounded context block `[1] ...` from search hits for any study generation prompt.
    public static func formatSources(_ items: [SearchResultItem], maxChars: Int = 14_000) -> String {
        formatNumberedSources(numbered(items), maxChars: maxChars).text
    }

    /// `used`: the sources that fit into the budget and are therefore visible to the model.
    public static func formatNumberedSources(_ items: [NumberedSource], maxChars: Int = 14_000) -> (text: String, used: [NumberedSource]) {
        var parts: [String] = []
        var used: [NumberedSource] = []
        var total = 0
        for item in items {
            let title = HippoTextSanitizer.displayTitle(item.hit.documentTitle)
            let body = HippoTextSanitizer.cleanText(item.hit.matchedContent)
            let block = "[\(item.number)] \(title), S. \(item.hit.pageNumber) (\(item.hit.breadcrumb))\n\(body)"
            if total + block.count > maxChars && !parts.isEmpty { break }
            parts.append(block)
            used.append(item)
            total += block.count
        }
        return (parts.joined(separator: "\n\n---\n\n"), used)
    }

    /// Optional emphasis the user typed next to the topic ("Prüfungsfallen", "Nebenwirkungen").
    public static func focusInstruction(_ focus: String) -> String {
        let trimmed = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return "\n\nSchwerpunkt des Nutzers (bevorzugt berücksichtigen, aber nur soweit die Quellen es hergeben): \(trimmed.prefix(400))"
    }

    /// Calls Hippo's configured LLM provider (server, Apple Intelligence, or Core AI) and collects the full text.
    public static func completeStudyPrompt(
        system: String,
        user: String,
        settings: HippoSettings,
        maxTokens: Int = 2200
    ) async throws -> String {
        let isEnglish = settings.answerLanguage.resolved(for: "") == .english
        let language = isEnglish
            ? "\n\nWrite all text for the reader in English, headings and labels included, and keep the requested format and JSON keys unchanged."
            : ""
        let text = try await HippoLLMService.shared.complete(
            task: .create,
            system: system + language,
            prompt: user,
            settings: settings,
            maxTokens: maxTokens
        )
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw NSError(domain: "HippoStudy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Das Sprachmodell hat keine Antwort zurückgegeben.".localizedText()])
        }
        return isEnglish ? StudyTextFinisher.withEnglishLabels(trimmed) : trimmed
    }

    /// Asks for a structured answer and reads it. A local model now and then loses the thread in a long one, so an unusable
    /// answer is asked for a second time. `raw` is the last answer, for callers that can show plain text.
    static func structuredAnswer<T>(_ ask: () async throws -> String, parse: (String) -> T?) async throws -> (value: T?, raw: String) {
        let first = try await ask()
        if let value = parse(first) { return (value, first) }
        try Task.checkCancellation()
        let second = try await ask()
        return (parse(second), second)
    }

    // MARK: Study Sheets / Tables / Dosage Cheat Sheet / Source Diff (Type-Separated)

    public enum SourceBucket: String, Equatable, Sendable {
        case lecture
        case textbook
    }

    public struct SeparatedDiffSources: Equatable, Sendable {
        public var lecture: [SearchResultItem]
        public var textbook: [SearchResultItem]
        public var fellBackToDocSplit: Bool

        public init(lecture: [SearchResultItem], textbook: [SearchResultItem], fellBackToDocSplit: Bool = false) {
            self.lecture = lecture
            self.textbook = textbook
            self.fellBackToDocSplit = fellBackToDocSplit
        }
    }

    /// Deterministically classifies a source document as Lecture/Slides/Script vs. Textbook/Guideline/Paper.
    /// The kind Hippo has recognised decides; names only where it says nothing.
    public static func classifySourceBucket(title: String, breadcrumb: String, filePath: String = "", kind: DocumentKind? = nil) -> SourceBucket {
        if kind == .book { return .textbook }
        if kind == .slides || kind == .recording { return .lecture }
        let hay = "\(title) \(breadcrumb) \(filePath)".lowercased()
        let lectureHints = [
            "vorlesung", "vl_", "vl ", " vl", "folien", "folie", "skript", "script",
            "seminar", "präsentation", "praesentation", "slides", "mitschrift",
            "transkript", ".pptx", ".key", ".m4a", ".mp3", ".wav", "dozent", "kurs"
        ]
        let textbookHints = [
            "lehrbuch", "buch", "leitlinie", "guideline", "viamedici", "amboss",
            "kompendium", "atlas", "handbuch", "paper", "review", "journal",
            "awmf", "s3-", "s2k-", "chapter", "kapitel", "harrison", "herold", "dual"
        ]
        let lScore = lectureHints.reduce(0) { $0 + (hay.contains($1) ? 1 : 0) }
        let tScore = textbookHints.reduce(0) { $0 + (hay.contains($1) ? 1 : 0) }
        if lScore > tScore { return .lecture }
        if tScore > lScore { return .textbook }
        // Tie-break: slide/page numbers without chapter structure default to lecture when short title, else textbook
        return hay.contains("vl") ? .lecture : .textbook
    }

    /// Splits retrieved passages into `[V1..V6]` (lecture/script) and `[L1..L6]` (textbook/guideline).
    public static func separateSourcesForDiff(
        passages: [SearchResultItem],
        db: HippoDatabase? = nil,
        scope: ScopeFilter = ScopeFilter()
    ) -> SeparatedDiffSources {
        var filePathsByDoc: [String: String] = [:], kindsByDoc: [String: DocumentKind] = [:]
        if let db, let docs = try? db.listDocuments() {
            for d in docs { (filePathsByDoc[d.id], kindsByDoc[d.id]) = (d.filePath, d.documentKind) }
        }
        var lecture: [SearchResultItem] = []
        var textbook: [SearchResultItem] = []
        for p in passages {
            let bucket = classifySourceBucket(
                title: p.documentTitle,
                breadcrumb: p.breadcrumb,
                filePath: filePathsByDoc[p.documentID] ?? "",
                kind: kindsByDoc[p.documentID]
            )
            if bucket == .lecture {
                if lecture.count < 6 { lecture.append(p) }
            } else {
                if textbook.count < 6 { textbook.append(p) }
            }
        }
        // If all passages landed in a single bucket but span >= 2 documents, split by distinct documents so diff remains meaningful
        if (lecture.isEmpty || textbook.isEmpty) {
            let distinctDocs = Array(NSOrderedSet(array: passages.map(\.documentID)).compactMap { $0 as? String })
            if distinctDocs.count >= 2 {
                let half = max(1, distinctDocs.count / 2)
                let leftDocs = Set(distinctDocs.prefix(half))
                let splitA = Array(passages.filter { leftDocs.contains($0.documentID) }.prefix(6))
                let splitB = Array(passages.filter { !leftDocs.contains($0.documentID) }.prefix(6))
                return SeparatedDiffSources(lecture: splitA, textbook: splitB, fellBackToDocSplit: true)
            }
        }
        return SeparatedDiffSources(lecture: lecture, textbook: textbook, fellBackToDocSplit: false)
    }

    public static func formatSeparatedDiffSources(_ separated: SeparatedDiffSources, maxChars: Int = 14_000) -> String {
        let halfBudget = maxChars / 2
        func render(_ items: [SearchResultItem], prefix: String, budget: Int) -> String {
            var blocks: [String] = []
            var total = 0
            for (i, item) in items.enumerated() {
                let title = HippoTextSanitizer.displayTitle(item.documentTitle)
                let body = HippoTextSanitizer.cleanText(item.matchedContent)
                let block = "[\(prefix)\(i + 1)] \(title), S. \(item.pageNumber) (\(item.breadcrumb))\n\(body)"
                if total + block.count > budget && !blocks.isEmpty { break }
                blocks.append(block)
                total += block.count
            }
            return blocks.isEmpty ? "(keine Einträge in dieser Kategorie)" : blocks.joined(separator: "\n\n")
        }
        let headerA = separated.fellBackToDocSplit ? "### Quellengruppe A [V1..Vn]" : "### Vorlesung / Skript / Folien [V1..Vn]"
        let headerB = separated.fellBackToDocSplit ? "### Quellengruppe B [L1..Ln]" : "### Lehrbuch / Leitlinie / Fachartikel [L1..Ln]"
        return """
        \(headerA)
        \(render(separated.lecture, prefix: "V", budget: halfBudget))

        ---

        \(headerB)
        \(render(separated.textbook, prefix: "L", budget: halfBudget))
        """
    }

    public static func generateStudyDocument(
        kind: StudyArtifactKind,
        topic: String,
        passages: [SearchResultItem],
        settings: HippoSettings
    ) async throws -> String {
        let sources: String
        if kind == .sourceDiff {
            sources = formatSeparatedDiffSources(separateSourcesForDiff(passages: passages))
        } else {
            sources = formatSources(passages)
        }
        let instruction: String = {
            switch kind {
            case .studySheet:
                return """
                Erstelle ein strukturiertes, prüfungsorientiertes Lernblatt in Markdown auf Basis der Quellen.
                Gliederung für medizinische Themen: 1. Kernkonzept & Definition, 2. Pathophysiologie / Mechanismen, 3. Diagnostik & Kriterien, 4. Therapie & Management, 5. Prüfungsfallen & Merksätze. Für andere Fächer: 1. Kernkonzept & Definition, 2. Funktionsweise, 3. Kennwerte, 4. Anwendung, 5. Grenzen, 6. Prüfungsfallen.
                Zitiere Fakten immer exakt mit [1], [2] usw. Erfinde nichts außerhalb der Quellen.
                """
            case .highYield:
                return """
                Erstelle einen ultra-kompakten High-Yield-Steckbrief (1 Seite, Bulletpoints, fettgedruckte Schlüsselwörter, Grenzwerte & Red Flags) ausschließlich aus den Quellen. Zitiere konsequent mit [1], [2].
                """
            case .comparisonTable:
                return """
                Erstelle eine übersichtliche Markdown-Vergleichstabelle (Differenzialdiagnosen, Wirkstoffe oder Konzepte im Thema) mit klaren Spalten (z. B. Merkmal, Klinik, Diagnostik, Therapie, Besonderheit) plus kurze Unterscheidungs-Merksätze darunter. Zitiere alle Angaben mit [1], [2].
                """
            case .dosageCheatSheet:
                return """
                Extrahiere alle Wirkstoffe, Dosierungen, Grenzwerte, Zielbereiche, Kontraindikationen und Erstlinien-Therapien aus den Quellen als kompakten Spickzettel mit Markdown-Tabelle. Kennzeichne fehlende Angaben klar als „nicht in den Quellen genannt“. Zitiere jede Zeile mit [1], [2].
                """
            case .sourceDiff:
                return """
                Vergleiche die übergebenen Quellen systematisch miteinander (z. B. Vorlesung/Skript vs. Lehrbuch/Leitlinie):
                1. **Übereinstimmungen** (Kernaussagen in mehreren Quellen)
                2. **Ergänzungen / Details** (nur in einzelnen Quellen enthalten)
                3. **Abweichungen / Widersprüche** (z. B. unterschiedliche Grenzwerte, Erstlinien-Empfehlungen oder Schwerpunkte)
                Zitiere jede Aussage exakt mit [1], [2].
                """
            default:
                return "Fasse die Quellen klar, strukturiert und vollständig mit [1], [2]-Quellenangaben zusammen."
            }
        }()

        let sys = "Du bist ein präziser wissenschaftlicher und medizinischer Lernassistent in Hippo. Arbeite strikt quellengeerdet."
        let usr = "Thema: \(topic)\n\nAufgabe:\n\(instruction)\n\nQuellen:\n\(sources)"
        return try await completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: 2600)
    }

    // MARK: IMPP-MC Quiz (Bounded Parallel Micro-Batches for Small Local LLMs)

    public static func generateMCQuiz(
        topic: String,
        count: Int = 5,
        passages: [SearchResultItem],
        settings: HippoSettings,
        focus: String = "",
        completer: StudyLLMCompleter? = nil
    ) async throws -> [MCQuestion] {
        let n = max(1, min(15, count))
        let sources = numbered(passages)
        let (concurrency, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .create, settings: settings)
        let activeCompleter: StudyLLMCompleter = completer ?? { sys, usr, maxTok in
            try await completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: maxTok)
        }

        // Split into 1-2 question micro-batches so even 4B models reliably produce valid 5-option A-E JSON
        let batchSize = 2
        let batchCount = Int(ceil(Double(n) / Double(batchSize)))
        struct QuizBatch: Sendable {
            let batchIndex: Int
            let targetCount: Int
            let slice: [NumberedSource]
        }

        var batches: [QuizBatch] = []
        for bi in 0..<batchCount {
            let remaining = n - bi * batchSize
            let target = min(batchSize, remaining)
            guard target > 0 else { continue }
            // Give each batch a rotated focused slice of passages to maximize topic breadth & minimize duplicate stems
            let slice = rotatedSlice(of: sources, batch: bi, of: batchCount)
            batches.append(QuizBatch(batchIndex: bi, targetCount: target, slice: slice))
        }

        let stableSystem = """
        Du erstellst anspruchsvolle IMPP-ähnliche Multiple-Choice-Fragen (genau 5 Antwortmöglichkeiten A–E, genau 1 richtige Antwort) ausschließlich auf Basis der gelieferten Quellen.
        Jede Frage MUSS eine präzise Begründung mit der Nummer der verwendeten Quelle in eckigen Klammern (z. B. [3]) UND eine kurze Abgrenzung der wichtigsten falschen Distraktoren enthalten. Nenne Antworten in der Begründung beim Inhalt, nie beim Buchstaben. „sourceIndex“ ist die Nummer der wichtigsten Quelle.
        Antworte NUR mit einem gültigen JSON-Array ohne Markdown-Fences im Format:
        [{"stem":"Klinischer/fachlicher Fragetext","options":["Antwort","Antwort","Antwort","Antwort","Antwort"],"correctIndex":0,"explanation":"Begründung mit [3] und warum Distraktoren falsch sind","sourceIndex":3}]
        „options“ enthält nur den Wortlaut der Antworten, ohne Buchstaben davor. „correctIndex“ zählt ab 0.
        """

        let focusAngles = [
            "Definition, Ätiologie & Pathophysiologie",
            "Diagnostik, Laborwerte & Grenzwerte",
            "Erstlinientherapie, Dosierungen & Pharmakologie",
            "Komplikationen, Notfälle & Differenzialdiagnosen",
            "Verlauf, Prophylaxe & Leitlinien-Besonderheiten",
        ]

        let batchResults: [[MCQuestion]] = try await LLMWorkScheduler.shared.runBounded(
            items: batches,
            maxConcurrency: min(concurrency, max(1, batches.count)),
            isRemote: isRemote,
            settings: settings
        ) { batch in
            let block = formatNumberedSources(batch.slice, maxChars: 6_500)
            let angle = focusAngles[batch.batchIndex % focusAngles.count]
            let parts = CachedPromptParts(
                stableSystemPrefix: stableSystem,
                variableUserPrompt: "Erstelle genau \(batch.targetCount) eigenständige IMPP-MC-Frage(n) (Block \(batch.batchIndex + 1)/\(batchCount), Schwerpunkt: \(angle)) zum Thema „\(topic)“ aus folgenden Quellen:\(focusInstruction(focus))\n\n\(block.text)"
            )
            let raw = (try? await activeCompleter(parts.stableSystemPrefix, parts.variableUserPrompt, 1250)) ?? ""
            let questions = parseMCQuestions(raw: raw, sources: block.used)
            guard questions.count < batch.targetCount, !raw.isEmpty, !Task.isCancelled else { return questions }
            // An answer was unusable: ask once more for what is missing.
            let known = questions.isEmpty ? "" : "\n\nDiese Frage gibt es schon, stelle eine andere: \(questions.map(\.stem).joined(separator: " | "))"
            let again = (try? await activeCompleter(parts.stableSystemPrefix, parts.variableUserPrompt + known, 1250)) ?? ""
            return Array((questions + parseMCQuestions(raw: again, sources: block.used)).prefix(batch.targetCount))
        }

        // Deduplicate stems while preserving order and cap to requested count
        var seenStems = Set<String>()
        var combined: [MCQuestion] = []
        for group in batchResults {
            for q in group {
                let norm = StudySynthesisPipeline.normalizeForQuoteMatch(q.stem)
                guard norm.count >= 12, seenStems.insert(norm).inserted else { continue }
                combined.append(q)
                if combined.count >= n { return balanced(combined) }
            }
        }
        return balanced(combined)
    }

    /// Language models nearly always put the right answer at B or C. Here it is spread evenly over all positions.
    static func balanced(_ questions: [MCQuestion]) -> [MCQuestion] {
        var positions: [Int] = []
        return questions.map { question in
            let count = question.options.count
            guard count > 1 else { return question }
            // Every position once before one comes again.
            if positions.isEmpty { positions = Array(0..<5).shuffled() }
            let i = positions.firstIndex { $0 < count } ?? 0
            return moved(question, to: positions.remove(at: i) % count)
        }
    }

    /// Swaps the right answer with the one at `target`; letters in the explanation follow.
    static func moved(_ question: MCQuestion, to target: Int) -> MCQuestion {
        let from = question.correctIndex
        guard from != target, question.options.indices.contains(from), question.options.indices.contains(target) else { return question }
        let letters = Array("ABCDEFGH")
        guard let text = rewritingLetters(in: question.explanation, { letter in
            letter == letters[from] ? String(letters[target]) : (letter == letters[target] ? String(letters[from]) : String(letter))
        }) else { return question }
        var moved = question
        moved.options.swapAt(from, target)
        moved.correctIndex = target
        moved.explanation = text
        return moved
    }

    /// Rewrites the letters that stand for an answer. Nil for a range ("A bis C"), which cannot be rewritten.
    static func rewritingLetters(in explanation: String, _ rewrite: (Character) -> String) -> String? {
        // Letters count as answers only next to such words, in lists or in brackets: "Vitamin C" must stay.
        let answer = #"(?:Option(?:en)?|Antwort(?:en|möglichkeit(?:en)?)?|Distraktor(?:en)?|Aussagen?|Auswahl|Choices?|Answers?|Distractors?)"#
        let list = #"[A-E](?:\s*(?:,|/|und|oder|sowie|and|or)\s*[A-E])*"#
        let pattern = "\\b\(answer)\\s+\(list)\\b|\\((?:\(list))\\)|\\b[A-E](?:\\s*,\\s*[A-E])*\\s+(?:und|oder|sowie|and|or)\\s+[A-E]\\b|(?:(?<=^)|(?<=[.;:!?]\\s))[A-E](?=\\s+(?:ist|sind|war|wäre|trifft|beschreibt|passt|gilt|is|are|describes)\\b|:)"
        guard let regex = try? NSRegularExpression(pattern: pattern), explanation.range(of: "\\b[A-E]\\s*(?:bis|–|-|to)\\s*[A-E]\\b", options: .regularExpression) == nil else { return nil }
        var text = explanation
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            var part = "", previous: Character = " "
            let source = Array(text[range])
            for (i, ch) in source.enumerated() {
                let next: Character = i + 1 < source.count ? source[i + 1] : " "
                // Single letters only, not the "A" of "Antwort".
                let isAlone = !previous.isLetter && !next.isLetter
                part += isAlone && ("A"..."E").contains(ch) ? rewrite(ch) : String(ch)
                previous = ch
            }
            text.replaceSubrange(range, with: part)
        }
        return text
    }

    /// Every batch sees a different window of the sources, which widens the topic and avoids duplicate questions.
    static func rotatedSlice(of sources: [NumberedSource], batch: Int, of batchCount: Int) -> [NumberedSource] {
        guard sources.count > 4 else { return sources }
        let perBatch = min(sources.count, max(3, min(6, Int(ceil(Double(sources.count) / Double(max(1, batchCount)))) + 1)))
        let start = (batch * max(1, sources.count / max(1, batchCount))) % sources.count
        return (0..<perBatch).map { sources[(start + $0) % sources.count] }
    }

    public static func parseMCQuestions(raw: String, passages: [SearchResultItem]) -> [MCQuestion] {
        parseMCQuestions(raw: raw, sources: numbered(passages))
    }

    static func parseMCQuestions(raw: String, sources: [NumberedSource]) -> [MCQuestion] {
        guard let data = extractJSONArrayData(from: raw),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var out: [MCQuestion] = []
        for obj in arr {
            guard let stem = (obj["stem"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !stem.isEmpty,
                  let rawOptions = obj["options"] as? [String] else { continue }
            let options = withoutLetters(rawOptions)
            // Without a clear right answer the question would teach something wrong.
            guard options.count >= 4, !options.contains(""),
                  let correct = answerIndex(obj["correctIndex"]), options.indices.contains(correct) else { continue }
            let expl = ((obj["explanation"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !StudyTextFinisher.isSelfTalk("\(stem)\n\(options.joined(separator: "\n"))\n\(expl)") else { continue }
            let source = matchedSource(obj["sourceIndex"], text: expl, in: sources)
            let src = source?.hit
            out.append(MCQuestion(
                stem: stem,
                options: options,
                correctIndex: correct,
                explanation: keepingValidCitations(expl, sources: sources),
                sourceDocumentID: src?.documentID ?? "",
                sourceTitle: src.map { HippoTextSanitizer.displayTitle($0.documentTitle) } ?? "",
                pageNumber: src?.pageNumber ?? 1,
                citationIndex: source?.number ?? 0
            ))
        }
        return out
    }

    /// Removes "A ", "B) ", "C. " in front of the answers. A bare letter or one with a full stop only counts when every
    /// answer has its own, so "A. carotis interna" stays whole.
    static func withoutLetters(_ options: [String]) -> [String] {
        let trimmed = options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let letters = trimmed.compactMap { option in
            option.range(of: #"^\(?[A-Ha-h](?:[).:]\s*|\s+[–-]\s+|\s+)(?=\S)"#, options: .regularExpression)
                .flatMap { option[$0].first { $0.isLetter }?.uppercased() }
        }
        let isLabelled = letters.count == options.count && Set(letters) == Set("ABCDEFGH".prefix(options.count).map(String.init))
        let label = isLabelled ? #"^\(?[A-Ha-h](?:[).:]\s*|\s+[–-]\s+|\s+)(?=\S)"# : #"^\(?[A-Ha-h]\)\s*(?=\S)"#
        return trimmed.map { $0.replacingOccurrences(of: label, with: "", options: .regularExpression) }
    }

    /// Position of the right answer: 2, "2" or "C".
    static func answerIndex(_ raw: Any?) -> Int? {
        if let number = raw as? Int { return number }
        guard let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if let number = Int(text) { return number }
        guard text.count == 1, let letter = text.uppercased().first else { return nil }
        return Array("ABCDEFGH").firstIndex(of: letter)
    }

    /// Source a generated item refers to: the given number, else the first one cited in its text. A number the model
    /// did not get falls back to the first source, as before.
    static func matchedSource(_ rawNumber: Any?, text: String, in sources: [NumberedSource]) -> NumberedSource? {
        if let n = rawNumber as? Int, let hit = sources.first(where: { $0.number == n }) { return hit }
        for n in CitationIndexing.cited(in: text) {
            if let hit = sources.first(where: { $0.number == n }) { return hit }
        }
        return sources.first
    }

    /// Removes references to sources that do not exist.
    static func keepingValidCitations(_ text: String, sources: [NumberedSource]) -> String {
        guard !sources.isEmpty else { return text }
        return CitationIndexing.renumber(text, mapping: Dictionary(sources.map { ($0.number, $0.number) }, uniquingKeysWith: { a, _ in a }))
    }

    // MARK: Stepwise Clinical Case (Key-Feature)

    public static func generateClinicalCase(
        topic: String,
        passages: [SearchResultItem],
        settings: HippoSettings,
        focus: String = ""
    ) async throws -> ClinicalCase {
        let sources = formatSources(passages, maxChars: 12_000)
        let sys = """
        Du erstellst einen schrittweisen klinischen Key-Feature-Fall (3–4 Schritte: z. B. Verdachtsdiagnose, Diagnostik, Akuttherapie, Komplikationen) strikt auf Basis der Quellen.
        Antworte NUR mit gültigem JSON ohne Markdown-Fences:
        {"title":"Falltitel","vignette":"Klinische Ausgangssituation","steps":[{"stageTitle":"Schritt 1: Verdachtsdiagnose","prompt":"Befund/Kontext","question":"Konkrete Entscheidungsfrage","idealAnswer":"Quellenbelegte Musterantwort [2]","keyPoints":["Punkt 1 [2]","Punkt 2 [4]"]}],"takeHome":"Wichtigste Take-Home-Message [1]"}
        Die Nummern in eckigen Klammern verweisen auf die gelieferten Quellen.
        """
        let usr = "Erstelle einen klinischen Fall zum Thema „\(topic)“ aus folgenden Quellen:\(focusInstruction(focus))\n\n\(sources)"
        let (parsed, raw) = try await structuredAnswer({ try await completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: 2200) }, parse: { parseClinicalCase(raw: $0) })
        return parsed ?? ClinicalCase(
            title: "Fallbeispiel: \(topic)",
            vignette: raw,
            steps: [],
            takeHome: ""
        )
    }

    public static func parseClinicalCase(raw: String) -> ClinicalCase? {
        guard let data = extractJSONObjectData(from: raw),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = obj["title"] as? String,
              let vignette = obj["vignette"] as? String else { return nil }
        let rawSteps = (obj["steps"] as? [[String: Any]]) ?? []
        let steps = rawSteps.compactMap { s -> ClinicalCaseStep? in
            guard let stage = s["stageTitle"] as? String,
                  let q = s["question"] as? String,
                  let ans = s["idealAnswer"] as? String else { return nil }
            return ClinicalCaseStep(
                stageTitle: stage,
                prompt: (s["prompt"] as? String) ?? "",
                question: q,
                idealAnswer: ans,
                keyPoints: (s["keyPoints"] as? [String]) ?? []
            )
        }
        return ClinicalCase(
            title: title,
            vignette: vignette,
            steps: steps,
            takeHome: (obj["takeHome"] as? String) ?? ""
        )
    }

    // MARK: Feynman Active-Recall Evaluator

    public static func evaluateFeynman(
        topic: String,
        userExplanation: String,
        passages: [SearchResultItem],
        settings: HippoSettings
    ) async throws -> FeynmanEvaluation {
        let sources = formatSources(passages, maxChars: 11_000)
        let sys = """
        Du bist ein strenger, konstruktiver Feynman-Prüfer. Vergleiche die Erklärung des Nutzers ausschließlich mit den übergebenen Quellen und gib eine ehrliche 3-Spalten-Auswertung.
        Antworte NUR mit gültigem JSON ohne Markdown-Fences:
        {"score":78,"correct":["Korrekt erklärte Punkte [1]"],"missing":["Wichtige fehlende Fakten/Grenzwerte aus den Quellen [2]"],"contradictions":["Widersprüche oder Ungenauigkeiten zur Quelle [1]"],"summary":"Kurzes Gesamturteil","followUpQuestion":"Eine gezielte Vertiefungsfrage zu einer Lücke"}
        """
        let usr = "Thema: \(topic)\n\nErklärung des Nutzers:\n\(userExplanation)\n\nQuellen:\n\(sources)"
        let (parsed, raw) = try await structuredAnswer({ try await completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: 1600) }, parse: { parseFeynman(raw: $0) })
        return parsed ?? FeynmanEvaluation(score: 50, correct: [], missing: [], contradictions: [], summary: raw, followUpQuestion: "")
    }

    public static func parseFeynman(raw: String) -> FeynmanEvaluation? {
        guard let data = extractJSONObjectData(from: raw),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return FeynmanEvaluation(
            score: (obj["score"] as? Int) ?? 50,
            correct: (obj["correct"] as? [String]) ?? [],
            missing: (obj["missing"] as? [String]) ?? [],
            contradictions: (obj["contradictions"] as? [String]) ?? [],
            summary: (obj["summary"] as? String) ?? "",
            followUpQuestion: (obj["followUpQuestion"] as? String) ?? ""
        )
    }

    // MARK: Flashcards (Numeric Cloze without a language model, repairCloze, Stable GUIDs & Parallel AI Batches)

    /// Deterministic SHA-256 card ID so re-generating or re-exporting to Anki updates notes instead of duplicating.
    public static func stableCardID(documentID: String, front: String, back: String) -> String {
        let key = "\(documentID)|\(StudySynthesisPipeline.normalizeForQuoteMatch(front))|\(StudySynthesisPipeline.normalizeForQuoteMatch(back))"
        let digest = SHA256.hash(data: Data(key.utf8))
        return "hc_" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Filters literature citations, page refs, ISBNs, URLs and figure captions.
    public static func isCitationOrFootnoteNoise(_ text: String) -> Bool {
        let lower = text.lowercased()
        let noiseMarkers = [
            "et al.", "isbn", "issn", "doi:", "http://", "https://", "www.",
            "copyright", "auflage", "verlag", "springer", "thieme", "elsevier",
            "abb.", "abbildung", "tabelle ", "tab.", "fig.", "vgl. s.", "siehe s."
        ]
        if noiseMarkers.contains(where: { lower.contains($0) }) { return true }
        // Pure page or year citations like "(Müller 2021, S. 42)" or "pp. 123-145"
        if let regex = try? NSRegularExpression(pattern: #"\b(?:s\.|p\.|pp\.)\s*\d{1,4}\b"#, options: [.caseInsensitive]) {
            let ns = text as NSString
            if regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil && text.count < 95 {
                return true
            }
        }
        return false
    }

    /// Repairs a cloze text:
    /// Validates `{{c1::answer}}` syntax, fixes trailing leaked answers outside the cloze, and rejects broken cards.
    public static func repairCloze(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"\{\{c(\d+)::([^}:]+)(?:::([^}]*))?\}\}"#) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }

        // Check every cloze has a substantive answer
        for m in matches {
            let answer = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if answer.isEmpty { return nil }
        }

        // Pattern A: trailing standalone cloze leaked after a complete sentence ("... Hypertonie. {{c1::>= 140/90 mmHg}}")
        if matches.count == 1, let first = matches.first {
            let prefix = ns.substring(to: first.range.location).trimmingCharacters(in: .whitespaces)
            let suffix = ns.substring(from: first.range.location + first.range.length).trimmingCharacters(in: .whitespaces)
            let answer = ns.substring(with: first.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)

            // If the exact answer also appears unmasked in prefix or suffix (leak!), strip the leaked copy or reject
            let normAns = StudySynthesisPipeline.normalizeForQuoteMatch(answer)
            if normAns.count >= 3 {
                let normPre = StudySynthesisPipeline.normalizeForQuoteMatch(prefix)
                let normSuf = StudySynthesisPipeline.normalizeForQuoteMatch(suffix)
                if normPre.contains(normAns) {
                    // Reject unrepairable front-leak where answer is already given before the cloze
                    return nil
                }
                if normSuf.contains(normAns) {
                    // Strip trailing leaked parenthetical / repeated answer after the cloze
                    let cleanedSuffix = suffix
                        .replacingOccurrences(of: "(\(answer))", with: "", options: .caseInsensitive)
                        .replacingOccurrences(of: answer, with: "", options: .caseInsensitive)
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "–-:,;")))
                    text = (prefix.isEmpty ? "" : prefix + " ") + ns.substring(with: first.range) + (cleanedSuffix.isEmpty ? "" : " " + cleanedSuffix)
                }
            }

            // If cloze sits orphaned after a period with nothing after it, convert cleanly into inline colon prompt
            if prefix.hasSuffix(".") && suffix.isEmpty {
                let head = String(prefix.dropLast()).trimmingCharacters(in: .whitespaces)
                if head.count >= 16 {
                    text = "\(head): \(ns.substring(with: first.range))"
                }
            }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Model-free deterministic flashcard generator for numeric thresholds, dosages, lab cutoffs & intervals.
    public static func generateNumericClozeCards(
        from passages: [SearchResultItem],
        collectionID: String,
        topic: String = "",
        limit: Int = 12
    ) -> [StudyCard] {
        let number = #"(?:\d{1,3}(?:[.\s]\d{3})+|\d+(?:[.,]\d+)?)"#
        // "100–110/60–70 mmHg" and "0,3 g/l in 24 h" are one value each.
        let valuePattern = #"(?:[<>≤≥≈]\s*)?"# + number + #"(?:\s*[-–]\s*"# + number + #")?(?:\s*/\s*"# + number + #"(?:\s*[-–]\s*"# + number + #")?)?"#
            + #"\s*(?:mg/dl|mg/dL|mmol/l|mmol/L|mmHg|g/dl|g/dL|mg/kg(?:/d|/Tag)?|[µμ]g/kg|ug/kg|mg|[µμ]g|ug|kg|g(?![a-zäöüß])|ml|mL|dl|l(?![a-zäöüß])|cm|mm|[µμ]m|°C|kPa|mEq|IE|U/l|U/L|G/l|/[µμ]l|/nl|%|SSW|Jahre(?:n)?|Monate(?:n)?|Wochen|Tage(?:n)?|Stunden|Std\.|Min\.|sek\.|ms|Hz|bpm|/min)(?:/(?:kg|dl|l|ml|d|h|min|Tag|Woche|Monat|24\s?h)(?![A-Za-zäöüß]))*"#
        guard let regex = try? NSRegularExpression(pattern: valuePattern, options: [.caseInsensitive]) else { return [] }

        var cards: [StudyCard] = []
        var seenIDs = Set<String>()
        var asked: [(value: String, words: Set<String>)] = []

        for passage in passages {
            let clean = HippoTextSanitizer.cleanText(separatingHeadings(passage.matchedContent))
            let sentences = splitGermanSentences(clean)

            for whole in sentences {
                // Several dots in one line: the fact is the last one.
                let sentence = whole.components(separatedBy: "•").last?.trimmingCharacters(in: .whitespaces) ?? whole
                guard sentence.count >= 24 && sentence.count <= 260 else { continue }
                // Torn off in the middle of a bracket: the rest stands in another passage.
                guard sentence.filter({ $0 == "(" }).count == sentence.filter({ $0 == ")" }).count else { continue }
                guard !isCitationOrFootnoteNoise(sentence) else { continue }
                let ns = sentence as NSString
                guard let match = regex.firstMatch(in: sentence, range: NSRange(location: 0, length: ns.length)) else { continue }
                // "5 Tage, zervikale Lymphknotenschwellung, …" lost its beginning: nobody could fill this gap.
                let behind = ns.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespaces)
                guard match.range.location > 3 || !(behind.hasPrefix(",") || behind.hasPrefix(";") || behind.hasPrefix(")")) else { continue }
                let valueStr = ns.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !valueStr.isEmpty else { continue }

                let clozeRaw = ns.replacingCharacters(in: match.range, with: "{{c1::\(valueStr)}}") + (sentence.hasSuffix(".") || sentence.hasSuffix("!") || sentence.hasSuffix("?") ? "" : ".")
                guard let repaired = repairCloze(clozeRaw) else { continue }

                let title = HippoTextSanitizer.displayTitle(passage.documentTitle)
                let cardID = stableCardID(documentID: passage.documentID, front: repaired, back: valueStr)
                guard seenIDs.insert(cardID).inserted else { continue }
                // The same fact from two documents, in slightly different words.
                let words = Set(sentence.lowercased().split { !$0.isLetter }.filter { $0.count >= 4 }.map(String.init))
                guard !asked.contains(where: { $0.value == valueStr && $0.words.intersection(words).count * 2 > min($0.words.count, words.count) }) else { continue }
                asked.append((valueStr, words))

                var tags = ["Grenzwerte"]
                if !topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    tags.append(topic.trimmingCharacters(in: .whitespacesAndNewlines))
                }

                cards.append(StudyCard(
                    id: cardID,
                    documentID: passage.documentID,
                    collectionID: collectionID,
                    chunkID: passage.chunkID,
                    pageNumber: passage.pageNumber,
                    sourceTitle: title,
                    kind: .cloze,
                    front: repaired,
                    back: valueStr,
                    tags: tags
                ))
                if cards.count >= limit { return cards }
            }
        }
        return cards
    }

    public static func generateFlashcards(
        topic: String,
        count: Int = 6,
        passages: [SearchResultItem],
        collectionID: String,
        settings: HippoSettings,
        completer: StudyLLMCompleter? = nil
    ) async throws -> [StudyCard] {
        let n = max(1, min(20, count))
        let (concurrency, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .create, settings: settings)
        let activeCompleter: StudyLLMCompleter = completer ?? { sys, usr, maxTok in
            try await completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: maxTok)
        }

        // Parallel 3-4 card batches via LLMWorkScheduler with Prefix-Cache system prompt
        let batchSize = 4
        let batchCount = Int(ceil(Double(n) / Double(batchSize)))
        struct CardBatch: Sendable {
            let batchIndex: Int
            let targetCount: Int
            let slice: [NumberedSource]
        }
        let numberedPassages = numbered(passages)

        var batches: [CardBatch] = []
        for bi in 0..<batchCount {
            let target = min(batchSize, n - bi * batchSize)
            guard target > 0 else { continue }
            let slice = rotatedSlice(of: numberedPassages, batch: bi, of: batchCount)
            batches.append(CardBatch(batchIndex: bi, targetCount: target, slice: slice))
        }

        let stableSystem = """
        Erstelle präzise, atomare Karteikarten (1 Fakt/Konzept pro Karte, ideal für Spaced Repetition) strikt aus den Quellen.
        Nutze bei Definitionen/Mechanismen Frage-Antwort (`"kind":"basic"`) und bei kurzen Merksätzen/Werten Lückentext (`"kind":"cloze"` mit `{{c1::Lösung}}`, niemals die Lösung außerhalb der Lücke verraten).
        Antworte NUR mit gültigem JSON-Array ohne Markdown-Fences:
        [{"kind":"basic","front":"Präzise Frage","back":"Klare, knappe Antwort","tags":["Tag1"],"sourceIndex":1}]
        """

        /// `known`: fronts that exist already and must not come again.
        @Sendable func cards(for batch: CardBatch, known: [String]) async -> [StudyCard] {
            let block = formatNumberedSources(batch.slice, maxChars: 6_500)
            let avoid = known.isEmpty ? "" : "\n\nDiese Fragen gibt es schon, wähle andere Inhalte:\n" + known.map { "- \($0.prefix(110))" }.joined(separator: "\n")
            let parts = CachedPromptParts(
                stableSystemPrefix: stableSystem,
                variableUserPrompt: "Erstelle genau \(batch.targetCount) atomare Karteikarten (Block \(batch.batchIndex + 1)/\(batchCount)) zum Thema „\(topic)“:\n\nQuellen:\n\(block.text)\(avoid)"
            )
            let raw = (try? await activeCompleter(parts.stableSystemPrefix, parts.variableUserPrompt, 1200)) ?? ""
            guard let data = extractJSONArrayData(from: raw),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
            var out: [StudyCard] = []
            for obj in arr {
                guard var front = ((obj["front"] ?? obj["question"] ?? obj["frage"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      var back = ((obj["back"] ?? obj["answer"] ?? obj["antwort"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !front.isEmpty, !back.isEmpty else { continue }
                let rawKind = (obj["kind"] as? String)?.lowercased() ?? "basic"
                var kind: StudyCardKind = (rawKind == "cloze" || front.contains("{{c1::")) ? .cloze : .basic
                if kind == .cloze {
                    if let repaired = repairCloze(front) {
                        front = repaired
                    } else {
                        // Fall back safely to basic if cloze leaked the answer
                        kind = .basic
                        front = front.replacingOccurrences(of: #"\{\{c\d+::([^}]+)\}\}"#, with: "[…]", options: .regularExpression)
                    }
                }
                let src = matchedSource(obj["sourceIndex"], text: back, in: block.used)?.hit
                // A card stands alone: numbers of a source list it does not carry would be meaningless on it.
                front = CitationIndexing.renumber(front, mapping: [:]).trimmingCharacters(in: .whitespaces)
                back = CitationIndexing.renumber(back, mapping: [:]).trimmingCharacters(in: .whitespaces)
                let docID = src?.documentID ?? ""
                let cardID = stableCardID(documentID: docID, front: front, back: back)
                out.append(StudyCard(
                    id: cardID,
                    documentID: docID,
                    collectionID: collectionID,
                    chunkID: src?.chunkID ?? "",
                    pageNumber: src?.pageNumber ?? 1,
                    sourceTitle: src.map { HippoTextSanitizer.displayTitle($0.documentTitle) } ?? topic,
                    kind: kind,
                    front: front,
                    back: back,
                    tags: (obj["tags"] as? [String]) ?? [topic]
                ))
            }
            return out
        }

        let batchCards: [[StudyCard]] = try await LLMWorkScheduler.shared.runBounded(
            items: batches,
            maxConcurrency: min(concurrency, max(1, batches.count)),
            isRemote: isRemote,
            settings: settings
        ) { await cards(for: $0, known: []) }

        var seen = Set<String>()
        var combined: [StudyCard] = []
        for group in batchCards {
            for card in group where seen.insert(card.id).inserted {
                combined.append(card)
                if combined.count >= n { return combined }
            }
        }
        // Unusable or repeated cards are asked for once more, so that as many come as were ordered.
        if !combined.isEmpty, !Task.isCancelled {
            let rest = CardBatch(batchIndex: batchCount, targetCount: n - combined.count + 1, slice: rotatedSlice(of: numberedPassages, batch: batchCount, of: batchCount + 1))
            for card in await cards(for: rest, known: combined.map(\.front)) where combined.count < n && seen.insert(card.id).inserted { combined.append(card) }
        }
        return combined
    }

    // MARK: Model-free Domain Lexicon (directly from Graph-Store)

    public static func buildLexicon(
        db: HippoDatabase,
        documentIDs: [String]? = nil,
        query: String = "",
        limit: Int = 80
    ) throws -> [LexiconEntry] {
        let rows: [(entityID: Int64, display: String, entityType: String, docFreq: Int, sampleDocumentID: String, samplePage: Int, sampleExcerpt: String, sampleTitle: String)]
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            let ids = try mostSpecificTerms(db: db, documentIDs: documentIDs, limit: limit)
            let place = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            rows = try db.listGraphLexiconTerms(documentIDs: documentIDs, entityIDs: ids, limit: limit).sorted { place[$0.entityID, default: 0] < place[$1.entityID, default: 0] }
        } else {
            rows = try db.listGraphLexiconTerms(documentIDs: documentIDs, searchQuery: query, limit: limit)
        }
        var entries: [LexiconEntry] = []
        for row in rows {
            var seen: Set<String> = [row.display.lowercased()]
            let related = ((try? db.relatedGraphTerms(entityID: row.entityID, limit: 14).map(\.display)) ?? []).filter { word in
                // "Mammakarzinoms" is no second term next to "Mammakarzinom".
                let word = word.lowercased()
                guard !seen.contains(where: { ($0.hasPrefix(word) || word.hasPrefix($0)) && abs($0.count - word.count) <= 2 }) else { return false }
                return seen.insert(word).inserted
            }.prefix(6)
            entries.append(LexiconEntry(
                id: "ent_\(row.entityID)",
                term: row.display,
                entityType: row.entityType,
                docFreq: row.docFreq,
                sampleDocumentID: row.sampleDocumentID,
                sampleTitle: HippoTextSanitizer.displayTitle(row.sampleTitle),
                samplePage: row.samplePage,
                sampleExcerpt: excerpt(of: row.sampleExcerpt, around: row.display),
                relatedTerms: Array(related)
            ))
        }
        return entries
    }

    /// About 240 characters with the term near the beginning, cut at words.
    static func excerpt(of text: String, around term: String, length: Int = 240) -> String {
        let clean = HippoTextSanitizer.cleanText(text).replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)
        let found = clean.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])?.lowerBound ?? clean.startIndex
        var start = clean.index(found, offsetBy: -60, limitedBy: clean.startIndex) ?? clean.startIndex
        // Best at the beginning of a sentence, else of a word.
        if start > clean.startIndex {
            start = clean[start..<found].range(of: ". ", options: .backwards)?.upperBound ?? clean[start..<found].firstIndex(of: " ").map(clean.index(after:)) ?? start
        }
        var end = clean.index(start, offsetBy: length, limitedBy: clean.endIndex) ?? clean.endIndex
        if end < clean.endIndex { end = clean[start..<end].lastIndex(of: " ") ?? end }
        return (start > clean.startIndex ? "… " : "") + clean[start..<end] + (end < clean.endIndex ? " …" : "")
    }

    /// Terms that stand for the subject: frequent in the scope, but not in every other document of the library, as "Patienten",
    /// "Maßnahmen" and the words of page templates are.
    static func mostSpecificTerms(db: HippoDatabase, documentIDs: [String]?, limit: Int) throws -> [Int64] {
        let library = Double(max(2, try db.countDocuments()))
        // In a few documents every term stands in one or two of them; there the passages tell what matters.
        let isBroad = (documentIDs?.count ?? Int(library)) >= 12
        return try db.graphTermFrequencies(documentIDs: documentIDs)
            .filter { !isRunningHeader($0.display) }
            .map { term -> (id: Int64, score: Double) in
                let rarity = max(0.05, log(library / Double(max(1, term.libraryDocuments))))
                let score = isBroad ? Double(term.documents) * pow(rarity, 3) : Double(term.passages) * rarity
                return (term.entityID, term.entityType == "term" ? score : score * 1.5)
            }
            .sorted { ($0.score, $1.id) > ($1.score, $0.id) }
            .prefix(limit).map(\.id)
    }

    /// "GYNÄKOLOGIE/GEBURT": long words in capitals come from headers of pages; "HELLP" is a term.
    static func isRunningHeader(_ term: String) -> Bool {
        let letters = term.filter(\.isLetter)
        return letters.count > 6 && term == term.uppercased()
    }

    // MARK: Interactive Source Mindmap (Deterministic Graph/TOC-based, no language model needed)

    public static func buildMindMap(
        topic: String,
        db: HippoDatabase,
        documentIDs: [String]?,
        passages: [SearchResultItem]
    ) -> MindMapGraph {
        let rootID = "root"
        var nodes: [MindMapNode] = [
            MindMapNode(id: rootID, label: topic.isEmpty ? "Wissensnetz".localizedText() : topic, subtitle: "%@ Quellen".localizedText("\(passages.count)"), level: 0)
        ]

        // Prefer Graph-Store entities if built; otherwise cluster by document/chapter headings
        // With a topic only when several terms of the store belong to it; else its passages say more about it.
        let hasTopic = !topic.trimmingCharacters(in: .whitespaces).isEmpty
        let topTerms = (try? buildLexicon(db: db, documentIDs: documentIDs, query: hasTopic ? topic : "", limit: 6)) ?? []
        if topTerms.count >= 4 || (!topTerms.isEmpty && (!hasTopic || passages.isEmpty)) {
            for (i, entry) in topTerms.enumerated() {
                let branchID = "b_\(i)"
                nodes.append(MindMapNode(
                    id: branchID,
                    label: entry.term,
                    subtitle: String.documentCount(entry.docFreq) + " · " + SourceAnchor.pageLabel(entry.samplePage),
                    level: 1,
                    parentID: rootID,
                    documentID: entry.sampleDocumentID,
                    pageNumber: entry.samplePage
                ))
                for (j, rel) in entry.relatedTerms.prefix(3).enumerated() {
                    nodes.append(MindMapNode(
                        id: "l_\(i)_\(j)",
                        label: rel,
                        subtitle: entry.sampleTitle,
                        level: 2,
                        parentID: branchID,
                        documentID: entry.sampleDocumentID,
                        pageNumber: entry.samplePage
                    ))
                }
            }
            return MindMapGraph(title: topic.isEmpty ? "Wissensnetz".localizedText() : topic, nodes: nodes)
        }

        // Without a graph store: chapters of the passages as branches, their characteristic terms as details.
        var branches: [(label: String, hits: [SearchResultItem])] = []
        for hit in passages {
            let label = mindMapSection(of: hit) ?? {
                // A page without a chapter is named by the term that sets it apart; its first line is often a page header.
                let known = (topic + " " + branches.map(\.label).joined(separator: " ")).lowercased()
                return CrossReferenceRadar.characteristicTerms(db: db, texts: [HippoTextSanitizer.cleanText(hit.matchedContent)], limit: 8)
                    .first { !known.contains($0.lowercased()) && !isRunningHeader($0) } ?? mindMapLabel(for: hit)
            }()
            if let i = branches.firstIndex(where: { $0.label == label && $0.hits[0].documentID == hit.documentID }) {
                branches[i].hits.append(hit)
            } else if branches.count < 8 {
                branches.append((label, [hit]))
            }
        }
        // A term is shown once, and not when the topic or the branch already says it.
        var used = topic.lowercased()
        for (i, branch) in branches.enumerated() {
            let first = branch.hits[0]
            let branchID = "d_\(i)"
            nodes.append(MindMapNode(
                id: branchID,
                label: branch.label,
                // The page first: a long title is cut off at its end.
                subtitle: SourceAnchor.pageLabel(first.pageNumber) + " · " + HippoTextSanitizer.displayTitle(first.documentTitle),
                level: 1,
                parentID: rootID,
                documentID: first.documentID,
                pageNumber: first.pageNumber
            ))
            let texts = branch.hits.map { HippoTextSanitizer.cleanText($0.matchedContent) }
            let known = used + " " + branch.label.lowercased()
            let terms = CrossReferenceRadar.characteristicTerms(db: db, texts: texts, limit: 14)
                .filter { !known.contains($0.lowercased()) }.prefix(branches.count < 4 ? 5 : 3)
            for (j, term) in terms.enumerated() {
                used += " " + term.lowercased()
                let source = zip(branch.hits, texts).first { $0.1.contains(term) }?.0 ?? first
                nodes.append(MindMapNode(
                    id: "c_\(i)_\(j)",
                    label: term,
                    subtitle: SourceAnchor.pageLabel(source.pageNumber),
                    level: 2,
                    parentID: branchID,
                    documentID: source.documentID,
                    pageNumber: source.pageNumber
                ))
            }
        }
        return MindMapGraph(title: topic.isEmpty ? "Wissensnetz".localizedText() : topic, nodes: nodes)
    }

    /// Chapter of a passage, nil when only its page is known.
    private static func mindMapSection(of hit: SearchResultItem) -> String? {
        let section = HippoTextSanitizer.displayTitle(hit.breadcrumb.components(separatedBy: " > ").last ?? "")
        return section.isEmpty || section.range(of: #"^(Seite|Page|S\.|Folie)\s*\d+$"#, options: .regularExpression) != nil ? nil : section
    }

    /// Chapter of a passage; slides and scans without chapters are named by the beginning of their text.
    static func mindMapLabel(for hit: SearchResultItem) -> String {
        if let section = mindMapSection(of: hit) { return section }
        let line = HippoTextSanitizer.cleanText(hit.matchedContent).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " •-–·*#\t")) }
            .first { $0.filter(\.isLetter).count >= 8 }
        guard let line else { return SourceAnchor.pageLabel(hit.pageNumber) }
        guard line.count > 46 else { return line }
        let cut = line.prefix(46)
        return cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)] + "…"
    }

    // MARK: Podcast Script & Interactive Interruption Q&A

    public static func generatePodcastScript(
        style: PodcastStyle,
        topic: String,
        passages: [SearchResultItem],
        settings: HippoSettings,
        focus: String = ""
    ) async throws -> PodcastScript {
        let sources = formatSources(passages, maxChars: 12_000)
        let styleGuide: String = {
            switch style {
            case .briefing:
                return "Erstelle ein kompaktes, flüssig sprechbares Audio-Briefing (6–8 kurze Segmente, abwechselnd Host A und Host B)."
            case .deepDive:
                return "Erstelle einen natürlichen, präzisen 2-Sprecher-Lernpodcast (8–12 Dialog-Beiträge zwischen Host A [erklärt strukturiert] und Host B [stellt kluge Rückfragen & nennt Eselsbrücken])."
            case .examDrill:
                return "Erstelle eine mündliche Prüfungs-Abfrage (8–10 Dialog-Beiträge: Host A stellt klinische Prüfungsfragen, Host B antwortet präzise mit Fakten und Differenzialdiagnosen)."
            }
        }()
        let sys = """
        \(styleGuide)
        Stütze dich ausschließlich auf die Quellen. Schreibe natürliche, gut vorlesbare Sätze ohne Markdown-Sternchen.
        Antworte NUR mit gültigem JSON ohne Markdown-Fences:
        {"title":"Episodentitel","turns":[{"speaker":"Host A","section":"Einleitung","text":"Gesprochener Text","citationIndices":[1]}]}
        """
        let usr = "Thema: \(topic)\(focusInstruction(focus))\n\nQuellen:\n\(sources)"
        let (parsed, raw) = try await structuredAnswer({ try await completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: 2400) },
                                                       parse: { parsePodcastScript(raw: $0, style: style, fallbackTitle: topic) })
        return parsed ?? PodcastScript(
            title: topic,
            style: style,
            turns: [PodcastTurn(speaker: "Host A", section: "Überblick", text: raw, citationIndices: [1])]
        )
    }

    public static func parsePodcastScript(raw: String, style: PodcastStyle, fallbackTitle: String) -> PodcastScript? {
        guard let data = extractJSONObjectData(from: raw),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTurns = obj["turns"] as? [[String: Any]],
              !rawTurns.isEmpty else { return nil }
        let title = (obj["title"] as? String) ?? fallbackTitle
        let turns = rawTurns.compactMap { t -> PodcastTurn? in
            guard let text = t["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return PodcastTurn(
                speaker: (t["speaker"] as? String) ?? "Host A",
                section: (t["section"] as? String) ?? "",
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                citationIndices: (t["citationIndices"] as? [Int]) ?? []
            )
        }
        guard !turns.isEmpty else { return nil }
        return PodcastScript(title: title, style: style, turns: turns)
    }

    /// Interactive "Einwerfen & Nachfragen" host reply grounded in the current episode + retrieved sources.
    public static func answerPodcastQuestion(
        question: String,
        currentTurn: PodcastTurn?,
        passages: [SearchResultItem],
        settings: HippoSettings
    ) async throws -> String {
        let sources = formatSources(passages, maxChars: 8_000)
        let contextLine = currentTurn.map { "Aktuelle Podcast-Stelle (\($0.speaker)): \($0.text)" } ?? ""
        let sys = """
        Du bist der Moderator eines medizinischen Lernpodcasts. Ein Hörer unterbricht kurz und stellt eine Zwischenfrage.
        Beantworte die Frage freundlich, direkt und in 2–5 gut vorlesbaren Sätzen ohne Markdown, ausschließlich nach den Quellen.
        Jeder Satz mit einer Aussage endet mit der Nummer seiner Quelle in eckigen Klammern, z. B. „… überwindet die Blut-Hirn-Schranke [2].“ (Die Nummern werden angezeigt, nicht vorgelesen.)
        """
        let usr = "\(contextLine)\n\nZwischenfrage des Hörers: \(question)\n\nQuellen:\n\(sources)"
        return try await completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: 600)
    }

    // MARK: German Sentence Splitter & JSON Helpers

    /// Splits German/medical prose into clean sentences without breaking ordinals (`20. SSW`, `1. Wahl`)
    /// or common medical/German abbreviations (`z. B.`, `ca.`, `i. v.`, `Min.`, `S. 12`, `bzw.`).
    /// Puts a paragraph break after headings, which the text of a page runs into the next sentence: "Übelkeit und Erbrechen Etwa 40 % …".
    /// A heading is a line much shorter than the others, without an end mark, before a line that starts with a capital.
    static func separatingHeadings(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let longest = lines.map(\.count).max() ?? 0
        var result: [String] = []
        for (i, line) in lines.enumerated() {
            result.append(line)
            guard i + 1 < lines.count, !line.isEmpty, line.count <= 60, line.count * 8 <= longest * 5, let last = line.last, last.isLetter || last.isNumber || last == ")" || last == "•",
                  let next = lines[i + 1].first, next.isUppercase || next.isNumber || next == "•" else { continue }
            result.append("")
        }
        return result.joined(separator: "\n")
    }

    private static func splitGermanSentences(_ text: String) -> [String] {
        let abbrevs: Set<String> = [
            "z", "b", "ca", "bzw", "vgl", "abb", "tab", "min", "std", "sek", "dr", "prof",
            "ggf", "inkl", "exkl", "max", "sog", "bzgl", "evtl", "usw", "etc", "jew", "insb", "entspr", "gem", "allg", "med", "nr", "sec", "resp", "u", "a", "d", "h", "s", "i", "v", "m", "o", "c", "p", "et", "al"
        ]
        var sentences: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            var current = ""
            let chars = Array(line)
            var i = 0
            while i < chars.count {
                let ch = chars[i]
                current.append(ch)
                let isTerminator = (ch == "." || ch == "!" || ch == "?")
                if isTerminator {
                    let nextIsEndOrSpace = (i + 1 >= chars.count) || chars[i + 1].isWhitespace
                    if nextIsEndOrSpace {
                        var keepGoing = false
                        if ch == "." {
                            // Don't split after ordinal digits ("20. SSW", "1. Wahl") or abbreviations ("z. B.", "ca.")
                            let prefixTrimmed = current.dropLast().trimmingCharacters(in: .whitespaces)
                            let lastWord = prefixTrimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last.map(String.init) ?? ""
                            if !lastWord.isEmpty && (lastWord.allSatisfy(\.isNumber) || abbrevs.contains(lastWord.lowercased())) {
                                keepGoing = true
                            }
                        }
                        if !keepGoing {
                            let s = current.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !s.isEmpty { sentences.append(s) }
                            current = ""
                        }
                    }
                }
                i += 1
            }
            let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { sentences.append(tail) }
        }
        return sentences
    }

    static func extractJSONArrayData(from raw: String) -> Data? {
        let cleaned = stripCodeFences(raw)
        // 1. Direct JSON array or wrapped object ({"cards": [...], "questions": [...]})
        if let directData = cleaned.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: directData) {
            if parsed is [Any] { return directData }
            if let dict = parsed as? [String: Any] {
                for key in ["cards", "flashcards", "questions", "steps", "items", "data", "results"] {
                    if let arr = dict[key] as? [Any],
                       let unwrapped = try? JSONSerialization.data(withJSONObject: arr) {
                        return unwrapped
                    }
                }
            }
        }
        // 2. Find JSON array of objects `[{...}]` (skipping inline citations like `[1]`)
        let ns = cleaned as NSString
        if let regex = try? NSRegularExpression(pattern: #"\[\s*\{"#),
           let match = regex.firstMatch(in: cleaned, range: NSRange(location: 0, length: ns.length)),
           let start = Range(match.range, in: cleaned)?.lowerBound,
           let end = cleaned.lastIndex(of: "]"),
           start <= end {
            let slice = String(cleaned[start...end])
            if let data = slice.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) is [Any] {
                return data
            }
            // The answer may also have been cut off after the last bracket.
            let data = Data(repairedJSON(String(cleaned[start...])).utf8)
            if (try? JSONSerialization.jsonObject(with: data)) is [Any] { return data }
        }
        // 3. Fallback: wrapped object inside prose
        if let objData = extractJSONObjectData(from: cleaned),
           let dict = (try? JSONSerialization.jsonObject(with: objData)) as? [String: Any] {
            for key in ["cards", "flashcards", "questions", "steps", "items", "data", "results"] {
                if let arr = dict[key] as? [Any],
                   let unwrapped = try? JSONSerialization.data(withJSONObject: arr) {
                    return unwrapped
                }
            }
        }
        guard let start = cleaned.firstIndex(of: "["),
              let end = cleaned.lastIndex(of: "]"),
              start <= end else { return nil }
        return Data(cleaned[start...end].utf8)
    }

    /// Closes what a model forgot to close and drops commas before a closing bracket. An answer whose last list ends with a
    /// citation, `"… [3]"}`, is otherwise lost as a whole. The same goes for `"value"> 5 mg/dl"`, quotes inside a text, and a text
    /// that ends with its citation instead of a quote.
    static func repairedJSON(_ text: String) -> String {
        let text = text.replacingOccurrences(of: #"([\p{L}\p{N}.!?)%] ?\[\d+(?:, ?\d+)*\])(?=\s*[}\]]\s*[,}\]])"#, with: "$1\"", options: .regularExpression)
        var result = "", open: [Character] = [], isString = false, isEscaped = false
        // A name in an object is followed by its value; `end`: where the last string was closed.
        var isName = false, end: String.Index?
        func closing(_ bracket: Character) -> Character { bracket == "{" ? "}" : "]" }
        func dropTrailingComma() {
            while let last = result.last, last.isWhitespace || last == "," { result.removeLast() }
        }
        for character in text {
            if isString {
                if isEscaped { isEscaped = false } else if character == "\\" { isEscaped = true } else if character == "\"" { isString = false; end = result.endIndex }
                result.append(character)
                continue
            }
            if let closed = end, !character.isWhitespace {
                end = nil
                if !":,}]".contains(character) {
                    // Text right after a closing quote: the start of the value is missing, or the quote belonged to the text.
                    if isName { result += ":\"" } else { result.insert("\\", at: closed) }
                    isName = false
                    isString = true
                    if character == "\"" { result.append("\\") }
                    result.append(character)
                    continue
                }
            }
            switch character {
            case "\"":
                isString = true
                isName = open.last == "{" && (result.last { !$0.isWhitespace }.map { "{,".contains($0) } ?? false)
            case "{", "[": open.append(character)
            case "}", "]":
                // Without a partner it is one bracket too many.
                guard let partner = open.lastIndex(where: { closing($0) == character }) else { continue }
                dropTrailingComma()
                while open.count > partner + 1 { result.append(closing(open.removeLast())) }
                open.removeLast()
                result.append(character)
                if open.isEmpty { return result }
                continue
            default: break
            }
            result.append(character)
        }
        if isString { result.append("\"") }
        dropTrailingComma()
        if result.last == ":" { result += "null" }
        while let bracket = open.popLast() { result.append(closing(bracket)) }
        return result
    }

    static func extractJSONObjectData(from raw: String) -> Data? {
        let cleaned = stripCodeFences(raw)
        guard let start = cleaned.firstIndex(of: "{") else { return nil }
        if let end = cleaned.lastIndex(of: "}"), start <= end {
            let data = Data(cleaned[start...end].utf8)
            if (try? JSONSerialization.jsonObject(with: data)) != nil { return data }
        }
        return Data(repairedJSON(String(cleaned[start...])).utf8)
    }

    private static func stripCodeFences(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Extract first fenced block anywhere in prose if present
        if let openRange = s.range(of: #"```(?:json|JSON)?\s*\n"#, options: .regularExpression),
           let closeRange = s.range(of: "```", range: openRange.upperBound..<s.endIndex) {
            return String(s[openRange.upperBound..<closeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.hasPrefix("```") {
            if let nl = s.firstIndex(of: "\n") { s = String(s[s.index(after: nl)...]) }
            if s.hasSuffix("```") { s = String(s.dropLast(3)) }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
