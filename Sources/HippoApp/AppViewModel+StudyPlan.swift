import AppKit
import HippoCore
import SwiftUI

// MARK: - Topic map, study plans and study bundles

@MainActor
extension AppViewModel {
    // MARK: Topic map

    /// The map of the selected scope; made again only when the documents change.
    func refreshInventory() {
        let documents = scopedDocuments
        let key = "\(documents.count)|\(documents.map(\.id).sorted().joined().hashValue)|\(documents.compactMap(\.indexedAt).max() ?? 0)|\(studyArtifacts.filter { $0.kind == .pastExamDiff }.count)"
        guard key != inventoryKey else { return }
        inventoryKey = key
        inventoryTask?.cancel()
        let db = service.db, progress = documentProgress
        isBuildingInventory = true
        inventoryTask = Task { [weak self] in
            let map = await Task.detached(priority: .userInitiated) { try? CorpusInventoryBuilder.build(db: db, documents: documents, progress: progress) }.value
            guard !Task.isCancelled, let self else { return }
            corpusInventory = map
            isBuildingInventory = false
        }
    }

    // MARK: Plans

    func loadStudyPlans() { studyPlans = (try? service.db.listStudyPlans()) ?? [] }

    /// Plans that are neither archived nor in the trash; those states belong to the entry among the artifacts.
    var activeStudyPlans: [StudyPlan] {
        let hidden = Set(studyArtifacts.filter { $0.kind == .studyPlan && $0.lifecycleState != .active }.map(\.id))
        return studyPlans.filter { !hidden.contains($0.id) }
    }

    var openStudyPlan: StudyPlan? { openPlanID.flatMap { id in studyPlans.first { $0.id == id } } }
    var existingDocumentIDs: Set<String> { Set(documents.map(\.id)) }

    func progress(of plan: StudyPlan) -> StudyPlanProgress { plan.progress(documentProgress, existing: existingDocumentIDs) }
    func progress(of step: StudyPlanStep) -> StudyPlanProgress { step.progress(documentProgress, existing: existingDocumentIDs) }

