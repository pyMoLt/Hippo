import FlowUI
import HippoCore
import SwiftUI

/// "Artefakte": everything that was created, in one place – study material with its progress, chats, cards and notes.
/// Items open where they can be continued; archive and trash keep the list short.
struct CreateArtifactsView: View {
    @Bindable var vm: AppViewModel
    @State private var search = ""
    @State private var category: ArtifactCategory = .all
    @State private var status: StatusFilter = .active
    /// Off: only artifacts from the collections selected in the sidebar.
    @State private var showsAllCollections = false
    @State private var pendingDeletion: ArtifactHubItem?
    @Environment(\.flowTheme) private var theme

    enum StatusFilter: String, CaseIterable, Identifiable {
        case active, pinned, archived, trashed

        var id: String { rawValue }

        var title: String {
            switch self {
            case .active: return "Aktiv"
            case .pinned: return "Angepinnt"
            case .archived: return "Archiviert"
            case .trashed: return "Papierkorb"
            }
        }

        var symbol: String {
            switch self {
            case .active: return "tray.full"
            case .pinned: return "pin"
            case .archived: return "archivebox"
            case .trashed: return "trash"
            }
        }
    }

    var body: some View {
        let all = ArtifactHubItem.items(vm: vm, restrictToScope: vm.hasSelection && !showsAllCollections)
        let visible = all.filter { matchesStatus($0) && $0.matches(search) }
        let shown = visible.filter { category.contains($0) }
        VStack(spacing: 0) {
            controls(visible)
                .frame(maxWidth: 880)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: FlowMetrics.groupSpacing) {
                    if shown.isEmpty {
                        emptyState(hasOtherItems: !visible.isEmpty)
                    } else {
                        ForEach(ArtifactPeriod.group(shown)) { section in
                            FlowGroup(section.title) {
                                ForEach(section.items) { item in row(item) }
                            }
                            .environment(\.flowLightSurfaces, true)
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
        .confirmationDialog("Endgültig löschen?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                            presenting: pendingDeletion) { item in
            Button("Endgültig löschen", role: .destructive) { delete(item) }
            Button("Abbrechen", role: .cancel) {}
        } message: { item in
            Text(verbatim: item.title)
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let command = note.object as? String, command.hasPrefix("artifacts-") else { return }
            let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
            switch parts[0] {
            case "artifacts-category": category = ArtifactCategory(rawValue: parts.count > 1 ? parts[1] : "") ?? .all
            case "artifacts-status": status = StatusFilter(rawValue: parts.count > 1 ? parts[1] : "") ?? .active
            case "artifacts-search": search = parts.count > 1 ? parts[1] : ""
            default: break
            }
        }
    }

    private func matchesStatus(_ item: ArtifactHubItem) -> Bool {
        switch status {
        case .active: return item.state == .active
        case .pinned: return item.isPinned && item.state != .trashed
        case .archived: return item.state == .archived
        case .trashed: return item.state == .trashed
        }
    }

    // MARK: Controls

    private func controls(_ items: [ArtifactHubItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Artefakte durchsuchen …".flowLocalized, text: $search)
                        .textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                            .buttonStyle(.plain)
                            .help("Eingabe leeren")
                    }
                }
                .flowField()
                if vm.hasSelection {
                    FlowSegmented(selection: $showsAllCollections,
                                  options: [FlowOption(false, "Aktiver Bereich".localizedText()), FlowOption(true, "Alle Sammlungen".localizedText())], width: 230)
                }
                FlowPicker(selection: $status, options: StatusFilter.allCases.map { FlowOption($0, $0.title, systemImage: $0.symbol) }, width: 142)
                Button { vm.exportStudyBundle(title: vm.scopeSummary.flowLocalized, documents: vm.scopedDocuments) } label: { Image(systemName: "shippingbox") }
                    .buttonStyle(.flow)
                    .help("Bereich als Lernpaket exportieren …")
                    .accessibilityLabel("Bereich als Lernpaket exportieren …")
            }
            FlowLayout(spacing: 6) {
                ForEach(ArtifactCategory.allCases) { option in
                    categoryPill(option, count: items.filter { option.contains($0) }.count)
                }
            }
        }
    }

