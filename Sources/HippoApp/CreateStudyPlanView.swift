import FlowUI
import HippoCore
import SwiftUI

/// "Lernplan": topic map of the selected material, new plans, and the open plan with its live progress.
struct CreateStudyPlanView: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        ScrollView {
            Group {
                if let plan = vm.openStudyPlan { StudyPlanDetailView(vm: vm, plan: plan).id(plan.id) } else { StudyPlanStartView(vm: vm) }
            }
            .frame(maxWidth: 880)
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        // A plan opens at its beginning, wherever the list was scrolled to.
        .id(vm.openPlanID ?? "")
        .onAppear {
            vm.loadStudyPlans()
            vm.refreshInventory()
        }
        .onChange(of: vm.scopedDocuments.count) { _, _ in vm.refreshInventory() }
        .onChange(of: vm.scopeSummary) { _, _ in vm.refreshInventory() }
    }
}

// MARK: - Start: plans, new plan, topic map

private struct StudyPlanStartView: View {
    @Bindable var vm: AppViewModel
    @State private var title = ""
    @State private var minutesPerDay = 60
    @State private var hasExam = false
    @State private var examDate = Calendar.current.date(byAdding: .day, value: 28, to: Date()) ?? Date()
    @State private var gapsFirst = true
    @State private var skipLearned = false
    @State private var focus = ""
    @State private var showsFocus = false

    var body: some View {
        VStack(alignment: .leading, spacing: FlowMetrics.groupSpacing) {
            let plans = vm.activeStudyPlans
            if !plans.isEmpty {
                FlowGroup("Deine Lernpläne") { ForEach(plans) { planRow($0) } }
            }
            newPlan
            TopicMapView(vm: vm)
        }
        .onAppear {
            if let goal = vm.studyExamGoals.filter({ $0.daysRemaining() > 0 }).min(by: { $0.examDate < $1.examDate }) {
                hasExam = true
                examDate = Date(timeIntervalSince1970: goal.examDate)
            }
        }
    }

    private func planRow(_ plan: StudyPlan) -> some View {
        let state = vm.progress(of: plan)
        let next = plan.nextStep(vm.documentProgress, existing: vm.existingDocumentIDs)
        return Button { vm.openPlanID = plan.id } label: {
            HStack(spacing: 14) {
                Image(systemName: "map").flowFont(.callout, weight: .semibold).foregroundStyle(Theme.accentText).frame(width: 22)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: plan.title).flowFont(.callout, weight: .semibold).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 8) {
                        ProgressLine(fraction: state.fraction, status: state.isComplete ? .learned : .inProgress).frame(width: 120)
                        Text(verbatim: "\("%@ / %@ Schritte".localizedText("\(state.done)", "\(state.total)")) · \(state.percent) %").flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
                        if let next { Text(verbatim: "· \("Als Nächstes: %@".localizedText(next.title))").flowFont(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").flowFont(.caption, weight: .semibold).foregroundStyle(.tertiary)
            }
            .padding(FlowMetrics.rowInsets)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var newPlan: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowGroup("Neuer Lernplan", footer: "Der Bereich ist die Auswahl in der Seitenleiste. Jedes Dokument wird Teil des Plans, auch wenn das KI-Modell eines vergisst.") {
                FlowRow("Titel") {
                    TextField(vm.scopeSummary.flowLocalized, text: $title)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .flowFont(.callout)
                        .frame(width: 280)
                }
                FlowStepperRow(title: "Lernzeit pro Tag", valueText: "\(minutesPerDay) min", value: $minutesPerDay, range: 15...600, step: 15)
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(flow: "Prüfungstermin")
                        Text(flow: "Verteilt die Schritte auf die Tage davor, mit etwas Zeit zum Wiederholen").flowFont(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if hasExam { DatePicker("", selection: $examDate, in: Date()..., displayedComponents: .date).labelsHidden().datePickerStyle(.compact).fixedSize() }
                    Toggle("", isOn: $hasExam).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent)
                }
                .padding(FlowMetrics.rowInsets)
                .frame(minHeight: FlowMetrics.rowMinHeight)
            }
            FlowAdvancedSection("Erweitert") {
                FlowGroup {
                    Toggle("Themen mit offenen Altfragen zuerst", isOn: $gapsFirst)
                    Toggle("Bereits Gelerntes weglassen", isOn: $skipLearned)
                }
                if showsFocus { FocusPromptEditor(text: $focus) }
                HStack {
                    Spacer()
                    FocusPromptButton(isShown: $showsFocus, hasText: !focus.isEmpty)
                }
            }
            HStack(spacing: 10) {
                Button { create(withAI: false) } label: { Label("Sofort-Lernplan ohne KI", systemImage: "bolt").frame(maxWidth: .infinity) }
                    .buttonStyle(.flowPrimary)
                Button { create(withAI: true) } label: { Label("Mit KI planen", systemImage: "sparkles").frame(maxWidth: .infinity) }
                    .buttonStyle(.flow)
                    .help("Ein Sprachmodell ordnet die Themen didaktisch und schreibt Lernziele")
            }
            .disabled(vm.scopedDocuments.isEmpty || vm.isGeneratingStudyContent)
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            switch note.object as? String {
            case "plan-create": create(withAI: false)
            case "plan-create-ai": create(withAI: true)
            default: break
            }
        }
    }

