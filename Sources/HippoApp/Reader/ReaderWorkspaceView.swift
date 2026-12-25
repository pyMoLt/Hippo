import AppKit
import FlowUI
import HippoCore
import SwiftUI
import UniformTypeIdentifiers

/// Separate reader window. Shows the session that was undocked from the tab.
struct ReaderWindowView: View {
    @Bindable var vm: AppViewModel
    let sessionID: UUID?
    @Environment(\.dismissWindow) private var dismissWindow

    private var session: ReaderSession? { vm.detachedReaders.first { $0.id == sessionID } }

    var body: some View {
        ZStack {
            FlowBackdrop(variant: 1)
            if let session {
                ReaderWorkspaceView(vm: vm, session: session)
                    .background(WindowReader { window in
                        session.window = window
                        window?.title = session.target?.title ?? "Reader"
                    })
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                        // The window used last receives the next document.
                        guard (note.object as? NSWindow) === session.window, vm.detachedReaders.last !== session,
                              let i = vm.detachedReaders.firstIndex(where: { $0 === session }) else { return }
                        vm.detachedReaders.append(vm.detachedReaders.remove(at: i))
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                        if (note.object as? NSWindow) === session.window { vm.readerWindowClosed(session.id) }
                    }
            }
        }
        .frame(minWidth: 620, minHeight: 520)
        // A window without a session (restored by the system) has nothing to show.
        .task { if session == nil { dismissWindow() } }
    }

    /// Extracts a clean section heading from a chunk breadcrumb without duplicating the page badge
    /// ("Seite 12", "S. 12", "Page 12", "Folie 12") already displayed beside it.
    nonisolated static func sectionName(_ breadcrumb: String, page: Int? = nil) -> String {
        let parts = HippoTextSanitizer.displayTitle(breadcrumb)
            .components(separatedBy: " > ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count > 1 else { return "" }
        let cleaned = parts.dropFirst().filter { segment in
            if IndexTextPreparer.isGenericOutlineLabel(segment) { return false }
            let lower = segment.lowercased()
            if let page {
                let dupes = ["s. \(page)", "s.\(page)", "seite \(page)", "page \(page)", "p. \(page)", "p.\(page)", "folie \(page)", "slide \(page)"]
                if dupes.contains(lower) { return false }
            }
            if lower.range(of: #"^(s\.|seite|page|p\.|folie|foliennummer|slide)\s*\d+$"#, options: .regularExpression) != nil {
                return false
            }
            return true
        }
        return cleaned.joined(separator: " › ")
    }
}

private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    private final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = window
            if window != nil { DispatchQueue.main.async { [onWindow] in onWindow?(window) } }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let view = Probe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

// MARK: - Workspace

