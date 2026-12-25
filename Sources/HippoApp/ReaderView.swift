import SwiftUI
import FlowUI
import PDFKit
import Quartz
import AppKit
import HippoCore

struct PDFThumbnailHost: NSViewRepresentable {
    let pdfView: PDFView
    func makeNSView(context: Context) -> PDFThumbnailView {
        let v = PDFThumbnailView()
        v.pdfView = pdfView
        v.thumbnailSize = CGSize(width: 150, height: 200)
        v.backgroundColor = .clear
        v.maximumNumberOfColumns = 1
        return v
    }
    func updateNSView(_ nsView: PDFThumbnailView, context: Context) {}
}

// MARK: - Reader window

enum ReaderSidebarMode: String, CaseIterable, Identifiable {
    case pages = "Seiten"
    case outline = "Inhalt"
    case sections = "Abschnitte"
    case annotations = "Notizen"
    case figures = "Abbildungen"
    case search = "Suche"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .pages: return "square.grid.2x2"
        case .outline: return "list.bullet.indent"
        case .sections: return "text.alignleft"
        case .annotations: return "highlighter"
        case .figures: return "photo"
        case .search: return "magnifyingglass"
        }
    }
}

// MARK: - Reader pieces (each observes only what it shows)

struct ReaderSectionRow: Identifiable, Equatable {
    let id: String
    let page: Int
    let section: String
    let preview: String
    let content: String
}

extension ReaderController {
    /// Outline of the PDF (bookmarks), flattened with levels.
    func outlineItems() -> [TOCItem] {
        guard let doc = document, let root = doc.outlineRoot else { return [] }
        var items: [TOCItem] = []
        func walk(_ node: PDFOutline, level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let label = child.label, let page = child.destination?.page {
                    items.append(TOCItem(title: label, pageNumber: doc.index(for: page) + 1, level: level))
                }
                walk(child, level: level + 1)
            }
        }
        walk(root, level: 1)
        // Exports without real titles ("Foliennummer 3") are no outline: the indexed slide titles are better.
        return items.allSatisfy { IndexTextPreparer.isGenericOutlineLabel($0.title) } ? [] : items
    }
}