    private func create(withAI: Bool) {
        let options = StudyPlanService.Options(minutesPerDay: minutesPerDay, examDate: hasExam ? examDate : nil, prioritiseExamGaps: gapsFirst, skipLearned: skipLearned)
        Task { await vm.createStudyPlan(title: title, options: options, withAI: withAI, focus: focus) }
    }
}

/// All topics of the scope as cards.
private struct TopicMapView: View {
    @Bindable var vm: AppViewModel
    @State private var showsAll = false
    @State private var expanded: String?
    private static let firstCount = 24

    private let columns = [GridItem(.adaptive(minimum: 260), spacing: 12, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(flow: "Themenkarte").flowFont(size: 12, weight: .semibold).foregroundStyle(.secondary).padding(.leading, 4)
                if vm.isBuildingInventory { ProgressView().controlSize(.mini) }
                Spacer()
                if let map = vm.corpusInventory, !map.clusters.isEmpty { Text(verbatim: summary(map)).flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary) }
            }
            if let map = vm.corpusInventory, !map.clusters.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    ForEach(showsAll ? map.clusters : Array(map.clusters.prefix(Self.firstCount))) { card($0) }
                }
                if map.clusters.count > Self.firstCount {
                    Button { withAnimation(Theme.quick) { showsAll.toggle() } } label: {
                        Text(verbatim: showsAll ? "Weniger anzeigen".localizedText() : "Alle %@ Themen anzeigen".localizedText("\(map.clusters.count)")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.flow)
                }
                FlowNote("Ohne KI-Modell aus Inhalt, Titeln und Ordnern berechnet. Lehrbücher werden nach Kapiteln aufgeteilt.")
            } else if !vm.isBuildingInventory {
                FlowEmptyState(symbol: "map", title: "Keine Dokumente im Bereich", message: "Wähle in der Seitenleiste eine Sammlung oder einen Ordner.".localizedText())
            }
        }
    }

    private func summary(_ map: CorpusInventory) -> String {
        ["%@ Themen".localizedText("\(map.clusters.count)"), "%@ Dokumente".localizedText("\(map.documentIDs.count)"), "etwa %@".localizedText(StudyPlanService.duration(map.minutes)),
         "in %@ s berechnet".localizedText(max(0.01, map.durationMs / 1000).formatted(.number.precision(.fractionLength(2))))].joined(separator: " · ")
    }

    private func card(_ cluster: CorpusTopicCluster) -> some View {
        let state = StudyPlanService.preview(cluster).progress(vm.documentProgress)
        let isOpen = expanded == cluster.id
        return VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(Theme.quick) { expanded = isOpen ? nil : cluster.id } } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: cluster.title).flowFont(.callout, weight: .semibold).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        if cluster.examGaps > 0 { Badge(text: "%@ Altfragen".localizedText("\(cluster.examGaps)"), systemImage: "exclamationmark.circle", style: .caution) }
                    }
                    Text(verbatim: cluster.keyTerms.prefix(4).joined(separator: " · ")).flowFont(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        ProgressLine(fraction: state.fraction, status: state.isComplete ? .learned : .inProgress)
                        Text(verbatim: "\(String.documentCount(cluster.documentIDs.count)) · \(StudyPlanService.duration(cluster.minutes))")
                            .flowFont(.caption2, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                Divider().opacity(0.4)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(cluster.units) { unit in PlanDocumentRow(vm: vm, ref: StudyPlanService.reference(for: unit)) }
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
        .flowCard(highlighted: isOpen)
    }
}

