import FlowUI
import HippoCore
import SwiftUI

/// Main workspace ("Lernen" in German / "Create" in English):
/// Uses the sidebar's active selection as its scope and divides tools cleanly via a FlowPillBar
/// into Studio · Lernplan · Artefakte · Karten · Prüfung · Wissen & Audio.
struct CreateView: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme
    @State private var player = PodcastPlayerController()

    // Studio state
    @State private var showNewGoalSheet = false
    /// Room of one tab; narrow windows show shorter names.
    @State private var tabWidth: CGFloat = 150

    var body: some View {
        VStack(spacing: 0) {
            // As wide as the contents below, so that all edges line up.
            headerBar
                .frame(maxWidth: 880)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 12)

            if let err = vm.studyError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(FlowTheme.cautionText)
                    Text(err)
                        .flowFont(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button { vm.studyError = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.flowQuiet)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .flowPill()
                .frame(maxWidth: 880)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }

            if vm.isGeneratingStudyContent {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(vm.studyGenerationStatus.isEmpty ? "Wird erstellt …".flowLocalized : vm.studyGenerationStatus)
                            .flowFont(.callout, weight: .medium)
                            .lineLimit(1)
                        Spacer()
                        if vm.studyModelIsThinking { Badge(text: "Modell denkt nach …".flowLocalized, systemImage: "brain", style: .accent) }
                        if !vm.studyActiveSlotsText.isEmpty {
                            Badge(text: vm.studyActiveSlotsText, systemImage: "square.stack.3d.up", style: .accent)
                        }
                        if vm.stopCreating != nil {
                            Button("Abbrechen") { vm.cancelStudyGeneration() }.buttonStyle(.flowCompact)
                        }
                    }
                    if vm.studyLiveProgressFraction > 0 {
                        ProgressView(value: vm.studyLiveProgressFraction, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(theme.accent)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .flowCard(highlighted: true)
                .frame(maxWidth: 880)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }

            Group {
                switch vm.activeCreateSubtab {
                case .studio:
                    studioBody
                case .plan:
                    CreateStudyPlanView(vm: vm)
                case .artifacts:
                    CreateArtifactsView(vm: vm)
                case .cards:
                    CreateCardsView(vm: vm)
                case .exam:
                    CreateExamView(vm: vm, voiceController: player)
                case .knowledge:
                    CreateKnowledgeView(vm: vm, player: player)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { vm.refreshStudyData() }
        .onDisappear { vm.flushArtifactPayloads() }
        .onChange(of: vm.scopeSummary) { _, _ in vm.refreshStudyData() }
        .onChange(of: vm.annotationsVersion) { _, _ in vm.refreshStudyData() }
        .sheet(isPresented: $showNewGoalSheet) {
            NewExamGoalSheet(vm: vm)
                .flowThemed(vm.settings.appearance)
        }
    }

    // MARK: - Header & Pill Bar

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                FlowOrb(symbol: "graduationcap", size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(flow: "Lernen")
                        .flowFont(size: 21, weight: .bold)
                    StudyScopeMenu(vm: vm)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    metricPill(
                        value: "\(vm.studyStats.dueCards)",
                        label: "Fällig",
                        symbol: "clock.badge.checkmark",
                        accent: vm.studyStats.dueCards > 0
                    )
                    metricPill(
                        value: "\(Int((vm.studyStats.averageMastery * 100).rounded())) %",
                        label: "Reife",
                        symbol: "chart.line.uptrend.xyaxis",
                        accent: false
                    )
                }
            }

            HStack(spacing: 6) {
                ForEach(CreateSubtab.allCases) { tab in
                    let active = vm.activeCreateSubtab == tab
                    Button {
                        withAnimation(Theme.quick) { vm.activeCreateSubtab = tab }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(flow: tabWidth < 112 ? tab.shortTitle : tab.title)
                                .flowFont(.caption, weight: active ? .semibold : .medium)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .padding(.horizontal, 6)
                        .foregroundStyle(active ? .white : .primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            active ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.primary.opacity(0.05)),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width / CGFloat(CreateSubtab.allCases.count) } action: { tabWidth = $0 }
        }
    }

    private func metricPill(value: String, label: String, symbol: String, accent: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent ? theme.accentText : .secondary)
            Text(value)
                .flowFont(.callout, weight: .bold, monospacedDigit: true)
            Text(flow: label)
                .flowFont(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11)
        .frame(height: 30)
        .flowSurface(Capsule(), highlighted: accent)
    }

    // MARK: - Studio Overview (Quick Cards + Exam Goals + Mastery Heatmap + Saved Artifacts)

    private var studioBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FlowMetrics.groupSpacing) {
                // 1. 2x2 Quick Launch Cards (equal width & equal height)
                FlowGroup("Werkzeuge für deine Auswahl", grouped: false) {
                    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                        GridRow {
                            quickLaunchCard(
                                title: "Karten & Abdeckung",
                                subtitle: vm.studyStats.dueCards > 0
                                    ? String(format: "%d Karten fällig · Abbildungen abdecken & Anki-Export".flowLocalized, vm.studyStats.dueCards)
                                    : "Karteikarten, abgedeckte Abbildungen & Markierungen wiederholen".flowLocalized,
                                symbol: "rectangle.stack",
                                badge: vm.studyStats.dueCards > 0 ? "\(vm.studyStats.dueCards) " + "fällig".flowLocalized : "Nichts fällig".flowLocalized
                            ) {
                                vm.activeCreateSubtab = .cards
                            }
                            quickLaunchCard(
                                title: "Prüfung & Feynman",
                                subtitle: "IMPP-MC-Quiz, klinische Fallbeispiele, Feynman-Check (Text & Sprache) & Fehlerprotokoll".flowLocalized,
                                symbol: "stethoscope",
                                badge: vm.studyMistakes.isEmpty ? "Aktiv" : vm.mistakeCountLabel
                            ) {
                                vm.activeCreateSubtab = .exam
                            }
                        }
                        GridRow {
                            quickLaunchCard(
                                title: "Lernblätter & Abgleich",
                                subtitle: "Steckbriefe, Vergleiche, Dosierungen, Quellen-Abgleich, Infografik & Foliensatz".flowLocalized,
                                symbol: "doc.text.fill",
                                badge: "PDF & PowerPoint"
                            ) {
                                vm.activeCreateSubtab = .knowledge
                            }
                            quickLaunchCard(
                                title: "Lexikon & Podcast",
                                subtitle: "Fachbegriff-Lexikon, Mindmap deiner Quellen & Podcast mit Nachfragen".flowLocalized,
                                symbol: "headphones",
                                badge: vm.studyLexicon.isEmpty ? "Audio" : "\(vm.studyLexicon.count)\(vm.studyLexicon.count >= 80 ? "+" : "") " + "Begriffe".flowLocalized
                            ) {
                                vm.activeCreateSubtab = .knowledge
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                // 2. Exam Goals & Countdown
                FlowGroup("Prüfungstermine", grouped: true) {
                    if vm.studyExamGoals.isEmpty {
                        FlowRow("Noch kein Prüfungstermin eingetragen", caption: "Lege ein Prüfungsdatum für dein Fach fest, um deinen täglichen Fortschritt zu verfolgen", systemImage: "calendar.badge.clock") {
                            Button { showNewGoalSheet = true } label: {
                                Label("Termin hinzufügen", systemImage: "plus")
                            }
                            .buttonStyle(.flowCompact)
                        }
                    } else {
                        ForEach(vm.studyExamGoals) { goal in
                            let days = goal.daysRemaining()
                            let colName = vm.collections.first(where: { $0.id == goal.collectionID })?.name ?? "Ganze Bibliothek".flowLocalized
                            FlowRow(goal.title, caption: "\(colName) · \(Date(timeIntervalSince1970: goal.examDate).formatted(date: .abbreviated, time: .omitted))", systemImage: "calendar") {
                                HStack(spacing: 8) {
                                    Badge(
                                        text: days >= 0 ? String(format: "in %d Tagen".flowLocalized, days) : "Vorbei".flowLocalized,
                                        style: days >= 0 && days <= 14 ? .caution : .accent
                                    )
                                    Button { vm.deleteExamGoal(id: goal.id) } label: { Image(systemName: "trash") }
                                        .buttonStyle(.flowQuiet)
                                        .help("Prüfungstermin entfernen")
                                }
                            }
                        }
                        FlowRow("Weiteren Termin planen") {
                            Button { showNewGoalSheet = true } label: {
                                Label("Termin hinzufügen", systemImage: "plus")
                            }
                            .buttonStyle(.flowCompact)
                        }
                    }
                }

                // 3. Mastery & Document Coverage Heatmap across Collections (0 LLM)
                let coverageRows = vm.collectionCoverageRows()
                let masteryByColID = Dictionary(uniqueKeysWithValues: vm.collectionMasteryRows().map { ($0.collection.id, $0) })
                if !coverageRows.isEmpty {
                    FlowGroup("Abdeckung & Lernlücken", footer: "Zeigt pro Sammlung, wie viele Dokumente du schon gelesen, abgehakt oder mit Karten, Markierungen und Quiz bearbeitet hast. Klick fokussiert die Sammlung.") {
                        ForEach(coverageRows) { row in
                            let mRow = masteryByColID[row.collection.id]
                            Button {
                                vm.clearSelection()
                                vm.toggleCollection(row.collection.id)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.collection.name)
                                            .flowFont(.callout, weight: .semibold)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(verbatim: String(
                                            format: "%d / %d Dok. bearbeitet · %d gelernt · %d gelesen · %d Karten".flowLocalized,
                                            row.touchedDocuments, row.totalDocuments, row.learnedDocuments, row.readDocuments, row.cardCount
                                        ))
                                        .flowFont(.caption2, monospacedDigit: true)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 10)
                                    if let m = mRow, m.cardCount > 0 {
                                        Badge(
                                            text: String(format: "Reife %d %%".flowLocalized, Int((m.mastery * 100).rounded())),
                                            style: m.mastery >= 0.75 ? .positive : (m.mastery >= 0.40 ? .caution : .neutral)
                                        )
                                    }
                                    masteryBar(row.coverageRatio)
                                    Text("\(Int((row.coverageRatio * 100).rounded())) %")
                                        .flowFont(.caption, weight: .semibold, monospacedDigit: true)
                                        .foregroundStyle(masteryColor(row.coverageRatio))
                                        .frame(width: 40, alignment: .trailing)
                                }
                                .padding(FlowMetrics.rowInsets)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 3b. Untouched Documents in Active Scope (quick jump to close gaps)
                let untouchedDocs = vm.untouchedScopedDocuments(limit: 5)
                if !untouchedDocs.isEmpty {
                    FlowGroup("Noch unberührte Dokumente im Bereich", footer: "Diese Dokumente sind weder gelesen noch mit Karteikarten oder Markierungen bearbeitet – ideal zum Schließen von Lernlücken vor der Prüfung.") {
                        ForEach(untouchedDocs) { doc in
                            FlowRow(
                                HippoTextSanitizer.displayTitle(doc.title),
                                caption: "\(vm.collectionName(doc.collectionID)) · \("%@ S.".localizedText("\(doc.pageCount)"))",
                                systemImage: "doc.badge.clock"
                            ) {
                                Button {
                                    vm.openReader(document: doc)
                                } label: {
                                    Label("Öffnen", systemImage: "text.viewfinder")
                                }
                                .buttonStyle(.flowCompact)
                            }
                        }
                    }
                }

                // 4. Latest artifacts; the full list with search, archive and trash is the "Artefakte" tab.
                let recent = vm.studyArtifacts.filter { $0.lifecycleState == .active }
                if !recent.isEmpty {
                    FlowGroup("Zuletzt erstellt") {
                        ForEach(recent.prefix(4)) { artifact in
                            FlowRow(artifact.title,
                                    caption: "\(artifact.kind.displayName.flowLocalized) · \(artifact.scopeSummary.flowLocalized) · \(Date(timeIntervalSince1970: artifact.updatedAt).formatted(date: .abbreviated, time: .shortened))",
                                    systemImage: artifact.kind.symbol) {
                                Button { vm.openArtifact(artifact) } label: { Text(flow: "Öffnen") }
                                    .buttonStyle(.flowCompact)
                            }
                        }
                        FlowRow("Alle Artefakte", caption: "Suchen, anpinnen, exportieren und aufräumen", systemImage: "archivebox") {
                            Button { vm.activeCreateSubtab = .artifacts } label: { Text(flow: "Anzeigen") }
                                .buttonStyle(.flowCompact)
                        }
                    }
                }
                if !vm.scopedDocuments.isEmpty {
                    FlowGroup {
                        FlowRow("Lernpaket", caption: "Fortschritt, Lernplan, Markierungen, Artefakte und Karten dieses Bereichs als Markdown und A4-PDF", systemImage: "shippingbox") {
                            Button { vm.exportStudyBundle(title: vm.scopeSummary.flowLocalized, documents: vm.scopedDocuments) } label: { Text(flow: "Exportieren …") }
                                .buttonStyle(.flowCompact)
                        }
                    }
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    private func quickLaunchCard(
        title: String,
        subtitle: String,
        symbol: String,
        badge: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .flowFont(size: 14, weight: .semibold)
                        .foregroundStyle(theme.accentText)
                        .frame(width: 28, height: 28)
                        .background(theme.accent.opacity(0.14), in: .rect(cornerRadius: 8, style: .continuous))
                    Text(flow: title)
                        .flowFont(.callout, weight: .semibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Badge(text: badge, style: .accent)
                }
                Text(subtitle)
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .flowCard()
    }

    private func masteryBar(_ value: Double) -> some View {
        let clamped = max(0, min(1, value))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(masteryColor(clamped))
                    .frame(width: max(clamped > 0 ? 6 : 0, geo.size.width * clamped))
            }
        }
        .frame(width: 116, height: 8)
    }

    private func masteryColor(_ value: Double) -> Color {
        if value >= 0.75 { return Theme.success }
        if value >= 0.40 { return Theme.warning }
        return value > 0 ? theme.accent : Color.secondary.opacity(0.45)
    }
}

// MARK: - New Exam Goal Sheet

private struct NewExamGoalSheet: View {
    @Bindable var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var title: String = ""
    @State private var collectionID: String = ""
    @State private var examDate: Date = Calendar.current.date(byAdding: .day, value: 21, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(flow: "Prüfungstermin anlegen")
                .flowFont(.title3, weight: .bold)

            FlowGroup {
                FlowRow("Prüfungsname") {
                    TextField("z. B. Klausur Onkologie".flowLocalized, text: $title)
                        .flowField()
                        .frame(width: 252)
                }
                FlowPicker(selection: $collectionID, options: [FlowOption("", "Ganze Bibliothek")] + vm.collections.map {
                    FlowOption($0.id, $0.name)
                })
                .flowRow("Sammlung")
                FlowRow("Datum") {
                    DatePicker("", selection: $examDate, displayedComponents: .date)
                        .labelsHidden()
                }
            }

            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }
                    .buttonStyle(.flow)
                    .keyboardShortcut(.cancelAction)
                Button("Speichern") {
                    vm.saveExamGoal(title: title, collectionID: collectionID, examDate: examDate)
                    dismiss()
                }
                .buttonStyle(.flowPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            collectionID = vm.primaryScopedCollectionID
        }
    }
}
