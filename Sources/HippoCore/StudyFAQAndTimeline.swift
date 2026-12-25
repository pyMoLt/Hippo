import Foundation

// Oral-exam questions with model answers, and courses as a chain of stages.

extension StudyStudioService {

    // MARK: Exam FAQ

    /// Oral-exam questions with sourced model answers. Small batches run in parallel, each on its own window of the sources.
    public static func generateExamFAQ(
        topic: String,
        count: Int,
        passages: [SearchResultItem],
        settings: HippoSettings,
        focus: String = "",
        completer: StudyLLMCompleter? = nil,
        onProgress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil
    ) async throws -> [ExamFAQEntry] {
        let wanted = max(1, min(24, count))
        let sources = numbered(passages)
        let (concurrency, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .create, settings: settings)
        let complete: StudyLLMCompleter = completer ?? { system, user, maxTokens in
            try await completeStudyPrompt(system: system, user: user, settings: settings, maxTokens: maxTokens)
        }

        struct Batch: Sendable {
            let index: Int
            let count: Int
            let slice: [NumberedSource]
        }
        let batchSize = 3
        let batchCount = Int(ceil(Double(wanted) / Double(batchSize)))
        let batches = (0..<batchCount).map { i in
            Batch(index: i, count: min(batchSize, wanted - i * batchSize), slice: rotatedSlice(of: sources, batch: i, of: batchCount))
        }

        let system = """
        Du bist Prüferin in einer mündlichen Prüfung (Testat, Staatsexamen). Du formulierst typische mündliche Prüfungsfragen und präzise Musterantworten ausschließlich aus den gelieferten Quellen.
        Eine Musterantwort hat 2–5 Sätze oder kurze Stichpunkte, nennt konkrete Werte und Kriterien und belegt jede Aussage mit der Nummer der verwendeten Quelle in eckigen Klammern, z. B. [3].
        „level“ ist „basic“ (Grundlage), „advanced“ (Vertiefung) oder „pitfall“ (typische Prüfungsfalle).
        Antworte NUR mit einem gültigen JSON-Array ohne Markdown-Fences:
        [{"question":"Mündliche Prüfungsfrage?","answer":"Musterantwort mit Beleg [3].","level":"basic"}]
        """
        let angles = [
            "Definition, Einteilung und Pathophysiologie", "Klinik, Diagnostik und Grenzwerte", "Therapie, Dosierungen und Kontraindikationen",
            "Komplikationen, Notfälle und Differenzialdiagnosen", "Prüfungsfallen und häufige Verwechslungen",
        ]

        let results: [[ExamFAQEntry]] = try await LLMWorkScheduler.shared.runBounded(
            items: batches,
            maxConcurrency: min(concurrency, max(1, batches.count)),
            isRemote: isRemote,
            settings: settings,
            onProgress: { done, total in onProgress?(done, total) }
        ) { batch in
            let block = formatNumberedSources(batch.slice, maxChars: 6_500)
            let user = "Thema: \(topic)\nErstelle genau \(batch.count) Frage(n), Blickwinkel: \(angles[batch.index % angles.count]).\(focusInstruction(focus))\n\nQuellen:\n\(block.text)"
            let raw = (try? await complete(system, user, 1300)) ?? ""
            return parseExamFAQ(raw: raw, sources: block.used)
        }

        var seen = Set<String>()
        let unique = results.flatMap { $0 }.filter { entry in
            let key = StudySynthesisPipeline.normalizeForQuoteMatch(entry.question)
            return key.count >= 8 && seen.insert(key).inserted
        }
        return Array(unique.prefix(wanted))
    }

