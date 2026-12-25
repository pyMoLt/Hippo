import AppKit
import FlowUI
import Carbon
import HippoCore
import SwiftUI

// MARK: - Carbon key mapping

extension QuickSearchShortcut {
    var carbonKeyCode: UInt32 {
        switch self {
        case .optionCommandSpace, .optionSpace, .controlSpace:
            return UInt32(kVK_Space)
        case .commandShiftH:
            return UInt32(kVK_ANSI_H)
        }
    }

    var carbonModifiers: UInt32 {
        switch self {
        case .optionCommandSpace:
            return UInt32(optionKey | cmdKey)
        case .optionSpace:
            return UInt32(optionKey)
        case .controlSpace:
            return UInt32(controlKey)
        case .commandShiftH:
            return UInt32(cmdKey | shiftKey)
        }
    }
}

// MARK: - Global Carbon Hotkey (no Accessibility permission required)

@MainActor
final class GlobalHotKeyRegistrar {
    private static let signature: OSType = 0x48495050 // 'HIPP'
    private static let hotKeyID: UInt32 = 1
    private static var activeCallback: (@MainActor () -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    func register(shortcut: QuickSearchShortcut, handler: @escaping @MainActor () -> Void) {
        unregister()
        Self.activeCallback = handler
        installHandlerIfNeeded()

        let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.carbonKeyCode,
            shortcut.carbonModifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            hotKeyRef = ref
        }
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        Self.activeCallback = nil
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return noErr }
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard err == noErr, hkID.signature == GlobalHotKeyRegistrar.signature, hkID.id == GlobalHotKeyRegistrar.hotKeyID else {
                return noErr
            }
            Task { @MainActor in
                GlobalHotKeyRegistrar.activeCallback?()
            }
            return noErr
        }
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &handlerRef
        )
        eventHandlerRef = handlerRef
    }
}

// MARK: - Floating Spotlight-style Panel

final class QuickSearchFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(content: some View) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 148),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        title = "Hippo Schnellsuche"
        setAccessibilityTitle("Hippo Schnellsuche")

        let hosting = NSHostingView(rootView: content)
        hosting.safeAreaRegions = []
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

// MARK: - Controller

@MainActor
@Observable
final class QuickSearchController {
    var query = ""
    var lastExecutedQuery = ""
    var results: [SearchResultItem] = []
    var isSearching = false
    var latencyMs: Double?
    var selectedIndex = 0
    var scrollToIndex: Int? = nil
    var isVisible = false
    var focusToken = UUID()
    var lastOpenedAt = Date.distantPast

    @ObservationIgnored private weak var vm: AppViewModel?
    @ObservationIgnored private var panel: QuickSearchFloatingPanel?
    @ObservationIgnored private var hotkey = GlobalHotKeyRegistrar()
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var pinnedForDebug = false

    static let panelWidth: CGFloat = 660

    init(vm: AppViewModel) {
        self.vm = vm
        syncHotkey()
    }

    func syncHotkey() {
        guard let vm else { return }
        if vm.settings.quickSearchEnabled {
            hotkey.register(shortcut: vm.settings.quickSearchShortcut) { [weak self] in
                self?.toggle()
            }
        } else {
            hotkey.unregister()
        }
    }

    func shutdown() {
        hotkey.unregister()
        hide()
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show(initialQuery: String? = nil, pinForDebug: Bool = false) {
        guard let vm else { return }
        pinnedForDebug = pinForDebug
        ensurePanel(vm: vm)
        if let initialQuery {
            query = initialQuery
            if !initialQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                runSearchNow()
            } else {
                clearResults()
            }
        }
        positionPanel(keepTop: false)
        installMonitors()
        lastOpenedAt = Date()
        isVisible = true
        focusToken = UUID()
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        debounceTask?.cancel()
        searchTask?.cancel()
        removeMonitors()
        pinnedForDebug = false
        isVisible = false
        panel?.orderOut(nil)
    }

    func clearResults() {
        debounceTask?.cancel()
        searchTask?.cancel()
        lastExecutedQuery = ""
        results = []
        latencyMs = nil
        selectedIndex = 0
        isSearching = false
        resizePanelToFit()
    }

