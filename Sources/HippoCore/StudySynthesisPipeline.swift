import Foundation

// MARK: - Study Synthesis Depth & Quality Models

/// Generation depth for `Create / Lernen 2.0` study sheets and study guides.
public enum StudyGenerationDepth: String, Codable, CaseIterable, Identifiable, Sendable {
    case focus = "focus"
    case highYield = "high_yield"
    case thorough = "thorough"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .focus: return "Fokus · Schnell"
        case .highYield: return "High-Yield · 80/20"
        case .thorough: return "Gründlich · Ganzes Modul"
        }
    }

    public var subtitle: String {
        switch self {
        case .focus: return "1 Thema, direkter Durchlauf mit Abbildungs-Manifest & Wiederholungsschutz"
        case .highYield: return "Kompakte Kernfakten, Grenzwerte & Red Flags für schnelles Wiederholen"
        case .thorough: return "Geht durch alle Dokumente im Bereich und ergänzt am Ende, was noch fehlt"
        }
    }

    public var symbol: String {
        switch self {
        case .focus: return "bolt.fill"
        case .highYield: return "sparkles"
        case .thorough: return "books.vertical.fill"
        }
    }
}

/// Atomic verified key fact extracted during Stage 1 of the synthesis pipeline.
public struct StudyKeyFact: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var category: String // definition | value | mechanism | diagnosis | therapy | red_flag | general
    public var documentID: String
    public var documentTitle: String
    public var pageNumber: Int
    public var quote: String
    public var importance: Int // 1..3 (3 = exam-critical)
    public var quoteVerified: Bool
    /// Number of the passage the fact was read from.
    public var citationIndex: Int?

    public init(
        id: String = UUID().uuidString,
        text: String,
        category: String = "general",
        documentID: String = "",
        documentTitle: String = "",
        pageNumber: Int = 1,
        quote: String = "",
        importance: Int = 2,
        quoteVerified: Bool = false,
        citationIndex: Int? = nil
    ) {
        self.id = id
        self.text = text
        self.category = category
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.pageNumber = pageNumber
        self.quote = quote
        self.importance = max(1, min(3, importance))
        self.quoteVerified = quoteVerified
        self.citationIndex = citationIndex
    }

    /// "(Title, S. 7) [12]"
    var sourceNote: String { "(\(documentTitle), S. \(pageNumber))" + (citationIndex.map { " [\($0)]" } ?? "") }
}

/// Compact text manifest entry representing an extracted PDF figure/table usable via `[ABB:F1]`.
public struct StudyFigureManifestEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String // short manifest tag, e.g. "F1"
    public var figureID: String
    public var documentID: String
    public var documentTitle: String
    public var pageNumber: Int
    public var label: String
    public var caption: String
    public var imagePath: String

    public init(
        id: String,
        figureID: String,
        documentID: String,
        documentTitle: String,
        pageNumber: Int,
        label: String,
        caption: String,
        imagePath: String
    ) {
        self.id = id
        self.figureID = figureID
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.pageNumber = pageNumber
        self.label = label
        self.caption = caption
        self.imagePath = imagePath
    }

    public var manifestLine: String {
        let cap = caption.isEmpty ? label : caption
        return "[ABB:\(id)] | \(documentTitle), S. \(pageNumber) | \(String(cap.prefix(160)))"
    }
}

public struct StudyCompressionWarning: Codable, Equatable, Sendable {
    public var sectionTitle: String
    public var sourceChars: Int
    public var outputChars: Int
    public var ratio: Double
    public var splitRetried: Bool

    public init(sectionTitle: String, sourceChars: Int, outputChars: Int, ratio: Double, splitRetried: Bool) {
        self.sectionTitle = sectionTitle
        self.sourceChars = sourceChars
        self.outputChars = outputChars
        self.ratio = ratio
        self.splitRetried = splitRetried
    }
}

/// Persisted inside `StudyArtifact.payloadJSON` and surfaced in the Create quality badge/tab.
public struct StudyQualityReport: Codable, Equatable, Sendable {
    public static func parallelText(_ count: Int) -> String {
        count <= 1 ? "Eine Anfrage nach der anderen".localizedText() : "%@ Anfragen gleichzeitig".localizedText("\(count)")
    }

    public var depth: StudyGenerationDepth
    public var totalSourceDocuments: Int
    public var totalSourceChars: Int
    public var totalKeyFacts: Int
    public var verifiedQuoteCount: Int
    public var coveredKeyFacts: Int
    public var coveragePercent: Int
    public var missingFactSummaries: [String]
    public var contradictionsFound: Int
    public var compressionWarnings: [StudyCompressionWarning]
    public var sectionsGenerated: Int
    public var figuresReferenced: Int
    public var durationSeconds: Double
    public var parallelSlotsUsed: Int
    public var figures: [StudyFigureManifestEntry]
    /// Only for thorough sheets; missing in those of earlier versions.
    public var reading: StudySynthesisPipeline.ScopeReading?

    public init(
        depth: StudyGenerationDepth = .focus,
        totalSourceDocuments: Int = 0,
        totalSourceChars: Int = 0,
        totalKeyFacts: Int = 0,
        verifiedQuoteCount: Int = 0,
        coveredKeyFacts: Int = 0,
        coveragePercent: Int = 100,
        missingFactSummaries: [String] = [],
        contradictionsFound: Int = 0,
        compressionWarnings: [StudyCompressionWarning] = [],
        sectionsGenerated: Int = 1,
        figuresReferenced: Int = 0,
        durationSeconds: Double = 0,
        parallelSlotsUsed: Int = 1,
        figures: [StudyFigureManifestEntry] = [],
        reading: StudySynthesisPipeline.ScopeReading? = nil
    ) {
        self.depth = depth
        self.totalSourceDocuments = totalSourceDocuments
        self.totalSourceChars = totalSourceChars
        self.totalKeyFacts = totalKeyFacts
        self.verifiedQuoteCount = verifiedQuoteCount
        self.coveredKeyFacts = coveredKeyFacts
        self.coveragePercent = max(0, min(100, coveragePercent))
        self.missingFactSummaries = missingFactSummaries
        self.contradictionsFound = contradictionsFound
        self.compressionWarnings = compressionWarnings
        self.sectionsGenerated = sectionsGenerated
        self.figuresReferenced = figuresReferenced
        self.durationSeconds = durationSeconds
        self.parallelSlotsUsed = max(1, parallelSlotsUsed)
        self.reading = reading
        self.figures = figures
    }

    public static func decode(from payloadJSON: String) -> StudyQualityReport? {
        guard !payloadJSON.isEmpty, let data = payloadJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(StudyQualityReport.self, from: data)
    }

    public func encodeJSON() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

public enum StudySynthesisStage: String, Sendable, Equatable {
    case inventory
    case keyfacts
    case briefs
    case writing
    case coverage
    case done
}

public struct StudySynthesisProgress: Sendable, Equatable {
    public var stage: StudySynthesisStage
    public var message: String
    public var completedSteps: Int
    public var totalSteps: Int
    public var activeSlots: Int
    public var maxSlots: Int
    public var partialMarkdown: String?

    public init(
        stage: StudySynthesisStage,
        message: String,
        completedSteps: Int = 0,
        totalSteps: Int = 1,
        activeSlots: Int = 1,
        maxSlots: Int = 1,
        partialMarkdown: String? = nil
    ) {
        self.stage = stage
        self.message = message
        self.completedSteps = completedSteps
        self.totalSteps = max(1, totalSteps)
        self.activeSlots = activeSlots
        self.maxSlots = max(1, maxSlots)
        self.partialMarkdown = partialMarkdown
    }
}

public struct StudySynthesisResult: Sendable, Equatable {
    public var markdown: String
    public var report: StudyQualityReport
    public var keyFacts: [StudyKeyFact]
    public var figures: [StudyFigureManifestEntry]
    /// Sources the `[n]` references in `markdown` point to.
    public var anchors: [SourceAnchor]

    public init(
        markdown: String,
        report: StudyQualityReport,
        keyFacts: [StudyKeyFact],
        figures: [StudyFigureManifestEntry],
        anchors: [SourceAnchor] = []
    ) {
        self.markdown = markdown
        self.report = report
        self.keyFacts = keyFacts
        self.figures = figures
        self.anchors = anchors
    }
}

/// Injectable completion function so the entire 5-stage pipeline is deterministic & unit-testable with stubs.
public typealias StudyLLMCompleter = @Sendable (
    _ system: String,
    _ prompt: String,
    _ maxTokens: Int
) async throws -> String

// MARK: - 5-Stage Map-Reduce Study Synthesis Pipeline

public enum StudySynthesisPipeline {