    private func categoryPill(_ option: ArtifactCategory, count: Int) -> some View {
        let selected = category == option
        return Button {
            withAnimation(Theme.quick) { category = option }
        } label: {
            HStack(spacing: 5) {
                Text(flow: option.title)
                    .flowFont(.caption, weight: selected ? .semibold : .medium)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .flowFont(.caption2, weight: .semibold, monospacedDigit: true)
                        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 28)
            .foregroundStyle(selected ? .white : .primary)
            .background(selected ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.primary.opacity(0.05)), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Rows

    private func row(_ item: ArtifactHubItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: item.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.accentText)
                .frame(width: 32, height: 32)
                .background(theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if item.isPinned {
                        Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(theme.accentText)
                    }
                    Text(verbatim: item.title)
                        .flowFont(.callout, weight: .semibold)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    Badge(text: item.typeName, style: .neutral)
                    if let sources = item.sourcesText {
                        Badge(text: sources, systemImage: item.hasCheckedSources ? "checkmark.seal.fill" : "quote.opening",
                              style: item.hasCheckedSources ? .positive : .neutral)
                    }
                    if let progress = item.progressText { Badge(text: progress, style: .accent) }
                    Text(verbatim: item.detail)
                        .flowFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions(item)
        }
        .padding(FlowMetrics.rowInsets)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if item.state != .trashed { item.open(vm) } }
        .contextMenu { menu(item) }
    }

    private func actions(_ item: ArtifactHubItem) -> some View {
        HStack(spacing: 6) {
            if item.state == .trashed || item.state == .archived {
                Button { item.setState(vm, .active) } label: { Text(flow: "Wiederherstellen") }
                    .buttonStyle(.flowCompact)
            } else {
                Button { item.open(vm) } label: { Text(flow: "Öffnen") }
                    .buttonStyle(.flowCompact)
            }
            if item.canPin, item.state != .trashed {
                Button { item.setPinned(vm, !item.isPinned) } label: {
                    Image(systemName: item.isPinned ? "pin.slash" : "pin").frame(width: 16)
                }
                .buttonStyle(.flowQuiet)
                .help(item.isPinned ? "Lösen" : "Anpinnen")
            }
            Menu { menu(item) } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 14)).frame(width: 22, height: 24)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help("Weitere Aktionen")
        }
    }

    @ViewBuilder
    private func menu(_ item: ArtifactHubItem) -> some View {
        if item.state != .trashed { Button("Öffnen") { item.open(vm) } }
        if item.canPin, item.state != .trashed { Button(item.isPinned ? "Lösen" : "Anpinnen") { item.setPinned(vm, !item.isPinned) } }
        if let artifact = item.artifact {
            Menu("Exportieren") {
                let quality = StudyQualityReport.decode(from: artifact.payloadJSON)
                switch artifact.kind {
                case .slideDeck:
                    Button("PowerPoint") { vm.exportSlides(artifact, as: .powerPoint) }
                    Button("PDF") { vm.exportSlides(artifact, as: .pdf) }
                case .infographic:
                    Button("Bild (PNG)") { vm.exportInfographic(artifact, asPDF: false) }
                    Button("PDF") { vm.exportInfographic(artifact, asPDF: true) }
                case .mindMap:
                    Button("Bild (PNG)") { vm.exportMindMap(artifact, asPDF: false) }
                    Button("PDF") { vm.exportMindMap(artifact, asPDF: true) }
                default:
                    Button("A4-PDF") {
                        vm.exportStudyPDF(title: artifact.title, subtitle: artifact.scopeSummary, markdown: artifact.exportMarkdown,
                                          figures: quality?.figures ?? [], qualityReport: quality)
                    }
                }
                Button("Markdown") { vm.exportStudyMarkdown(title: artifact.title, markdown: artifact.readableMarkdown) }
                if TableCSVExporter.containsTable(artifact.markdown) {
                    Button("CSV / Excel") { vm.exportTablesAsCSV(title: artifact.title, markdown: artifact.markdown) }
                }
            }
        }
        if item.hasLifecycle {
            Divider()
            if item.state != .active { Button("Wiederherstellen") { item.setState(vm, .active) } }
            if item.state == .active { Button("Archivieren") { item.setState(vm, .archived) } }
            if item.state != .trashed { Button("In Papierkorb") { item.setState(vm, .trashed) } }
        }
        if item.state == .trashed || !item.hasLifecycle {
            Divider()
            Button("Endgültig löschen …", role: .destructive) { pendingDeletion = item }
        }
    }

    private func delete(_ item: ArtifactHubItem) {
        item.delete(vm)
        pendingDeletion = nil
    }

    private func emptyState(hasOtherItems: Bool) -> some View {
        let title: String
        let message: String
        if !search.isEmpty {
            title = "Nichts gefunden"
            message = "Versuche andere Begriffe oder eine andere Kategorie."
        } else if status == .trashed {
            title = "Der Papierkorb ist leer"
            message = "Gelöschte Artefakte liegen hier, bis du sie endgültig entfernst."
        } else if status == .archived {
            title = "Das Archiv ist leer"
            message = "Archivierte Artefakte bleiben erhalten, stehen aber nicht mehr im Weg."
        } else if status == .pinned {
            title = "Nichts angepinnt"
            message = "Angepinnte Artefakte werden nie automatisch archiviert oder gelöscht."
        } else if hasOtherItems {
            title = "In dieser Kategorie gibt es noch nichts"
            message = "Wähle eine andere Kategorie."
        } else {
            title = "Noch keine Artefakte"
            message = "Lernblätter, Quizzes, Fälle, Mindmaps, Podcasts und Chats erscheinen hier, sobald du sie erstellst."
        }
        return FlowEmptyState(symbol: status == .active ? "archivebox" : status.symbol, title: title, message: message)
            .padding(.vertical, 24)
            .flowCard()
    }
}

