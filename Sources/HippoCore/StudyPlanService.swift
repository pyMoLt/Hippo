import Foundation

/// Turns the topic map into a study plan: at once without a model, or with a language model that puts the topics into a
/// didactic order. In both cases every document of the scope is part of the plan.
public enum StudyPlanService {
    public struct Options: Equatable, Sendable {
        public var minutesPerDay: Int
        public var examDate: Date?
        public var startDate: Date
        /// Topics with badly answered questions of past exams come first.
        public var prioritiseExamGaps: Bool
        public var skipLearned: Bool

        public init(minutesPerDay: Int = 60, examDate: Date? = nil, startDate: Date = Date(), prioritiseExamGaps: Bool = true, skipLearned: Bool = false) {
            self.minutesPerDay = max(10, minutesPerDay)
            self.examDate = examDate
            self.startDate = startDate
            self.prioritiseExamGaps = prioritiseExamGaps
            self.skipLearned = skipLearned
        }
    }

    public enum PlanError: Error, LocalizedError {
        case emptyScope, unusableAnswer

        public var errorDescription: String? {
            switch self {
            case .emptyScope: return "Im gewählten Bereich gibt es keine Dokumente.".localizedText()
            case .unusableAnswer: return "Das Modell hat keinen lesbaren Plan geliefert. Der Sofort-Lernplan ohne KI steht weiter zur Verfügung.".localizedText()
            }
        }
    }

    // MARK: Without a model

    public static func instantPlan(title: String, inventory: CorpusInventory, options: Options, collectionID: String = "", scopeSummary: String = "",
                                   progress: [String: DocumentProgress] = [:]) throws -> StudyPlan {
        guard !inventory.clusters.isEmpty else { throw PlanError.emptyScope }
        var clusters = inventory.clusters
        if options.prioritiseExamGaps {
            // Stable: apart from the gaps the order of the course stays.
            clusters = clusters.filter { $0.examGaps > 0 }.sorted { $0.examGaps > $1.examGaps } + clusters.filter { $0.examGaps == 0 }
        }
        let steps = clusters.map { step(from: $0) }
        var plan = StudyPlan(title: title, collectionID: collectionID, scopeSummary: scopeSummary, examDate: options.examDate?.timeIntervalSince1970,
                             minutesPerDay: options.minutesPerDay, steps: steps)
        finish(&plan, options: options, progress: progress)
        return plan
    }

    static func step(from cluster: CorpusTopicCluster) -> StudyPlanStep {
        StudyPlanStep(title: cluster.title, summary: goal(of: cluster), keyTopics: cluster.keyTerms, documents: cluster.units.map { reference($0) }, estimatedMinutes: max(1, cluster.minutes))
    }

    /// A topic as it would become a step, to show its progress before there is a plan.
    public static func preview(_ cluster: CorpusTopicCluster) -> StudyPlanStep { StudyPlanStep(id: cluster.id, title: cluster.title, documents: cluster.units.map { reference($0) }) }
    public static func reference(for unit: CorpusUnit) -> StudyPlanDocumentRef { reference(unit) }

    static func reference(_ unit: CorpusUnit, added: Bool = false) -> StudyPlanDocumentRef {
        StudyPlanDocumentRef(documentID: unit.documentID, title: unit.title, pageStart: unit.pages?.lowerBound, pageEnd: unit.pages?.upperBound, role: unit.role, addedByCheck: added)
    }

    private static func goal(of cluster: CorpusTopicCluster) -> String {
        if cluster.units.allSatisfy({ $0.role == .exam }) { return "Prüfungsfragen durcharbeiten und offene Punkte nachlesen.".localizedText() }
        let headings = cluster.units.flatMap(\.headings).filter { $0.count <= 60 && $0 != cluster.title && !CorpusInventoryBuilder.isExamTitle($0) }
        var seen = Set<String>()
        let main = headings.filter { seen.insert($0.lowercased()).inserted }.prefix(3)
        guard !main.isEmpty else { return "" }
        return "Schwerpunkte: %@".localizedText(main.joined(separator: ", "))
    }

    /// Learned steps are left out if wanted, the others are spread over the days.
    private static func finish(_ plan: inout StudyPlan, options: Options, progress: [String: DocumentProgress]) {
        if options.skipLearned { plan.steps.removeAll { $0.progress(progress).isComplete && !$0.documents.isEmpty } }
        schedule(&plan, options: options, progress: progress)
    }

    // MARK: Dates

