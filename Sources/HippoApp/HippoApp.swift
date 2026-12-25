import SwiftUI
import FlowUI
import AppKit
import HippoCore
import HippoEmbedders
import HippoVision
import HippoIPC

@MainActor
final class HippoServicesProvider: NSObject {
    @objc func searchFromService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let text = extractText(from: pboard) else {
            error.pointee = "Kein Text ausgewählt." as NSString
            return
        }
        Task { @MainActor in
            AppViewModel.shared?.openSearchFromExternal(query: text, withAI: false)
        }
    }

    @objc func askFromService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let text = extractText(from: pboard) else {
            error.pointee = "Kein Text ausgewählt." as NSString
            return
        }
        Task { @MainActor in
            AppViewModel.shared?.openSearchFromExternal(query: text, withAI: true)
        }
    }

    private func extractText(from pboard: NSPasteboard) -> String? {
        guard let raw = pboard.string(forType: .string) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

@MainActor
final class HippoAppDelegate: NSObject, NSApplicationDelegate {
    private var signalSources: [DispatchSourceSignal] = []
    private var sheetObserver: (any NSObjectProtocol)?
    private let servicesProvider = HippoServicesProvider()
    private static var pendingOpenURLs: [URL] = []

    static func drainPendingURLs(into vm: AppViewModel) {
        guard !pendingOpenURLs.isEmpty else { return }
        let urls = pendingOpenURLs
        pendingOpenURLs.removeAll()
        let fileURLs = urls.filter(\.isFileURL)
        if !fileURLs.isEmpty {
            vm.showMainWindow()
            vm.beginImport(fileURLs)
        }
        for url in urls where !url.isFileURL {
            vm.handleOpenURL(url)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A small dialog must not keep the app from quitting, or the Mac from logging out.
        sheetObserver = NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                window?.attachedSheet?.preventsApplicationTerminationWhenModal = false
                DispatchQueue.main.async { window?.attachedSheet?.preventsApplicationTerminationWhenModal = false }
            }
        }
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                AppViewModel.shared?.shutdownAndResetOnExit()
                NSApplication.shared.terminate(nil)
            }
            src.resume()
            signalSources.append(src)
        }

        let settings = HippoSettingsManager.shared.settings
        NSApp.setActivationPolicy(settings.showDockIcon ? .regular : .accessory)
        FlowAppearance.apply(settings.appearance.colorScheme)
        NSApp.servicesProvider = servicesProvider
        NSUpdateDynamicServices()
        FlowScrollChaining.install()
        AppViewModel.shared?.startSystemIntegrations()
        if let vm = AppViewModel.shared {
            Self.drainPendingURLs(into: vm)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let vm = AppViewModel.shared {
            let fileURLs = urls.filter(\.isFileURL)
            if !fileURLs.isEmpty {
                vm.showMainWindow()
                vm.beginImport(fileURLs)
            }
            for url in urls where !url.isFileURL {
                vm.handleOpenURL(url)
            }
        } else {
            Self.pendingOpenURLs.append(contentsOf: urls)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppViewModel.shared?.shutdownAndResetOnExit()
        // Everything is saved. Without this, exit() would take the C++ libraries apart while text recognition or a model may
        // still be running on another thread, and the app would crash at the very end.
        atexit { _exit(0) }
    }
}

@main
struct HippoMainApp: App {
    @NSApplicationDelegateAdaptor(HippoAppDelegate.self) private var appDelegate
    @State private var vm = AppViewModel()