// MARK: - Categories

enum ArtifactCategory: String, CaseIterable, Identifiable {
    case all, plans, sheets, exams, mindmaps, podcasts, chats, cards

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Alle"
        case .plans: return "Lernpläne"
        case .sheets: return "Lernblätter & Berichte"
        case .exams: return "Quizzes & Fälle"
        case .mindmaps: return "Mindmaps"
        case .podcasts: return "Podcasts"
        case .chats: return "Chats"
        case .cards: return "Karten & Notizen"
        }
    }

    static func category(of kind: StudyArtifactKind) -> ArtifactCategory {
        switch kind {
        case .studyPlan: return .plans
        case .studySheet, .highYield, .comparisonTable, .dosageCheatSheet, .sourceDiff, .examFAQ, .timeline, .infographic, .slideDeck: return .sheets
        case .mcQuiz, .clinicalCase, .feynmanEval, .pastExamDiff: return .exams
        case .mindMap: return .mindmaps
        case .podcastScript: return .podcasts
        case .readerNote: return .cards
        }
    }

    @MainActor
    func contains(_ item: ArtifactHubItem) -> Bool { self == .all || item.category == self }
}

// MARK: - Items

/// Uniform entry of the hub for artifacts, chats, the card decks and reader notes.
@MainActor
struct ArtifactHubItem: Identifiable {
    enum Content {
        case artifact(StudyArtifact)
        case chat(SavedSearchSession)
        case deck(collectionID: String, name: String, count: Int, due: Int)
        case note(ScopedHighlightItem)
    }

    let content: Content
    let id: String
    let updatedAt: Double

    var artifact: StudyArtifact? { if case .artifact(let a) = content { a } else { nil } }

