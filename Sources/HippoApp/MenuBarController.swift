import AppKit
import FlowUI
import HippoCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Drag-capable NSStatusItem controller

/// Manages the macOS menu bar icon and its Flow-styled popover.
/// Supports dropping files/folders directly onto the menu bar icon and displays live indexing progress beside the mark.
@MainActor
final class MenuBarController: NSObject {
    private weak var vm: AppViewModel?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var dropView: StatusItemDropTargetView?

    init(vm: AppViewModel) {
        self.vm = vm
        super.init()
        syncVisibility()
    }

    func syncVisibility() {
        guard let vm else { return }
        if vm.settings.showMenuBarItem {
            installStatusItemIfNeeded()
            updateIcon()
        } else {
            removeStatusItem()
        }
    }

    func updateIcon() {
        guard let vm, let button = statusItem?.button else { return }
        button.image = HippoMark.menuBarImage(active: vm.isDaemonActive)
        let total = vm.importer.jobs.count
        let done = vm.importer.jobs.filter {
            if case .done = $0.state { return true }
            if case .failed = $0.state { return true }
            return false
        }.count
        if vm.isIndexing && total > 0 {
            button.imagePosition = .imageLeading
            button.title = " \(min(done + 1, total))/\(total)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        } else {
            button.imagePosition = .imageOnly
            button.title = ""
        }
        button.toolTip = "Hippo – klicken für Schnellzugriff oder Dateien zum Importieren hierher ziehen".flowLocalized
    }

    func togglePopover() {
        if popover?.isShown == true {
            closePopover()
        } else {
            openPopover()
        }
    }

    func openPopover(pinForDebug: Bool = false) {
        guard let vm else { return }
        let wasMissing = (statusItem == nil)
        installStatusItemIfNeeded()
        let showNow = { [weak self] in
            guard let self, let vm = self.vm, let button = self.statusItem?.button else { return }
            // Always a new popover: replacing the contents of one that is open or still closing overflows the stack in AppKit.
            guard self.popover?.isShown != true else { return }
            let pop = self.makePopover()
            pop.behavior = pinForDebug ? .applicationDefined : .transient
            let root = MenuBarContent(vm: vm, onClose: { [weak self] in self?.closePopover() })
                .flowThemed(vm.settings.appearance)
            let hosting = NSHostingController(rootView: root)
            hosting.sizingOptions = [.preferredContentSize]
            hosting.safeAreaRegions = []
            pop.contentViewController = hosting
            self.popover = pop
            NSApp.activate(ignoringOtherApps: true)
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            pop.contentViewController?.view.window?.makeKey()
        }
        if wasMissing {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: showNow)
        } else {
            showNow()
        }
    }

    func closePopover() {
        popover?.performClose(nil)
    }

    func shutdown() {
        closePopover()
        removeStatusItem()
    }

    private func makePopover() -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        return pop
    }

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageOnly
            let overlay = StatusItemDropTargetView(frame: button.bounds)
            overlay.autoresizingMask = [.width, .height]
            overlay.onClick = { [weak self] in self?.togglePopover() }
            overlay.onHighlight = { [weak button] active in
                button?.highlight(active)
            }
            overlay.onDropURLs = { [weak self] urls in
                guard let self, let vm = self.vm, !urls.isEmpty else { return }
                self.closePopover()
                NSApp.setActivationPolicy(vm.settings.showDockIcon ? .regular : .accessory)
                vm.showMainWindow()
                vm.beginImport(urls)
            }
            button.addSubview(overlay)
            dropView = overlay
        }
        statusItem = item
        updateIcon()
    }

    private func removeStatusItem() {
        closePopover()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            dropView = nil
        }
    }
}

/// Transparent overlay on `NSStatusBarButton` that handles file/folder drags onto the menu bar icon
/// while forwarding normal clicks to open the popover.
final class StatusItemDropTargetView: NSView {
    var onClick: (() -> Void)?
    var onHighlight: ((Bool) -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = droppedFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        onHighlight?(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onHighlight?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onHighlight?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHighlight?(false)
        return drop(from: sender.draggingPasteboard)
    }

    func drop(from pasteboard: NSPasteboard) -> Bool {
        let urls = droppedFileURLs(from: pasteboard)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }

    private func droppedFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let classes: [AnyClass] = [NSURL.self]
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let raw = (pasteboard.readObjects(forClasses: classes, options: options) as? [URL]) ?? []
        return raw.filter { url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
            if isDir.boolValue { return true }
            return DocumentFormats.isSupported(url)
        }
    }
}

// MARK: - Redesigned Flow Menu Bar Popover (zero clipping)

