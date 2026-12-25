import Foundation

// Structured content of artifacts (`StudyArtifact.payloadJSON`), including the user's progress, so that everything can be
// continued after a restart.

/// Quiz or exam simulation with the answers given so far.
public struct MCQuizPayload: Codable, Equatable, Sendable {
    public var questions: [MCQuestion]
    /// Question id → chosen option.
    public var answers: [String: Int]
    public var isSimulation: Bool
    public var isSubmitted: Bool
    public var remainingSeconds: Int
    public var elapsedSeconds: Int

    public static let secondsPerQuestion = 90
    public static let passPercent = 60

    public init(questions: [MCQuestion], answers: [String: Int] = [:], isSimulation: Bool = false, isSubmitted: Bool = false,
                remainingSeconds: Int? = nil, elapsedSeconds: Int = 0) {
        self.questions = questions
        self.answers = answers
        self.isSimulation = isSimulation
        self.isSubmitted = isSubmitted
        self.remainingSeconds = remainingSeconds ?? (isSimulation ? questions.count * Self.secondsPerQuestion : 0)
        self.elapsedSeconds = elapsedSeconds
    }

    public var answeredCount: Int { questions.filter { answers[$0.id] != nil }.count }
    public var correctCount: Int { questions.filter { answers[$0.id] == $0.correctIndex }.count }
    public var percent: Int {
        questions.isEmpty ? 0 : Int((Double(correctCount) / Double(questions.count) * 100).rounded())
    }
    public var isFinished: Bool { isSimulation ? isSubmitted : answeredCount == questions.count }

    public func toMarkdown(title: String) -> String {
        let letters = ["A", "B", "C", "D", "E", "F"]
        var lines = ["# \(title)", ""]
        for (i, q) in questions.enumerated() {
            lines += ["## \(i + 1). \(q.stem)", ""]
            lines += q.options.enumerated().map { "- **\(letters[min($0.offset, letters.count - 1)])** \($0.element)" }
            let correct = q.options.indices.contains(q.correctIndex) ? q.options[q.correctIndex] : ""
            lines += ["", "> **\("Lösung %@".localizedText(letters[min(q.correctIndex, letters.count - 1)])):** \(correct)", "", q.explanation, ""]
        }
        return lines.joined(separator: "\n")
    }
}

/// Case with the user's notes and the steps already revealed.
public struct ClinicalCasePayload: Codable, Equatable, Sendable {
    public var clinicalCase: ClinicalCase
    public var revealedStepCount: Int
    /// Step id → decision written by the user.
    public var notes: [String: String]
    public var revealedAnswers: Set<String>

    public init(clinicalCase: ClinicalCase, revealedStepCount: Int = 1, notes: [String: String] = [:], revealedAnswers: Set<String> = []) {
        self.clinicalCase = clinicalCase
        self.revealedStepCount = revealedStepCount
        self.notes = notes
        self.revealedAnswers = revealedAnswers
    }

    public func toMarkdown() -> String {
        var lines = ["# \(clinicalCase.title)", "", clinicalCase.vignette, ""]
        for step in clinicalCase.steps {
            lines += ["## \(step.stageTitle)", ""]
            if !step.prompt.isEmpty { lines += [step.prompt, ""] }
            lines += ["**\(step.question)**", "", step.idealAnswer, ""]
            lines += step.keyPoints.map { "- \($0)" }
            lines.append("")
        }
        if !clinicalCase.takeHome.isEmpty { lines += ["> **\("Merke".localizedText()):** \(clinicalCase.takeHome)"] }
        return lines.joined(separator: "\n")
    }
}

public struct FeynmanPayload: Codable, Equatable, Sendable {
    public var topic: String
    public var explanation: String
    public var evaluation: FeynmanEvaluation

    public init(topic: String, explanation: String, evaluation: FeynmanEvaluation) {
        self.topic = topic
        self.explanation = explanation
        self.evaluation = evaluation
    }