    static func items(vm: AppViewModel, restrictToScope: Bool) -> [ArtifactHubItem] {
        let collectionIDs = restrictToScope ? Set(vm.scopedStudyCollectionIDs ?? []) : nil
        let documentIDs = restrictToScope ? Set(vm.scopedStudyDocumentIDs ?? []) : nil
        func isInScope(collection: String, document: String = "") -> Bool {
            guard let collectionIDs, let documentIDs else { return true }
            if !document.isEmpty { return documentIDs.contains(document) }
            // Material made from the whole library belongs to every scope.
            return collection.isEmpty || collectionIDs.contains(collection)
        }
        var items = vm.studyArtifacts
            .filter { isInScope(collection: $0.collectionID, document: $0.documentID) }
            .map { ArtifactHubItem(content: .artifact($0), id: $0.id, updatedAt: $0.updatedAt) }
        items += vm.allSessions.filter { session in
            let ids = Set(session.scope.collectionIDs ?? [])
            guard let collectionIDs, !ids.isEmpty else { return true }
            return !ids.isDisjoint(with: collectionIDs)
        }
        .map { ArtifactHubItem(content: .chat($0), id: "chat:" + $0.id, updatedAt: $0.updatedAt) }

        let now = Date()
        for (collectionID, cards) in Dictionary(grouping: vm.studyCards, by: \.collectionID) {
            let name = vm.collectionName(collectionID)
            items.append(ArtifactHubItem(
                content: .deck(collectionID: collectionID, name: name.isEmpty ? "Ganze Bibliothek".flowLocalized : name,
                               count: cards.count, due: cards.filter { $0.isDue(at: now) }.count),
                id: "deck:" + collectionID, updatedAt: cards.map { $0.lastReviewedAt ?? $0.createdAt }.max() ?? 0
            ))
        }
        items += vm.studyHighlights.map { ArtifactHubItem(content: .note($0), id: "note:" + $0.id, updatedAt: $0.annotation.updatedAt) }
        return items.sorted { ($0.isPinned ? 1 : 0, $0.updatedAt) > ($1.isPinned ? 1 : 0, $1.updatedAt) }
    }

    // MARK: Description

    var title: String {
        switch content {
        case .artifact(let a): return a.title
        case .chat(let s): return s.title
        case .deck(_, let name, _, _): return String(format: "Karteikarten: %@".flowLocalized, name)
        case .note(let n):
            let text = n.annotation.noteText.isEmpty ? n.annotation.selectedText : n.annotation.noteText
            return text.isEmpty ? HippoTextSanitizer.displayTitle(n.documentTitle) : String(text.prefix(160))
        }
    }

    var typeName: String {
        switch content {
        case .artifact(let a): return a.kind.displayName
        case .chat: return "Chat"
        case .deck: return "Karteikarten"
        case .note(let n): return n.annotation.noteText.isEmpty ? "Markierung" : "Notiz"
        }
    }

    var symbol: String {
        switch content {
        case .artifact(let a): return a.kind.symbol
        case .chat: return "bubble.left.and.text.bubble.right"
        case .deck: return "rectangle.stack"
        case .note(let n): return n.annotation.noteText.isEmpty ? "highlighter" : "note.text"
        }
    }

    /// Collection or document, and the date.
    var detail: String {
        let date = Date(timeIntervalSince1970: updatedAt).formatted(date: .abbreviated, time: .shortened)
        switch content {
        case .artifact(let a): return [a.scopeSummary.flowLocalized, date].filter { !$0.isEmpty }.joined(separator: " · ")
        case .chat(let s): return [s.scopeSummary.flowLocalized, date].filter { !$0.isEmpty }.joined(separator: " · ")
        case .deck: return date
        case .note(let n):
            return "\(HippoTextSanitizer.displayTitle(n.documentTitle)) · " + HippoFormat.page(n.annotation.pageNumber)
        }
    }

    var sourcesText: String? {
        let (count, checked): (Int, Int)
        switch content {
        case .artifact(let a): (count, checked) = (a.sourceCount, a.verifiedCount)
        case .chat(let s): (count, checked) = (s.turns.last.map { $0.anchors?.count ?? $0.sources.count } ?? 0,
                                               s.turns.last?.anchors?.filter(\.verifiedByUser).count ?? 0)
        default: return nil
        }
        guard count > 0 else { return nil }
        let sources = count == 1 ? "1 Beleg".flowLocalized : String(format: "%ld Belege".flowLocalized, count)
        return checked > 0 ? sources + " · " + String(format: "%ld geprüft".flowLocalized, checked) : sources
    }

    var hasCheckedSources: Bool {
        switch content {
        case .artifact(let a): return a.verifiedCount > 0
        case .chat(let s): return s.turns.last?.anchors?.contains(where: \.verifiedByUser) ?? false
        default: return false
        }
    }