    var body: some Scene {
        WindowGroup("Hippo", id: "main") {
            MainWorkspaceView(vm: vm)
                .id(vm.settings.appearance.accent)
                .onOpenURL { url in vm.handleOpenURL(url) }
        }
        .handlesExternalEvents(matching: ["main"])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            HippoCommands(vm: vm)
            CommandGroup(replacing: .appSettings) {
                Button("Einstellungen …") { vm.openSettings(.general) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }

        WindowGroup("Reader", id: "reader", for: UUID.self) { $sessionID in
            ReaderWindowView(vm: vm, sessionID: sessionID)
                .flowThemed(vm.settings.appearance)
        }
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .defaultSize(width: 1180, height: 860)
    }
}

// MARK: - Menu commands

struct HippoCommands: Commands {
    @Bindable var vm: AppViewModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Dokumente oder Aufnahmen importieren …") { vm.importViaPanel() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Schnellsuche öffnen") { vm.openQuickSearch() }
                .keyboardShortcut("f", modifiers: [.command, .option])
        }
        CommandMenu("Ansicht") {
            Button(WorkspaceTab.ask.title) { vm.activeTab = .ask }.keyboardShortcut("1", modifiers: .command)
            Button(WorkspaceTab.reader.title) { vm.activeTab = .reader }.keyboardShortcut("2", modifiers: .command)
            Button(WorkspaceTab.create.title.flowLocalized) { vm.activeTab = .create }.keyboardShortcut("3", modifiers: .command)
            Button("Bibliothek") { vm.activeTab = .library }.keyboardShortcut("4", modifiers: .command)
            Button("Agenten") { vm.activeTab = .agents }.keyboardShortcut("5", modifiers: .command)
            Divider()
            Button(vm.sidebarVisible ? "Seitenleiste ausblenden" : "Seitenleiste einblenden") {
                vm.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Button(vm.settings.enableAISynthesis ? "KI-Antwort ausschalten" : "KI-Antwort einschalten") {
                vm.setAIEnabled(!vm.settings.enableAISynthesis)
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            Button(vm.settings.agentAccessEnabled ? "Agenten-Zugriff sperren" : "Agenten-Zugriff erlauben") {
                vm.setAgentAccess(!vm.settings.agentAccessEnabled)
            }
        }
        CommandGroup(replacing: .help) {
            Button("Ersteinrichtungs-Assistent …") {
                vm.showSetupAssistant = true
            }
        }
    }
}

// MARK: - Brand mark

/// Hippo's mark (see `HippoMark`) in the accent gradient: logo in the window, setup assistant and empty states.
struct HippoPrismSymbol: View {
    var size: CGFloat = 22

    var body: some View {
        HippoMarkShape(detailed: size >= 24)
            .fill(LinearGradient(colors: [Theme.accent2, Theme.accent], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .accessibilityLabel("Hippo")
    }
}

struct HippoMarkShape: Shape {
    var detailed = true
    func path(in rect: CGRect) -> Path { Path(HippoMark.path(in: rect, detailed: detailed)) }
}

extension HippoMark {
    /// Template image for the menu bar: filled while agents may connect, outlined otherwise.
    @MainActor static func menuBarImage(active: Bool, pointSize: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let mark = HippoMark.path(in: rect.insetBy(dx: 0.5, dy: 0.5), detailed: false)
            ctx.addPath(mark)
            ctx.setFillColor(NSColor.black.cgColor)
            if active {
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(NSColor.black.cgColor)
                ctx.setLineWidth(1.3)
                ctx.strokePath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Hippo"
        return image
    }
}

// MARK: - Main window

struct AgentAccessToolbarButton: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        Button {
            vm.setAgentAccess(!vm.settings.agentAccessEnabled)
            vm.showToast(vm.settings.agentAccessEnabled ? "Agenten-Zugriff aktiviert" : "Agenten-Zugriff gesperrt")
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(vm.isDaemonActive ? Theme.success : Color.secondary.opacity(0.6))
                    .frame(width: 7, height: 7)
                    .shadow(color: vm.isDaemonActive ? Theme.success : .clear, radius: 3)
                ViewThatFits(in: .horizontal) {
                    Text(vm.isDaemonActive ? "Agenten an" : "Agenten aus")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(vm.isDaemonActive ? "an" : "aus")
                        .font(.system(size: 11.5, weight: .semibold))
                }
            }
            .padding(.horizontal, 3)
        }
        .help("CLI- & MCP-Zugriff für KI-Agenten ein-/ausschalten (\(HippoPaths.socketPath))")
    }
}
