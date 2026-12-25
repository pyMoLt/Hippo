import AppKit
import Foundation
import HippoCore
import HippoVision
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

public struct ScopedHighlightItem: Identifiable, Equatable, Sendable {
    public var id: String { annotation.id }
    public var annotation: ReaderAnnotation
    public var documentTitle: String
    public var collectionID: String

    public init(annotation: ReaderAnnotation, documentTitle: String, collectionID: String) {
        self.annotation = annotation
        self.documentTitle = documentTitle
        self.collectionID = collectionID
    }
}

public struct CollectionMasteryRow: Identifiable, Equatable, Sendable {
    public var id: String { collection.id }
    public var collection: LibraryCollection
    public var documentCount: Int
    public var cardCount: Int
    public var dueCount: Int
    public var mastery: Double
}

@MainActor
extension AppViewModel {

    /// Document IDs currently in scope (nil = entire library).
    public var scopedStudyDocumentIDs: [String]? {
        hasSelection ? scopedDocuments.map(\.id) : nil
    }

    /// Collection IDs currently in scope (nil = entire library).
    public var scopedStudyCollectionIDs: [String]? {
        guard hasSelection else { return nil }
        let ids = Set(scopedDocuments.map(\.collectionID).filter { !$0.isEmpty })
        return Array(ids)
    }

    public var primaryScopedCollectionID: String {
        scopedStudyCollectionIDs?.first ?? collections.first?.id ?? ""
    }

    // MARK: - Refresh Study State

    public func refreshStudyData() {
        let docIDs = scopedStudyDocumentIDs
        let now = Date()
        let scheduler = FSRSScheduler()
        let known = Set(documents.map(\.id)), selected = docIDs.map(Set.init), selectedCollections = Set(scopedStudyCollectionIDs ?? [])
        func isInScope(_ documentID: String, _ collectionID: String) -> Bool {
            StudyScope.includes(documentID: documentID, collectionID: collectionID, documents: selected, collections: selectedCollections, known: known)
        }

        let cards = ((try? service.db.listStudyCards(limit: 100_000)) ?? []).map(filed).filter { isInScope($0.documentID, $0.collectionID) }
        let startOfDay = Calendar.current.startOfDay(for: now)
        let reviewsToday = (try? service.db.reviewsCountSince(startOfDay)) ?? 0

        studyCards = cards
        studyStats = StudyDeckStats(
            totalCards: cards.count,
            dueCards: cards.filter { $0.isDue(at: now) }.count,
            newCards: cards.filter { $0.state == .new }.count,
            matureCards: cards.filter { $0.stability >= 21 }.count,
            reviewsToday: reviewsToday,
            averageMastery: scheduler.masteryScore(cards: cards, now: now)
        )
        studyExamGoals = (try? service.db.listExamGoals()) ?? []
        flushArtifactPayloads()
        reloadArtifacts()
        studyMistakes = Array(((try? service.db.listStudyMistakes(limit: 100_000)) ?? []).filter { isInScope($0.documentID, $0.collectionID) }.prefix(120))
        let rawAnn = (try? service.db.listScopedAnnotations(documentIDs: docIDs, limit: 5000)) ?? []
        studyHighlights = rawAnn
            .filter { $0.annotation.kind == .highlight || !$0.annotation.noteText.isEmpty }
            .map { ScopedHighlightItem(annotation: $0.annotation, documentTitle: $0.documentTitle, collectionID: $0.collectionID) }
        studyLexicon = (try? StudyStudioService.buildLexicon(db: service.db, documentIDs: docIDs, query: "", limit: 80)) ?? []
    }

    public func searchStudyLexicon(_ query: String) {
        let docIDs = scopedStudyDocumentIDs
        studyLexicon = (try? StudyStudioService.buildLexicon(db: service.db, documentIDs: docIDs, query: query, limit: 80)) ?? []
    }

    public func scopedFiguresForStudy(filter: String = "", limit: Int) -> [FigureResultItem] {
        let docs = scopedStudyDocumentIDs
        return (try? service.db.listFigures(documentIDs: docs, tablesOnly: false, filterText: filter, limit: limit)) ?? []
    }

    public func collectionMasteryRows() -> [CollectionMasteryRow] {
        let allCards = (try? service.db.listStudyCards(limit: 100_000)) ?? []
        let now = Date()
        let scheduler = FSRSScheduler()
        let cardsByCol = Dictionary(grouping: allCards, by: \.collectionID)
        let docsByCol = Dictionary(grouping: documents, by: \.collectionID)
        return collections.compactMap { col in
            let docCount = docsByCol[col.id]?.count ?? 0
            let cards = cardsByCol[col.id] ?? []
            if docCount == 0 && cards.isEmpty { return nil }
            let due = cards.filter { $0.isDue(at: now) }.count
            let mastery = scheduler.masteryScore(cards: cards, now: now)
            return CollectionMasteryRow(
                collection: col,
                documentCount: docCount,
                cardCount: cards.count,
                dueCount: due,
                mastery: mastery
            )
        }
        .sorted { $0.dueCount > $1.dueCount || ($0.dueCount == $1.dueCount && $0.documentCount > $1.documentCount) }
    }

    /// Study coverage per document, without a language model: heatmap across collections (touched vs. untouched documents).
    public func collectionCoverageRows() -> [CollectionCoverageRow] {
        let allCards = (try? service.db.listStudyCards(limit: 100_000)) ?? []
        let allAnnotations = (try? service.db.listScopedAnnotations(documentIDs: nil, limit: 100_000)) ?? []
        let allMistakes = (try? service.db.listStudyMistakes(limit: 100_000)) ?? []
        return ExamQuestionImportService.buildCoverageHeatmap(
            collections: collections,
            documents: documents,
            cards: allCards,
            highlights: allAnnotations.map { ($0.annotation.documentID, $0.collectionID) },
            mistakes: allMistakes,
            progress: documentProgress
        )
    }