    func onQueryEdited() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearResults()
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.runSearchNow()
        }
    }

    func runSearchNow() {
        guard let vm else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearResults()
            return
        }
        debounceTask?.cancel()
        searchTask?.cancel()
        isSearching = true
        let engine = vm.activeEngine
        searchTask = Task { [weak self] in
            do {
                let resp = try await vm.service.search(
                    query: trimmed,
                    scope: ScopeFilter(useUISelection: false),
                    contextChunks: 0,
                    includeFigures: true,
                    topK: 8,
                    source: "quick-search",
                    engineOverride: engine,
                    content: .all
                )
                guard !Task.isCancelled, let self else { return }
                vm.ensureTextProfiles(for: resp.results.map(\.documentID))
                self.lastExecutedQuery = trimmed
                self.results = resp.results
                self.latencyMs = resp.latencyMs
                self.selectedIndex = 0
                self.scrollToIndex = 0
                self.isSearching = false
                self.resizePanelToFit()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isSearching = false
            }
        }
    }

    func moveSelection(delta: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = max(0, min(results.count - 1, selectedIndex + delta))
        scrollToIndex = selectedIndex
    }

    func openSelectedResult() {
        guard results.indices.contains(selectedIndex) else {
            openSearchInMainWindow()
            return
        }
        openResult(results[selectedIndex])
    }

    func openResult(_ item: SearchResultItem) {
        guard let vm else { return }
        hide()
        NSApp.setActivationPolicy(vm.settings.showDockIcon ? .regular : .accessory)
        vm.openReader(result: item)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openSearchInMainWindow() {
        guard let vm else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        hide()
        if q.isEmpty {
            vm.showMainWindow()
        } else {
            vm.openSearchFromExternal(query: q, withAI: false)
        }
    }

    func openAnswerInMainWindow() {
        guard let vm else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        hide()
        vm.openSearchFromExternal(query: q, withAI: true)
    }

    // MARK: Panel geometry & lifecycle

    private func ensurePanel(vm: AppViewModel) {
        if let existing = panel {
            if let hosting = existing.contentView as? NSHostingView<AnyView> {
                hosting.rootView = AnyView(QuickSearchContentView(controller: self, vm: vm).flowThemed(vm.settings.appearance))
            }
            return
        }
        let root = AnyView(QuickSearchContentView(controller: self, vm: vm).flowThemed(vm.settings.appearance))
        let created = QuickSearchFloatingPanel(content: root)
        created.onEscape = { [weak self] in self?.hide() }
        panel = created
    }

    private var desiredPanelHeight: CGFloat {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if results.isEmpty {
            return (trimmed.isEmpty || isSearching) ? 114 : 168
        }
        let rowsHeight = min(370, CGFloat(results.count) * 74 + 12)
        return 114 + rowsHeight
    }

    private func positionPanel(keepTop: Bool) {
        guard let panel else { return }
        let targetHeight = desiredPanelHeight
        if keepTop, panel.isVisible {
            var frame = panel.frame
            let topY = frame.maxY
            frame.size = NSSize(width: Self.panelWidth, height: targetHeight)
            frame.origin.y = topY - targetHeight
            panel.setFrame(frame, display: true, animate: false)
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let topY = visible.maxY - min(180, visible.height * 0.16)
        let origin = NSPoint(
            x: round(visible.midX - Self.panelWidth / 2),
            y: round(max(visible.minY + 40, topY - targetHeight))
        )
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: Self.panelWidth, height: targetHeight)), display: true)
    }

    private func resizePanelToFit() {
        guard isVisible else { return }
        positionPanel(keepTop: true)
    }

    private func installMonitors() {
        removeMonitors()
        if let panel {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.pinnedForDebug else { return }
                    self.hide()
                }
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.panel?.isKeyWindow == true else { return event }
            switch event.keyCode {
            case 53: // Escape
                self.hide()
                return nil
            case 125: // Down arrow
                self.moveSelection(delta: 1)
                return nil
            case 126: // Up arrow
                self.moveSelection(delta: -1)
                return nil
            case 36, 76: // Return / Keypad Enter
                if event.modifierFlags.contains(.command) {
                    self.openAnswerInMainWindow()
                    return nil
                }
                let trimmed = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed == self.lastExecutedQuery, !self.results.isEmpty {
                    self.openSelectedResult()
                    return nil
                }
                self.runSearchNow()
                return nil
            default:
                return event
            }
        }
    }

    private func removeMonitors() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        if let o = resignObserver {
            NotificationCenter.default.removeObserver(o)
            resignObserver = nil
        }
    }
}

// MARK: - SwiftUI Content