/// A document or chapter with its state; a click opens it in the reader.
private struct PlanDocumentRow: View {
    @Bindable var vm: AppViewModel
    let ref: StudyPlanDocumentRef

    var body: some View {
        let document = vm.document(id: ref.documentID)
        let progress = vm.documentProgress[ref.documentID]
        let done = ref.isDone(progress)
        Button { vm.open(ref) } label: {
            HStack(spacing: 8) {
                Image(systemName: done ? "checkmark.circle.fill" : (document == nil ? "questionmark.circle" : (ref.fraction(progress) > 0 ? "circle.lefthalf.filled" : "circle")))
                    .font(.system(size: 12))
                    .foregroundStyle(done ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.tertiary))
                    .frame(width: 16)
                Text(verbatim: ref.title).flowFont(.caption, weight: .medium).lineLimit(1).truncationMode(.middle)
                if let pages = ref.pages { Text(verbatim: "S. %@–%@".localizedText("\(pages.lowerBound)", "\(pages.upperBound)")).flowFont(.caption2, monospacedDigit: true).foregroundStyle(.secondary).fixedSize() }
                Spacer(minLength: 6)
                if ref.addedByCheck {
                    Image(systemName: "plus.circle").font(.system(size: 11)).foregroundStyle(FlowTheme.cautionText).help("Vom KI-Modell vergessen, automatisch ergänzt")
                }
                Text(flow: document == nil ? "Entfernt" : ref.role.displayName).flowFont(.caption2).foregroundStyle(.secondary).fixedSize()
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 26)
        }
        .buttonStyle(ReaderRowStyle())
        .disabled(document == nil)
        .help(ref.title)
    }
}

// MARK: - Open plan

private struct StudyPlanDetailView: View {
    @Bindable var vm: AppViewModel
    let plan: StudyPlan
    @State private var expanded: Set<String> = []
    @State private var renaming: Renaming?
    /// Step that gets another document.
    @State private var extending: String?
    @State private var newName = ""
    @State private var showsSchedule = false
    @State private var dropTarget: String?
    @Environment(\.flowTheme) private var theme

    private enum Renaming: Identifiable {
        case plan, step(String)
        var id: String { if case .step(let id) = self { return id } else { return "plan" } }
    }

    private var next: StudyPlanStep? { plan.nextStep(vm.documentProgress, existing: vm.existingDocumentIDs) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            let needed = StudyPlanService.requiredMinutesPerDay(plan, options: options, progress: vm.documentProgress)
            if plan.examDate != nil, needed > plan.minutesPerDay {
                FlowNote("Bis zur Prüfung brauchst du etwa %@ min pro Tag, eingeplant sind %@ min.".localizedText("\(needed)", "\(plan.minutesPerDay)"), systemImage: "calendar.badge.exclamationmark", tone: .warning)
            }
            VStack(spacing: 10) { ForEach(Array(plan.steps.enumerated()), id: \.element.id) { i, step in stepCard(step, number: i + 1) } }
        }
        .onAppear { if let next { expanded = [next.id] } }
        .alert("Umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { target in
            TextField("Titel", text: $newName)
            Button("Abbrechen", role: .cancel) {}
            Button("Speichern") { rename(target) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            switch note.object as? String {
            case "plan-start-next": if let next { vm.startStep(next, of: plan) }
            case "plan-expand": expanded = Set(plan.steps.prefix(3).map(\.id))
            case "plan-close": vm.openPlanID = nil
            case "plan-move": if plan.steps.count > 2 { vm.moveStep(plan.steps[2].id, before: plan.steps[0].id, in: plan.id) }
            default: break
            }
        }
    }