/// The complete reader, used by the tab and by separate windows.
struct ReaderWorkspaceView: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @State private var width: CGFloat = 1000
    @State private var droppedFile: URL?
    @State private var isDropTarget = false
    @AppStorage("hippoReaderSidebarWidth") private var sidebarWidth = 248.0
    @AppStorage("hippoReaderPanelWidth") private var panelWidth = 360.0
    @Environment(\.flowTheme) private var theme

    private static let minimumPage: CGFloat = 320

    private var panel: CGFloat { min(CGFloat(panelWidth), max(290, width - Self.minimumPage)) }
    /// The list gives way when page and side panel need the space.
    private var sidebarFits: Bool { width - CGFloat(sidebarWidth) - (session.showsPanel ? panel : 0) >= Self.minimumPage + (session.showsPanel ? 150 : 40) }

    var body: some View {
        VStack(spacing: 10) {
            if session.target == nil {
                ReaderStartView(vm: vm, session: session) { droppedFile = $0 }
            } else {
                ReaderHeader(vm: vm, session: session, droppedFile: $droppedFile)
                    .padding(.leading, leadingInset)
                if session.mode == .study, vm.studyQueue != nil { StudyQueueBar(vm: vm, session: session) }
                if session.documentID == nil { unindexedNotice }
                content
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, session.target == nil ? 0 : 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The header takes the row of the window buttons, as the sidebar does.
        .ignoresSafeArea(.container, edges: session.target == nil ? [] : .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 24 } action: { width = $0 }
        .dropDestination(for: URL.self) { urls, _ in
            guard let file = urls.first(where: { DocumentFormats.supportedExtensions.contains($0.pathExtension.lowercased()) }) else {
                vm.showToast("Keine unterstützten Dateien gefunden (PDF, Office, EPUB, Audio/Video)")
                return false
            }
            droppedFile = file
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .confirmationDialog(
            "Wie möchtest du „%@“ öffnen?".localizedText(droppedFile?.lastPathComponent ?? ""),
            isPresented: Binding(get: { droppedFile != nil }, set: { if !$0 { droppedFile = nil } }),
            titleVisibility: .visible,
            presenting: droppedFile
        ) { file in
            Button("In Sammlung importieren & öffnen") { vm.importAndOpen(file) }
            Button("Schnell-Analyse im Dokument-Studio") { vm.openFileInStudio(file, in: session) }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text(flow: "Importierte Dokumente sind durchsuchbar und merken sich Fortschritt, Notizen und Gespräche. Die Schnell-Analyse öffnet die Datei nur.")
        }
        .onAppear { session.setVisible(true) }
        .onDisappear { session.setVisible(false) }
        .onChange(of: vm.annotationsVersion) { _, _ in session.refreshAnnotations() }
        .modifier(ReaderDebugCommands(vm: vm, session: session))
    }

    /// Room for the window buttons, or for the button that shows the sidebar again.
    private var leadingInset: CGFloat {
        if session.isDetached { return 66 }
        return vm.sidebarVisible ? 0 : 104
    }

    private var unindexedNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.badge.clock").foregroundStyle(theme.accentText)
            Text(flow: "Schnell-Analyse: Die Datei ist nicht in deiner Bibliothek. Fortschritt, Notizen und Gespräche werden nicht gespeichert.")
                .flowFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("In Sammlung importieren") {
                if let path = session.target?.documentPath { vm.importAndOpen(URL(fileURLWithPath: path)) }
            }
            .buttonStyle(.flowCompact)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .flowSurface(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var content: some View {
        HStack(spacing: 0) {
            if session.showsSidebar, !session.isRecording, sidebarFits {
                ReaderSidebar(vm: vm, session: session)
                    .frame(width: CGFloat(sidebarWidth))
                    .flowSurface(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .transition(.move(edge: .leading).combined(with: .opacity))
                ReaderPaneHandle(width: $sidebarWidth, range: 190...380, growsToRight: true)
            }
            page
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
            if session.showsPanel {
                ReaderPaneHandle(width: $panelWidth, range: 290...620, growsToRight: false)
                Group {
                    if session.mode == .studio { DocumentStudioSidebarView(vm: vm, session: session) } else {
                        ReaderAIPanelView(vm: vm, session: session)
                    }
                }
                .frame(width: panel)
                .flowSurface(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(theme.animation(.smooth(duration: 0.22)), value: session.showsPanel)
        .animation(theme.animation(.smooth(duration: 0.22)), value: session.showsSidebar)
    }

    @ViewBuilder
    private var page: some View {
        if let target = session.target {
            if session.isRecording {
                RecordingReaderView(vm: vm, session: session)
                    .background(Color.primary.opacity(0.02))
            } else if session.isPreparing {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text(flow: "Dokument wird für die Anzeige vorbereitet …").flowFont(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = session.loadError {
                ContentUnavailableView("Dokument kann nicht angezeigt werden", systemImage: "doc.questionmark", description: Text(verbatim: error))
            } else if !FileManager.default.fileExists(atPath: DocumentFormats.readablePDFPath(for: target.documentPath)) {
                ContentUnavailableView {
                    Label("Dokument nicht gefunden", systemImage: "doc.questionmark")
                } description: {
                    Text("„\(target.title)“ liegt nicht mehr unter\n\(target.documentPath)\nDie indizierten Abschnitte bleiben durchsuchbar. Zum Lesen die Datei zurücklegen oder neu importieren.")
                }
            } else {
                ReaderDocumentPane(vm: vm, session: session)
            }
        }
    }
}

/// Thin handle between two panes.
private struct ReaderPaneHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    let growsToRight: Bool
    @State private var start: Double?
    @State private var hovering = false
    @Environment(\.flowTheme) private var theme

    var body: some View {
        Capsule()
            .fill(hovering || start != nil ? theme.accent.opacity(0.5) : Color.primary.opacity(0.10))
            .frame(width: 3, height: 36)
            .frame(width: 10)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .flowCursor(.resizeLeftRight)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let from = start ?? width
                        start = from
                        width = min(range.upperBound, max(range.lowerBound, from + (growsToRight ? 1 : -1) * value.translation.width))
                    }
                    .onEnded { _ in start = nil }
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Header

struct ReaderHeader: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @Binding var droppedFile: URL?
    @Environment(\.flowTheme) private var theme

    private enum Density { case full, compact, minimal }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(.full)
            row(.compact)
            row(.minimal)
        }
    }

    private func row(_ density: Density) -> some View {
        HStack(spacing: 8) {
            if let origin = session.origin, !session.isDetached {
                iconButton("chevron.left", title: density == .minimal ? nil : origin.title, active: false,
                           help: "Zurück zu „%@“".localizedText(origin.title.flowLocalized)) { vm.leaveReader() }
                    .keyboardShortcut("[", modifiers: .command)
            }
            if !session.isRecording {
                iconButton("sidebar.left", active: session.showsSidebar, help: "Seitenleiste des Dokuments") { session.showsSidebar.toggle() }
            }
            ReaderTitleMenu(vm: vm, session: session)
                .frame(minWidth: density == .minimal ? 110 : 150, idealWidth: density == .full ? 210 : 150, maxWidth: .infinity, alignment: .leading)
            FlowSegmented(selection: $session.mode, options: ReaderWorkspaceMode.allCases.map { FlowOption($0, $0.title, systemImage: $0.symbol) },
                          width: nil, showsTitles: density != .minimal)
                .fixedSize()
            if session.documentID != nil { ReaderStatusMenu(vm: vm, session: session, showsTitle: density == .full) }
            iconButton("sparkles", title: density == .full ? "KI" : nil, active: session.showsPanel, help: "KI zum Dokument fragen (⌘K)") { session.toggleAI() }
                .keyboardShortcut("k", modifiers: .command)
            iconButton("square.and.arrow.down.on.square", active: false, help: "Datei öffnen (PDF, Word, PowerPoint, EPUB, Audio, Video)") {
                droppedFile = vm.chooseFileForReader()
            }
            if session.isDetached {
                iconButton("rectangle.inset.filled.and.person.filled", active: false, help: "Zurück ins Hauptfenster", symbol: "arrow.down.left.square") { vm.dockReader(session) }
            } else {
                iconButton("macwindow.badge.plus", active: false, help: "In eigenem Fenster öffnen") { vm.detachReader() }
            }
            ReaderMoreMenu(vm: vm, session: session)
        }
        .frame(height: 32 * max(1, theme.textScale))
    }

    private func iconButton(_ icon: String, title: String? = nil, active: Bool, help: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { ReaderHeaderLabel(symbol: symbol ?? icon, title: title, active: active) }
            .buttonStyle(.plain)
            .help(help.flowLocalized)
            .accessibilityLabel(help.flowLocalized)
    }
}

/// Equal height for every control of the header.
struct ReaderHeaderLabel: View {
    let symbol: String
    var title: String?
    var active = false
    var tint: Color?
    @Environment(\.flowTheme) private var theme

    var body: some View {
        let height = FlowMetrics.controlHeight * max(1, theme.textScale)
        HStack(spacing: 5) {
            Image(systemName: symbol).flowFont(.callout, weight: .medium)
            if let title { Text(flow: title).flowFont(.callout, weight: .medium).lineLimit(1).fixedSize() }
        }
        .foregroundStyle(active ? AnyShapeStyle(theme.accentText) : (tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary)))
        .padding(.horizontal, title == nil ? 0 : 11)
        .frame(minWidth: height, minHeight: height, maxHeight: height)
        .background(active ? theme.accent.opacity(0.15) : Color.primary.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(active ? theme.accent.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 0.5))
        .contentShape(Capsule())
    }
}

/// Title of the document; a click shows the documents used last.
private struct ReaderTitleMenu: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @State private var isPicking = false

    var body: some View {
        Menu {
            Section("Zuletzt geöffnet") {
                ForEach(vm.recentDocuments.filter { $0.id != session.documentID }) { doc in
                    Button(HippoTextSanitizer.displayTitle(doc.title)) { open(doc) }
                }
            }
            Button("Anderes Dokument öffnen …") { isPicking = true }
            Divider()
            Button("Dokument schließen") { session.closeDocument() }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(verbatim: session.target?.title ?? "")
                        .flowFont(.callout, weight: .semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down").flowFont(size: 8.5, weight: .bold).foregroundStyle(.secondary)
                }
                ReaderPositionLine(session: session)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .popover(isPresented: $isPicking) {
            DocumentPicker(vm: vm, collectionID: session.collectionID, current: session.documentID) { open($0) }
        }
        .help(session.target?.title ?? "")
    }

    private func open(_ doc: LibraryDocument) {
        session.open(ReaderTarget(documentID: doc.id, documentPath: doc.filePath, title: HippoTextSanitizer.displayTitle(doc.title), pageNumber: 1, isExplicitPlace: false))
        vm.recordRecentDocument(doc.id)
        if vm.studyQueue?.documentIDs.contains(doc.id) == true { vm.studyQueue?.select(doc.id) }
    }
}

/// "S. 12 / 24" with a fine bar. Observes the page on its own, so turning pages redraws nothing else.
private struct ReaderPositionLine: View {
    let session: ReaderSession

    var body: some View {
        let fraction = session.progress?.fraction ?? 0
        HStack(spacing: 7) {
            Text(verbatim: place).flowFont(.caption2, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
            if session.documentID != nil {
                ProgressLine(fraction: fraction, status: session.progress?.status ?? .unread).frame(maxWidth: 90)
                Text(verbatim: "\(Int((fraction * 100).rounded())) %").flowFont(.caption2, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
            }
        }
    }

    private var place: String {
        if session.isRecording {
            return "\(TranscriptFormatting.timestamp(session.recording.currentTime)) / \(TranscriptFormatting.timestamp(session.recording.duration))"
        }
        if session.controller.loadFailed { return "" }
        return "\(HippoFormat.page(session.controller.currentPage)) / \(session.controller.pageCount)"
    }
}

/// Fine progress bar in the colour of the status; shared by reader, library and sidebar.
struct ProgressLine: View {
    let fraction: Double
    var status: DocumentProgressStatus = .inProgress
    var height: CGFloat = 3.5
    @Environment(\.flowTheme) private var theme

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.10))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(status.tint(theme.accent)).frame(width: max(fraction > 0 ? height : 0, geo.size.width * min(1, fraction)))
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

extension DocumentProgressStatus {
    func tint(_ accent: Color) -> Color {
        switch self {
        case .learned: return Theme.success
        case .reviewAgain: return Theme.warning
        case .unread, .inProgress, .read: return accent
        }
    }
}

/// "✓ Gelernt" with all states and the short check.
private struct ReaderStatusMenu: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    let showsTitle: Bool
    @State private var showsCheck = false

    private var status: DocumentProgressStatus { session.progress?.status ?? .unread }

    var body: some View {
        Menu {
            Button { session.setStatus(.learned) } label: { Label("Gelernt", systemImage: "checkmark.circle") }
            Button { session.setStatus(.reviewAgain) } label: { Label("Nochmal wiederholen", systemImage: "arrow.counterclockwise") }
            Button { session.setStatus(.inProgress) } label: { Label("In Arbeit", systemImage: "book") }
            Divider()
            Button { showsCheck = true } label: { Label("Kurz abfragen …", systemImage: "questionmark.bubble") }
            Divider()
            Button { session.setStatus(.unread) } label: { Label("Fortschritt zurücksetzen", systemImage: "xmark.circle") }
        } label: {
            ReaderHeaderLabel(symbol: status == .learned ? "checkmark.circle.fill" : (status == .reviewAgain ? "arrow.counterclockwise.circle.fill" : "checkmark.circle"),
                              title: showsTitle ? (status.isManual ? status.displayName : "Gelernt?") : nil,
                              tint: status == .learned ? Theme.success : (status == .reviewAgain ? Theme.warning : nil))
        } primaryAction: {
            session.setStatus(status == .learned ? .inProgress : .learned)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Klick: als gelernt abhaken · Halten: weitere Möglichkeiten (⌘↩)")
        .background {
            Button("") { session.mode == .study ? vm.learnedAndNext(in: session) : session.setStatus(status == .learned ? .inProgress : .learned) }
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .popover(isPresented: $showsCheck, arrowEdge: .bottom) {
            ReaderQuickCheckView(vm: vm, session: session) { showsCheck = false }
                .flowThemed(vm.settings.appearance)
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            if (note.object as? String) == "reader-check" { showsCheck.toggle() }
        }
    }
}

private struct ReaderMoreMenu: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession

    var body: some View {
        let path = session.target?.documentPath ?? ""
        let url = URL(fileURLWithPath: path)
        Menu {
            if !session.isRecording {
                if let id = session.documentID {
                    let page = session.controller.currentPage
                    let bookmark = vm.annotations(forDocumentID: id).first { $0.kind == .bookmark && $0.pageNumber == page }
                    Button {
                        if let bookmark { vm.deleteAnnotation(id: bookmark.id) } else {
                            vm.saveAnnotation(ReaderAnnotation(documentID: id, pageNumber: page, kind: .bookmark, color: .blue,
                                                               noteText: String(format: "Lesezeichen S. %ld".flowLocalized, page)))
                        }
                    } label: {
                        Label(bookmark == nil ? "Lesezeichen auf dieser Seite setzen" : "Lesezeichen entfernen", systemImage: bookmark == nil ? "bookmark" : "bookmark.slash")
                    }
                    .keyboardShortcut("d", modifiers: .command)
                }
                Button { session.toggleSplit() } label: {
                    Label(session.splitDocumentID == nil ? "Zweites Dokument daneben öffnen" : "Split-Screen schließen", systemImage: "rectangle.split.2x1")
                }
                Divider()
            }
            Button { QuickLookPresenter.shared.show(url) } label: { Label("Quick Look", systemImage: "eye") }
                .keyboardShortcut("y", modifiers: .command)
            OpenWithMenu(url: url)
            ShareLink(item: url) { Label("Teilen", systemImage: "square.and.arrow.up") }
            Divider()
            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            if session.isRecording, let id = session.documentID, FileManager.default.fileExists(atPath: TranscriptStore.markdownURL(for: id).path) {
                Button("Transkript im Finder") { NSWorkspace.shared.activateFileViewerSelecting([TranscriptStore.markdownURL(for: id)]) }
            }
            Button("Pfad kopieren") { NSPasteboard.copy(path) }
            if let id = session.documentID, let link = HippoDeepLink.openDocumentURL(documentID: id, page: session.controller.currentPage) {
                Button("Deep-Link kopieren (hippo://)") { NSPasteboard.copy(link.absoluteString) }
            }
            Button("Zitat kopieren (Titel, aktuelle Seite)") {
                NSPasteboard.copy("\(session.target?.title ?? ""), \(HippoFormat.page(session.controller.currentPage))")
            }
        } label: {
            ReaderHeaderLabel(symbol: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Weitere Aktionen")
    }
}

// MARK: - Study queue

struct StudyQueueBar: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @State private var showsList = false

    var body: some View {
        if let queue = vm.studyQueue {
            let learned = queue.doneCount(vm.documentProgress)
            ViewThatFits(in: .horizontal) {
                row(queue, learned: learned, titles: true)
                row(queue, learned: learned, titles: false)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .flowSurface(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
                switch note.object as? String {
                case "queue-list": showsList.toggle()
                case "queue-learned": vm.learnedAndNext(in: session)
                case "queue-skip": step { $0.skip() }
                case "queue-previous": step { $0.previous() }
                default: break
                }
            }
        }
    }

    private func row(_ queue: StudyQueueState, learned: Int, titles: Bool) -> some View {
        // Opened from the library or a search in the middle of a round: the round waits, this document is not part of it.
        let isInRound = session.documentID.map(queue.documentIDs.contains) ?? false
        return HStack(spacing: 8) {
            if isInRound {
                Button { step { $0.previous() } } label: { label("Vorheriges", "chevron.left", titles) }
                    .buttonStyle(.flow)
                    .disabled(!queue.hasPrevious)
                    .help("Vorheriges Dokument")
            } else {
                Button { vm.openQueueDocument(in: session) } label: { label("Zurück zur Runde", "arrow.uturn.backward", titles) }
                    .buttonStyle(.flow)
                    .help("Zurück zur Runde")
            }
            Button { showsList.toggle() } label: {
                HStack(spacing: 6) {
                    Text(verbatim: isInRound ? "Dokument %@ von %@".localizedText("\(queue.currentIndex + 1)", "\(queue.documentIDs.count)") : "Nicht in dieser Runde".localizedText())
                        .flowFont(.callout, weight: .semibold, monospacedDigit: true)
                        .fixedSize()
                    Text(verbatim: "· \(queue.title)").flowFont(.callout).lineLimit(1).truncationMode(.tail)
                    if isInRound, !chapter(queue).isEmpty { Text(verbatim: chapter(queue)).flowFont(.callout, monospacedDigit: true).fixedSize() }
                    Text(verbatim: "(\("%@ / %@ gelernt".localizedText("\(learned)", "\(queue.documentIDs.count)")))")
                        .flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
                    Image(systemName: "chevron.down").flowFont(size: 8.5, weight: .bold).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(minWidth: titles ? 250 : 190, idealWidth: titles ? 330 : 200, maxWidth: .infinity)
            .popover(isPresented: $showsList, arrowEdge: .bottom) {
                StudyQueueList(vm: vm, session: session) { showsList = false }.flowThemed(vm.settings.appearance)
            }
            if isInRound {
                Button { step { $0.skip() } } label: { label("Überspringen", "forward", titles) }
                    .buttonStyle(.flow)
                    .disabled(!queue.hasNext)
                    .help("Weiter, ohne abzuhaken")
            }
            Button { vm.learnedAndNext(in: session) } label: { Label("Gelernt & Weiter", systemImage: "checkmark") }
                .buttonStyle(.flowPrimary)
                .help("Abhaken und das nächste offene Dokument öffnen (⌘↩)")
        }
    }

    private func chapter(_ queue: StudyQueueState) -> String {
        let parts = queue.currentDocumentID.map(queue.chapters) ?? []
        guard !parts.isEmpty else { return "" }
        return "S. %@".localizedText(parts.map { "\($0.lowerBound)–\($0.upperBound)" }.joined(separator: ", "))
    }

    @ViewBuilder
    private func label(_ title: String, _ symbol: String, _ showsTitle: Bool) -> some View {
        if showsTitle { Label(LocalizedStringKey(title), systemImage: symbol) } else { Image(systemName: symbol).accessibilityLabel(title.flowLocalized) }
    }

    private func step(_ move: (inout StudyQueueState) -> String?) {
        guard var queue = vm.studyQueue, move(&queue) != nil else { return }
        vm.studyQueue = queue
        vm.openQueueDocument(in: session)
    }
}

private struct StudyQueueList: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    let close: () -> Void
    @Environment(\.flowTheme) private var theme

    var body: some View {
        if let queue = vm.studyQueue {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(verbatim: queue.title).flowFont(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    FlowPicker(selection: Binding(get: { queue.ordering }, set: { order($0) }),
                               options: StudyQueueOrdering.allCases.map { FlowOption($0, $0.displayName) }, width: 170)
                }
                List {
                    ForEach(Array(queue.documentIDs.enumerated()), id: \.element) { i, id in
                        row(id, position: i, isCurrent: i == queue.currentIndex)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                    }
                    .onMove { source, destination in
                        guard let from = source.first else { return }
                        vm.studyQueue?.move(from: from, to: destination > from ? destination - 1 : destination)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(height: min(420, CGFloat(queue.documentIDs.count) * 38 + 12))
                HStack {
                    Text(flow: "Ziehen ändert die Reihenfolge").flowFont(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button("Runde beenden") {
                        close()
                        session.mode = .read
                        vm.studyQueue = nil
                    }
                    .buttonStyle(.flowCompact)
                }
            }
            .padding(14)
            .frame(width: 440)
        }
    }

    private func row(_ id: String, position: Int, isCurrent: Bool) -> some View {
        let document = vm.document(id: id)
        let progress = vm.documentProgress[id]
        return Button {
            vm.studyQueue?.select(id)
            vm.openQueueDocument(in: session)
            close()
        } label: {
            HStack(spacing: 9) {
                Text(verbatim: "\(position + 1)").flowFont(.caption, weight: .semibold, monospacedDigit: true).foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                Text(verbatim: HippoTextSanitizer.displayTitle(document?.title ?? "–")).flowFont(.callout, weight: isCurrent ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                DocumentProgressLabel(progress: progress, pageCount: document?.pageCount ?? 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(isCurrent ? theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func order(_ ordering: StudyQueueOrdering) {
        let documents = Dictionary(vm.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        vm.studyQueue?.order(by: ordering, documents: documents, progress: vm.documentProgress)
    }
}

/// "S. 12/24", "✓ Gelernt" or "↻ Wiederholen".
struct DocumentProgressLabel: View {
    let progress: DocumentProgress?
    let pageCount: Int
    var isRecording = false
    @Environment(\.flowTheme) private var theme

    var body: some View {
        let status = progress?.status ?? .unread
        HStack(spacing: 4) {
            switch status {
            case .unread:
                Text(flow: "Ungelesen").foregroundStyle(.tertiary)
            case .inProgress where !isRecording:
                Text(verbatim: "S. %@/%@".localizedText("\(progress?.lastPage ?? 1)", "\(max(pageCount, progress?.totalPages ?? 0))")).foregroundStyle(.secondary)
            default:
                Image(systemName: status.symbol)
                Text(flow: status.displayName)
            }
        }
        .flowFont(.caption2, weight: .medium, monospacedDigit: true)
        .foregroundStyle(status.isManual ? status.tint(theme.accentText) : .secondary)
        .fixedSize()
    }
}