    /// Days are filled with the daily time. Before an exam the last days (a tenth, at most a week) stay free for review.
    public static func schedule(_ plan: inout StudyPlan, options: Options, progress: [String: DocumentProgress] = [:]) {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: options.startDate)
        let perDay = Double(options.examDate == nil ? options.minutesPerDay : max(options.minutesPerDay, requiredMinutesPerDay(plan, options: options, progress: progress)))
        var used = 0.0
        for i in plan.steps.indices {
            let state = plan.steps[i].progress(progress)
            guard !state.isComplete || plan.steps[i].documents.isEmpty else {
                plan.steps[i].targetDate = nil
                continue
            }
            used += Double(plan.steps[i].estimatedMinutes) * (1 - state.fraction)
            // The day on which the last minute of this step falls.
            let day = max(0, Int((max(0, used - 0.5) / perDay).rounded(.down)))
            var date = calendar.date(byAdding: .day, value: day, to: start) ?? start
            if let exam = options.examDate { date = min(date, calendar.startOfDay(for: exam)) }
            plan.steps[i].targetDate = date.timeIntervalSince1970
        }
        plan.minutesPerDay = options.minutesPerDay
        plan.examDate = options.examDate?.timeIntervalSince1970
    }

    /// Minutes a day that are needed to be ready before the exam.
    public static func requiredMinutesPerDay(_ plan: StudyPlan, options: Options, progress: [String: DocumentProgress] = [:]) -> Int {
        guard let exam = options.examDate else { return options.minutesPerDay }
        let calendar = Calendar.current
        let days = max(1, calendar.dateComponents([.day], from: calendar.startOfDay(for: options.startDate), to: calendar.startOfDay(for: exam)).day ?? 1)
        let review = min(7, days / 10)
        let open = plan.steps.reduce(0.0) { $0 + Double($1.estimatedMinutes) * (1 - $1.progress(progress).fraction) }
        return Int((open / Double(max(1, days - review))).rounded(.up))
    }

    // MARK: With a language model

    /// The model only sees the compact topic map (a few thousand tokens also for hundreds of documents).
    public static func aiPlan(title: String, inventory: CorpusInventory, options: Options, focus: String = "", collectionID: String = "", scopeSummary: String = "",
                              progress: [String: DocumentProgress] = [:], modelName: String = "", completer: StudyLLMCompleter) async throws -> StudyPlan {
        guard !inventory.clusters.isEmpty else { throw PlanError.emptyScope }
        let map = PromptMap(inventory)
        let answer = try await completer(systemPrompt, prompt(map, title: title, inventory: inventory, options: options, focus: focus), min(8000, 900 + map.lineCount * 45))
        guard let draft = parse(answer, map: map), !draft.isEmpty else { throw PlanError.unusableAnswer }
        let steps = completed(draft, inventory: inventory)
        var plan = StudyPlan(title: title, collectionID: collectionID, scopeSummary: scopeSummary, minutesPerDay: options.minutesPerDay, modelUsed: modelName, steps: steps)
        finish(&plan, options: options, progress: progress)
        return plan
    }

    static let systemPrompt = """
    Du bist Studienberater und erstellst Lernpläne aus einer vorhandenen Materialsammlung. Ordne die Themen didaktisch: Grundlagen, dann Mechanismen, \
    dann Klinik und Diagnostik, dann Therapie, zuletzt Prüfungsmaterial und Wiederholung. Fasse eng verwandte Themen zu einem Schritt zusammen und trenne, was nicht zusammengehört. \
    Erfinde keine Dokumente. Antworte ausschließlich mit gültigem JSON.
    """

    /// Short numbers for documents (small scopes) or topics (large ones), so that the answer stays short.
    struct PromptMap {
        let usesClusters: Bool
        let unitsByKey: [String: [CorpusUnit]]
        let text: String
        let lineCount: Int
        static let largestDocumentList = 70

        init(_ inventory: CorpusInventory) {
            let units = inventory.clusters.flatMap(\.units)
            usesClusters = units.count > Self.largestDocumentList
            var keys: [String: [CorpusUnit]] = [:]
            var lines: [String] = []
            var number = 0
            for (i, cluster) in inventory.clusters.enumerated() {
                let gaps = cluster.examGaps > 0 ? " | \(cluster.examGaps) offene Prüfungsfragen" : ""
                if usesClusters {
                    let titles = cluster.units.filter { $0.title != cluster.title }.prefix(3).map { String($0.title.prefix(48)) }.joined(separator: "; ")
                    keys["T\(i + 1)"] = cluster.units
                    lines.append("T\(i + 1) | \(cluster.title.prefix(70)) | \(cluster.minutes) min | \(cluster.units.count) Dok.\(titles.isEmpty ? "" : ": \(titles)")\(gaps)")
                } else {
                    lines.append("Thema „\(cluster.title.prefix(70))“ (\(cluster.keyTerms.prefix(4).joined(separator: ", ")))\(gaps)")
                    for unit in cluster.units {
                        number += 1
                        keys["D\(number)"] = [unit]
                        let place = unit.pages.map { " S. \($0.lowerBound)–\($0.upperBound)" } ?? ""
                        lines.append("  D\(number) | \(unit.title.prefix(80))\(place) | \(unit.role.displayName) | \(unit.minutes) min")
                    }
                }
            }
            unitsByKey = keys
            text = lines.joined(separator: "\n")
            lineCount = usesClusters ? inventory.clusters.count : number
        }
    }

    static func prompt(_ map: PromptMap, title: String, inventory: CorpusInventory, options: Options, focus: String) -> String {
        let key = map.usesClusters ? "T1" : "D1"
        var text = """
        Fach / Bereich: \(title)
        Lernzeit: \(options.minutesPerDay) Minuten pro Tag, insgesamt etwa \(inventory.minutes) Minuten Material.
        """
        if let exam = options.examDate {
            let days = Calendar.current.dateComponents([.day], from: options.startDate, to: exam).day ?? 0
            text += "\nPrüfung in \(max(0, days)) Tagen."
        }
        if options.prioritiseExamGaps, inventory.clusters.contains(where: { $0.examGaps > 0 }) { text += "\nThemen mit offenen Prüfungsfragen kommen möglichst früh." }
        let trimmed = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { text += "\nWunsch des Lernenden: \(trimmed)" }
        text += """


        Vorhandenes Material:
        \(map.text)

        Aufgabe: Erstelle eine sinnvolle Reihenfolge von Lernschritten. Jede Nummer (\(map.usesClusters ? "T…" : "D…")) gehört in genau einen Schritt, keine darf fehlen. \
        Ein Schritt soll in ein bis zwei Sitzungen zu schaffen sein (45–120 Minuten Material); rechne mit etwa \(stepCount(inventory)) Schritten. \
        Gib je Schritt einen kurzen, konkreten Titel, ein Lernziel in einem Satz („Du kannst …“) und 2–5 Schwerpunkte an.
        Format:
        {"steps":[{"title":"…","goal":"…","topics":["…","…"],"items":["\(key)"]}]}
        """
        return text
    }

    static func stepCount(_ inventory: CorpusInventory) -> Int { max(min(4, inventory.clusters.count), min(60, Int((Double(inventory.minutes) / 90).rounded()))) }

    /// Reads the answer. Unknown numbers are ignored; the first step that names a document keeps it.
    static func parse(_ answer: String, map: PromptMap) -> [StudyPlanStep]? {
        let entries: [[String: Any]]
        if let data = StudyStudioService.extractJSONObjectData(from: answer), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = (object["steps"] ?? object["schritte"]) as? [[String: Any]] {
            entries = list
        } else if let data = StudyStudioService.extractJSONArrayData(from: answer), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            entries = list
        } else { return nil }

        var taken = Set<String>()
        return entries.compactMap { entry in
            let title = ((entry["title"] ?? entry["titel"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let raw = (entry["items"] ?? entry["documents"] ?? entry["dokumente"] ?? entry["topicsIDs"]) as? [Any] ?? []
            // Models write "D3", "3" or "D3–D5".
            let keys = raw.flatMap { keys(in: "\($0)", prefix: map.usesClusters ? "T" : "D") }
            let units = keys.compactMap { map.unitsByKey[$0] }.flatMap { $0 }.filter { taken.insert($0.id).inserted }
            guard !title.isEmpty, !units.isEmpty else { return nil }
            return StudyPlanStep(
                title: String(title.prefix(120)), summary: String((((entry["goal"] ?? entry["ziel"]) as? String) ?? "").prefix(400)),
                keyTopics: ((entry["topics"] ?? entry["schwerpunkte"]) as? [Any] ?? []).prefix(6).map { String("\($0)".prefix(60)) },
                documents: units.map { reference($0) }, estimatedMinutes: max(1, units.reduce(0) { $0 + $1.minutes })
            )
        }
    }

    private static func keys(in text: String, prefix: String) -> [String] {
        let numbers = text.split { !$0.isNumber }.compactMap { Int($0) }
        if numbers.count == 2, text.range(of: #"\d\s*[–-]\s*[A-Za-z]?\d"#, options: .regularExpression) != nil, numbers[0] < numbers[1], numbers[1] - numbers[0] < 500 {
            return (numbers[0]...numbers[1]).map { "\(prefix)\($0)" }
        }
        return numbers.map { "\(prefix)\($0)" }
    }

    // MARK: Completeness

    /// Guarantees that every document (and every chapter of a book) is part of the plan. What the model has left out goes
    /// to the step that already holds most of the same topic, else into a step of its own; both are marked.
    public static func completed(_ steps: [StudyPlanStep], inventory: CorpusInventory) -> [StudyPlanStep] {
        var steps = steps
        var present = Set(steps.flatMap(\.documents).map(\.id))
        var rest: [CorpusUnit] = []
        for cluster in inventory.clusters {
            let missing = cluster.units.filter { !present.contains(reference($0).id) }
            guard !missing.isEmpty else { continue }
            let own = Set(cluster.units.map { reference($0).id })
            let best = steps.indices.map { i in (i, steps[i].documents.filter { own.contains($0.id) }.count) }.max { $0.1 < $1.1 }
            let target = best.flatMap { $0.1 > 0 ? $0.0 : nil } ?? closest(steps, to: cluster)
            if let target {
                steps[target].documents += missing.map { reference($0, added: true) }
                steps[target].estimatedMinutes += missing.reduce(0) { $0 + $1.minutes }
            } else {
                rest += missing
            }
            present.formUnion(missing.map { reference($0).id })
        }
        if !rest.isEmpty {
            let step = StudyPlanStep(title: "Weitere zugehörige Unterlagen".localizedText(), summary: "Vom Modell nicht zugeordnet, bei der Prüfung auf Vollständigkeit ergänzt.".localizedText(),
                                     documents: rest.map { reference($0, added: true) }, estimatedMinutes: max(1, rest.reduce(0) { $0 + $1.minutes }))
            // Before the exam material, which closes the plan.
            let end = steps.lastIndex { !$0.documents.allSatisfy { $0.role == .exam } }.map { $0 + 1 } ?? 0
            steps.insert(step, at: end)
        }
        return steps
    }

    /// Step whose words overlap most with a topic the model has left out completely.
    private static func closest(_ steps: [StudyPlanStep], to cluster: CorpusTopicCluster) -> Int? {
        let own = CorpusInventoryBuilder.stems(([cluster.title] + cluster.keyTerms).joined(separator: " "))
        guard !own.isEmpty else { return nil }
        let scored = steps.enumerated().map { i, step in
            (i, own.intersection(CorpusInventoryBuilder.stems(([step.title] + step.keyTopics + step.documents.map(\.title)).joined(separator: " "))).count)
        }
        guard let best = scored.max(by: { ($0.1, $1.0) < ($1.1, $0.0) }), best.1 >= 2 || (best.1 == 1 && own.count <= 2) else { return nil }
        return best.0
    }

    /// Documents of the scope that no step contains; empty by construction, checked again after every change by hand.
    public static func missingDocuments(_ plan: StudyPlan, scope: [String]) -> [String] {
        let present = plan.documentIDs
        return scope.filter { !present.contains($0) }
    }

    // MARK: Text

    /// The plan as Markdown, for the artifact list and the export.
    public static func markdown(_ plan: StudyPlan, progress: [String: DocumentProgress] = [:], now: Date = Date()) -> String {
        let overall = plan.progress(progress)
        var lines = ["# \(plan.title)", ""]
        var facts = ["%@ Schritte".localizedText("\(plan.steps.count)"), "%@ Dokumente".localizedText("\(plan.documentIDs.count)"), duration(plan.minutes),
                     "%@ %% erledigt".localizedText("\(overall.percent)")]
        if let exam = plan.examDate { facts.append("Prüfung am %@".localizedText(Date(timeIntervalSince1970: exam).formatted(date: .long, time: .omitted))) }
        lines += [facts.joined(separator: " · "), ""]
        for (i, step) in plan.steps.enumerated() {
            let state = step.progress(progress)
            lines.append("## \(i + 1). \(step.title)\(state.isComplete ? " ✓" : "")")
            var info = [duration(step.estimatedMinutes), "%@ / %@ gelernt".localizedText("\(state.done)", "\(state.total)")]
            if let date = step.targetDate { info.append("bis %@".localizedText(Date(timeIntervalSince1970: date).formatted(date: .abbreviated, time: .omitted))) }
            lines += ["*\(info.joined(separator: " · "))*", ""]
            if !step.summary.isEmpty { lines += [step.summary, ""] }
            if !step.keyTopics.isEmpty { lines += ["**\("Schwerpunkte".localizedText()):** \(step.keyTopics.joined(separator: ", "))", ""] }
            for ref in step.documents {
                let place = ref.pages.map { ", S. \($0.lowerBound)–\($0.upperBound)" } ?? ""
                lines.append("- [\(step.manualDone || ref.isDone(progress[ref.documentID]) ? "x" : " ")] \(ref.title)\(place) (\(ref.role.displayName.localizedText()))")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// "45 min", "3 h 20 min"
    public static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 || minutes >= 600 ? "\(Int((Double(minutes) / 60).rounded())) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