    /// Documents inside the active scope that have no cards, highlights, or mistake entries yet.
    public func untouchedScopedDocuments(limit: Int = 5) -> [LibraryDocument] {
        let rows = collectionCoverageRows()
        let untouchedSet = Set(rows.flatMap { $0.untouchedDocuments.map(\.id) })
        return Array(scopedDocuments.filter { untouchedSet.contains($0.id) }.prefix(limit))
    }

    // MARK: - Past Exam Questions Importer & Model-free Coverage Diff

    public func importAndAnalyzeExamFile() {
        let panel = NSOpenPanel()
        panel.title = "Altfragen importieren (.pdf, .txt, .csv, .json)".flowLocalized
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = [.pdf, .plainText, .commaSeparatedText, .json]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await analyzeExamFile(url) }
    }

    func analyzeExamFile(_ url: URL) async {
        do {
            let questions: [ImportedExamQuestion]
            if url.pathExtension.lowercased() == "pdf" {
                let pdfText = extractPDFText(at: url)
                questions = ExamQuestionImportService.parsePlainText(pdfText, sourceFileName: url.lastPathComponent)
            } else {
                questions = try ExamQuestionImportService.parseFile(at: url)
            }
            guard !questions.isEmpty else {
                studyError = "In der Datei konnten keine Altfragen erkannt werden.".flowLocalized
                return
            }
            await analyzeImportedExamQuestions(questions, sourceLabel: url.lastPathComponent)
        } catch {
            studyError = error.localizedDescription
        }
    }

    public func analyzeExamQuestionsText(_ rawText: String, sourceLabel: String = "Eingefügte Altfragen") async {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let questions: [ImportedExamQuestion]
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
            let parsed = ExamQuestionImportService.parseJSON(Data(trimmed.utf8), sourceFileName: sourceLabel)
            questions = parsed.isEmpty ? ExamQuestionImportService.parsePlainText(trimmed, sourceFileName: sourceLabel) : parsed
        } else {
            questions = ExamQuestionImportService.parsePlainText(trimmed, sourceFileName: sourceLabel)
        }
        guard !questions.isEmpty else {
            studyError = "Keine erkennbaren Fragen gefunden (mind. 12 Zeichen je Frage).".flowLocalized
            return
        }
        await analyzeImportedExamQuestions(questions, sourceLabel: sourceLabel)
    }

    private func analyzeImportedExamQuestions(_ questions: [ImportedExamQuestion], sourceLabel: String) async {
        isAnalyzingExamQuestions = true
        studyError = nil
        defer { isAnalyzingExamQuestions = false }

        guard !currentStudyScope.isEmpty else {
            studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
            return
        }
        let scope: ScopeFilter? = scopedStudyDocumentIDs.map { ScopeFilter(documentIDs: $0) }
        let svc = service
        let report = await ExamQuestionImportService.analyzeCoverage(
            questions: Array(questions.prefix(120)),
            sourceLabel: sourceLabel
        ) { query in
            (try? await svc.search(
                query: query,
                scope: scope,
                contextChunks: 0,
                includeFigures: false,
                topK: 4,
                source: "exam_diff",
                content: .text
            ).results) ?? []
        }
        examCoverageReport = report
        openExamDiff = storeArtifact(
            kind: .pastExamDiff, title: "\(StudyArtifactKind.pastExamDiff.displayName.flowLocalized): \(sourceLabel)",
            markdown: Self.markdown(of: report), payload: report, anchors: StudyStudioService.anchors(of: report)
        )
    }

    /// Result of a past-exam comparison as text (export, search in the artifact list).
    private static func markdown(of report: ExamCoverageReport) -> String {
        var lines = ["# \(report.sourceLabel)", "", "**\(report.coveragePercent) %** · \(report.coveredCount) / \(report.totalCount)", ""]
        for item in report.items {
            lines.append("- **\(item.status.displayName.flowLocalized):** \(item.question.question)")
            if let top = item.evidence.first { lines.append("  - \(top.documentTitle), \(HippoFormat.page(top.pageNumber))") }
        }
        return lines.joined(separator: "\n")
    }

    public func addExamGapToMistakes(_ item: ExamQuestionCoverageItem) {
        let top = item.evidence.first
        let entry = StudyMistakeEntry(
            collectionID: primaryScopedCollectionID,
            documentID: top?.documentID ?? "",
            pageNumber: top?.pageNumber ?? 1,
            sourceTitle: top?.documentTitle ?? item.question.sourceFileName,
            question: item.question.question,
            chosenAnswer: "Altfragen-Lücke (noch nicht sicher abgedeckt)".flowLocalized,
            correctAnswer: top.map { "\($0.documentTitle) (\(HippoFormat.page($0.pageNumber))): \($0.excerpt)" } ?? "In eigenen Unterlagen nacharbeiten".flowLocalized,
            explanation: item.question.options.joined(separator: " · ")
        )
        recordStudyMistake(entry)
        showToast("Altfrage ins Fehlerprotokoll übernommen")
    }

    public func convertExamQuestionToCard(_ item: ExamQuestionCoverageItem) {
        let top = item.evidence.first
        let back: String
        if let top {
            back = "\(top.excerpt)\n\n(\(top.documentTitle), \(HippoFormat.page(top.pageNumber)))"
        } else if !item.question.options.isEmpty {
            back = item.question.options.joined(separator: "\n")
        } else {
            back = "In den Unterlagen ergänzen (Altfragen-Lücke)".flowLocalized
        }
        let card = StudyCard(
            id: StudyStudioService.stableCardID(documentID: top?.documentID ?? "", front: item.question.question, back: back),
            documentID: top?.documentID ?? "",
            collectionID: primaryScopedCollectionID,
            pageNumber: top?.pageNumber ?? 1,
            sourceTitle: top?.documentTitle ?? item.question.sourceFileName,
            kind: .basic,
            front: item.question.question,
            back: back,
            tags: ["Altfragen", item.status.displayName]
        )
        saveStudyCard(card)
        showToast("Altfrage als Karteikarte gespeichert")
    }

    private func extractPDFText(at url: URL) -> String {
        guard let doc = PDFDocument(url: url) else { return "" }
        var parts: [String] = []
        for idx in 0..<doc.pageCount {
            if let page = doc.page(at: idx), let text = page.string, !text.isEmpty {
                parts.append(text)
            }
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Flashcards (FSRS-5), Occlusion & Anki Export

    /// A card belongs to the collection of its document, not to the one that happened to be selected first.
    func filed(_ card: StudyCard) -> StudyCard {
        guard let collection = document(id: card.documentID)?.collectionID, !collection.isEmpty, collection != card.collectionID else { return card }
        var card = card
        card.collectionID = collection
        return card
    }

    public func saveStudyCard(_ card: StudyCard) {
        do {
            try service.db.saveStudyCard(filed(card))
            refreshStudyData()
        } catch {
            studyError = error.localizedDescription
        }
    }

    public func deleteStudyCard(id: String) {
        try? service.db.deleteStudyCard(id: id)
        refreshStudyData()
    }

    public func reviewStudyCard(_ card: StudyCard, rating: FSRSRating, elapsedMs: Int = 0) {
        let scheduler = FSRSScheduler()
        let (updated, log) = scheduler.schedule(card: card, rating: rating, elapsedMs: elapsedMs)
        do {
            try service.db.recordStudyReview(card: updated, log: log)
            refreshStudyData()
        } catch {
            studyError = error.localizedDescription
        }
    }

    public func convertHighlightToCard(_ item: ScopedHighlightItem) {
        let title = HippoTextSanitizer.displayTitle(item.documentTitle)
        let note = item.annotation.noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = item.annotation.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let front = note.isEmpty
            ? String(format: "Was besagt die markierte Stelle aus „%@“ (S. %d)?".flowLocalized, title, item.annotation.pageNumber)
            : note
        let back = excerpt.isEmpty ? note : excerpt
        let card = StudyCard(
            documentID: item.annotation.documentID,
            collectionID: item.collectionID,
            pageNumber: item.annotation.pageNumber,
            sourceTitle: title,
            kind: .highlight,
            front: front,
            back: back,
            tags: [item.annotation.color.displayName]
        )
        saveStudyCard(card)
        showToast("Als Karteikarte gespeichert")
    }

    public func convertMistakeToCard(_ mistake: StudyMistakeEntry) {
        let card = StudyCard(
            documentID: mistake.documentID,
            collectionID: mistake.collectionID,
            pageNumber: mistake.pageNumber,
            sourceTitle: mistake.sourceTitle,
            kind: .basic,
            front: mistake.question,
            back: "\(mistake.correctAnswer)\n\n\(mistake.explanation)",
            tags: ["Fehlerprotokoll"]
        )
        var updatedMistake = mistake
        updatedMistake.convertedToCardID = card.id
        do {
            try service.db.saveStudyCard(card)
            try service.db.saveStudyMistake(updatedMistake)
            refreshStudyData()
            showToast("Aus Fehlerprotokoll als Karteikarte übernommen")
        } catch {
            studyError = error.localizedDescription
        }
    }

    public func exportStudyCardsToAnki() {
        let cards = studyCards
        guard !cards.isEmpty else {
            showToast("Keine Karteikarten zum Exportieren vorhanden")
            return
        }
        guard let url = ExportPanel.destination("Hippo-\(safeFileStem(scopeSummary)).apkg", types: [UTType(filenameExtension: "apkg") ?? .data], title: "Als Anki-Paket (.apkg) exportieren".flowLocalized) else { return }
        do {
            let cards = cards.map { card in
                var card = card
                card.figureImagePath = picturePath(card.figureImagePath, figureID: card.figureID)
                return card
            }
            try AnkiExporter.exportAPKG(cards: cards, deckName: "Hippo – \(scopeSummary)", to: url)
            showToast("Anki-Paket (.apkg) exportiert")
        } catch {
            studyError = error.localizedDescription
        }
    }

    // MARK: - Exam Goals

    public func saveExamGoal(title: String, collectionID: String, examDate: Date, targetMastery: Double = 0.85) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let goal = StudyExamGoal(
            collectionID: collectionID,
            title: trimmed,
            examDate: examDate.timeIntervalSince1970,
            targetMastery: targetMastery
        )
        try? service.db.saveExamGoal(goal)
        refreshStudyData()
    }

    public func deleteExamGoal(id: String) {
        try? service.db.deleteExamGoal(id: id)
        refreshStudyData()
    }

    // MARK: - Study Artifacts, Mistakes & Source Jumps

    public func saveStudyArtifact(_ artifact: StudyArtifact) {
        try? service.db.saveStudyArtifact(artifact)
        refreshStudyData()
    }

    public func recordStudyMistake(_ mistake: StudyMistakeEntry) {
        try? service.db.recordStudyMistake(mistake)
        refreshStudyData()
    }

    public func deleteStudyMistake(id: String) {
        try? service.db.deleteStudyMistake(id: id)
        refreshStudyData()
    }

    public func openStudySource(documentID: String, page: Int, highlight: String = "") {
        guard !documentID.isEmpty, let doc = documents.first(where: { $0.id == documentID }) else { return }
        openReader(document: doc, page: max(1, page), chunkText: highlight.isEmpty ? nil : highlight)
    }

    // MARK: - Scoped Retrieval & AI Generators

    public func retrieveStudyPassages(topic: String, limit: Int = 10, scope studyScope: StudyScope? = nil) async -> [SearchResultItem] {
        let studyScope = studyScope ?? currentStudyScope
        let queryText = topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? studyScope.summary : topic
        guard !studyScope.isEmpty else { return [] }
        let scope = studyScope.filter
        if topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Without a topic from everywhere in the scope. A search for its name would only find title pages.
            let db = service.db, ids = studyScope.documentIDs ?? documents.map(\.id)
            let spread = await Task.detached { DocumentExplorer.overview(db: db, documentIDs: ids, limit: limit) }.value
            if !spread.isEmpty { return spread }
        }
        if let resp = try? await service.search(
            query: queryText,
            scope: scope,
            contextChunks: 1,
            includeFigures: false,
            topK: limit,
            source: "study",
            content: .text
        ), !resp.results.isEmpty {
            return resp.results
        }
        return []
    }

    /// Lectures and textbooks searched on their own: in one list the many short scripts leave no room for a textbook.
    private func passagesOfBothSourceTypes(topic: String, scope: StudyScope) async -> [SearchResultItem] {
        let ids = scope.documentIDs.map(Set.init)
        let buckets = Dictionary(grouping: documents.filter { ids?.contains($0.id) ?? true }) {
            StudyStudioService.classifySourceBucket(title: $0.title, breadcrumb: "", filePath: $0.filePath, kind: $0.documentKind)
        }
        var passages: [SearchResultItem] = []
        for bucket in [StudyStudioService.SourceBucket.lecture, .textbook] {
            guard let documents = buckets[bucket], !documents.isEmpty else { continue }
            passages += await retrieveStudyPassages(topic: topic, limit: 6, scope: StudyScope(documentIDs: documents.map(\.id), summary: scope.summary, collectionID: scope.collectionID))
        }
        return passages
    }

    public func generateStudyDocument(
        kind: StudyArtifactKind,
        topic: String,
        depth: StudyGenerationDepth = .focus,
        focus: String = "",
        enableCoverageCheck: Bool? = nil,
        slideStyle: SlideDeckStyle = .presenting,
        scope: StudyScope? = nil
    ) async -> StudyArtifact? {
        await creating { [self] in
            let studyScope = scope ?? currentStudyScope
            isGeneratingStudyContent = true
            studyGenerationStatus = String(format: "%@ wird aus deinen Quellen erstellt …".flowLocalized, kind.displayName.flowLocalized)
            studyLivePreviewMarkdown = ""
            studyLiveProgressFraction = 0.05
            studyFollowsModel = [.timeline, .infographic, .slideDeck].contains(kind)
            studyActiveSlotsText = ""
            studyError = nil
            defer {
                endStudyGeneration()
                studyLivePreviewMarkdown = ""
                studyActiveSlotsText = ""
            }

            let retrievalLimit = depth == .thorough ? 24 : 14
            let passages = kind == .sourceDiff ? await passagesOfBothSourceTypes(topic: topic, scope: studyScope)
                : await retrieveStudyPassages(topic: topic, limit: retrievalLimit, scope: studyScope)
            guard !passages.isEmpty || (depth == .thorough && studyScope.documentIDs?.isEmpty != true && !documents.isEmpty) else {
                studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
                return nil
            }

            let effectiveTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? studyScope.summary : topic
            let title = artifactTitle(kind, topic: topic, scope: studyScope)
            do {
                switch kind {
                case .examFAQ:
                    let count = depth == .thorough ? 18 : (depth == .highYield ? 6 : 9)
                    let entries = try await StudyStudioService.generateExamFAQ(
                        topic: effectiveTopic, count: count, passages: passages, settings: studySettings(for: topic), focus: focus,
                        onProgress: { done, total in
                            Task { @MainActor [weak self] in self?.studyLiveProgressFraction = max(0.05, Double(done) / Double(max(1, total))) }
                        }
                    )
                    try Task.checkCancellation()
                    guard !entries.isEmpty else { return unusableModelAnswer() }
                    let payload = ExamFAQPayload(entries: entries)
                    return storeArtifact(kind: kind, title: title, markdown: payload.toMarkdown(title: title), payload: payload,
                                         anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope)
                case .timeline:
                    let steps = try await StudyStudioService.generateTimeline(topic: effectiveTopic, passages: passages, settings: studySettings(for: topic), focus: focus)
                    try Task.checkCancellation()
                    guard !steps.isEmpty else { return unusableModelAnswer() }
                    let payload = TimelinePayload(steps: steps)
                    return storeArtifact(kind: kind, title: title, markdown: payload.toMarkdown(title: title), payload: payload,
                                         anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope)
                case .infographic:
                    guard let payload = try await StudyStudioService.generateInfographic(topic: effectiveTopic, passages: passages, settings: studySettings(for: topic), focus: focus) else {
                        return unusableModelAnswer()
                    }
                    return storeArtifact(kind: kind, title: title, markdown: payload.toMarkdown(title: title), payload: payload,
                                         anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope)
                case .slideDeck:
                    let pictures = await pictures(topic: effectiveTopic, passages: passages, limit: 10)
                    guard let payload = try await StudyStudioService.generateSlideDeck(topic: effectiveTopic, style: slideStyle, depth: depth, passages: passages,
                                                                                       pictures: pictures, settings: studySettings(for: topic), focus: focus) else { return unusableModelAnswer() }
                    return storeArtifact(kind: kind, title: title, markdown: payload.toMarkdown(title: title), payload: payload,
                                         anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope)
                default:
                    break
                }
                // A comparison of sources quotes both sides and shows no pictures.
                let pictures = kind == .sourceDiff ? [] : await pictures(topic: effectiveTopic, passages: passages, documentIDs: depth == .thorough ? studyScope.documentIDs : nil, limit: depth == .thorough ? 18 : 8)
                let result = try await StudySynthesisPipeline.synthesize(
                    kind: kind,
                    topic: effectiveTopic,
                    depth: depth,
                    db: service.db,
                    scope: studyScope.filter ?? ScopeFilter(),
                    passages: passages,
                    pictures: pictures,
                    settings: studySettings(for: topic),
                    focus: focus,
                    coversWholeScope: topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    enableCoverageCheck: enableCoverageCheck,
                    onProgress: { [weak self] prog in
                        Task { @MainActor in
                            guard let self else { return }
                            self.studyGenerationStatus = prog.message
                            if prog.totalSteps > 0 {
                                let stageWeight: Double = {
                                    switch prog.stage {
                                    case .inventory: return 0.08
                                    case .keyfacts: return 0.10 + 0.25 * (Double(prog.completedSteps) / Double(prog.totalSteps))
                                    case .briefs: return 0.38
                                    case .writing: return 0.40 + 0.45 * (Double(prog.completedSteps) / Double(prog.totalSteps))
                                    case .coverage: return 0.90
                                    case .done: return 1.0
                                    }
                                }()
                                self.studyLiveProgressFraction = min(1.0, max(0.05, stageWeight))
                            }
                            if prog.maxSlots > 1 && prog.activeSlots > 0 {
                                self.studyActiveSlotsText = StudyQualityReport.parallelText(prog.activeSlots)
                            } else {
                                self.studyActiveSlotsText = ""
                            }
                            if let partial = prog.partialMarkdown, !partial.isEmpty {
                                self.studyLivePreviewMarkdown = partial
                            }
                        }
                    }
                )
                try Task.checkCancellation()
                return storeArtifact(kind: kind, title: title, markdown: result.markdown, payload: result.report,
                                     anchors: result.anchors, scope: studyScope)
            } catch {
                studyError = error.localizedDescription
                return nil
            }
        }
    }

    /// Real pictures for an output, named by what they show.
    private func pictures(topic: String, passages: [SearchResultItem], documentIDs: [String]? = nil, limit: Int) async -> [StudyFigureManifestEntry] {
        let db = service.db
        let found = await Task.detached {
            StudyStudioService.pictures(db: db, topic: topic, passages: passages, documentIDs: documentIDs, limit: limit) { PDFVisionPipeline.ensureCroppedFigureExists($0) }
        }.value
        return await StudyStudioService.titled(found, settings: studySettings(for: topic))
    }

    /// The settings with the language in which something new about this topic is written.
    func studySettings(for topic: String) -> HippoSettings {
        var resolved = settings
        resolved.answerLanguage = settings.answerLanguage.resolved(for: topic)
        return resolved
    }

    /// Runs a generator so that "Abbrechen" ends it together with its request to the language model. What was stopped
    /// is neither stored nor reported as an error.
    func creating<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let task = Task { await work() }
        stopCreating = { task.cancel() }
        let result = await task.value
        stopCreating = nil
        if task.isCancelled {
            studyError = nil
            showToast("Erstellen abgebrochen")
        }
        return result
    }

    func cancelStudyGeneration() {
        studyGenerationStatus = "Wird abgebrochen …".flowLocalized
        stopCreating?()
    }

    func endStudyGeneration() {
        isGeneratingStudyContent = false
        studyGenerationStatus = ""
        studyLiveProgressFraction = 0
        studyModelIsThinking = false
        studyFollowsModel = false
    }

    func show(_ progress: HippoLLMService.Progress) {
        guard isGeneratingStudyContent else { return }
        studyModelIsThinking = progress.isThinking
        // Outputs rarely take all the room they are given; the bar must not wait at the end.
        if studyFollowsModel { studyLiveProgressFraction = min(0.95, max(0.05, Double(progress.characters) / Double(max(1, progress.needed)) / 1.8)) }
    }

    private func unusableModelAnswer() -> StudyArtifact? {
        studyError = "Das Sprachmodell hat kein auswertbares Ergebnis geliefert. Versuche es erneut oder mit einem anderen Modell.".flowLocalized
        return nil
    }

    /// Model-free deterministic numeric/dosage/threshold cloze card generator for the active scope.
    @discardableResult
    public func generateNumericClozeCards(topic: String, limit: Int = 12) async -> [StudyCard] {
        studyError = nil
        let passages = await retrieveStudyPassages(topic: topic, limit: 24)
        var sourcePassages = passages
        if sourcePassages.isEmpty {
            // Fall back directly to scoped document chunks so extraction without a language model works even without a query match
            let targetDocs = Array(scopedDocuments.prefix(10))
            for doc in targetDocs {
                if let chunks = try? service.db.listChunks(documentID: doc.id) {
                    for (idx, ch) in chunks.prefix(4).enumerated() {
                        sourcePassages.append(SearchResultItem(
                            rank: idx + 1,
                            score: 1.0,
                            vectorScore: 0,
                            keywordScore: 0,
                            chunkID: ch.id,
                            documentID: doc.id,
                            documentTitle: doc.title,
                            documentPath: doc.filePath,
                            collectionID: doc.collectionID,
                            collectionName: collectionName(doc.collectionID),
                            moduleID: "",
                            moduleName: "",
                            pageNumber: ch.pageNumber,
                            breadcrumb: ch.breadcrumb,
                            contextBefore: "",
                            matchedContent: ch.content,
                            contextAfter: "",
                            fullPageImagePath: "",
                            figuresOnPage: []
                        ))
                    }
                }
            }
        }
        let cards = StudyStudioService.generateNumericClozeCards(
            from: sourcePassages,
            collectionID: primaryScopedCollectionID,
            topic: topic,
            limit: limit
        )
        guard !cards.isEmpty else {
            showToast("Keine klaren Zahlen- oder Grenzwerte im gewählten Bereich gefunden")
            return []
        }
        for c in cards { try? service.db.saveStudyCard(filed(c)) }
        refreshStudyData()
        showToast(LocalizedStringKey(String(format: "%d Lückentexte aus Zahlen erstellt".flowLocalized, cards.count)))
        return cards
    }

    /// Creates a quiz (or exam simulation) and opens it.
    @discardableResult
    public func generateMCQuiz(topic: String, count: Int = 5, focus: String = "", asSimulation: Bool = false,
                               scope: StudyScope? = nil) async -> [MCQuestion] {
        await creating { [self] in
            let studyScope = scope ?? currentStudyScope
            isGeneratingStudyContent = true
            studyGenerationStatus = "IMPP-Fragen werden aus deinen Quellen erstellt …".flowLocalized
            studyError = nil
            defer {
                endStudyGeneration()
            }
            let passages = await retrieveStudyPassages(topic: topic, limit: 12, scope: studyScope)
            guard !passages.isEmpty else {
                studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
                return []
            }
            do {
                let qs = try await StudyStudioService.generateMCQuiz(
                    topic: topic.isEmpty ? studyScope.summary : topic,
                    count: count,
                    passages: passages,
                    settings: studySettings(for: topic),
                    focus: focus
                )
                guard !qs.isEmpty else {
                    studyError = "Das Sprachmodell hat kein gültiges Quiz-Format zurückgegeben.".flowLocalized
                    return []
                }
                let payload = MCQuizPayload(questions: qs, isSimulation: asSimulation)
                try Task.checkCancellation()
                let title = artifactTitle(.mcQuiz, topic: topic, scope: studyScope)
                let artifact = storeArtifact(kind: .mcQuiz, title: title, markdown: payload.toMarkdown(title: title), payload: payload,
                                             anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope)
                openQuiz = OpenArtifact(artifact: artifact, payload: payload)
                return qs
            } catch {
                studyError = error.localizedDescription
                return []
            }
        }
    }

    /// Creates a case and opens it.
    @discardableResult
    public func generateClinicalCase(topic: String, focus: String = "", scope: StudyScope? = nil) async -> ClinicalCase? {
        await creating { [self] in
            let studyScope = scope ?? currentStudyScope
            isGeneratingStudyContent = true
            studyGenerationStatus = "Klinischer Fall wird aus deinen Quellen aufgebaut …".flowLocalized
            studyFollowsModel = true
            studyError = nil
            defer {
                endStudyGeneration()
            }
            let passages = await retrieveStudyPassages(topic: topic, limit: 12, scope: studyScope)
            guard !passages.isEmpty else {
                studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
                return nil
            }
            do {
                let clinicalCase = try await StudyStudioService.generateClinicalCase(
                    topic: topic.isEmpty ? studyScope.summary : topic,
                    passages: passages,
                    settings: studySettings(for: topic),
                    focus: focus
                )
                try Task.checkCancellation()
                let payload = ClinicalCasePayload(clinicalCase: clinicalCase)
                let artifact = storeArtifact(
                    kind: .clinicalCase, title: "\(StudyArtifactKind.clinicalCase.displayName.flowLocalized): \(clinicalCase.title)",
                    markdown: payload.toMarkdown(), payload: payload,
                    anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope
                )
                openCase = OpenArtifact(artifact: artifact, payload: payload)
                return clinicalCase
            } catch {
                studyError = error.localizedDescription
                return nil
            }
        }
    }

    /// Checks the user's explanation against the sources and opens the result.
    @discardableResult
    public func evaluateFeynman(topic: String, explanation: String, scope: StudyScope? = nil) async -> FeynmanEvaluation? {
        await creating { [self] in
            let studyScope = scope ?? currentStudyScope
            isGeneratingStudyContent = true
            studyGenerationStatus = "Deine Erklärung wird mit den Quellen abgeglichen …".flowLocalized
            studyFollowsModel = true
            studyError = nil
            defer {
                endStudyGeneration()
            }
            let passages = await retrieveStudyPassages(topic: topic, limit: 10, scope: studyScope)
            guard !passages.isEmpty else {
                studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
                return nil
            }
            do {
                let evaluation = try await StudyStudioService.evaluateFeynman(
                    topic: topic,
                    userExplanation: explanation,
                    passages: passages,
                    settings: studySettings(for: topic)
                )
                let payload = FeynmanPayload(topic: topic, explanation: explanation, evaluation: evaluation)
                let artifact = storeArtifact(
                    kind: .feynmanEval, title: artifactTitle(.feynmanEval, topic: topic, scope: studyScope), markdown: payload.toMarkdown(),
                    payload: payload, anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope
                )
                openFeynman = OpenArtifact(artifact: artifact, payload: payload)
                return evaluation
            } catch {
                studyError = error.localizedDescription
                return nil
            }
        }
    }

    public func generateAIFlashcards(topic: String, count: Int = 6) async -> [StudyCard] {
        await creating { [self] in
            isGeneratingStudyContent = true
            studyGenerationStatus = "Karteikarten werden aus deinen Quellen entworfen …".flowLocalized
            studyError = nil
            defer {
                endStudyGeneration()
            }
            let passages = await retrieveStudyPassages(topic: topic, limit: 10)
            guard !passages.isEmpty else {
                studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
                return []
            }
            do {
                let cards = try await StudyStudioService.generateFlashcards(
                    topic: topic.isEmpty ? scopeSummary : topic,
                    count: count,
                    passages: passages,
                    collectionID: primaryScopedCollectionID,
                    settings: studySettings(for: topic)
                )
                try Task.checkCancellation()
                for c in cards { try? service.db.saveStudyCard(filed(c)) }
                refreshStudyData()
                if !cards.isEmpty {
                    showToast(LocalizedStringKey(String(format: "%d Karteikarten erstellt".flowLocalized, cards.count)))
                }
                return cards
            } catch {
                studyError = error.localizedDescription
                return []
            }
        }
    }

    /// Builds the mind map of the scope and opens it. `usesAI`: a language model names the branches; else, and when it
    /// does not answer, they come from the index alone.
    @discardableResult
    public func buildScopedMindMap(topic: String, usesAI: Bool = true, scope: StudyScope? = nil) async -> MindMapGraph {
        await creating { [self] in
            let studyScope = scope ?? currentStudyScope
            isGeneratingStudyContent = true
            studyGenerationStatus = String(format: "%@ wird aus deinen Quellen erstellt …".flowLocalized, StudyArtifactKind.mindMap.displayName.flowLocalized)
            studyError = nil
            studyFollowsModel = true
            defer {
                endStudyGeneration()
            }
            var passages = await retrieveStudyPassages(topic: topic, limit: 14, scope: studyScope)
            // Without running headers: the beginning of a passage names its node.
            ensureTextProfiles(for: passages.map(\.documentID))
            for i in passages.indices {
                passages[i].matchedContent = displayText(passages[i].matchedContent, documentID: passages[i].documentID, page: passages[i].pageNumber)
            }
            let name = topic.isEmpty ? studyScope.summary : topic
            var named: MindMapGraph?
            if usesAI, !passages.isEmpty {
                named = try? await StudyStudioService.generateMindMap(topic: name, passages: passages, settings: studySettings(for: topic))
                guard !Task.isCancelled else { return MindMapGraph(title: name, nodes: []) }
                if named == nil { showToast("Sprachmodell nicht erreichbar – Mindmap aus dem Index erstellt") }
            }
            var graph = named ?? StudyStudioService.buildMindMap(topic: name, db: service.db, documentIDs: studyScope.documentIDs, passages: passages)
            guard graph.nodes.count > 1 else {
                studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
                return graph
            }
            let anchors = StudyStudioService.mindMapAnchors(&graph, db: service.db, passages: passages)
            let title = artifactTitle(.mindMap, topic: topic, scope: studyScope)
            let artifact = storeArtifact(kind: .mindMap, title: title, markdown: graph.toMarkdown(), payload: graph, anchors: anchors, scope: studyScope)
            openMindMap = OpenArtifact(artifact: artifact, payload: graph)
            return graph
        }
    }

    /// Writes an episode and opens it in the player.
    @discardableResult
    public func generatePodcastEpisode(style: PodcastStyle, topic: String, focus: String = "",
                                       scope: StudyScope? = nil) async -> (PodcastScript, [SearchResultItem])? {
        await creating { [self] in
            let studyScope = scope ?? currentStudyScope
            isGeneratingStudyContent = true
            studyGenerationStatus = "Podcast-Skript wird aus deinen Quellen erstellt …".flowLocalized
            studyFollowsModel = true
            studyError = nil
            defer {
                endStudyGeneration()
            }
            let passages = await retrieveStudyPassages(topic: topic, limit: 10, scope: studyScope)
            guard !passages.isEmpty else {
                studyError = "Keine passenden Quellen im gewählten Bereich gefunden.".flowLocalized
                return nil
            }
            do {
                let script = try await StudyStudioService.generatePodcastScript(
                    style: style,
                    topic: topic.isEmpty ? studyScope.summary : topic,
                    passages: passages,
                    settings: studySettings(for: topic),
                    focus: focus
                )
                openPodcast = storeArtifact(kind: .podcastScript, title: script.title, markdown: script.toMarkdown(), payload: script,
                                            anchors: StudyStudioService.numbered(passages).map(\.anchor), scope: studyScope)
                return (script, passages)
            } catch {
                studyError = error.localizedDescription
                return nil
            }
        }
    }

    // MARK: - Pictures

    /// File of a figure. Crops live in a bounded cache: one that has been cleared away is made from the PDF again.
    func picturePath(_ stored: String, figureID: String) -> String {
        guard !figureID.isEmpty, !FileManager.default.fileExists(atPath: stored),
              let figure = try? service.db.figures(figureID: figureID, limit: 1).items.first else { return stored }
        return PDFVisionPipeline.ensureCroppedFigureExists(figure)
    }

    private func withPictures(_ figures: [StudyFigureManifestEntry]) -> [StudyFigureManifestEntry] {
        figures.map { entry in
            var entry = entry
            entry.imagePath = picturePath(entry.imagePath, figureID: entry.figureID)
            return entry
        }
    }

    // MARK: - Study Exports (A4 PDF, Markdown, LaTeX, Podcast Script)

    public func exportStudyMarkdown(title: String, markdown: String) {
        guard let url = ExportPanel.destination("\(safeFileStem(title)).md", types: [.plainText]) else { return }
        try? markdown.write(to: url, atomically: true, encoding: .utf8)
        showToast("Markdown exportiert")
    }

    public func exportStudyLaTeX(
        title: String,
        subtitle: String = "",
        markdown: String,
        figures: [StudyFigureManifestEntry] = [],
        qualityReport: StudyQualityReport? = nil
    ) {
        let tex = StudyDocumentExporter.renderLaTeX(
            title: title,
            subtitle: subtitle.isEmpty ? scopeSummary : subtitle,
            markdown: markdown,
            figures: withPictures(figures),
            qualityReport: qualityReport
        )
        guard let url = ExportPanel.destination("\(safeFileStem(title)).tex", types: [.plainText]) else { return }
        try? tex.write(to: url, atomically: true, encoding: .utf8)
        showToast("LaTeX-Datei (.tex) exportiert")
    }

    /// Installs the official Apache-2.0 Typst binary (~15 MB) into Hippo's Application Support folder.
    public func installTypstToolchain() async {
        guard !isInstallingTypst else { return }
        isInstallingTypst = true
        studyError = nil
        defer { isInstallingTypst = false }
        do {
            _ = try await TypstToolchain.installTypst { [weak self] msg in
                Task { @MainActor in self?.studyGenerationStatus = msg }
            }
            isTypstInstalled = TypstToolchain.isInstalled
            showToast("Typst installiert – A4-PDFs enthalten jetzt Inhaltsverzeichnis & Seitenzahlen")
        } catch {
            studyError = error.localizedDescription
        }
    }

    public func exportStudyPDF(
        title: String,
        subtitle: String = "",
        markdown: String,
        figures: [StudyFigureManifestEntry] = [],
        qualityReport: StudyQualityReport? = nil
    ) {
        guard let url = ExportPanel.destination("\(safeFileStem(title)).pdf", types: [.pdf]) else { return }

        let effectiveSubtitle = subtitle.isEmpty ? scopeSummary : subtitle
        let effectiveFigures = withPictures(figures.isEmpty ? (qualityReport?.figures ?? []) : figures)
        let markdown = MathNotation.renderDocument(markdown)

        // 1. Primary path: Typst (exact TOC with page numbers, running headers, callout boxes, tables & figures)
        if TypstToolchain.isInstalled {
            do {
                try StudyDocumentExporter.compileTypstPDF(
                    title: title,
                    subtitle: effectiveSubtitle,
                    markdown: markdown,
                    figures: effectiveFigures,
                    qualityReport: qualityReport,
                    to: url
                )
                showToast("A4-PDF mit Typst exportiert (Inhaltsverzeichnis & Seitenzahlen)")
                return
            } catch {
                // Fall back gracefully to styled HTML/WebKit A4 PDF if Typst hits a syntax edge case
                studyError = "PDF ohne Typst erstellt: %@".localizedText(error.localizedDescription)
            }
        }

        // 2. Improved fallback: styled A4 HTML rendered to multi-page PDF via WebKit
        let html = StudyDocumentExporter.renderHTMLDocument(
            title: title,
            subtitle: effectiveSubtitle,
            markdown: markdown,
            figures: effectiveFigures,
            qualityReport: qualityReport
        )
        Task { @MainActor in
            let rendered = await WebKitA4PDFRenderer.render(html: html, to: url)
            if rendered {
                self.showToast("A4-PDF exportiert")
            } else {
                self.exportStudyPDFLegacyCoreGraphics(title: title, markdown: markdown, to: url)
                self.showToast("A4-PDF exportiert")
            }
        }
    }

    private func exportStudyPDFLegacyCoreGraphics(title: String, markdown: String, to url: URL) {
        let pageRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89) // ISO A4 in pt
        let margin: CGFloat = 48
        let contentRect = pageRect.insetBy(dx: margin, dy: margin)

        let full = NSMutableAttributedString()
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .bold),
            .foregroundColor: NSColor.labelColor,
        ]
        full.append(NSAttributedString(string: title + "\n\n", attributes: titleAttr))
        if let md = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            let ns = NSMutableAttributedString(md)
            ns.addAttributes([
                .font: NSFont.systemFont(ofSize: 10.5),
                .foregroundColor: NSColor.labelColor,
            ], range: NSRange(location: 0, length: ns.length))
            full.append(ns)
        } else {
            full.append(NSAttributedString(string: markdown, attributes: [
                .font: NSFont.systemFont(ofSize: 10.5),
                .foregroundColor: NSColor.labelColor,
            ]))
        }

        let framesetter = CTFramesetterCreateWithAttributedString(full)
        var mediaBox = pageRect
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return }

        var currentIndex = 0
        var pageNum = 1
        while currentIndex < full.length && pageNum <= 50 {
            ctx.beginPDFPage(nil)
            let path = CGMutablePath()
            path.addRect(contentRect)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: currentIndex, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
            let visible = CTFrameGetVisibleStringRange(frame)
            let footer = NSAttributedString(
                string: "Hippo · Seite %@".localizedText("\(pageNum)"),
                attributes: [.font: NSFont.systemFont(ofSize: 8.5), .foregroundColor: NSColor.secondaryLabelColor]
            )
            let line = CTLineCreateWithAttributedString(footer)
            ctx.textPosition = CGPoint(x: margin, y: 24)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()

            if visible.length <= 0 { break }
            currentIndex += visible.length
            pageNum += 1
        }
        ctx.closePDF()
    }

    public func exportPodcastScript(_ script: PodcastScript, format: String) {
        let stem = safeFileStem(script.title)
        switch format {
        case "json":
        guard let url = ExportPanel.destination("\(stem).json", types: [.json]) else { return }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(script) { try? data.write(to: url) }
        case "txt":
            guard let url = ExportPanel.destination("\(stem).txt", types: [.plainText]) else { return }
            try? script.toPlainScript().write(to: url, atomically: true, encoding: .utf8)
        default:
            guard let url = ExportPanel.destination("\(stem).md", types: [.plainText]) else { return }
            try? script.toMarkdown().write(to: url, atomically: true, encoding: .utf8)
        }
        showToast("Podcast-Skript exportiert")
    }

    /// Finds the best matching PDF slide/page for a lecture transcript excerpt (Audio-Slide Sync).
    public func findMatchingSlide(forTranscriptExcerpt text: String, excludingDocumentID: String) async -> SearchResultItem? {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(320))
        guard trimmed.count >= 12 else { return nil }
        let nonAudioDocIDs = documents
            .filter { $0.id != excludingDocumentID && !DocumentFormats.isAudioOrVideo($0.filePath) }
            .map(\.id)
        guard !nonAudioDocIDs.isEmpty else { return nil }
        return try? await service.search(
            query: trimmed,
            scope: ScopeFilter(documentIDs: nonAudioDocIDs),
            contextChunks: 0,
            includeFigures: true,
            topK: 3,
            source: "study",
            content: .all
        ).results.first
    }

    func safeFileStem(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let cleaned = raw.unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[ -]+", with: "-", options: .regularExpression)
        // Long titles end at a whole word.
        let stem = cleaned.count <= 60 ? cleaned : cleaned.prefix(61).split(separator: "-").dropLast().joined(separator: "-")
        return stem.isEmpty ? "Hippo-Export" : String(stem.prefix(60))
    }
}