    var progressText: String? {
        switch content {
        case .artifact(let a) where a.kind == .mcQuiz:
            guard let quiz = a.payload(MCQuizPayload.self) else { return nil }
            return quiz.isFinished ? "\(quiz.percent) %" : "\(quiz.answeredCount)/\(quiz.questions.count)"
        case .artifact(let a) where a.kind == .examFAQ:
            guard let faq = a.payload(ExamFAQPayload.self), !faq.known.isEmpty else { return nil }
            return "\(faq.known.count)/\(faq.entries.count)"
        case .chat(let s):
            return s.turns.count > 1 ? String(format: "%ld Runden".flowLocalized, s.turns.count) : nil
        case .deck(_, _, let count, let due):
            return due > 0 ? String(format: "%ld fällig".flowLocalized, due) : String(format: "%ld Karten".flowLocalized, count)
        default: return nil
        }
    }

    func matches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        if title.localizedCaseInsensitiveContains(query) || detail.localizedCaseInsensitiveContains(query)
            || typeName.flowLocalized.localizedCaseInsensitiveContains(query) { return true }
        switch content {
        case .artifact(let a): return a.markdown.localizedCaseInsensitiveContains(query)
        case .chat(let s): return s.turns.contains { $0.question.localizedCaseInsensitiveContains(query) || $0.answer.localizedCaseInsensitiveContains(query) }
        case .note(let n): return n.annotation.selectedText.localizedCaseInsensitiveContains(query)
        case .deck: return false
        }
    }

    var category: ArtifactCategory {
        switch content {
        case .artifact(let a): return ArtifactCategory.category(of: a.kind)
        case .chat: return .chats
        case .deck, .note: return .cards
        }
    }

    // MARK: State

    var state: ArtifactLifecycleState {
        switch content {
        case .artifact(let a): return a.lifecycleState
        case .chat(let s): return s.lifecycleState
        case .deck, .note: return .active
        }
    }

    var isPinned: Bool {
        switch content {
        case .artifact(let a): return a.pinned
        case .chat(let s): return s.pinned
        case .deck, .note: return false
        }
    }

    /// Cards and annotations are learning state: they have no archive and are never cleaned up.
    var hasLifecycle: Bool {
        switch content {
        case .artifact, .chat: return true
        case .deck, .note: return false
        }
    }
    var canPin: Bool { hasLifecycle }

    // MARK: Actions

    func open(_ vm: AppViewModel) {
        switch content {
        case .artifact(let a): vm.openArtifact(a)
        case .chat(let s): vm.openSavedSession(s)
        case .deck: vm.activeCreateSubtab = .cards
        case .note(let n):
            vm.openStudySource(documentID: n.annotation.documentID, page: n.annotation.pageNumber, highlight: n.annotation.selectedText)
        }
    }

    func setPinned(_ vm: AppViewModel, _ pinned: Bool) {
        switch content {
        case .artifact(let a): vm.setArtifactPinned(a, pinned)
        case .chat(let s): if s.pinned != pinned { vm.togglePinSession(s) }
        case .deck, .note: break
        }
    }

    func setState(_ vm: AppViewModel, _ state: ArtifactLifecycleState) {
        switch content {
        case .artifact(let a): vm.setArtifactState(a, state)
        case .chat(let s): vm.setSessionState(s, state)
        case .deck, .note: break
        }
    }

    func delete(_ vm: AppViewModel) {
        switch content {
        case .artifact(let a): vm.deleteArtifactPermanently(a)
        case .chat(let s): vm.deleteSavedSession(s)
        case .note(let n): vm.deleteAnnotation(id: n.annotation.id)
        case .deck: break
        }
    }
}

/// Sections of the hub: pinned first, then by age.
@MainActor
struct ArtifactPeriod: Identifiable {
    let id: String
    let items: [ArtifactHubItem]
    var title: String { id }

    static func group(_ items: [ArtifactHubItem], now: Date = Date()) -> [ArtifactPeriod] {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now).timeIntervalSince1970
        let titles = ["Angepinnt", "Heute", "Letzte 7 Tage", "Letzte 30 Tage", "Älter"]
        func section(_ item: ArtifactHubItem) -> String {
            if item.isPinned { return titles[0] }
            if item.updatedAt >= startOfToday { return titles[1] }
            if item.updatedAt >= startOfToday - 6 * 86_400 { return titles[2] }
            return item.updatedAt >= startOfToday - 29 * 86_400 ? titles[3] : titles[4]
        }
        let groups = Dictionary(grouping: items, by: section)
        return titles.compactMap { title in groups[title].map { ArtifactPeriod(id: title, items: $0) } }
    }
}