    private var options: StudyPlanService.Options { .init(minutesPerDay: plan.minutesPerDay, examDate: plan.examDate.map { Date(timeIntervalSince1970: $0) }) }

    private func rename(_ target: Renaming) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        vm.updateStudyPlan(plan.id) { plan in
            switch target {
            case .plan: plan.title = name
            case .step(let id): if let i = plan.steps.firstIndex(where: { $0.id == id }) { plan.steps[i].title = name }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        let state = vm.progress(of: plan)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button { vm.openPlanID = nil } label: { Label("Alle Pläne", systemImage: "chevron.left") }.buttonStyle(.flowCompact)
                Spacer()
                Button { showsSchedule.toggle() } label: { Label("Termine", systemImage: "calendar") }
                    .buttonStyle(.flowCompact)
                    .popover(isPresented: $showsSchedule, arrowEdge: .bottom) { ScheduleEditor(vm: vm, plan: plan).flowThemed(vm.settings.appearance) }
                planMenu
            }
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: plan.title).flowFont(.title3, weight: .semibold).lineLimit(2)
                    HStack(spacing: 10) {
                        ProgressLine(fraction: state.fraction, status: state.isComplete ? .learned : .inProgress, height: 6).frame(maxWidth: 260)
                        Text(verbatim: "\(state.percent) %").flowFont(.callout, weight: .semibold, monospacedDigit: true).fixedSize()
                    }
                    Text(verbatim: facts(state)).flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let next {
                    Button { vm.startStep(next, of: plan) } label: { Label("Weiterlernen", systemImage: "play.fill") }
                        .buttonStyle(.flowPrimary)
                        .help("Als Nächstes: %@".localizedText(next.title))
                } else {
                    Label("Geschafft", systemImage: "checkmark.seal.fill").flowFont(.callout, weight: .semibold).foregroundStyle(FlowTheme.positiveText)
                }
            }
        }
        .padding(16)
        .flowCard()
    }

    private func facts(_ state: StudyPlanProgress) -> String {
        var parts = ["%@ / %@ Schritte".localizedText("\(state.done)", "\(state.total)"), "%@ Dokumente".localizedText("\(plan.documentIDs.count)"), StudyPlanService.duration(plan.minutes)]
        if let exam = plan.examDate { parts.append("Prüfung am %@".localizedText(Date(timeIntervalSince1970: exam).formatted(date: .abbreviated, time: .omitted))) }
        parts.append(plan.modelUsed.isEmpty ? "ohne KI erstellt".localizedText() : plan.modelUsed)
        return parts.joined(separator: " · ")
    }

    private var planMenu: some View {
        Menu {
            Button { newName = plan.title; renaming = .plan } label: { Label("Umbenennen …", systemImage: "pencil") }
            Divider()
            Button { vm.exportStudyBundle(title: plan.title, documents: vm.documents.filter { plan.documentIDs.contains($0.id) }) } label: { Label("Als Lernpaket exportieren …", systemImage: "shippingbox") }
            Button { vm.exportStudyPDF(title: plan.title, subtitle: plan.scopeSummary, markdown: StudyPlanService.markdown(plan, progress: vm.documentProgress)) } label: { Label("Plan als A4-PDF …", systemImage: "doc.richtext") }
            Button { vm.exportStudyMarkdown(title: plan.title, markdown: StudyPlanService.markdown(plan, progress: vm.documentProgress)) } label: { Label("Plan als Markdown …", systemImage: "doc.plaintext") }
            Divider()
            Button(role: .destructive) {
                if let entry = vm.studyArtifacts.first(where: { $0.id == plan.id }) { vm.setArtifactState(entry, .trashed) }
                vm.openPlanID = nil
                vm.showToast("Lernplan in den Papierkorb verschoben")
            } label: { Label("In den Papierkorb", systemImage: "trash") }
        } label: { Label("Mehr", systemImage: "ellipsis") }
            .menuStyle(.button)
            .buttonStyle(.flowCompact)
            .menuIndicator(.hidden)
            .fixedSize()
    }

    // MARK: Steps

    private func stepCard(_ step: StudyPlanStep, number: Int) -> some View {
        let state = vm.progress(of: step)
        let isOpen = expanded.contains(step.id)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 12) {
                Button { vm.updateStudyPlan(plan.id) { plan in if let i = plan.steps.firstIndex(where: { $0.id == step.id }) { plan.steps[i].manualDone.toggle() } } } label: {
                    ZStack {
                        Circle().fill(state.isComplete ? Theme.success : Color.primary.opacity(0.07))
                        if state.isComplete { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) } else {
                            Text(verbatim: "\(number)").flowFont(.callout, weight: .semibold, monospacedDigit: true)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(step.manualDone ? "Schritt wieder öffnen" : "Schritt als erledigt abhaken")
                .accessibilityLabel(step.manualDone ? "Schritt wieder öffnen" : "Schritt als erledigt abhaken")

                Button { withAnimation(Theme.quick) { if isOpen { expanded.remove(step.id) } else { expanded.insert(step.id) } } } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: step.title).flowFont(.callout, weight: .semibold).multilineTextAlignment(.leading).lineLimit(2)
                            Spacer(minLength: 8)
                            Text(verbatim: when(step)).flowFont(.caption, monospacedDigit: true).foregroundStyle(isLate(step, state) ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.secondary)).fixedSize()
                            Image(systemName: isOpen ? "chevron.up" : "chevron.down").flowFont(.caption2, weight: .semibold).foregroundStyle(.tertiary)
                        }
                        HStack(spacing: 8) {
                            ProgressLine(fraction: state.fraction, status: state.isComplete ? .learned : .inProgress).frame(width: 110)
                            Text(verbatim: "%@ / %@ Dokumente gelernt · %@ %%".localizedText("\(state.done)", "\(state.total)", "\(state.percent)")).flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if isOpen { details(step) }
        }
        .padding(14)
        .flowCard(highlighted: dropTarget == step.id || next?.id == step.id)
        .draggable(step.id) { Text(verbatim: step.title).padding(8).background(.regularMaterial, in: Capsule()) }
        .dropDestination(for: String.self) { ids, _ in
            dropTarget = nil
            guard let id = ids.first, plan.steps.contains(where: { $0.id == id }) else { return false }
            withAnimation(Theme.spring) { vm.moveStep(id, before: step.id, in: plan.id) }
            return true
        } isTargeted: { over in
            if over { dropTarget = step.id } else if dropTarget == step.id { dropTarget = nil }
        }
        .contextMenu { stepMenu(step, number: number) }
    }

    private func details(_ step: StudyPlanStep) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            if !step.summary.isEmpty { Text(verbatim: step.summary).flowFont(.callout).fixedSize(horizontal: false, vertical: true) }
            if !step.keyTopics.isEmpty {
                FlowLayout(spacing: 6) { ForEach(step.keyTopics, id: \.self) { Badge(text: $0, style: .neutral) } }
            }
            VStack(alignment: .leading, spacing: 1) { ForEach(step.documents) { PlanDocumentRow(vm: vm, ref: $0) } }
            FlowLayout(spacing: 8) {
                Button { vm.startStep(step, of: plan) } label: { Label("Im Lernmodus starten", systemImage: "graduationcap") }.buttonStyle(.flowPrimary)
                Button { vm.generateForStep(step, kind: .studySheet) } label: { Label("Lernblatt", systemImage: "doc.text") }.buttonStyle(.flow)
                Button { vm.generateForStep(step, kind: .examFAQ) } label: { Label("Prüfungs-FAQ", systemImage: "questionmark.bubble") }.buttonStyle(.flow)
                Button { vm.quizForStep(step) } label: { Label("Quiz", systemImage: "checklist") }.buttonStyle(.flow)
                Menu { stepMenu(step, number: (plan.steps.firstIndex { $0.id == step.id } ?? 0) + 1) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.flow).menuIndicator(.hidden).fixedSize().help("Weitere Aktionen")
                    .popover(isPresented: Binding(get: { extending == step.id }, set: { if !$0 { extending = nil } })) {
                        DocumentPicker(vm: vm, collectionID: plan.collectionID, excluded: Set(step.documents.map(\.documentID))) { vm.addDocument($0, toStep: step.id, in: plan.id) }
                    }
            }
            .disabled(vm.isGeneratingStudyContent)
        }
        .padding(.leading, 42)
    }

    @ViewBuilder
    private func stepMenu(_ step: StudyPlanStep, number: Int) -> some View {
        Button { newName = step.title; renaming = .step(step.id) } label: { Label("Umbenennen …", systemImage: "pencil") }
        Button { vm.searchInStep(step) } label: { Label("Fragen zu diesen Dokumenten stellen", systemImage: "magnifyingglass") }
        Button { extending = step.id } label: { Label("Dokument hinzufügen …", systemImage: "plus") }
        Divider()
        Button { vm.moveStep(step.id, before: plan.steps[number - 2].id, in: plan.id) } label: { Label("Nach oben", systemImage: "arrow.up") }.disabled(number <= 1)
        Button { vm.moveStep(step.id, before: plan.steps[number].id, in: plan.id) } label: { Label("Nach unten", systemImage: "arrow.down") }.disabled(number >= plan.steps.count)
        Button { vm.mergeStepWithPrevious(step.id, in: plan.id) } label: { Label("Mit dem Schritt davor zusammenlegen", systemImage: "arrow.triangle.merge") }.disabled(number <= 1)
    }

    /// "45 min · Mo., 4. Jan."
    private func when(_ step: StudyPlanStep) -> String {
        var parts = [StudyPlanService.duration(step.estimatedMinutes)]
        if let date = step.targetDate.map({ Date(timeIntervalSince1970: $0) }) {
            parts.append(Calendar.current.isDateInToday(date) ? "heute".localizedText() : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
        }
        return parts.joined(separator: " · ")
    }

    private func isLate(_ step: StudyPlanStep, _ state: StudyPlanProgress) -> Bool {
        guard let date = step.targetDate, !state.isComplete else { return false }
        return date < Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
    }
}