private struct QuickSearchContentView: View {
    @Bindable var controller: QuickSearchController
    @Bindable var vm: AppViewModel
    @FocusState private var isFieldFocused: Bool
    @State private var hoveredIndex: Int?
    @Environment(\.flowTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    private var hasQuery: Bool {
        !controller.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.35)
            bodyArea
            Divider().opacity(0.35)
            footerBar
        }
        .frame(width: QuickSearchController.panelWidth)
        .frame(maxHeight: .infinity)
        .background(
            (scheme == .dark
                ? Color(red: 0.11, green: 0.115, blue: 0.135).opacity(0.90)
                : Color(red: 0.975, green: 0.977, blue: 0.985).opacity(0.92)),
            in: shape
        )
        .flowSurface(shape)
        .clipShape(shape)
        .onAppear { isFieldFocused = true }
        .onChange(of: controller.focusToken) { _, _ in
            DispatchQueue.main.async { isFieldFocused = true }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            ZStack {
                if controller.isSearching {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(theme.accentText)
                }
            }
            .frame(width: 22, height: 22)

            TextField(vm.searchPlaceholder, text: $controller.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17 * theme.textScale, weight: .regular))
                .focused($isFieldFocused)
                .onChange(of: controller.query) { _, _ in
                    controller.onQueryEdited()
                }
                .onSubmit {
                    if !controller.results.isEmpty && controller.query.trimmingCharacters(in: .whitespacesAndNewlines) == controller.lastExecutedQuery {
                        controller.openSelectedResult()
                    } else {
                        controller.runSearchNow()
                    }
                }

            if hasQuery {
                Button {
                    controller.query = ""
                    controller.clearResults()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Suche leeren")
            }

            Text(vm.settings.quickSearchShortcut.shortBadge)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }

    @ViewBuilder
    private var bodyArea: some View {
        if !controller.results.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(controller.results.enumerated()), id: \.element.id) { index, item in
                            QuickSearchResultRow(
                                item: item,
                                snippet: vm.displayText(item.matchedContent, documentID: item.documentID, page: item.pageNumber),
                                isSelected: index == controller.selectedIndex,
                                isHovered: hoveredIndex == index
                            )
                            .id(index)
                            .onTapGesture {
                                controller.openResult(item)
                            }
                            .onHover { hovering in
                                hoveredIndex = hovering ? index : (hoveredIndex == index ? nil : hoveredIndex)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .scrollContentBackground(.hidden)
                .onChange(of: controller.scrollToIndex) { _, idx in
                    guard let idx else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(idx, anchor: idx == 0 ? .top : .center)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        } else if hasQuery && !controller.isSearching {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                Text(flow: "Keine passenden Treffer in der Bibliothek.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .frame(maxHeight: .infinity)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                HippoPrismSymbol(size: 16)
                if !controller.results.isEmpty {
                    let dur = HippoFormat.duration(ms: controller.latencyMs ?? 0)
                    Text(String(format: "%@ Treffer · %@".flowLocalized, controller.results.count.formatted(), dur))
                        .flowFont(.caption, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                } else {
                    Text(String(format: "%@ Dokumente".flowLocalized, vm.documents.count.formatted()))
                        .flowFont(.caption, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button {
                controller.openSearchInMainWindow()
            } label: {
                Text(flow: "In Hippo öffnen")
            }
            .buttonStyle(.flow)
            .disabled(!hasQuery)

            Button {
                controller.openAnswerInMainWindow()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                    Text(flow: "Antwort öffnen")
                    Text("⌘↩")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .opacity(0.8)
                }
            }
            .buttonStyle(.flowPrimary)
            .disabled(!hasQuery)
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }
}

private struct QuickSearchResultRow: View {
    let item: SearchResultItem
    let snippet: String
    let isSelected: Bool
    var isHovered: Bool = false
    @Environment(\.flowTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    private var isRecording: Bool { DocumentFormats.isAudioOrVideo(item.documentPath) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            Text("#\(item.rank)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? .white : theme.accentText)
                .frame(width: 26, height: 22)
                .background(
                    isSelected ? theme.accent : theme.accent.opacity(scheme == .dark ? 0.20 : 0.12),
                    in: Capsule()
                )
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(HippoTextSanitizer.displayTitle(item.documentTitle))
                        .flowFont(.callout, weight: .semibold)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if isRecording {
                        HStack(spacing: 3) {
                            Image(systemName: "waveform")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(item.breadcrumb.isEmpty ? "Aufnahme".flowLocalized : item.breadcrumb)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        }
                        .foregroundStyle(theme.accentText)
                    } else {
                        Text("\(item.collectionName) · " + HippoFormat.page(item.pageNumber))
                            .flowFont(.caption, monospacedDigit: true)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if item.isFigure {
                        Image(systemName: "photo")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.accentText)
                    }
                }
                Text(snippet.replacingOccurrences(of: "\n", with: " "))
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected
                ? theme.accent.opacity(scheme == .dark ? 0.18 : 0.10)
                : (isHovered ? Color.primary.opacity(scheme == .dark ? 0.06 : 0.04) : Color.clear),
            in: shape
        )
        .overlay(
            shape.strokeBorder(
                isSelected ? theme.accent.opacity(0.35) : Color.clear,
                lineWidth: 0.75
            )
        )
        .contentShape(shape)
    }
}