    @discardableResult
    func createStudyPlan(title: String, options: StudyPlanService.Options, withAI: Bool, focus: String = "") async -> StudyPlan? {
        await creating { [self] in
            let scope = currentStudyScope, documents = scopedDocuments, db = service.db, progress = documentProgress, settings = settings
            let base = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? scope.summary.flowLocalized : title
            // Two plans for the same subject need different names.
            let taken = Set(activeStudyPlans.map(\.title))
            let name = taken.contains(base) ? (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) } ?? base : base
            studyError = nil
            if withAI {
                isGeneratingStudyContent = true
                studyGenerationStatus = "Lernplan wird aus der Themenkarte erstellt …".flowLocalized
            }
            defer {
                if withAI {
                    endStudyGeneration()
                }
            }
            do {
                let map = try await Task.detached(priority: .userInitiated) { try CorpusInventoryBuilder.build(db: db, documents: documents, progress: progress) }.value
                let plan: StudyPlan
                if withAI {
                    let provider = settings.provider(for: .create)
                    let model = AnswerProviderID.isBuiltIn(provider) ? settings.providerName(provider) : settings.routed(for: .create).llmSelectedModel
                    plan = try await StudyPlanService.aiPlan(title: name, inventory: map, options: options, focus: focus, collectionID: scope.collectionID, scopeSummary: scope.summary,
                                                             progress: progress, modelName: model) { system, prompt, tokens in
                        try await StudyStudioService.completeStudyPrompt(system: system, user: prompt, settings: settings, maxTokens: tokens)
                    }
                } else {
                    plan = try StudyPlanService.instantPlan(title: name, inventory: map, options: options, collectionID: scope.collectionID, scopeSummary: scope.summary, progress: progress)
                }
                try Task.checkCancellation()
                saveStudyPlan(plan)
                openPlanID = plan.id
                return plan
            } catch {
                studyError = error.localizedDescription
                return nil
            }
        }
    }

    /// Stores the plan and its entry among the artifacts; pins, archive and trash of the entry stay as they are.
    func saveStudyPlan(_ plan: StudyPlan) {
        var plan = plan
        plan.updatedAt = Date().timeIntervalSince1970
        do { try service.db.saveStudyPlan(plan) } catch {
            studyError = error.localizedDescription
            return
        }
        if let i = studyPlans.firstIndex(where: { $0.id == plan.id }) { studyPlans[i] = plan } else { studyPlans.insert(plan, at: 0) }
        let known = (try? service.db.studyArtifact(id: plan.id)) ?? nil
        var entry = known ?? StudyArtifact(id: plan.id, kind: .studyPlan, title: plan.title, scopeSummary: plan.scopeSummary, collectionID: plan.collectionID)
        entry.title = plan.title
        entry.markdown = StudyPlanService.markdown(plan, progress: documentProgress)
        entry.updatedAt = plan.updatedAt
        try? service.db.saveStudyArtifact(entry)
        if known == nil { try? service.db.setArtifactPinned(id: plan.id, pinned: true) }
        reloadArtifacts()
    }

    func updateStudyPlan(_ id: String, _ change: (inout StudyPlan) -> Void) {
        guard var plan = studyPlans.first(where: { $0.id == id }) else { return }
        change(&plan)
        saveStudyPlan(plan)
    }

    func reschedule(_ plan: StudyPlan, minutesPerDay: Int? = nil, examDate: Date?? = nil) {
        updateStudyPlan(plan.id) { plan in
            let exam = examDate ?? plan.examDate.map { Date(timeIntervalSince1970: $0) }
            StudyPlanService.schedule(&plan, options: .init(minutesPerDay: minutesPerDay ?? plan.minutesPerDay, examDate: exam), progress: documentProgress)
        }
    }

    func moveStep(_ stepID: String, before targetID: String?, in planID: String) {
        guard stepID != targetID else { return }
        updateStudyPlan(planID) { plan in
            guard let from = plan.steps.firstIndex(where: { $0.id == stepID }) else { return }
            let step = plan.steps.remove(at: from)
            let to = targetID.flatMap { id in plan.steps.firstIndex { $0.id == id } } ?? plan.steps.count
            // Dropped on a later step: it takes that place, the others move up.
            plan.steps.insert(step, at: min(plan.steps.count, targetID != nil && to >= from ? to + 1 : to))
            StudyPlanService.schedule(&plan, options: .init(minutesPerDay: plan.minutesPerDay, examDate: plan.examDate.map { Date(timeIntervalSince1970: $0) }), progress: documentProgress)
        }
    }

    /// Joins a step with the one before it; no document gets lost.
    func mergeStepWithPrevious(_ stepID: String, in planID: String) {
        updateStudyPlan(planID) { plan in
            guard let i = plan.steps.firstIndex(where: { $0.id == stepID }), i > 0 else { return }
            let step = plan.steps.remove(at: i)
            plan.steps[i - 1].documents += step.documents
            plan.steps[i - 1].keyTopics += step.keyTopics.filter { !plan.steps[i - 1].keyTopics.contains($0) }
            plan.steps[i - 1].estimatedMinutes += step.estimatedMinutes
        }
    }

    func addDocument(_ document: LibraryDocument, toStep stepID: String, in planID: String) {
        updateStudyPlan(planID) { plan in
            guard let i = plan.steps.firstIndex(where: { $0.id == stepID }), !plan.steps[i].documents.contains(where: { $0.documentID == document.id }) else { return }
            plan.steps[i].documents.append(StudyPlanDocumentRef(documentID: document.id, title: HippoTextSanitizer.displayTitle(document.title)))
            plan.steps[i].estimatedMinutes += max(1, document.pageCount)
        }
    }

    // MARK: Working through a step

    func startStep(_ step: StudyPlanStep, of plan: StudyPlan) {
        startStudyQueue(title: step.title, documentIDs: step.documentIDs, planStepID: step.id, chapters: step.pageRanges)
    }

    /// Study sheet or FAQ from exactly the documents of the step.
    func generateForStep(_ step: StudyPlanStep, kind: StudyArtifactKind) {
        let scope = studyScope(documentIDs: step.documentIDs.filter(existingDocumentIDs.contains), summary: step.title)
        Task {
            if let artifact = await generateStudyDocument(kind: kind, topic: step.title, focus: step.keyTopics.joined(separator: ", "), scope: scope) { openArtifact(artifact) }
        }
    }

    func quizForStep(_ step: StudyPlanStep) {
        let scope = studyScope(documentIDs: step.documentIDs.filter(existingDocumentIDs.contains), summary: step.title)
        Task {
            if await !generateMCQuiz(topic: step.title, count: 5, focus: step.keyTopics.joined(separator: ", "), scope: scope).isEmpty {
                activeCreateSubtab = .exam
                examMode = .mcQuiz
            }
        }
    }

    /// Asks the search about exactly the documents of the step.
    func searchInStep(_ step: StudyPlanStep) {
        clearSelection()
        for id in step.documentIDs where existingDocumentIDs.contains(id) { toggleDocument(id) }
        settingsPage = nil
        activeTab = .ask
    }

    func open(_ ref: StudyPlanDocumentRef) {
        guard let document = document(id: ref.documentID) else { return }
        openReader(document: document, page: ref.pageStart)
    }

    // MARK: Study bundle

    /// Asks for a folder and writes everything about these documents into it.
    func exportStudyBundle(title: String, documents: [LibraryDocument]) {
        guard !documents.isEmpty else { return showToast("Hier gibt es keine Dokumente zum Exportieren") }
        let panel = NSOpenPanel()
        panel.title = "Als Lernpaket exportieren".localizedText()
        panel.message = "In welchem Ordner soll das Lernpaket angelegt werden?".localizedText()
        panel.prompt = "Exportieren".localizedText()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await writeStudyBundle(title: title, documents: documents, into: folder, reveal: true) }
    }

    @discardableResult
    func writeStudyBundle(title: String, documents: [LibraryDocument], into folder: URL, reveal: Bool) async -> StudyBundleExporter.Result? {
        flushProgress()
        flushArtifactPayloads()
        let db = service.db
        do {
            var result = try await Task.detached(priority: .userInitiated) {
                try StudyBundleExporter.write(try StudyBundleExporter.collect(db: db, title: title, documents: documents), into: folder)
            }.value
            if result.pdf == nil {
                // Without Typst the PDF is made from the styled web page.
                let target = result.folder.appendingPathComponent("\("Lernpaket".localizedText()).pdf")
                let html = StudyDocumentExporter.renderHTMLDocument(title: title, subtitle: "Lernpaket".localizedText(), markdown: result.printed, figures: result.figures)
                if await WebKitA4PDFRenderer.render(html: html, to: target) {
                    result.pdf = target
                    result.files += 1
                }
            }
            showToast("Lernpaket exportiert")
            if reveal { NSWorkspace.shared.activateFileViewerSelecting([result.folder]) }
            return result
        } catch {
            errorBanner = "Export fehlgeschlagen: %@".localizedText(error.localizedDescription)
            return nil
        }
    }
}