    /// Internal source block grouped for a document or outline section.
    public struct SourceSectionGroup: Sendable {
        public var title: String
        public var documentIDs: [String]
        public var citationHeader: String
        public var text: String
        public var pageStart: Int
        public var pageEnd: Int
        public var figures: [StudyFigureManifestEntry]
        /// The documents of a shared section on their own; empty when it holds only one.
        public var parts: [SourceSectionGroup]

        public init(
            title: String,
            documentIDs: [String],
            citationHeader: String,
            text: String,
            pageStart: Int = 1,
            pageEnd: Int = 1,
            figures: [StudyFigureManifestEntry] = [],
            parts: [SourceSectionGroup] = []
        ) {
            self.title = title
            self.documentIDs = documentIDs
            self.citationHeader = citationHeader
            self.text = text
            self.pageStart = pageStart
            self.pageEnd = pageEnd
            self.figures = figures
            self.parts = parts
        }
    }

    private struct SectionBrief: Sendable {
        let index: Int
        let group: SourceSectionGroup
        let facts: [StudyKeyFact]
        let conflictHints: [String]
    }

    /// Runs the local-LLM-safe 5-stage synthesis pipeline (Focus, High-Yield, or Thorough Multi-Doc Map-Reduce).
    public static func synthesize(
        kind: StudyArtifactKind,
        topic: String,
        depth: StudyGenerationDepth,
        db: HippoDatabase? = nil,
        scope: ScopeFilter = ScopeFilter(),
        passages: [SearchResultItem],
        pictures: [StudyFigureManifestEntry]? = nil,
        settings: HippoSettings,
        focus: String = "",
        coversWholeScope: Bool = true,
        enableCoverageCheck: Bool? = nil,
        completer: StudyLLMCompleter? = nil,
        onProgress: (@Sendable (StudySynthesisProgress) -> Void)? = nil
    ) async throws -> StudySynthesisResult {
        // The optional emphasis travels with the topic line of every prompt.
        let topicLine = topic + StudyStudioService.focusInstruction(focus)
        let startedAt = Date()
        let runCoverage = enableCoverageCheck ?? (depth == .thorough)
        let (concurrency, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .create, settings: settings)
        let activeCompleter: StudyLLMCompleter = completer ?? { sys, usr, maxTok in
            try await StudyStudioService.completeStudyPrompt(system: sys, user: usr, settings: settings, maxTokens: maxTok)
        }

        // MARK: Stage 0 — Inventory, Outline & Figure Manifest (0 LLM)
        onProgress?(StudySynthesisProgress(
            stage: .inventory,
            message: "Gliederung wird aufgebaut …".localizedText(),
            completedSteps: 0,
            totalSteps: 5,
            activeSlots: 1,
            maxSlots: concurrency
        ))

        let (groups, allFigures, docCount, anchors, reading) = buildInventory(
            kind: kind,
            topic: topic,
            depth: depth,
            db: db,
            scope: scope,
            passages: passages,
            pictures: pictures,
            coversWholeScope: coversWholeScope
        )

        guard !groups.isEmpty else {
            throw NSError(
                domain: "HippoStudy",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Keine passenden Quellen im gewählten Bereich gefunden.".localizedText()]
            )
        }

        let totalSourceChars = groups.reduce(0) { $0 + $1.text.count }

        // Fast single-pass path for Focus mode when corpus fits comfortably in one window
        if depth == .focus && groups.count == 1 && kind != .sourceDiff {
            return try await runFocusedSinglePass(
                kind: kind,
                topic: topicLine,
                group: groups[0],
                anchors: anchors,
                figures: allFigures,
                docCount: docCount,
                totalSourceChars: totalSourceChars,
                startedAt: startedAt,
                completer: activeCompleter,
                onProgress: onProgress
            )
        }

        // Type-separated Source Diff fast path (dedicated lecture vs textbook comparison)
        if kind == .sourceDiff && depth != .thorough {
            return try await runSeparatedSourceDiff(
                topic: topicLine,
                passages: passages,
                db: db,
                scope: scope,
                figures: allFigures,
                startedAt: startedAt,
                completer: activeCompleter,
                onProgress: onProgress
            )
        }

        // MARK: Stage 1 — Keyfact Inventory (parallel via LLMWorkScheduler, with a fallback without a language model)
        struct ExtractionWindow: Sendable {
            let groupIndex: Int
            let sectionTitle: String
            let documentID: String
            let documentTitle: String
            let pageStart: Int
            let text: String
        }

        // Many sections: longer windows instead of facts from the first sections only.
        let windowChars = depth == .thorough ? max(3200, StudySectionPlan.sectionLength / max(1, 40 / groups.count) + 200) : 3200
        let factsPerWindow = windowChars > 5000 ? 12 : 8
        var windows: [ExtractionWindow] = []
        for (gi, g) in groups.enumerated() {
            let slices = sliceIntoWindows(g.text, windowChars: windowChars, overlapChars: 180)
            for s in slices {
                windows.append(ExtractionWindow(
                    groupIndex: gi,
                    sectionTitle: g.title,
                    documentID: g.documentIDs.first ?? "",
                    documentTitle: g.citationHeader,
                    pageStart: g.pageStart,
                    text: s
                ))
            }
        }
        // Cap windows in High-Yield mode so 80/20 stays snappy even on large folders
        let maxWindows = depth == .highYield ? min(windows.count, 10) : windows.count
        let activeWindows = Array(windows.prefix(maxWindows))

        onProgress?(StudySynthesisProgress(
            stage: .keyfacts,
            message: "Wichtige Fakten werden gesammelt …".localizedText(),
            completedSteps: 0,
            totalSteps: max(1, activeWindows.count),
            activeSlots: min(concurrency, activeWindows.count),
            maxSlots: concurrency
        ))

        let inventorySystem = """
        Du extrahierst prüfungsrelevante, atomare Kernfakten aus Fachtexten (Definitionen, Grenzwerte, Dosierungen, Mechanismen, Diagnostik, Erstlinientherapie, Red Flags).
        Antworte NUR mit einem gültigen JSON-Array ohne Markdown-Fences:
        [{"text":"Eigenständiger präziser Fakt","category":"value|definition|mechanism|diagnosis|therapy|red_flag","importance":3,"quote":"wörtlicher kurzer Beleg (5-14 Wörter) aus dem Text"}]
        Maximal \(factsPerWindow) wichtigste Fakten pro Abschnitt. Erfinde nichts.
        """

        let extractedPerWindow: [(Int, [StudyKeyFact])] = try await LLMWorkScheduler.shared.runBounded(
            items: activeWindows,
            maxConcurrency: concurrency,
            isRemote: isRemote,
            settings: settings,
            onProgress: { done, total in
                onProgress?(StudySynthesisProgress(
                    stage: .keyfacts,
                    message: "Wichtige Fakten: Teil %@ von %@ …".localizedText("\(done)", "\(total)"),
                    completedSteps: done,
                    totalSteps: total,
                    activeSlots: min(concurrency, max(1, total - done)),
                    maxSlots: concurrency
                ))
            }
        ) { win in
            let parts = CachedPromptParts(
                stableSystemPrefix: inventorySystem,
                variableUserPrompt: "Abschnitt: \(win.sectionTitle) (\(win.documentTitle), S. \(win.pageStart))\n\nText:\n\(win.text)"
            )
            var parsed: [StudyKeyFact] = []
            if let raw = try? await activeCompleter(parts.stableSystemPrefix, parts.variableUserPrompt, factsPerWindow > 8 ? 1600 : 900) {
                parsed = parseKeyFacts(
                    raw: raw,
                    sourceText: win.text,
                    documentID: win.documentID,
                    documentTitle: win.documentTitle,
                    pageNumber: win.pageStart
                )
            }
            if parsed.isEmpty {
                // Deterministic fallback without a language model so small models never leave a section without anchors
                parsed = extractDeterministicNumericFacts(
                    from: win.text.replacingOccurrences(of: #"\[\d{1,3}\] S\. \d+ · [^\n]*\n"#, with: "\n", options: .regularExpression),
                    documentID: win.documentID,
                    documentTitle: win.documentTitle,
                    pageNumber: win.pageStart
                )
            }
            for i in parsed.indices {
                guard let place = passageLabel(before: parsed[i].quote, in: win.text) else { continue }
                parsed[i].citationIndex = place.number
                parsed[i].pageNumber = place.page
            }
            return (win.groupIndex, parsed)
        }

        var factsByGroup: [Int: [StudyKeyFact]] = [:]
        var allFactsRaw: [StudyKeyFact] = []
        for (gi, facts) in extractedPerWindow {
            factsByGroup[gi, default: []].append(contentsOf: facts)
            allFactsRaw.append(contentsOf: facts)
        }
        let dedupedFacts = deduplicateKeyFacts(allFactsRaw)
        let verifiedQuotes = dedupedFacts.filter(\.quoteVerified).count

        // MARK: Stage 2 — Section Briefs & Cross-Document Conflict Detection (0 LLM)
        onProgress?(StudySynthesisProgress(
            stage: .briefs,
            message: "%@ Fakten werden geordnet und auf Widersprüche geprüft …".localizedText("\(dedupedFacts.count)"),
            completedSteps: 1,
            totalSteps: 1,
            activeSlots: 1,
            maxSlots: concurrency
        ))

        let conflicts = detectCrossDocumentConflicts(facts: dedupedFacts)

        let briefs: [SectionBrief] = groups.enumerated().map { idx, g in
            let sectionFacts = deduplicateKeyFacts(factsByGroup[idx] ?? [])
            let relatedConflicts = conflicts.filter { c in
                sectionFacts.contains { f in c.lowercased().contains(String(f.text.prefix(18)).lowercased()) }
            }
            return SectionBrief(index: idx, group: g, facts: sectionFacts, conflictHints: Array(relatedConflicts.prefix(3)))
        }

        // MARK: Stage 3 — Parallel Section Writing + Prefix Cache + Live Preview + Compression Guard
        let writerSystem = sectionWriterSystemPrompt(kind: kind, depth: depth)
        let sectionAccumulator = SectionPreviewAccumulator(totalSections: briefs.count, header: "# \(resolvedDocumentTitle(kind: kind, topic: topic))\n")

        struct WrittenSection: Sendable {
            let index: Int
            let title: String
            let markdown: String
            let warning: StudyCompressionWarning?
        }

        let writtenSections: [WrittenSection] = try await LLMWorkScheduler.shared.runBounded(
            items: briefs,
            maxConcurrency: concurrency,
            isRemote: isRemote,
            settings: settings
        ) { brief in
            let userPrompt = buildSectionWriterPrompt(
                topic: topicLine,
                kind: kind,
                depth: depth,
                brief: brief,
                totalSections: briefs.count
            )
            let parts = CachedPromptParts(stableSystemPrefix: writerSystem, variableUserPrompt: userPrompt)
            let maxTok = depth == .highYield ? 1200 : 3200
            let raw = try await activeCompleter(parts.stableSystemPrefix, parts.variableUserPrompt, maxTok)
            var clean = withoutBrokenEnd(LLMRepetitionGuard.sanitize(raw).text)

            var warning: StudyCompressionWarning? = nil
            let eval = evaluateCompression(sourceChars: brief.group.text.count, outputChars: clean.count, depth: depth)
            if !eval.ok {
                // Automatic 2-way split retry when a thorough section dropped too much source detail
                if depth == .thorough && brief.group.text.count >= 2400 {
                    let (leftText, rightText) = splitTextCleanly(brief.group.text)
                    let leftBrief = SectionBrief(
                        index: brief.index,
                        group: SourceSectionGroup(
                            title: "\(brief.group.title) (Teil 1)",
                            documentIDs: brief.group.documentIDs,
                            citationHeader: brief.group.citationHeader,
                            text: leftText,
                            pageStart: brief.group.pageStart,
                            pageEnd: brief.group.pageEnd,
                            figures: brief.group.figures
                        ),
                        facts: Array(brief.facts.prefix(max(1, brief.facts.count / 2))),
                        conflictHints: brief.conflictHints
                    )
                    let rightBrief = SectionBrief(
                        index: brief.index,
                        group: SourceSectionGroup(
                            title: "\(brief.group.title) (Teil 2)",
                            documentIDs: brief.group.documentIDs,
                            citationHeader: brief.group.citationHeader,
                            text: rightText,
                            pageStart: brief.group.pageStart,
                            pageEnd: brief.group.pageEnd,
                            figures: []
                        ),
                        facts: Array(brief.facts.dropFirst(brief.facts.count / 2)),
                        conflictHints: []
                    )
                    if let r1 = try? await activeCompleter(writerSystem, buildSectionWriterPrompt(topic: topicLine, kind: kind, depth: depth, brief: leftBrief, totalSections: briefs.count), 1600),
                       let r2 = try? await activeCompleter(writerSystem, buildSectionWriterPrompt(topic: topicLine, kind: kind, depth: depth, brief: rightBrief, totalSections: briefs.count), 1600) {
                        let merged = [LLMRepetitionGuard.sanitize(r1).text, LLMRepetitionGuard.sanitize(r2).text]
                            .map(withoutBrokenEnd)
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n\n")
                        if merged.count > clean.count {
                            clean = merged
                        }
                        let reEval = evaluateCompression(sourceChars: brief.group.text.count, outputChars: clean.count, depth: depth)
                        warning = StudyCompressionWarning(
                            sectionTitle: brief.group.title,
                            sourceChars: brief.group.text.count,
                            outputChars: clean.count,
                            ratio: reEval.ratio,
                            splitRetried: true
                        )
                    }
                } else {
                    warning = StudyCompressionWarning(
                        sectionTitle: brief.group.title,
                        sourceChars: brief.group.text.count,
                        outputChars: clean.count,
                        ratio: eval.ratio,
                        splitRetried: false
                    )
                }
            }

            for part in droppedParts(of: brief.group, in: clean) {
                let numbers = passageNumbers(in: part.text)
                let extra = SectionBrief(index: brief.index, group: part, facts: brief.facts.filter { $0.citationIndex.map(numbers.contains) ?? false }, conflictHints: [])
                guard let raw = try? await activeCompleter(writerSystem, buildSectionWriterPrompt(topic: topicLine, kind: kind, depth: depth, brief: extra, totalSections: briefs.count), 1400) else { continue }
                let text = withoutBrokenEnd(LLMRepetitionGuard.sanitize(raw).text)
                    .replacingOccurrences(of: #"(?m)^#{1,2} "#, with: "### ", options: .regularExpression)
                if !text.isEmpty { clean += "\n\n" + (text.hasPrefix("#") ? text : "### \(part.title)\n\n\(text)") }
            }

            let headed = ensureSectionHeading(clean, title: brief.group.title, index: brief.index + 1)
            let snapshot = await sectionAccumulator.record(index: brief.index, text: headed)
            onProgress?(StudySynthesisProgress(
                stage: .writing,
                message: "Abschnitt %@ von %@ geschrieben …".localizedText("\(snapshot.done)", "\(briefs.count)"),
                completedSteps: snapshot.done,
                totalSteps: briefs.count,
                activeSlots: min(concurrency, max(1, briefs.count - snapshot.done)),
                maxSlots: concurrency,
                partialMarkdown: snapshot.markdown
            ))

            return WrittenSection(index: brief.index, title: brief.group.title, markdown: headed, warning: warning)
        }

        var sectionTexts = writtenSections.sorted { $0.index < $1.index }.map(\.markdown)
        let warnings = writtenSections.compactMap(\.warning)
        let docTitle = resolvedDocumentTitle(kind: kind, topic: topic)

        // MARK: Stage 4 — Coverage-Gate (Targeted Single-Sentence Patching, max +25 % growth)
        let importantFacts = dedupedFacts.filter { $0.importance >= 2 }
        let checkFacts = importantFacts.isEmpty ? dedupedFacts : importantFacts

        var assembledBody = sectionTexts.joined(separator: "\n\n")
        var coverageEval = evaluateFactCoverage(facts: checkFacts, in: assembledBody)

        if runCoverage && !coverageEval.missing.isEmpty {
            onProgress?(StudySynthesisProgress(
                stage: .coverage,
                message: "%@ fehlende Fakten werden ergänzt …".localizedText("\(coverageEval.missing.count)"),
                completedSteps: 0,
                totalSteps: 1,
                activeSlots: 1,
                maxSlots: concurrency,
                partialMarkdown: "# \(docTitle)\n\n" + assembledBody
            ))

            // Group missing facts into small batches (max 4 per batch, max 3 batches) for targeted bullet patching
            let missingToPatch = Array(coverageEval.missing.prefix(12))
            let batches = stride(from: 0, to: missingToPatch.count, by: 4).map {
                Array(missingToPatch[$0..<min($0 + 4, missingToPatch.count)])
            }
            let patchSystem = """
            Du ergänzt ein bestehendes medizinisches Lernblatt minimal-invasiv um wenige fehlende Prüfungsfakten.
            Gib NUR 1 präzise, knappe Bulletpoint-Zeile pro Fakt zurück (kein Umschreiben des restlichen Textes, max. 1–2 Sätze pro Fakt, mit der Quellennummer in eckigen Klammern aus der Vorgabe).
            Format:
            - **Stichwort:** Präziser Fakt [12]
            """
            let patchedBlocks: [String] = try await LLMWorkScheduler.shared.runBounded(
                items: batches,
                maxConcurrency: min(concurrency, batches.count),
                isRemote: isRemote,
                settings: settings
            ) { batch in
                let list = batch.map { "- \($0.text) \($0.sourceNote)" }.joined(separator: "\n")
                let prompt = "Thema: \(topic)\n\nNoch fehlende Kernfakten (bitte jeweils als genau einen knappen Merksatz-Bullet ergänzen):\n\(list)"
                let raw = (try? await activeCompleter(patchSystem, prompt, 480)) ?? ""
                return LLMRepetitionGuard.sanitize(raw).text.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let addition = patchedBlocks.filter { !$0.isEmpty }.joined(separator: "\n")
            // Enforce strict max +25 % length growth guard
            let maxAllowedExtra = max(450, Int(Double(assembledBody.count) * 0.25))
            if !addition.isEmpty {
                let boundedAddition = addition.count > maxAllowedExtra ? String(addition.prefix(maxAllowedExtra)) : addition
                let supplement = "## \("Ergänzte Prüfungsfakten".localizedText())\n\n\(boundedAddition)"
                sectionTexts.append(supplement)
                assembledBody = sectionTexts.joined(separator: "\n\n")
                coverageEval = evaluateFactCoverage(facts: checkFacts, in: assembledBody)
            }
        }

        // Only the passages the text really cites stay in the source list, numbered in the order of appearance.
        let finished = StudyTextFinisher.finish(assembledBody, figures: allFigures)
        let (finalMarkdown, usedAnchors) = CitationIndexing.compact(text: "# \(docTitle)\n\n\(finished)", anchors: anchors)

        let referencedFigureIDs = extractReferencedFigureIDs(from: finalMarkdown)
        let usedFigures = allFigures.filter { referencedFigureIDs.contains($0.id) || referencedFigureIDs.contains($0.figureID) }

        let totalFacts = checkFacts.count
        let coveredCount = totalFacts - coverageEval.missing.count
        let coveragePct = totalFacts > 0 ? Int((Double(coveredCount) / Double(totalFacts) * 100.0).rounded()) : 100

        let report = StudyQualityReport(
            depth: depth,
            totalSourceDocuments: docCount,
            totalSourceChars: totalSourceChars,
            totalKeyFacts: totalFacts,
            verifiedQuoteCount: verifiedQuotes,
            coveredKeyFacts: coveredCount,
            coveragePercent: coveragePct,
            missingFactSummaries: coverageEval.missing.prefix(8).map(\.text),
            contradictionsFound: conflicts.count,
            compressionWarnings: warnings,
            sectionsGenerated: sectionTexts.count,
            figuresReferenced: usedFigures.count,
            durationSeconds: Date().timeIntervalSince(startedAt),
            parallelSlotsUsed: concurrency,
            figures: allFigures,
            reading: reading
        )

        onProgress?(StudySynthesisProgress(
            stage: .done,
            message: "Fertig: %@ %% der wichtigen Fakten enthalten".localizedText("\(coveragePct)"),
            completedSteps: 1,
            totalSteps: 1,
            activeSlots: 0,
            maxSlots: concurrency,
            partialMarkdown: finalMarkdown
        ))

        return StudySynthesisResult(
            markdown: finalMarkdown,
            report: report,
            keyFacts: dedupedFacts,
            figures: allFigures,
            anchors: usedAnchors
        )
    }

    /// Label `[12] S. 7 · …` of the passage that contains `quote`.
    private static func passageLabel(before quote: String, in text: String) -> (number: Int, page: Int)? {
        let head = quote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)
        guard head.count >= 8, let found = text.range(of: head, options: [.caseInsensitive, .diacriticInsensitive]),
              let label = text.range(of: #"\[\d{1,3}\] S\. \d+"#, options: .regularExpression, range: lastLabelSearchRange(in: text, upTo: found.lowerBound)) else { return nil }
        let numbers = text[label].split { !$0.isNumber }.compactMap { Int($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
    }

    /// Start of the last label before `end` (regular expressions cannot search backwards).
    private static func lastLabelSearchRange(in text: String, upTo end: String.Index) -> Range<String.Index> {
        guard let last = text.range(of: "] S. ", options: .backwards, range: text.startIndex..<end),
              let open = text.range(of: "[", options: .backwards, range: text.startIndex..<last.lowerBound) else { return end..<end }
        return open.lowerBound..<text.endIndex
    }

    // MARK: - Single-Pass Focus & Type-Separated Source Diff Helpers

    private static func runFocusedSinglePass(
        kind: StudyArtifactKind,
        topic: String,
        group: SourceSectionGroup,
        anchors: [SourceAnchor],
        figures: [StudyFigureManifestEntry],
        docCount: Int,
        totalSourceChars: Int,
        startedAt: Date,
        completer: StudyLLMCompleter,
        onProgress: (@Sendable (StudySynthesisProgress) -> Void)?
    ) async throws -> StudySynthesisResult {
        onProgress?(StudySynthesisProgress(
            stage: .writing,
            message: "%@ wird erstellt …".localizedText(kind.displayName.localizedText()),
            completedSteps: 0,
            totalSteps: 1,
            activeSlots: 1,
            maxSlots: 1
        ))
        let figureHint: String = figures.isEmpty ? "" : """

        Verfügbare Abbildungen (nur einbinden, wenn sie genau den Absatz zeigen: Tag [ABB:F1] usw. allein in eine eigene Zeile, höchstens 3):
        \(figures.prefix(6).map(\.manifestLine).joined(separator: "\n"))
        """
        let sys = sectionWriterSystemPrompt(kind: kind, depth: .focus)
        let usr = """
        Thema: \(topic)
        Format: \(kind.displayName)
        \(figureHint)

        Quellen:
        \(String(group.text.prefix(15_000)))
        """
        // Enough for a complete text; with less, long sheets ended in the middle of a sentence.
        let raw = try await completer(sys, usr, 4200)
        // Numbers stay as the model saw them; references to passages that do not exist are removed.
        let numbers = Dictionary(anchors.map { ($0.index, $0.index) }, uniquingKeysWith: { first, _ in first })
        let clean = CitationIndexing.renumber(StudyTextFinisher.finish(LLMRepetitionGuard.sanitize(raw).text, figures: figures), mapping: numbers)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let refIDs = extractReferencedFigureIDs(from: clean)
        let usedFigs = figures.filter { refIDs.contains($0.id) || refIDs.contains($0.figureID) }
        let report = StudyQualityReport(
            depth: .focus,
            totalSourceDocuments: docCount,
            totalSourceChars: totalSourceChars,
            totalKeyFacts: 0,
            verifiedQuoteCount: 0,
            coveredKeyFacts: 0,
            coveragePercent: 100,
            missingFactSummaries: [],
            contradictionsFound: 0,
            compressionWarnings: [],
            sectionsGenerated: 1,
            figuresReferenced: usedFigs.count,
            durationSeconds: Date().timeIntervalSince(startedAt),
            parallelSlotsUsed: 1,
            figures: figures
        )
        return StudySynthesisResult(markdown: clean, report: report, keyFacts: [], figures: figures, anchors: anchors)
    }

    private static func runSeparatedSourceDiff(
        topic: String,
        passages: [SearchResultItem],
        db: HippoDatabase?,
        scope: ScopeFilter,
        figures: [StudyFigureManifestEntry],
        startedAt: Date,
        completer: StudyLLMCompleter,
        onProgress: (@Sendable (StudySynthesisProgress) -> Void)?
    ) async throws -> StudySynthesisResult {
        onProgress?(StudySynthesisProgress(
            stage: .writing,
            message: "Vorlesung & Lehrbuch werden getrennt abgeglichen …".localizedText(),
            completedSteps: 0,
            totalSteps: 1,
            activeSlots: 1,
            maxSlots: 1
        ))
        let separated = StudyStudioService.separateSourcesForDiff(passages: passages, db: db, scope: scope)
        let formatted = StudyStudioService.formatSeparatedDiffSources(separated)
        let sys = """
        Du vergleichst zwei getrennte Quellentypen streng quellengeerdet:
        - [V1], [V2], … = Vorlesung / Skript / Folien
        - [L1], [L2], … = Lehrbuch / Leitlinie / Fachartikel / Kompendium

        Was in die vier Abschnitte gehört (wiederhole diese Erläuterung nicht):
        1: Aussagen, die in beiden Quellentypen stehen, jeweils mit einem Beleg aus jedem Typ.
        2: Betonungen, Merksätze oder Werte, die nur in den Vorlesungsquellen stehen.
        3: Mechanismen, Differenzialdiagnosen oder Kriterien, die nur in den Lehrbuchquellen stehen.
        4: eine Tabelle `Merkmal | Vorlesung | Lehrbuch/Leitlinie | Bewertung` für unterschiedliche Grenzwerte, Dosierungen oder Empfehlungen; gibt es keine, ein Satz dazu.
        Belege stehen einzeln in Klammern, z. B. [V1] oder [V1, L2], nie als Bereich. Beginne ohne Vorbemerkung mit der ersten Überschrift.

        Antworte genau mit diesen vier Überschriften und Inhalt darunter:
        ## 1. Übereinstimmungen
        ## 2. Nur in Vorlesung / Skript (Klausur-Schwerpunkte)
        ## 3. Nur in Lehrbuch / Leitlinie (Vertiefung)
        ## 4. Abweichungen & Widersprüche
        """
        let usr = "Thema: \(topic)\n\n\(formatted)"
        let raw = try await completer(sys, usr, 4200)
        let (clean, anchors) = resolveDiffLabels(StudyTextFinisher.finish(LLMRepetitionGuard.sanitize(raw).text, figures: []), separated: separated, prompt: formatted)
        let uniqueDocs = Set(passages.map(\.documentID)).count
        let report = StudyQualityReport(
            depth: .focus,
            totalSourceDocuments: max(1, uniqueDocs),
            totalSourceChars: formatted.count,
            totalKeyFacts: 0,
            verifiedQuoteCount: 0,
            coveredKeyFacts: 0,
            coveragePercent: 100,
            missingFactSummaries: [],
            contradictionsFound: separated.lecture.isEmpty || separated.textbook.isEmpty ? 0 : 1,
            compressionWarnings: [],
            sectionsGenerated: 4,
            figuresReferenced: 0,
            durationSeconds: Date().timeIntervalSince(startedAt),
            parallelSlotsUsed: 1,
            figures: figures
        )
        return StudySynthesisResult(markdown: clean, report: report, keyFacts: [], figures: figures, anchors: anchors)
    }

    /// Turns the prompt's `[V1]` / `[L2]` labels into the numbers of one source list: lecture first, then textbook.
    static func resolveDiffLabels(
        _ text: String,
        separated: StudyStudioService.SeparatedDiffSources,
        prompt: String
    ) -> (text: String, anchors: [SourceAnchor]) {
        let lecture = separated.lecture.enumerated().filter { prompt.contains("[V\($0.offset + 1)]") }.map(\.element)
        let textbook = separated.textbook.enumerated().filter { prompt.contains("[L\($0.offset + 1)]") }.map(\.element)
        let anchors = (lecture + textbook).enumerated().map { SourceAnchor(hit: $0.element, index: $0.offset + 1) }
        let pattern = try! NSRegularExpression(pattern: #"\[\s*((?:[VL]\s*[\dx]+)(?:\s*[,;/–-]\s*[VL]\s*[\dx]+)*)\s*\]"#)
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let numbers = ns.substring(with: match.range(at: 1)).components(separatedBy: CharacterSet(charactersIn: ",;/–-")).compactMap { part -> Int? in
                let label = part.trimmingCharacters(in: .whitespaces)
                guard let n = Int(label.dropFirst().trimmingCharacters(in: .whitespaces)), n >= 1 else { return nil }
                if label.hasPrefix("V") { return n <= lecture.count ? n : nil }
                return n <= textbook.count ? lecture.count + n : nil
            }
            if !numbers.isEmpty { result += "[" + numbers.map(String.init).joined(separator: ", ") + "]" }
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return (result.trimmingCharacters(in: .whitespacesAndNewlines), anchors)
    }

    // MARK: - Stage 0 Inventory Builder

    public static func buildInventory(
        kind: StudyArtifactKind,
        topic: String,
        depth: StudyGenerationDepth,
        db: HippoDatabase?,
        scope: ScopeFilter,
        passages: [SearchResultItem],
        pictures: [StudyFigureManifestEntry]? = nil,
        coversWholeScope: Bool = true
    ) -> (groups: [SourceSectionGroup], figures: [StudyFigureManifestEntry], documentCount: Int, anchors: [SourceAnchor], reading: ScopeReading?) {
        // Load scoped figures for selective text manifest (max 18 total, 2–3 per section)
        let docIDsFromPassages = Array(Set(passages.map(\.documentID)).filter { !$0.isEmpty })
        let resolvedScopeDocIDs: [String]? = {
            if let db, let scoped = try? db.resolveScopedDocumentIDs(scope), !scoped.isEmpty {
                return Array(scoped)
            }
            return docIDsFromPassages.isEmpty ? nil : docIDsFromPassages
        }()

        // The app hands over pictures it has looked at. Without them everything that was cut out of a page counts as a figure.
        var allFigures: [StudyFigureManifestEntry] = pictures ?? []
        let figureDocIDs = depth == .thorough ? resolvedScopeDocIDs : docIDsFromPassages
        if pictures == nil, let db, let rawFigs = try? db.listFigures(documentIDs: figureDocIDs, tablesOnly: false, filterText: "", limit: 4_000) {
            let fitting = fittingFigures(rawFigs, topic: topic, passages: passages, onlyFromPassages: depth != .thorough)
            for (i, fig) in fitting.prefix(18).enumerated() {
                allFigures.append(StudyFigureManifestEntry(
                    id: "F\(i + 1)",
                    figureID: fig.id,
                    documentID: fig.documentID,
                    documentTitle: HippoTextSanitizer.displayTitle(fig.documentTitle),
                    pageNumber: fig.pageNumber,
                    label: fig.label,
                    caption: fig.caption,
                    imagePath: fig.croppedImagePath
                ))
            }
        }
        let figuresByDoc = Dictionary(grouping: allFigures, by: \.documentID)

        // Focus mode: keep single combined passage group
        if depth == .focus {
            let (text, used) = StudyStudioService.formatNumberedSources(StudyStudioService.numbered(passages), maxChars: 14_500)
            guard !text.isEmpty else { return ([], allFigures, 0, [], nil) }
            let docIDs = Array(Set(passages.map(\.documentID)).filter { !$0.isEmpty })
            let grp = SourceSectionGroup(
                title: topic.isEmpty ? kind.displayName : topic,
                documentIDs: docIDs,
                citationHeader: passages.first.map { HippoTextSanitizer.displayTitle($0.documentTitle) } ?? topic,
                text: text,
                pageStart: passages.map(\.pageNumber).min() ?? 1,
                pageEnd: passages.map(\.pageNumber).max() ?? 1,
                figures: Array(allFigures.prefix(6))
            )
            return ([grp], allFigures, max(1, docIDs.count), used.map(\.anchor), nil)
        }

        // Every passage gets one number across all sections, so parallel section writers never cite the same number twice
        // for different places. Passages cut off by a length limit are not citable.
        var anchors: [SourceAnchor] = []
        func citable(in groups: [SourceSectionGroup]) -> [SourceAnchor] {
            let visible = groups.map(\.text).joined(separator: "\n")
            return anchors.filter { visible.contains("[\($0.index)] S. ") }
        }

        // Thorough: every document of the scope, or with a topic every one that is about it.
        if depth == .thorough, let db {
            let scopedIDs = ((try? db.resolveScopedDocumentIDs(scope)) ?? nil).map { Set($0) }
            // The search always fills its list. Behind the best hits only passages that name the topic are about it.
            let relevant = coversWholeScope ? passages : passages.enumerated().filter { $0.offset < 8 || StudySectionPlan.names(topic, in: $0.element.matchedContent) }.map(\.element)
            let hits = Dictionary(grouping: relevant, by: \.documentID).mapValues { $0.map(\.chunkID) }
            let rank = Dictionary(relevant.enumerated().map { ($0.element.documentID, $0.offset) }, uniquingKeysWith: { first, _ in first })
            var documents = ((try? db.listDocuments()) ?? []).filter { scopedIDs?.contains($0.id) ?? true }
            if coversWholeScope {
                documents.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            } else {
                documents = documents.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
            }
            let asked = StudySectionPlan.spread(documents, limit: StudySectionPlan.maxDocuments)
            let readable = asked.compactMap { doc in (try? db.listChunks(documentID: doc.id)).flatMap { $0.isEmpty ? nil : (doc: doc, chunks: $0) } }
            // A document that only mentions the topic gives the places that do, not its whole text.
            func wanted(_ doc: LibraryDocument, _ chunks: [HippoDatabase.ChunkLocator]) -> Int {
                let length = StudySectionPlan.length(chunks), count = hits[doc.id]?.count ?? 0
                return coversWholeScope || count >= 4 || StudySectionPlan.names(topic, in: doc.title) ? length : min(length, count * 3_000)
            }
            let lengths = readable.map { wanted($0.doc, $0.chunks) }
            let share = StudySectionPlan.share(lengths: lengths)
            var groups: [SourceSectionGroup] = [], read = 0
            for (doc, chunks) in readable {
                let title = HippoTextSanitizer.displayTitle(doc.title)
                let chosen = StudySectionPlan.chosen(chunks, hits: coversWholeScope ? [] : hits[doc.id] ?? [], vectors: DocumentExplorer.vectors(db: db, documentID: doc.id), budget: min(share, wanted(doc, chunks)))
                read += StudySectionPlan.length(chosen)
                let parts = StudySectionPlan.parts(chosen)
                for part in parts {
                    let text = part.map { chunk in
                        anchors.append(SourceAnchor(chunk: chunk, document: doc, index: anchors.count + 1))
                        return "[\(anchors.count)] S. \(chunk.pageNumber) · \(chunk.breadcrumb)\n\(HippoTextSanitizer.cleanText(chunk.content))"
                    }.joined(separator: "\n\n")
                    let first = part[0].pageNumber, last = part[part.count - 1].pageNumber
                    // Books have chapters with names of their own; the breadcrumb of a short script only names its folder.
                    let chapter = StudySectionPlan.length(chunks) > 15_000 ? DocumentExplorer.Passage(id: "", page: first, breadcrumb: part[0].breadcrumb, text: "").chapter : ""
                    let figures = figuresByDoc[doc.id] ?? []
                    groups.append(SourceSectionGroup(
                        title: parts.count == 1 ? title : (chapter.isEmpty ? "\(title), S. \(first)" + (last > first ? "–\(last)" : "") : chapter),
                        documentIDs: [doc.id], citationHeader: title, text: text, pageStart: first, pageEnd: last,
                        figures: Array((parts.count == 1 ? figures : figures.filter { (first...max(first, last)).contains($0.pageNumber) }).prefix(3))
                    ))
                }
            }
            if !groups.isEmpty {
                let sections = packed(groups)
                // Documents that were passed over count with the average length of the others.
                // Those without any text do not count.
                let inScope = documents.count - (asked.count - readable.count)
                let scopeLength = Double(lengths.reduce(0, +)) * Double(inScope) / Double(readable.count)
                let reading = ScopeReading(documentsRead: readable.count, documentsInScope: inScope, textPercent: share >= lengths.max() ?? 0 && inScope == readable.count ? 100 : min(99, max(1, Int((Double(read) / max(1, scopeLength) * 100).rounded()))))
                return (sections, allFigures, readable.count, citable(in: sections), reading)
            }
        }

        // Fallback / High-Yield grouping directly from retrieved passages grouped by document
        let byDoc = Dictionary(grouping: passages, by: \.documentID)
        var groups: [SourceSectionGroup] = []
        for (docID, items) in byDoc.sorted(by: { ($0.value.first?.score ?? 0) > ($1.value.first?.score ?? 0) }) {
            let sorted = items.sorted { $0.pageNumber < $1.pageNumber }
            let cleanTitle = sorted.first.map { HippoTextSanitizer.displayTitle($0.documentTitle) } ?? topic
            let text = sorted.map { hit in
                anchors.append(SourceAnchor(hit: hit, index: anchors.count + 1))
                return "[\(anchors.count)] S. \(hit.pageNumber) · \(hit.breadcrumb)\n\(HippoTextSanitizer.cleanText(hit.matchedContent))"
            }.joined(separator: "\n\n")
            groups.append(SourceSectionGroup(
                title: cleanTitle,
                documentIDs: [docID],
                citationHeader: cleanTitle,
                text: text,
                pageStart: sorted.first?.pageNumber ?? 1,
                pageEnd: sorted.last?.pageNumber ?? 1,
                figures: Array((figuresByDoc[docID] ?? []).prefix(2))
            ))
        }
        let coalesced = coalesceSmallGroups(groups, maxGroups: depth == .highYield ? 5 : 8)
        return (coalesced, allFigures, max(1, byDoc.count), citable(in: coalesced), nil)
    }

    // MARK: - Testable Quality, Quote, Compression & Coverage Primitives

    /// Tolerant substring/token verification for noisy PDFs.
    public static func normalizeForQuoteMatch(_ raw: String) -> String {
        let dehyphenated = raw
            .replacingOccurrences(of: "-\n", with: "")
            .replacingOccurrences(of: "ﬁ", with: "fi")
            .replacingOccurrences(of: "ﬂ", with: "fl")
        let folded = dehyphenated.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de_DE"))
        let cleaned = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : Character(" ") }
        return String(cleaned)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func verifyQuote(_ quote: String, in source: String) -> Bool {
        let q = normalizeForQuoteMatch(quote)
        guard q.count >= 8 else { return false }
        let s = normalizeForQuoteMatch(source)
        if s.contains(q) { return true }
        let qTokens = Set(q.split(separator: " ").filter { $0.count >= 3 }.map(String.init))
        guard qTokens.count >= 2 else { return false }
        let sTokens = Set(s.split(separator: " ").map(String.init))
        let overlap = qTokens.intersection(sTokens).count
        return Double(overlap) / Double(qTokens.count) >= 0.72
    }

    /// Detects severe under-compression in thorough study guides.
    public static func evaluateCompression(
        sourceChars: Int,
        outputChars: Int,
        depth: StudyGenerationDepth
    ) -> (ok: Bool, ratio: Double) {
        guard sourceChars > 0 else { return (true, 1.0) }
        let ratio = Double(outputChars) / Double(sourceChars)
        switch depth {
        case .focus, .highYield:
            return (outputChars >= min(220, sourceChars / 3), ratio)
        case .thorough:
            if sourceChars < 1200 { return (outputChars >= 180, ratio) }
            let minChars = max(420, Int(Double(sourceChars) * 0.14))
            return (outputChars >= minChars, ratio)
        }
    }

    /// Deduplicates extracted key facts by normalized token Jaccard similarity, keeping highest importance.
    public static func deduplicateKeyFacts(_ facts: [StudyKeyFact]) -> [StudyKeyFact] {
        var kept: [StudyKeyFact] = []
        var keptTokenSets: [Set<String>] = []
        let sorted = facts.sorted { a, b in
            if a.importance != b.importance { return a.importance > b.importance }
            if a.quoteVerified != b.quoteVerified { return a.quoteVerified && !b.quoteVerified }
            return a.text.count > b.text.count
        }
        for fact in sorted {
            let trimmed = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 12 else { continue }
            let toks = Set(normalizeTokens(trimmed))
            guard !toks.isEmpty else { continue }
            let isDuplicate = keptTokenSets.contains { existing in
                let inter = existing.intersection(toks).count
                let union = existing.union(toks).count
                return union > 0 && Double(inter) / Double(union) >= 0.68
            }
            if !isDuplicate {
                kept.append(fact)
                keptTokenSets.append(toks)
            }
        }
        return kept
    }

    /// Evaluates which key facts are already covered in `markdown` (0 LLM, deterministic numeric + stem overlap).
    public static func evaluateFactCoverage(
        facts: [StudyKeyFact],
        in markdown: String
    ) -> (covered: [StudyKeyFact], missing: [StudyKeyFact]) {
        guard !facts.isEmpty else { return ([], []) }
        let normDoc = normalizeForQuoteMatch(markdown)
        let docTokens = Set(normalizeTokens(markdown))
        let docNumbers = extractNumbers(normDoc)

        var covered: [StudyKeyFact] = []
        var missing: [StudyKeyFact] = []

        for fact in facts {
            let factTokens = Set(normalizeTokens(fact.text))
            guard !factTokens.isEmpty else {
                covered.append(fact)
                continue
            }
            let overlap = Double(factTokens.intersection(docTokens).count) / Double(factTokens.count)
            let factNums = extractNumbers(normalizeForQuoteMatch(fact.text))
            let numbersMatched: Bool = {
                if factNums.isEmpty { return true }
                let hits = factNums.filter { docNumbers.contains($0) }.count
                return Double(hits) / Double(factNums.count) >= 0.5
            }()
            if overlap >= 0.58 && numbersMatched {
                covered.append(fact)
            } else {
                missing.append(fact)
            }
        }
        return (covered, missing)
    }

    /// Extracts `[ABB:F1]` / `[ABB:<id>]` tags referenced in study markdown.
    public static func extractReferencedFigureIDs(from markdown: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\[ABB:([A-Za-z0-9_\-]+)\]"#) else { return [] }
        let ns = markdown as NSString
        let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var out: [String] = []
        for m in matches where m.numberOfRanges >= 2 {
            let id = ns.substring(with: m.range(at: 1))
            if seen.insert(id).inserted { out.append(id) }
        }
        return out
    }

    /// Deterministic fallback extractor without a language model for numeric thresholds / dosages / criteria in text.
    public static func extractDeterministicNumericFacts(
        from text: String,
        documentID: String,
        documentTitle: String,
        pageNumber: Int
    ) -> [StudyKeyFact] {
        let pattern = #"(?:[<>≤≥]\s*)?\d+(?:[.,]\d+)?\s*(?:mg/dl|mg/dL|mmol/l|mmol/L|mmHg|g/dl|g/dL|mg/kg|mg|µg|ug|ml|mL|IE|U/l|U/L|%|Jahre|Tage|Stunden|Min\.|SSW)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let sentences = text
            .replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: CharacterSet(charactersIn: ".!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var facts: [StudyKeyFact] = []
        for sentence in sentences where sentence.count >= 28 && sentence.count <= 240 {
            if StudyStudioService.isCitationOrFootnoteNoise(sentence) { continue }
            let ns = sentence as NSString
            if regex.firstMatch(in: sentence, range: NSRange(location: 0, length: ns.length)) != nil {
                facts.append(StudyKeyFact(
                    text: sentence,
                    category: "value",
                    documentID: documentID,
                    documentTitle: documentTitle,
                    pageNumber: pageNumber,
                    quote: String(sentence.prefix(80)),
                    importance: 3,
                    quoteVerified: true
                ))
                if facts.count >= 4 { break }
            }
        }
        return facts
    }

    // MARK: - Private Prompt & Parsing Helpers

    private static func parseKeyFacts(
        raw: String,
        sourceText: String,
        documentID: String,
        documentTitle: String,
        pageNumber: Int
    ) -> [StudyKeyFact] {
        guard let data = extractJSONArray(raw),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var out: [StudyKeyFact] = []
        for obj in arr {
            guard let text = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  text.count >= 12 else { continue }
            let quote = (obj["quote"] as? String) ?? ""
            let verified = quote.isEmpty ? false : verifyQuote(quote, in: sourceText)
            let importance = (obj["importance"] as? Int) ?? 2
            let category = (obj["category"] as? String) ?? "general"
            out.append(StudyKeyFact(
                text: text,
                category: category,
                documentID: documentID,
                documentTitle: documentTitle,
                pageNumber: pageNumber,
                quote: quote,
                importance: importance,
                quoteVerified: verified
            ))
        }
        return out
    }

    private static func sectionWriterSystemPrompt(kind: StudyArtifactKind, depth: StudyGenerationDepth) -> String {
        let depthGuide: String = {
            switch depth {
            case .focus:
                return "Arbeite präzise, kompakt und strukturiert mit [1], [2]-Quellenbelegen."
            case .highYield:
                return "Verdichte im High-Yield-80/20-Stil: fettgedruckte Schlüsselbegriffe, Grenzwerte, Erstlinien-Therapie, Red Flags. Keine Füllsätze. Belege jeden Punkt mit der Nummer der Textstelle, z. B. [12]."
            case .thorough:
                return """
                Schreibe einen gründlichen, prüfungstauglichen Lehrbuch-Abschnitt auf 1,0-Niveau:
                - Jeder genannte Kernfakt (inkl. Zahlen, Grenzwerte, Dosierungen, Kriterien) MUSS vorkommen.
                - Nutze klare Unterüberschriften (###), Markdown-Tabellen für Vergleiche/Werte und didaktische Callouts:
                  > **Merke:** …
                  > **Klinik / Fall:** …
                  > **Prüfungsfalle:** …
                  > **Leitlinie:** …
                - Wenn eine passende Abbildung im Manifest steht, binde sie exakt als `[ABB:F1]` (eigene Zeile) ein.
                - Belege jeden Fakt mit der Nummer der Textstelle in eckigen Klammern, z. B. [12]. Verwende nur Nummern, die im Quelltext vor einer Textstelle stehen. Erfinde nichts.
                """
            }
        }()

        let kindGuide: String = {
            switch kind {
            case .comparisonTable:
                return "Lege den Schwerpunkt auf übersichtliche Markdown-Vergleichstabellen und klare Abgrenzungsmerkmale."
            case .dosageCheatSheet:
                return "Lege den Schwerpunkt auf Wirkstoffe, Dosierungen, Zielbereiche, Grenzwerte, Kontraindikationen und Erstlinien-Therapien in Tabellenform."
            case .sourceDiff:
                return "Hebe Übereinstimmungen, Ergänzungen und Widersprüche zwischen den Quellen klar hervor."
            case .highYield:
                return "Fokussiere auf die 20 % prüfungsrelevantesten Fakten, Red Flags und Merksätze."
            default:
                return """
                Gliedere mit Überschriften, die zum Fach passen, und lass Abschnitte weg, zu denen die Quellen nichts sagen:
                - Medizin: Definition, Pathophysiologie, Diagnostik & Werte, Therapie, Prüfungsfallen.
                - Jedes andere Fach (Informatik, Technik, Recht …): Definition, Funktionsweise, Kennwerte, Anwendung, Grenzen, Prüfungsfallen. „Therapie“, „Diagnostik“ und „Pathophysiologie“ sind dort falsch.
                """
            }
        }()

        return """
        Du bist ein präziser wissenschaftlicher und medizinischer Lernassistent in Hippo.
        Arbeite strikt quellengeerdet. \(kindGuide)
        Zahlen, Dosierungen und Grenzwerte nennst du nur, wenn sie genau so in den Quellen stehen, nie aus eigenem Wissen. Fehlt eine Angabe, schreibe „in den Quellen nicht angegeben“ oder lass die Zeile weg.
        Sprich nie vom „Quelltext“ oder „Textausschnitt“. Was darin nur erwähnt, aber nicht erklärt wird, lässt du weg.
        Beginne direkt mit dem Inhalt: keine Vorbemerkung, keine Angaben zu Zielgruppe oder Aufgabe. Schreibe kein Quellenverzeichnis, die App ergänzt es.
        \(depthGuide)
        """
    }

    private static func buildSectionWriterPrompt(
        topic: String,
        kind: StudyArtifactKind,
        depth: StudyGenerationDepth,
        brief: SectionBrief,
        totalSections: Int
    ) -> String {
        let factLines = brief.facts.prefix(depth == .thorough ? 20 : 14).map { f in
            let star = f.importance >= 3 ? " [MUSS]" : ""
            return "- \(f.text)\(star) \(f.sourceNote)"
        }.joined(separator: "\n")

        let figureBlock: String = brief.group.figures.isEmpty ? "" : """

        Verfügbare Abbildungen für diesen Abschnitt (exakt als `[ABB:F...]` zitierbar):
        \(brief.group.figures.map(\.manifestLine).joined(separator: "\n"))
        """

        let conflictBlock: String = brief.conflictHints.isEmpty ? "" : """

        Achtung – mögliche Abweichungen zwischen Quellen (explizit einordnen):
        \(brief.conflictHints.map { "- \($0)" }.joined(separator: "\n"))
        """

        return """
        Gesamtthema: \(topic)
        Format: \(kind.displayName) (\(depth.displayName))
        Abschnitt \(brief.index + 1) von \(totalSections): \(brief.group.title) (Quelle: \(brief.group.citationHeader), S. \(brief.group.pageStart)–\(brief.group.pageEnd))

        Verifizierte Kernfakten (alle [MUSS]-Punkte vollständig integrieren):
        \(factLines.isEmpty ? "(direkt aus dem Quelltext ableiten)" : factLines)
        \(conflictBlock)\(figureBlock)

        \(brief.group.parts.isEmpty ? "" : "Der Quelltext enthält mehrere Dokumente. Gib jedem einen eigenen Unterabschnitt mit „### “ und lass keines weg: \(joinedNames(brief.group.parts))\n\n")Quelltext:
        \(String(brief.group.text.prefix(depth == .highYield ? 5500 : StudySectionPlan.sectionLength + 500)))
        """
    }

    private static func joinedNames(_ groups: [SourceSectionGroup]) -> String {
        var names: [String] = []
        for name in groups.map(\.citationHeader) where !names.contains(name) { names.append(name) }
        return names.map { "„\($0)“" }.joined(separator: ", ")
    }

    private static func detectCrossDocumentConflicts(facts: [StudyKeyFact]) -> [String] {
        // Lightweight conflict detector without a language model: finds facts from different documents sharing >= 2 domain tokens but different numbers
        let valueFacts = facts.filter { !extractNumbers(normalizeForQuoteMatch($0.text)).isEmpty && !$0.documentID.isEmpty }
        guard valueFacts.count >= 2 else { return [] }
        var conflicts: [String] = []
        for i in 0..<min(valueFacts.count, 35) {
            let a = valueFacts[i]
            let aTok = Set(normalizeTokens(a.text).filter { $0.count >= 5 })
            let aNum = extractNumbers(normalizeForQuoteMatch(a.text))
            for j in (i + 1)..<min(valueFacts.count, 35) {
                let b = valueFacts[j]
                guard a.documentID != b.documentID else { continue }
                let bTok = Set(normalizeTokens(b.text).filter { $0.count >= 5 })
                let shared = aTok.intersection(bTok)
                guard shared.count >= 2 else { continue }
                let bNum = extractNumbers(normalizeForQuoteMatch(b.text))
                if aNum != bNum {
                    conflicts.append("\(a.documentTitle) (S. \(a.pageNumber)): „\(String(a.text.prefix(90)))“ vs. \(b.documentTitle) (S. \(b.pageNumber)): „\(String(b.text.prefix(90)))“")
                    if conflicts.count >= 6 { return conflicts }
                }
            }
        }
        return conflicts
    }

    private static func ensureSectionHeading(_ body: String, title: String, index: Int) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("## ") { return trimmed }
        if trimmed.hasPrefix("# ") {
            return "#" + trimmed // demote H1 to H2 so the document has one clean H1 title
        }
        return "## \(index). \(title)\n\n\(trimmed)"
    }

    private static func resolvedDocumentTitle(kind: StudyArtifactKind, topic: String) -> String {
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? kind.displayName : "\(kind.displayName): \(t)"
    }

    private static func sliceIntoWindows(_ text: String, windowChars: Int, overlapChars: Int) -> [String] {
        guard text.count > windowChars else { return [text] }
        var slices: [String] = []
        var offset = text.startIndex
        while offset < text.endIndex {
            let end = text.index(offset, offsetBy: windowChars, limitedBy: text.endIndex) ?? text.endIndex
            slices.append(String(text[offset..<end]))
            if end == text.endIndex { break }
            let step = max(200, windowChars - overlapChars)
            offset = text.index(offset, offsetBy: step, limitedBy: text.endIndex) ?? text.endIndex
        }
        return slices
    }

    private static func splitTextCleanly(_ text: String) -> (String, String) {
        let mid = text.index(text.startIndex, offsetBy: text.count / 2)
        if let nl = text[mid...].firstIndex(of: "\n") {
            return (String(text[..<nl]), String(text[text.index(after: nl)...]))
        }
        return (String(text[..<mid]), String(text[mid...]))
    }

    /// Parts of one document get its name once: "Sterben, S. 3–6" and "Sterben, S. 6–9" → "Sterben, S. 3–9".
    static func joinedTitle(_ titles: [String]) -> String {
        let pattern = #"(, S\. (\d+)(–(\d+))?| – (Grundlagen & Teil 1|Vertiefung & Teil 2))$"#
        var names: [String] = [], pages: [Int] = []
        for title in titles {
            let name = title.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            if let range = title.range(of: #", S\. [\d–]+$"#, options: .regularExpression) { pages += title[range].split { !$0.isNumber }.compactMap { Int($0) } }
            if !names.contains(name) { names.append(name) }
        }
        if names.count == 1, let first = pages.min(), let last = pages.max() { return "\(names[0]), S. \(first)" + (last > first ? "–\(last)" : "") }
        return names.prefix(3).joined(separator: " · ") + (names.count > 3 ? " …" : "")
    }

    private static func coalesceSmallGroups(_ groups: [SourceSectionGroup], maxGroups: Int) -> [SourceSectionGroup] {
        guard groups.count > maxGroups else { return groups }
        var result: [SourceSectionGroup] = []
        let bucketSize = Int(ceil(Double(groups.count) / Double(maxGroups)))
        for start in stride(from: 0, to: groups.count, by: bucketSize) {
            let slice = Array(groups[start..<min(start + bucketSize, groups.count)])
            if slice.count == 1 {
                result.append(slice[0])
            } else {
                let title = joinedTitle(slice.map(\.title))
                let text = slice.map { "### \($0.title)\n\($0.text)" }.joined(separator: "\n\n")
                result.append(SourceSectionGroup(
                    title: title,
                    documentIDs: slice.flatMap(\.documentIDs),
                    citationHeader: slice.map(\.citationHeader).joined(separator: "; "),
                    text: text,
                    pageStart: slice.map(\.pageStart).min() ?? 1,
                    pageEnd: slice.map(\.pageEnd).max() ?? 1,
                    figures: Array(slice.flatMap(\.figures).prefix(4))
                ))
            }
        }
        return result
    }

    /// Figures on the pages the text is written from come first. Others are offered only for whole documents, and with a
    /// topic only when they name it: a picture that does not belong to the text is worse than none.
    static func fittingFigures(_ figures: [FigureResultItem], topic: String, passages: [SearchResultItem], onlyFromPassages: Bool) -> [FigureResultItem] {
        var rankOfPage: [String: Int] = [:]
        for (rank, hit) in passages.enumerated() where rankOfPage["\(hit.documentID)#\(hit.pageNumber)"] == nil {
            rankOfPage["\(hit.documentID)#\(hit.pageNumber)"] = rank
        }
        let tokens = Set(normalizeTokens(topic))
        return figures.compactMap { figure -> (figure: FigureResultItem, rank: Int, relevance: Int)? in
            let rank = rankOfPage["\(figure.documentID)#\(figure.pageNumber)"]
            let relevance = figureRelevance(figure, topicTokens: tokens)
            guard rank != nil || (!onlyFromPassages && (tokens.isEmpty || relevance >= 3)) else { return nil }
            return (figure, rank ?? .max, relevance)
        }
        .sorted { ($0.rank, -$0.relevance, $0.figure.pageNumber, $0.figure.id) < ($1.rank, -$1.relevance, $1.figure.pageNumber, $1.figure.id) }
        .map(\.figure)
    }

    private static func figureRelevance(_ fig: FigureResultItem, topicTokens: Set<String>) -> Int {
        guard !topicTokens.isEmpty else { return fig.caption.isEmpty ? 0 : 1 }
        let hay = Set(normalizeTokens("\(fig.label) \(fig.caption) \(fig.documentTitle)"))
        return hay.intersection(topicTokens).count * 3 + (fig.caption.isEmpty ? 0 : 1)
    }

    private static func normalizeTokens(_ text: String) -> [String] {
        let stop: Set<String> = [
            "der", "die", "das", "und", "oder", "eine", "einer", "eines", "einem", "einen",
            "mit", "von", "für", "bei", "aus", "dem", "den", "des", "ist", "sind", "wird",
            "werden", "kann", "können", "nicht", "auch", "nach", "über", "unter", "durch",
            "sowie", "the", "and", "for", "with", "that", "this", "from", "are", "was",
        ]
        return normalizeForQuoteMatch(text)
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 3 && !stop.contains($0) }
    }

    private static func extractNumbers(_ normalized: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: #"\b\d+(?:\s+\d+)?\b"#) else { return [] }
        let ns = normalized as NSString
        return Set(regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
            .filter { !$0.isEmpty && $0.count <= 6 })
    }

    private static func extractJSONArray(_ raw: String) -> Data? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let nl = s.firstIndex(of: "\n") { s = String(s[s.index(after: nl)...]) }
            if s.hasSuffix("```") { s = String(s.dropLast(3)) }
        }
        guard let start = s.firstIndex(of: "["), let end = s.lastIndex(of: "]"), start <= end else { return nil }
        return Data(s[start...end].utf8)
    }
}

/// Concurrency-safe collector that assembles ordered live partial Markdown as parallel sections finish.
private actor SectionPreviewAccumulator {
    private let totalSections: Int
    private let header: String
    private var completed: [Int: String] = [:]

    init(totalSections: Int, header: String) {
        self.totalSections = totalSections
        self.header = header
    }

    func record(index: Int, text: String) -> (done: Int, markdown: String) {
        completed[index] = text
        let ordered = (0..<totalSections).compactMap { completed[$0] }
        let md = header + "\n" + ordered.joined(separator: "\n\n")
        return (completed.count, md)
    }
}