    public func toMarkdown() -> String {
        func list(_ title: String, _ items: [String]) -> [String] {
            items.isEmpty ? [] : ["## \(title)", ""] + items.map { "- \($0)" } + [""]
        }
        var lines = ["# Feynman-Check: \(topic)", "", "**\(evaluation.score) / 100** – \(evaluation.summary)", "",
                     "## Eigene Erklärung", "", explanation, ""]
        lines += list("Richtig erklärt", evaluation.correct)
        lines += list("Fehlt noch", evaluation.missing)
        lines += list("Widerspruch", evaluation.contradictions)
        if !evaluation.followUpQuestion.isEmpty { lines += ["> **Vertiefungsfrage:** \(evaluation.followUpQuestion)"] }
        return lines.joined(separator: "\n")
    }
}

/// One oral-exam question with its model answer.
public struct ExamFAQEntry: Codable, Identifiable, Equatable, Sendable {
    public enum Level: String, Codable, CaseIterable, Sendable {
        case basic, advanced, pitfall

        public var displayName: String {
            switch self {
            case .basic: return "Grundlage"
            case .advanced: return "Vertiefung"
            case .pitfall: return "Prüfungsfalle"
            }
        }
    }

    public var id: String
    public var question: String
    /// Markdown with `[n]` references.
    public var answer: String
    public var level: Level

    public init(id: String = UUID().uuidString, question: String, answer: String, level: Level = .basic) {
        self.id = id
        self.question = question
        self.answer = answer
        self.level = level
    }
}

public struct ExamFAQPayload: Codable, Equatable, Sendable {
    public var entries: [ExamFAQEntry]
    /// Questions the user has marked as known.
    public var known: Set<String>

    public init(entries: [ExamFAQEntry], known: Set<String> = []) {
        self.entries = entries
        self.known = known
    }

    public func toMarkdown(title: String) -> String {
        (["# \(title)", ""] + entries.enumerated().flatMap { i, entry in
            ["## \(i + 1). \(entry.question)", "", entry.answer, ""]
        }).joined(separator: "\n")
    }
}

/// One stage of a course (disease, procedure, development).
public struct TimelineStep: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var stageLabel: String
    public var title: String
    public var timeframeOrTrigger: String
    public var keyFindings: [String]
    public var clinicalAction: String
    public var citationIndices: [Int]

    public init(id: String = UUID().uuidString, stageLabel: String, title: String, timeframeOrTrigger: String = "",
                keyFindings: [String] = [], clinicalAction: String = "", citationIndices: [Int] = []) {
        self.id = id
        self.stageLabel = stageLabel
        self.title = title
        self.timeframeOrTrigger = timeframeOrTrigger
        self.keyFindings = keyFindings
        self.clinicalAction = clinicalAction
        self.citationIndices = citationIndices
    }
}

public struct TimelinePayload: Codable, Equatable, Sendable {
    public var steps: [TimelineStep]

    public init(steps: [TimelineStep]) { self.steps = steps }

    public func toMarkdown(title: String) -> String {
        var lines = ["# \(title)", ""]
        for step in steps {
            let label = step.stageLabel.isEmpty ? "" : "\(step.stageLabel): "
            lines += ["## \(label)\(step.title)", ""]
            if !step.timeframeOrTrigger.isEmpty { lines += ["*\(step.timeframeOrTrigger)*", ""] }
            lines += step.keyFindings.map { "- \($0)" }
            if !step.clinicalAction.isEmpty { lines += ["", "**Vorgehen:** \(step.clinicalAction)"] }
            if !step.citationIndices.isEmpty { lines += ["", "Belege: " + step.citationIndices.map { "[\($0)]" }.joined(separator: " ")] }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

extension SearchResultItem {
    /// A stored source as a search hit, for follow-up questions about a reopened artifact.
    public init(anchor: SourceAnchor, documentPath: String = "") {
        self.init(
            rank: anchor.index, score: 1, vectorScore: 0, keywordScore: 0,
            chunkID: anchor.chunkID ?? anchor.id, documentID: anchor.documentID, documentTitle: anchor.documentTitle,
            documentPath: documentPath, collectionID: anchor.collectionID, collectionName: "", moduleID: "", moduleName: "",
            pageNumber: anchor.pageNumber,
            breadcrumb: anchor.sectionTitle.isEmpty ? anchor.documentTitle : "\(anchor.documentTitle) > \(anchor.sectionTitle)",
            contextBefore: "", matchedContent: anchor.excerpt, contextAfter: "", fullPageImagePath: "", figuresOnPage: []
        )
    }
}