struct MenuBarContent: View {
    @Bindable var vm: AppViewModel
    var onClose: (() -> Void)? = nil
    @State private var isDropTargeted = false
    @Environment(\.flowTheme) private var theme

    private var activeServer: LLMServerProfile? {
        guard !AnswerProviderID.isBuiltIn(vm.settings.provider(for: .answers)) else { return nil }
        return vm.settings.activeLLMProfile
    }

    private var activeServerPing: LLMPingResult? {
        activeServer.flatMap { vm.profilePings[$0.id] }
    }

    private var activeServerChatModels: [DiscoveredLLMModel] {
        (activeServerPing?.models ?? []).filter(\.isChatModel)
    }

    private var currentEnergyMode: HippoEnergyMode {
        let raw = HippoEnergyMode.from(vm.settings) ?? vm.settings.energyMode
        if !vm.hasInternalBattery && raw == .auto {
            switch vm.settings.throttlingMode {
            case .ecoSilent: return .saver
            case .balanced: return .balanced
            case .turbo: return .maximum
            }
        }
        return raw
    }

    private var activePowerGuardBadge: (label: String, isCaution: Bool)? {
        let telemetry = PowerBudgetController.shared.currentTelemetry()
        if telemetry.isUnderMemoryPressure {
            return ("RAM-Bremse".flowLocalized, true)
        }
        if vm.hasInternalBattery {
            let cap = vm.isOnBattery ? vm.settings.batteryWattCap : vm.settings.acWattCap
            if cap > 0 {
                return (String(format: "Limit %d W".flowLocalized, cap), vm.isOnBattery)
            }
        } else if vm.settings.desktopLoadBudget != .full {
            return (vm.settings.desktopLoadBudget.shortBadge.flowLocalized, false)
        }
        return nil
    }