    static func parseExamFAQ(raw: String, sources: [NumberedSource]) -> [ExamFAQEntry] {
        guard let data = extractJSONArrayData(from: raw),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let question = text(item["question"] ?? item["frage"]), let answer = text(item["answer"] ?? item["antwort"]) else { return nil }
            var level = ExamFAQEntry.Level(rawValue: (item["level"] as? String ?? "").lowercased()) ?? .basic
            if level == .basic, question.localizedCaseInsensitiveContains("prüfungsfalle") { level = .pitfall }
            return ExamFAQEntry(question: question, answer: keepingValidCitations(answer, sources: sources), level: level)
        }
    }

    // MARK: Timeline

    /// Course of a disease, procedure or development as an ordered chain of stages.
    public static func generateTimeline(
        topic: String,
        passages: [SearchResultItem],
        settings: HippoSettings,
        focus: String = "",
        completer: StudyLLMCompleter? = nil
    ) async throws -> [TimelineStep] {
        let complete: StudyLLMCompleter = completer ?? { system, user, maxTokens in
            try await completeStudyPrompt(system: system, user: user, settings: settings, maxTokens: maxTokens)
        }
        let block = formatNumberedSources(numbered(passages), maxChars: 14_000)
        let system = """
        Du ordnest einen Verlauf (Krankheitsstadien, Entwicklungsphasen, Ablauf einer Diagnostik oder Therapie) in seine zeitliche oder logische Reihenfolge – ausschließlich nach den gelieferten Quellen.
        3 bis 9 Stationen. „stageLabel“ ist die kurze Bezeichnung (z. B. „Stadium II“, „Tag 3–5“), „timeframeOrTrigger“ Zeitraum oder Auslöser, „keyFindings“ 2 bis 4 kurze Befunde, Merkmale oder Grenzwerte dieser Station (nie leer), „clinicalAction“ das Vorgehen in dieser Station (leer, wenn die Quellen nichts dazu sagen).
        „citationIndices“ enthält die Nummern der verwendeten Quellen.
        Antworte NUR mit einem gültigen JSON-Array ohne Markdown-Fences:
        [{"stageLabel":"Stadium I","title":"Kurzer Titel","timeframeOrTrigger":"ab der 20. SSW","keyFindings":["Befund","Grenzwert"],"clinicalAction":"Maßnahme","citationIndices":[1,3]}]
        """
        let user = "Thema: \(topic)\(focusInstruction(focus))\n\nQuellen:\n\(block.text)"
        return try await structuredAnswer({ try await complete(system, user, 2200) }, parse: { raw -> [TimelineStep]? in
            let steps = parseTimeline(raw: raw, sources: block.used)
            return steps.isEmpty ? nil : steps
        }).value ?? []
    }

    static func parseTimeline(raw: String, sources: [NumberedSource]) -> [TimelineStep] {
        guard let data = extractJSONArrayData(from: raw),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let known = Set(sources.map(\.number))
        return items.compactMap { item in
            let label = text(item["stageLabel"]) ?? ""
            guard let title = text(item["title"]) ?? text(item["stageLabel"]) else { return nil }
            // Some models put the references into the text instead of the list.
            // Some models write one text instead of a list.
            let findings = (item["keyFindings"] as? [Any])?.compactMap(text)
                ?? text(item["keyFindings"]).map { $0.components(separatedBy: CharacterSet(charactersIn: ";\n")).compactMap(text) } ?? []
            let action = text(item["clinicalAction"]) ?? ""
            let listed = (item["citationIndices"] as? [Any] ?? []).compactMap { ($0 as? Int) ?? ($0 as? String).flatMap { Int($0) } }
            let inText = CitationIndexing.cited(in: (findings + [title, action]).joined(separator: " "))
            var seen = Set<Int>()
            let cited = (listed + inText).filter { known.contains($0) && seen.insert($0).inserted }
            func plain(_ s: String) -> String {
                CitationIndexing.renumber(s, mapping: [:]).replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
            }
            return TimelineStep(
                stageLabel: label == title ? "" : plain(label), title: plain(title),
                timeframeOrTrigger: text(item["timeframeOrTrigger"]).map(plain) ?? "",
                keyFindings: findings.map(plain).filter { !$0.isEmpty }, clinicalAction: plain(action), citationIndices: cited
            )
        }
    }

    private static func text(_ value: Any?) -> String? {
        guard let trimmed = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: Sources of artifacts without a single prompt

    /// Sources of a mind map: every node that points into a document, numbered in the order of the nodes.
    public static func mindMapAnchors(_ graph: inout MindMapGraph, db: HippoDatabase, passages: [SearchResultItem]) -> [SourceAnchor] {
        var anchors: [SourceAnchor] = []
        var numberByPlace: [String: Int] = [:]
        let documents = Dictionary(((try? db.listDocuments()) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in graph.nodes.indices where !graph.nodes[i].documentID.isEmpty {
            let node = graph.nodes[i]
            let place = "\(node.documentID)#\(node.pageNumber)"
            if let known = numberByPlace[place] {
                graph.nodes[i].citationIndex = known
                continue
            }
            let number = anchors.count + 1
            if let hit = passages.first(where: { $0.documentID == node.documentID && $0.pageNumber == node.pageNumber }) {
                anchors.append(SourceAnchor(hit: hit, index: number))
            } else {
                let document = documents[node.documentID]
                let page = (try? db.readPages(documentID: node.documentID, from: node.pageNumber, to: node.pageNumber).first?.text) ?? ""
                anchors.append(SourceAnchor(
                    index: number, documentID: node.documentID,
                    documentTitle: HippoTextSanitizer.displayTitle(document?.title ?? node.subtitle),
                    collectionID: document?.collectionID ?? "", pageNumber: node.pageNumber, sectionTitle: node.label,
                    excerpt: HippoTextSanitizer.cleanText(page)
                ))
            }
            numberByPlace[place] = number
            graph.nodes[i].citationIndex = number
        }
        return anchors
    }

    /// Evidence of a past-exam comparison, each place once.
    public static func anchors(of report: ExamCoverageReport) -> [SourceAnchor] {
        var seen = Set<String>()
        return report.items.flatMap(\.evidence).filter { seen.insert($0.id).inserted }.enumerated().map { i, hit in
            SourceAnchor(index: i + 1, documentID: hit.documentID, documentTitle: hit.documentTitle, chunkID: hit.id,
                         pageNumber: hit.pageNumber, sectionTitle: hit.breadcrumb, excerpt: hit.excerpt)
        }
    }
}