/// Off-screen WebKit A4 paginated PDF exporter (styled fallback when Typst is not installed).
@MainActor
final class WebKitA4PDFRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var destinationURL: URL?
    /// Printing needs a window; this one is never shown.
    private var window: NSWindow?

    static func render(html: String, to destinationURL: URL) async -> Bool {
        let renderer = WebKitA4PDFRenderer()
        return await renderer.run(html: html, to: destinationURL)
    }

    private func run(html: String, to destinationURL: URL) async -> Bool {
        self.destinationURL = destinationURL
        let config = WKWebViewConfiguration()
        let frame = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let wv = WKWebView(frame: frame, configuration: config)
        wv.navigationDelegate = self
        self.webView = wv
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = wv
        self.window = window

        return await withCheckedContinuation { cont in
            self.continuation = cont
            wv.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let dest = destinationURL else {
            finish(false)
            return
        }
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.paperSize = NSSize(width: 595.28, height: 841.89) // ISO A4
        printInfo.topMargin = 36
        printInfo.bottomMargin = 36
        printInfo.leftMargin = 36
        printInfo.rightMargin = 36
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = dest

        let op = webView.printOperation(with: printInfo)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = NSRect(x: 0, y: 0, width: 595.28 - 72, height: 841.89 - 72)
        guard let window else { return finish(false) }
        // Not `run()`: the number of pages is laid out in the web process and arrives over this run loop. While `run()`
        // blocks it, printing goes on for ever, freezes the app and writes gigabytes.
        op.canSpawnSeparateThread = true
        op.runModal(for: window, delegate: self, didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
    }

    @objc nonisolated private func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [self] in
            finish(success && destinationURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(false)
    }

    private func finish(_ success: Bool) {
        let cont = continuation
        continuation = nil
        webView?.navigationDelegate = nil
        webView = nil
        window?.contentView = nil
        window = nil
        cont?.resume(returning: success)
    }
}