private struct ScheduleEditor: View {
    @Bindable var vm: AppViewModel
    let plan: StudyPlan
    @State private var minutes = 60
    @State private var hasExam = false
    @State private var exam = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(flow: "Termine neu verteilen").flowFont(.headline)
            HStack {
                Text(flow: "Lernzeit pro Tag").flowFont(.callout)
                Spacer()
                Text(verbatim: "\(minutes) min").flowFont(.callout, monospacedDigit: true).foregroundStyle(.secondary)
                Stepper("", value: $minutes, in: 15...600, step: 15).labelsHidden()
            }
            HStack {
                Toggle("Prüfungstermin", isOn: $hasExam).toggleStyle(.checkbox)
                Spacer()
                DatePicker("", selection: $exam, in: Date()..., displayedComponents: .date).labelsHidden().disabled(!hasExam)
            }
            Text(flow: "Offene Schritte werden ab heute verteilt, gelernte bleiben ohne Termin.").flowFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Verteilen") { vm.reschedule(plan, minutesPerDay: minutes, examDate: .some(hasExam ? exam : nil)) }.buttonStyle(.flowPrimary)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear {
            minutes = plan.minutesPerDay
            hasExam = plan.examDate != nil
            exam = plan.examDate.map { Date(timeIntervalSince1970: $0) } ?? Calendar.current.date(byAdding: .day, value: 28, to: Date()) ?? Date()
        }
    }
}