struct ReaderSelectionActionBar: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    @State private var showNotePopover = false
    @State private var draftNote = ""
    @State private var draftColor: AnnotationColor = .yellow
    @State private var showLexiconPopover = false
    @State private var lexiconMatches: [LexiconEntry] = []

    private var controller: ReaderController { session.controller }
    private var documentID: String? { session.documentID }

    private var trimmed: String {
        controller.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveHighlight(color: AnnotationColor, note: String = "") {
        guard let docID = documentID else { return }
        controller.expandSelectionToWords()
        let kind: AnnotationKind = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .highlight : .note
        let ann = ReaderAnnotation(
            documentID: docID,
            pageNumber: controller.currentPage,
            kind: kind,
            color: color,
            selectedText: trimmed,
            noteText: note.trimmingCharacters(in: .whitespacesAndNewlines),
            bbox: controller.currentSelectionBBox()
        )
        vm.saveAnnotation(ann)
        controller.pdfView.clearSelection()
        controller.selectedText = ""
    }

    var body: some View {
        if trimmed.count >= 4, !controller.selectionIsSearchHit {
            ViewThatFits(in: .horizontal) {
                bar(titles: true)
                bar(titles: false)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glassSurface(cornerRadius: 20, interactive: true)
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func bar(titles: Bool) -> some View {
            HStack(spacing: 6) {
                if documentID != nil {
                    HStack(spacing: 5) {
                        ForEach(AnnotationColor.allCases) { color in
                            Button {
                                saveHighlight(color: color)
                            } label: {
                                Circle()
                                    .fill(color.swiftUIColor)
                                    .frame(width: 15, height: 15)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .help(String(format: "Markieren: %@".flowLocalized, color.displayName.flowLocalized))
                        }
                        Button {
                            draftNote = ""
                            draftColor = .yellow
                            showNotePopover = true
                        } label: {
                            if titles { Label("Notiz", systemImage: "note.text.badge.plus").fixedSize() } else { Image(systemName: "note.text.badge.plus").accessibilityLabel("Notiz") }
                        }
                        .buttonStyle(.flowCompact)
                        .help("Randnotiz speichern")
                        .popover(isPresented: $showNotePopover, arrowEdge: .top) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(flow: "Randnotiz speichern")
                                    .flowFont(.headline, weight: .semibold)
                                HStack(spacing: 8) {
                                    ForEach(AnnotationColor.allCases) { c in
                                        Button { draftColor = c } label: {
                                            HStack(spacing: 4) {
                                                Circle().fill(c.swiftUIColor).frame(width: 9, height: 9)
                                                Text(flow: c.displayName).flowFont(.caption2)
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(draftColor == c ? c.swiftUIColor.opacity(0.22) : Color.primary.opacity(0.05), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                TextField("Eigene Notiz oder Prüfungsmerkmal …".flowLocalized, text: $draftNote, axis: .vertical)
                                    .textFieldStyle(.roundedBorder)
                                    .lineLimit(3...6)
                                HStack {
                                    Spacer()
                                    Button("Abbrechen") { showNotePopover = false }
                                        .buttonStyle(.flow)
                                        .keyboardShortcut(.cancelAction)
                                    Button("Speichern") {
                                        saveHighlight(color: draftColor, note: draftNote)
                                        showNotePopover = false
                                    }
                                    .buttonStyle(.flowPrimary)
                                    .keyboardShortcut(.defaultAction)
                                }
                            }
                            .padding(14)
                            .frame(width: 340)
                        }
                    }
                    Divider().frame(height: 18)
                }
                Button { session.askAboutSelection() } label: { Label("Fragen", systemImage: "sparkles") }
                    .buttonStyle(.flowPrimary)
                    .fixedSize()
                    .help("KI zu dieser Stelle fragen (⌘K)")
                Menu {
                    Button {
                        session.showsQuickAsk = true
                        session.dialog.mode = .passage
                        session.ask("Erkläre diese Stelle verständlich.".flowLocalized)
                    } label: { Label("Erklären", systemImage: "text.bubble") }
                    Button { session.readAloud() } label: { Label("Ab hier vorlesen", systemImage: "speaker.wave.2") }
                    Divider()
                    Button { session.findRelated(trimmed, in: .meaning) } label: { Label("Dazu in diesem Dokument", systemImage: "doc.text.magnifyingglass") }
                    Button { session.findRelated(trimmed, in: .others) } label: { Label("Dazu in anderen Dokumenten", systemImage: "square.stack.3d.up") }
                    Button {
                        lexiconMatches = (try? StudyStudioService.buildLexicon(db: vm.service.db, documentIDs: nil, query: String(trimmed.prefix(40)), limit: 6)) ?? []
                        showLexiconPopover = true
                    } label: { Label("Im Lexikon nachschlagen", systemImage: "character.book.closed") }
                    Button { vm.searchFromReader(trimmed, explainWithAI: false) } label: { Label("In Suche übernehmen", systemImage: "magnifyingglass") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12.5, weight: .semibold)).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Weitere Aktionen")
                .popover(isPresented: $showLexiconPopover, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Fachbegriff-Lexikon (Graph-Store)", systemImage: "character.book.closed")
                            .flowFont(.headline)
                        if lexiconMatches.isEmpty {
                            Text(flow: "Kein Eintrag im Graph-Store für diesen Ausschnitt gefunden.")
                                .flowFont(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(lexiconMatches) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(entry.term).flowFont(.callout, weight: .semibold)
                                        Spacer()
                                        Text(verbatim: String.documentCount(entry.docFreq)).flowFont(.caption2).foregroundStyle(.secondary)
                                    }
                                    if !entry.relatedTerms.isEmpty {
                                        Text(entry.relatedTerms.joined(separator: " · "))
                                            .flowFont(.caption2)
                                            .foregroundStyle(Theme.accentText)
                                            .lineLimit(2)
                                    }
                                    if !entry.sampleExcerpt.isEmpty {
                                        Text(entry.sampleExcerpt)
                                            .flowFont(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(8)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    .padding(14)
                    .frame(width: 340)
                }
                Button {
                    controller.pdfView.clearSelection()
                    controller.selectedText = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Auswahl aufheben")
            }
    }
}

struct ReaderMatchNotice: View {
    let controller: ReaderController
    let page: Int
    var body: some View {
        if !controller.lastJumpMatchedExactly {
            Label("Textstelle nicht exakt gefunden – Seite \(page) geöffnet", systemImage: "info.circle")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .glassSurface(cornerRadius: 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// "Öffnen mit": every app that can open the document (Preview, Acrobat, PowerPoint, Keynote …).
struct OpenWithMenu: View {
    let url: URL
    var body: some View {
        Menu {
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
            let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
            if let defaultApp {
                Button(appName(defaultApp) + " (Standard)") { open(with: defaultApp) }
                Divider()
            }
            ForEach(apps.filter { $0 != defaultApp }.prefix(12), id: \.self) { app in
                Button(appName(app)) { open(with: app) }
            }
        } label: {
            Image(systemName: "arrow.up.forward.app")
        }
        .menuIndicator(.hidden)
        .help("Öffnen mit …")
    }

    private func appName(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    private func open(with app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

// MARK: - Sidebar

struct ReaderSidebar: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @FocusState private var searchFocused: Bool

    private var controller: ReaderController { session.controller }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").flowFont(.caption, weight: .medium).foregroundStyle(.secondary)
                TextField("Wort, Thema oder Frage …".flowLocalized, text: $session.findQuery)
                    .textFieldStyle(.plain)
                    .flowFont(.callout)
                    .focused($searchFocused)
                    .onSubmit { session.find() }
                if !session.findQuery.isEmpty {
                    Button { session.clearFind() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Suche leeren")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .background {
                Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
            }

            FlowSegmented(selection: $session.sidebarMode, options: ReaderSidebarMode.allCases.map { FlowOption($0, $0.rawValue, systemImage: $0.icon) },
                          compact: true, width: nil, showsTitles: false)
                .frame(maxWidth: .infinity)

            HStack {
                Text(LocalizedStringKey(session.sidebarMode.rawValue)).textCase(.uppercase)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                if session.sidebarMode == .search { ReaderFindStepper(session: session) }
            }
            .frame(minHeight: 16)
            .padding(.horizontal, 4)

            Group {
                switch session.sidebarMode {
                case .pages: PDFThumbnailHost(pdfView: controller.pdfView)
                case .outline: ReaderOutlineList(session: session)
                case .sections: ReaderSectionList(vm: vm, session: session)
                case .annotations: ReaderAnnotationList(vm: vm, session: session)
                case .figures: ReaderFigureList(controller: controller, figures: session.figures)
                case .search: ReaderSearchList(session: session)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(10)
    }
}

/// Chapters with their check marks.
struct ReaderOutlineList: View {
    let session: ReaderSession

    var body: some View {
        let items = session.outline
        if items.isEmpty {
            FlowEmptyState(symbol: "list.bullet.indent", title: "Kein Inhaltsverzeichnis", message: "Dieses Dokument enthält keine Gliederung.".localizedText())
        } else {
            let current = items.last(where: { $0.pageNumber <= session.controller.currentPage })?.id
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(items) { item in ReaderChapterRow(session: session, item: item, isCurrent: item.id == current).id(item.id) }
                    }
                }
                .onChange(of: current) { _, id in
                    if let id { withAnimation(Theme.quick) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }
}

/// One chapter with its check mark.
struct ReaderChapterRow: View {
    let session: ReaderSession
    let item: TOCItem
    var isCurrent = false
    /// With a menu that lets the AI work on the whole chapter.
    var asksAI = false

    var body: some View {
        let learned = session.sectionStatus(item) == .learned
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if session.documentID != nil {
                Button { session.setSection(item, learned ? .unread : .learned) } label: {
                    Image(systemName: learned ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(learned ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.tertiary))
                        .frame(width: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(learned ? "Kapitel wieder öffnen" : "Kapitel als gelernt abhaken")
                .accessibilityLabel(learned ? "Kapitel wieder öffnen" : "Kapitel als gelernt abhaken")
            }
            Button { session.go(to: item) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: item.title)
                        .font(.system(size: 12, weight: item.level <= 1 ? .semibold : .regular))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(learned ? .secondary : .primary)
                        .padding(.leading, CGFloat(min(4, max(0, item.level - 1))) * 10)
                    Spacer(minLength: 6)
                    Text(verbatim: "\(item.pageNumber)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if asksAI {
                Menu {
                    Button { ask("Fasse das Kapitel „%@“ zusammen.") } label: { Label("Zusammenfassen", systemImage: "text.redaction") }
                    Button { ask("Welche Punkte, Zahlen und Grenzwerte aus dem Kapitel „%@“ muss ich kennen?") } label: { Label("Wichtigste Punkte", systemImage: "list.star") }
                    Button { ask("Stelle mir fünf Prüfungsfragen zum Kapitel „%@“, mit Antworten.") } label: { Label("Prüfungsfragen", systemImage: "questionmark.bubble") }
                } label: {
                    Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Theme.accentText).frame(width: 18).contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(session.dialog.isBusy)
                .help("KI zu diesem Kapitel")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(isCurrent ? Theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func ask(_ question: String) {
        session.studioTab = .dialog
        session.ask(question.localizedText(item.title), about: item)
    }
}

struct ReaderSectionList: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession

    private var rows: [ReaderSectionRow] { session.rows }

    var body: some View {
        if rows.isEmpty {
            FlowEmptyState(symbol: "text.alignleft", title: "Keine Abschnitte", message: "Das Dokument ist nicht indiziert.".localizedText())
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            let active = session.activeChunkID == row.id
                            Button {
                                session.activeChunkID = row.id
                                session.controller.jump(page: row.page, text: row.content)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(HippoFormat.page(row.page))
                                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                            .foregroundStyle(Theme.accentText)
                                        if !row.section.isEmpty {
                                            Text(row.section)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Text(row.preview)
                                        .font(.system(size: 11.5))
                                        .lineLimit(3)
                                        .foregroundStyle(.primary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(active ? Theme.accent.opacity(0.14) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    if let target = session.target {
                                        vm.findSimilarFromReader(chunkID: row.id, target: target, page: row.page, preview: row.preview)
                                    }
                                } label: {
                                    Label("Ähnliche Stellen", systemImage: "square.stack.3d.up")
                                }
                                Button {
                                    session.controller.jump(page: row.page, text: row.content)
                                    session.openPanel()
                                    session.dialog.mode = .passage
                                    session.ask("Erkläre diese Stelle verständlich: %@".localizedText(String(row.preview.prefix(160))))
                                } label: {
                                    Label("Erklären", systemImage: "sparkles")
                                }
                                Button {
                                    vm.searchFromReader(row.preview, explainWithAI: false)
                                } label: {
                                    Label("In Suche übernehmen", systemImage: "magnifyingglass")
                                }
                            }
                            .id(row.id)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .onChange(of: session.activeChunkID, initial: true) { _, id in
                    guard let id else { return }
                    // Lazy rows have estimated heights at first; scroll again once they are measured.
                    for delay in [0.15, 0.6] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
    }
}

struct ReaderFigureList: View {
    let controller: ReaderController
    let figures: [FigureResultItem]

    var body: some View {
        if figures.isEmpty {
            FlowEmptyState(symbol: "photo", title: "Keine Abbildungen", message: "Für dieses Dokument wurden keine Abbildungen ausgeschnitten.".localizedText())
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(figures) { fig in
                        Button {
                            controller.highlightFigure(bbox: fig.bbox, page: fig.pageNumber)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                AssetImage(path: fig.croppedImagePath, maxHeight: 120, cornerRadius: 8, figure: fig)
                                HStack {
                                    Text(fig.label.shownFigureLabel).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.figure)
                                    Spacer()
                                    Text(verbatim: HippoFormat.page(fig.pageNumber)).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .padding(8)
                            .contentCard(cornerRadius: 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
        }
    }
}

extension ReaderController {
    /// Text around a hit of the literal search.
    func context(of sel: PDFSelection) -> String {
        guard let copy = sel.copy() as? PDFSelection else { return sel.string ?? "" }
        copy.extend(atStart: 40)
        copy.extend(atEnd: 60)
        // Begin and end at a word.
        let text = (copy.string ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard let start = text.firstIndex(of: " "), let end = text.lastIndex(of: " "), start < end else { return text }
        return "…" + text[text.index(after: start)..<end] + "…"
    }
}

// MARK: - Quick Look

/// Apple's Quick Look panel for the original file (also Word/PowerPoint originals).
@MainActor
final class QuickLookPresenter: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookPresenter()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Space opens the preview and closes it again, as in the Finder.
    func toggle(_ url: URL) {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, self.url == url {
            panel.orderOut(nil)
        } else {
            show(url)
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
}

/// Space bar while the view is on screen, except while text is typed or another window has the keyboard.
struct SpaceKeyMonitor: NSViewRepresentable {
    let action: () -> Void

    final class MonitorView: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 49, !event.isARepeat, event.window === self.window,
                      event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                      !(self.window?.firstResponder is NSText) else { return event }
                self.action?()
                return nil
            }
        }
    }

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.action = action }
}

// MARK: - Persistent Annotations List & Color Semantics

extension AnnotationColor {
    var swiftUIColor: Color {
        switch self {
        case .yellow: return Color(red: 0.96, green: 0.77, blue: 0.16)
        case .red: return Color(red: 0.90, green: 0.30, blue: 0.30)
        case .blue: return Color(red: 0.24, green: 0.56, blue: 0.96)
        case .green: return Color(red: 0.22, green: 0.72, blue: 0.44)
        }
    }

    var nsColor: NSColor {
        switch self {
        case .yellow: return NSColor(calibratedRed: 0.96, green: 0.82, blue: 0.16, alpha: 1)
        case .red: return NSColor(calibratedRed: 0.92, green: 0.32, blue: 0.32, alpha: 1)
        case .blue: return NSColor(calibratedRed: 0.24, green: 0.58, blue: 0.96, alpha: 1)
        case .green: return NSColor(calibratedRed: 0.24, green: 0.76, blue: 0.46, alpha: 1)
        }
    }
}

struct ReaderAnnotationList: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    @State private var filterColor: AnnotationColor? = nil
    @State private var newNoteText = ""
    @State private var showAddNote = false

    private var controller: ReaderController { session.controller }

    private var annotations: [ReaderAnnotation] {
        guard let docID = session.documentID else { return [] }
        let all = vm.annotations(forDocumentID: docID)
        if let filterColor { return all.filter { $0.color == filterColor } }
        return all
    }

    var body: some View {
        VStack(spacing: 6) {
            if let docID = session.documentID {
                HStack(spacing: 5) {
                    Button { filterColor = nil } label: {
                        Text(flow: "Alle")
                            .font(.system(size: 10.5, weight: filterColor == nil ? .semibold : .regular))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(filterColor == nil ? Theme.accent.opacity(0.16) : Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    ForEach(AnnotationColor.allCases) { c in
                        Button { filterColor = filterColor == c ? nil : c } label: {
                            Circle()
                                .fill(c.swiftUIColor)
                                .frame(width: 12, height: 12)
                                .padding(3)
                                .background(filterColor == c ? c.swiftUIColor.opacity(0.24) : Color.clear, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(LocalizedStringKey(c.displayName))
                    }
                    Spacer()
                    Button { showAddNote.toggle() } label: {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.accentText)
                    }
                    .buttonStyle(.plain)
                    .help("Notiz zu dieser Seite hinzufügen")
                }
                .padding(.horizontal, 10)

                if showAddNote {
                    VStack(spacing: 6) {
                        TextField(String(format: "Seitennotiz zu %@ …".flowLocalized, HippoFormat.page(controller.currentPage)), text: $newNoteText, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                            .lineLimit(2...4)
                        HStack {
                            Spacer()
                            Button("Abbrechen") { showAddNote = false; newNoteText = "" }
                                .buttonStyle(.flow)
                                .keyboardShortcut(.cancelAction)
                            Button("Speichern") {
                                let t = newNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !t.isEmpty else { return }
                                vm.saveAnnotation(ReaderAnnotation(
                                    documentID: docID,
                                    pageNumber: controller.currentPage,
                                    kind: .note,
                                    color: filterColor ?? .yellow,
                                    noteText: t
                                ))
                                newNoteText = ""
                                showAddNote = false
                            }
                            .buttonStyle(.flowPrimary)
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }

            if annotations.isEmpty {
                FlowEmptyState(symbol: "highlighter", title: "Keine Markierungen", message: "Markiere Text im Dokument oder setze oben ein Lesezeichen.".localizedText())
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(annotations) { ann in
                            Button {
                                if !ann.selectedText.isEmpty {
                                    controller.jump(page: ann.pageNumber, text: ann.selectedText)
                                } else {
                                    controller.go(toPage: ann.pageNumber)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(ann.color.swiftUIColor)
                                            .frame(width: 8, height: 8)
                                        Text(flow: ann.kind == .bookmark ? "Lesezeichen" : ann.color.displayName)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(HippoFormat.page(ann.pageNumber))
                                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                            .foregroundStyle(Theme.accentText)
                                    }
                                    if !ann.selectedText.isEmpty {
                                        Text("„\(ann.selectedText)“")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                    }
                                    if !ann.noteText.isEmpty {
                                        Text(ann.noteText)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(4)
                                    }
                                }
                                .padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(ann.color.swiftUIColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ann.color.swiftUIColor.opacity(0.24), lineWidth: 0.75))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    vm.deleteAnnotation(id: ann.id)
                                } label: {
                                    Label("Entfernen", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
        .id(vm.annotationsVersion)
    }
}

/// Secondary PDF pane for Split-Screen Reader.
struct ReaderSplitSecondPane: View {
    @Bindable var vm: AppViewModel
    let document: LibraryDocument
    let controller: ReaderController
    let onPickDocument: (String) -> Void
    let onClose: () -> Void

    @State private var isPicking = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { isPicking = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11, weight: .semibold))
                        Text(HippoTextSanitizer.displayTitle(document.title))
                            .flowFont(.caption, weight: .semibold)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.flowCompact)
                .popover(isPresented: $isPicking) {
                    DocumentPicker(vm: vm, collectionID: document.collectionID, current: document.id, readableOnly: true) { onPickDocument($0.id) }
                }

                Spacer()

                Text("\(controller.currentPage) / \(max(1, controller.pageCount))")
                    .flowFont(.caption2, monospacedDigit: true)
                    .foregroundStyle(.secondary)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.flowQuiet)
                .help("Split-Screen schließen")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial)

            Divider().opacity(0.35)

            ZStack(alignment: .bottom) {
                PDFKitHost(pdfView: controller.pdfView)
                    .ignoresSafeArea(edges: .bottom)
                HStack(spacing: 10) {
                    ReaderPageStepper(controller: controller)
                    Divider().frame(height: 18)
                    ReaderZoomControls(controller: controller)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .glassSurface(cornerRadius: 20, interactive: true)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .padding(.bottom, 14)
            }
        }
    }
}