    private var formattedChunks: String {
        let n = vm.totalChunkCount
        if n >= 1000 {
            return String(format: "%.1fk", Double(n) / 1000.0)
        }
        return "\(n)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            if vm.isIndexing {
                indexingCard
            }
            aiEndpointCard
            agentsAndRuntimeCard
            footerRow
        }
        .padding(14)
        .frame(width: 360)
        .background(FlowBackdrop(variant: vm.isIndexing ? 2 : (vm.isDaemonActive ? 1 : 0)))
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(4)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    // MARK: 1. Header

    private var headerRow: some View {
        HStack(spacing: 8) {
            HippoPrismSymbol(size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Hippo")
                    .flowFont(.headline, weight: .semibold)
                Text(String(format: "%ld Dok. · %@ Abschnitte".flowLocalized, vm.documents.count, formattedChunks))
                    .flowFont(.caption, monospacedDigit: true)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button {
                onClose?()
                vm.openQuickSearch()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                    Text(vm.settings.quickSearchShortcut.shortBadge)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                }
            }
            .buttonStyle(.flowCompact)
            .help("Schnellsuche öffnen".flowLocalized)

            Button {
                onClose?()
                vm.showMainWindow()
                vm.importViaPanel()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.flowCompact)
            .help("Dokumente oder Aufnahmen importieren …".flowLocalized)
            .accessibilityLabel("Importieren")
        }
    }

    // MARK: 2. Live Indexing Queue (0 px when idle)

    private var indexingCard: some View {
        let jobs = vm.importer.jobs
        let total = max(1, jobs.count)
        let finished = jobs.filter {
            if case .done = $0.state { return true }
            if case .failed = $0.state { return true }
            return false
        }.count
        let current = jobs.first(where: {
            if case .running = $0.state { return true }
            return false
        })
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.accentText)
                Text(current?.title ?? "Indizierung läuft …".flowLocalized)
                    .flowFont(.caption, weight: .semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(min(finished + 1, total))/\(total)")
                    .flowFont(.caption2, monospacedDigit: true)
                    .foregroundStyle(.secondary)
                Button {
                    if vm.importer.isPaused { vm.importer.resume() } else { vm.importer.pause() }
                } label: {
                    Image(systemName: vm.importer.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10))
                }
                .buttonStyle(.flowCompact)
                .help(vm.importer.isPaused ? "Fortsetzen".flowLocalized : "Pausieren".flowLocalized)
            }
            ProgressView(value: Double(finished), total: Double(total))
                .progressViewStyle(.linear)
                .tint(theme.accent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .flowCard(highlighted: true)
    }

    // MARK: 3. AI Answers & Endpoint Dropdown

    private var aiEndpointCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(flow: "KI-Antwort bei Suche")
                    .flowFont(.callout, weight: .medium)
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { vm.settings.enableAISynthesis }, set: { vm.setAIEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Theme.accent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider().opacity(0.4).padding(.leading, 12)

            // Provider dropdown + live ping button
            HStack(spacing: 6) {
                Menu {
                    ForEach(vm.settings.llmProfiles) { profile in
                        let ping = vm.profilePings[profile.id]
                        let isSelected = vm.activeAnswerProviderID == profile.id
                        Button {
                            vm.activateProfile(profile.id)
                        } label: {
                            HStack {
                                Image(systemName: profile.isRemote ? "network" : "desktopcomputer")
                                Text(verbatim: endpointMenuTitle(profile: profile, ping: ping))
                                if isSelected {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    Divider()

                    Button {
                        vm.useAppleForAnswers(AnswerProviderID.appleOnDevice)
                    } label: {
                        HStack {
                            Image(systemName: "apple.logo")
                            Text(flow: "Apple (auf dem Mac)")
                            if vm.activeAnswerProviderID == AnswerProviderID.appleOnDevice {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    if vm.settings.allowPrivateCloudCompute {
                        Button {
                            vm.useAppleForAnswers(AnswerProviderID.applePrivateCloud)
                        } label: {
                            HStack {
                                Image(systemName: "icloud")
                                Text(flow: "Private Cloud Compute")
                                if vm.activeAnswerProviderID == AnswerProviderID.applePrivateCloud {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    if vm.settings.allowCoreAILLM {
                        Button {
                            vm.useCoreAIForAnswers()
                        } label: {
                            HStack {
                                Image(systemName: "cpu")
                                Text(flow: "Neural Engine (Core AI)")
                                if vm.activeAnswerProviderID == AnswerProviderID.coreAINeuralEngine {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    Divider()

                    Button {
                        Task { await vm.pingAllProfiles() }
                    } label: {
                        Label("Verbindungen prüfen".flowLocalized, systemImage: "dot.radiowaves.left.and.right")
                    }

                    Button {
                        onClose?()
                        vm.openSettings(.answers)
                    } label: {
                        Label("Endpunkte verwalten …".flowLocalized, systemImage: "slider.horizontal.3")
                    }
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(providerStatusColor)
                            .frame(width: 7, height: 7)
                        Image(systemName: providerSymbol)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(verbatim: vm.activeAnswerProviderLabel)
                            .flowFont(.callout, weight: .medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)

                Button {
                    Task { await vm.pingAllProfiles() }
                } label: {
                    if !vm.pingingProfiles.isEmpty {
                        ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(.flowCompact)
                .help("Verbindungen prüfen".flowLocalized)
                .accessibilityLabel("Verbindungen prüfen")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Active model row + quick model switch & unload (only for server endpoints)
            if let server = activeServer {
                Divider().opacity(0.4).padding(.leading, 12)
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if activeServerChatModels.count > 1 {
                        Menu {
                            ForEach(activeServerChatModels) { m in
                                MenuChoice(m.displayLabel, isOn: m.id == server.model) { vm.selectModel(m.id) }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: server.model.isEmpty ? "Modell wählen".flowLocalized : server.model)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                    } else {
                        Text(verbatim: server.model.isEmpty ? "Kein Modell gewählt".flowLocalized : server.model)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if let ping = activeServerPing, ping.ok {
                        Text(HippoFormat.duration(ms: ping.latencyMs))
                            .flowFont(.caption2, monospacedDigit: true)
                            .foregroundStyle(.tertiary)
                    }
                    if server.supportsUnload && !server.model.isEmpty {
                        Button {
                            vm.unloadActiveModel()
                        } label: {
                            Image(systemName: "eject")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(.flowQuiet)
                        .help("Sprachmodell aus Speicher entladen".flowLocalized)
                        .accessibilityLabel("Sprachmodell aus Speicher entladen")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .flowCard()
    }

    // MARK: 4. Agents, Runtime Metrics & Energy Mode

    private var agentsAndRuntimeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(vm.isDaemonActive ? Theme.success : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(flow: "Agenten-Zugriff")
                        .flowFont(.callout, weight: .medium)
                    Text(agentStatusSubtitle)
                        .flowFont(.caption)
                        .foregroundStyle(vm.isDaemonActive ? Theme.success : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { vm.settings.agentAccessEnabled }, set: { vm.setAgentAccess($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Theme.accent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider().opacity(0.4).padding(.leading, 12)

            // Search engine & RAM metrics + free memory button
            HStack(spacing: 6) {
                Image(systemName: "memorychip")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(runtimeMetricsLine)
                    .flowFont(.caption, monospacedDigit: true)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button {
                    vm.unloadSearchMemory()
                } label: {
                    Image(systemName: "eject")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.flowQuiet)
                .help("Suchspeicher freigeben".flowLocalized)
                .accessibilityLabel("Suchspeicher freigeben")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().opacity(0.4).padding(.leading, 12)

            // Energy mode quick selector + live power source / active Watt-cap badge
            HStack(spacing: 6) {
                Image(systemName: !vm.hasInternalBattery ? "desktopcomputer" : (vm.isOnBattery ? "battery.75percent" : "powerplug"))
                    .font(.system(size: 11))
                    .foregroundStyle(vm.isOnBattery ? Theme.warning : .secondary)
                Text(flow: "Energiemodus")
                    .flowFont(.caption, weight: .medium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let badge = activePowerGuardBadge {
                    Badge(text: badge.label, style: badge.isCaution ? .caution : .neutral)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 6)
                Menu {
                    ForEach(HippoEnergyMode.availableCases(hasInternalBattery: vm.hasInternalBattery)) { mode in
                        Button {
                            var s = vm.settings
                            mode.apply(to: &s)
                            vm.settings = s
                        } label: {
                            HStack {
                                Image(systemName: mode.symbol)
                                Text(flow: mode.displayName)
                                if mode == currentEnergyMode {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: currentEnergyMode.symbol)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.accentText)
                        Text(flow: currentEnergyMode.displayName)
                            .flowFont(.caption, weight: .medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .flowCard()
    }

    // MARK: 5. Equal-height Footer

    private var footerRow: some View {
        HStack(spacing: 8) {
            Button {
                onClose?()
                NSApp.setActivationPolicy(vm.settings.showDockIcon ? .regular : .accessory)
                vm.showMainWindow()
            } label: {
                Text(flow: "Fenster öffnen")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.flowPrimary)

            Button {
                onClose?()
                vm.openSettings(.general)
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.flow)
            .help("Einstellungen".flowLocalized)
            .accessibilityLabel("Einstellungen")

            Button {
                vm.shutdownAndResetOnExit()
                NSApp.terminate(nil)
            } label: {
                Text(flow: "Beenden")
            }
            .buttonStyle(.flow)
        }
    }

    // MARK: Helpers

    private var providerSymbol: String {
        let id = vm.settings.provider(for: .answers)
        if id == AnswerProviderID.appleOnDevice { return "apple.logo" }
        if id == AnswerProviderID.applePrivateCloud { return "icloud" }
        if id == AnswerProviderID.coreAINeuralEngine { return "cpu" }
        return activeServer?.isRemote == true ? "network" : "desktopcomputer"
    }

    private var providerStatusColor: Color {
        let id = vm.settings.provider(for: .answers)
        if AnswerProviderID.isCoreAI(id) {
            return vm.coreAIStatus().available ? Theme.success : Theme.warning
        }
        if AnswerProviderID.isApple(id) {
            return vm.appleStatus(privateCloud: id == AnswerProviderID.applePrivateCloud).available ? Theme.success : Theme.warning
        }
        guard let ping = activeServerPing else { return Color.secondary.opacity(0.55) }
        return ping.ok ? Theme.success : Color.red
    }

    private func endpointMenuTitle(profile: LLMServerProfile, ping: LLMPingResult?) -> String {
        var parts = [profile.displayTitle]
        if let ping {
            parts.append(ping.ok ? "● \(HippoFormat.duration(ms: ping.latencyMs))" : "○ Offline")
        }
        return parts.joined(separator: "  ")
    }

    private var agentStatusSubtitle: String {
        guard vm.isDaemonActive else { return "CLI & MCP sind gesperrt".flowLocalized }
        if vm.settings.shareSelectionWithAgents && vm.hasSelection {
            return String(format: "Aktiv · %@".flowLocalized, vm.scopeSummary)
        }
        return "CLI & MCP aktiv · Ganze Bibliothek".flowLocalized
    }

    private var runtimeMetricsLine: String {
        var parts = [vm.activeSearchModelName]
        if let reranker = vm.activeRerankerName {
            let short = reranker
                .replacingOccurrences(of: " Reranker", with: "")
                .replacingOccurrences(of: " v2-M3", with: "")
            parts.append(short)
        }
        parts.append("\(Int(vm.memoryUsageMB)) MB")
        return parts.joined(separator: " · ")
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let collector = DroppedURLCollector()
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL {
                    collector.append(url)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collector.all()
            guard !urls.isEmpty else { return }
            onClose?()
            vm.showMainWindow()
            vm.beginImport(urls)
        }
        return true
    }
}

private final class DroppedURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.withLock { urls.append(url) }
    }

    func all() -> [URL] {
        lock.withLock { urls }
    }
}
