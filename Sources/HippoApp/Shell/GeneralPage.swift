import AppKit
import FlowUI
import HippoCore
import SwiftUI

/// Settings → General in the Flow layout: interface language as large cards, then app icons, content languages,
/// agent access; storage location and the setup assistant under "Advanced".
struct GeneralPage: View {
    @Bindable var vm: AppViewModel
    @State private var storageSize = "…"
    @State private var cleanupResult: ArtifactSweepResult?
    @Environment(\.flowTheme) private var theme

    private var actionWidth: CGFloat { 148 * max(1, theme.textScale) }

    private var languageNeedsRestart: Bool {
        let active = vm.activeInterfaceLanguageCode.hasPrefix("en") ? "en" : "de"
        switch vm.settings.interfaceLanguage {
        case .system:
            let globalLangs = CFPreferencesCopyValue(
                "AppleLanguages" as CFString,
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            ) as? [String]
            let first = globalLangs?.first ?? Locale.preferredLanguages.first ?? "de"
            let system = first.hasPrefix("en") ? "en" : "de"
            return system != active
        case .german: return active != "de"
        case .english: return active != "en"
        }
    }

    var body: some View {
        SettingsFlowPage(page: .general) {
            FlowGroup("Sprache", footer: "Die Suche ist mehrsprachig: Eine deutsche Frage findet auch englische Stellen und umgekehrt. Die Dokumentsprache steuert die Regeln drumherum – Fragen-Erkennung, Nachsortierung, Folgefragen und Abbildungsbeschriftungen.") {
                FlowPicker(selection: $vm.settings.interfaceLanguage, options: [
                    FlowOption(.system, "Systemsprache (macOS)", systemImage: "globe"),
                    FlowOption(.german, "Deutsch", systemImage: "character.bubble"),
                    FlowOption(.english, "English", systemImage: "textformat.abc"),
                ])
                .flowRow("Oberflächensprache", caption: "Folgt standardmäßig automatisch deiner macOS-Systemsprache")
                if languageNeedsRestart {
                    FlowRow("Neustart erforderlich", caption: "Die Sprache wird nach einem Neustart übernommen.", systemImage: "arrow.clockwise.circle") {
                        Button("Jetzt neu starten") { vm.relaunch() }
                            .buttonStyle(.flowPrimary)
                    }
                }
                FlowPicker(selection: $vm.settings.contentLanguage,
                           options: ContentLanguage.allCases.map { FlowOption($0, $0.displayName) })
                    .flowRow("Sprache der Dokumente", caption: "Bei gemischten Bibliotheken „gemischt“ wählen")
                FlowPicker(selection: $vm.settings.answerLanguage,
                           options: AnswerLanguage.allCases.map { FlowOption($0, $0.displayName) })
                    .flowRow("Sprache der KI-Antworten")
            }

            FlowGroup("App", footer: "Mindestens eines der beiden Symbole bleibt sichtbar, damit Hippo erreichbar ist.") {
                Toggle(isOn: $vm.settings.showDockIcon) {
                    FlowLabel("Symbol im Dock")
                }
                .disabled(!vm.settings.showMenuBarItem)
                Toggle(isOn: $vm.settings.showMenuBarItem) {
                    FlowLabel("Symbol in der Menüleiste", caption: "Schnellzugriff, Agenten-Schalter und Dateien zum Importieren darauf ziehen")
                }
                .disabled(!vm.settings.showDockIcon)
            }

            FlowGroup(
                "Systemintegration",
                footer: "Ebenfalls aktiv: „In Hippo suchen“ & „Hippo fragen“ im macOS-Dienste-Menü, Kurzbefehle (App Intents) und das URL-Schema hippo://search?q=…"
            ) {
                Toggle(isOn: $vm.settings.quickSearchEnabled) {
                    FlowLabel("Globale Schnellsuche", caption: "Schwebendes Suchfeld aus jeder App per Kurzbefehl öffnen")
                }
                if vm.settings.quickSearchEnabled {
                    FlowPicker(
                        selection: $vm.settings.quickSearchShortcut,
                        options: QuickSearchShortcut.allCases.map { FlowOption($0, $0.displayName) }
                    )
                    .flowRow("Kurzbefehl", caption: "Funktioniert ohne Bedienungshilfen-Berechtigung")
                }
                FlowRow("Schnellsuche testen", caption: "Zeigt Treffer direkt im Glas-Panel und öffnet auf Wunsch die KI-Antwort") {
                    Button { vm.openQuickSearch() } label: {
                        Text(flow: "Öffnen").frame(width: actionWidth)
                    }
                    .buttonStyle(.flowCompact)
                }
            }

            FlowGroup("KI-Agenten (CLI & MCP)", footer: "CLI und MCP funktionieren nur, solange Hippo läuft und der Zugriff aktiv ist. Beenden der App sperrt den Zugriff vollständig.") {
                Toggle(isOn: Binding(get: { vm.settings.agentAccessEnabled }, set: { vm.setAgentAccess($0) })) {
                    FlowLabel("Agenten-Zugriff aktiv", caption: "Socket %@".localizedText(HippoPaths.socketPath))
                }
                Toggle(isOn: $vm.settings.shareSelectionWithAgents) {
                    FlowLabel("Auswahl der Seitenleiste für Agenten verwenden", caption: "Agenten suchen nur in den markierten Sammlungen")
                }
            }

            FlowGroup("Speicher & Verlauf", footer: "Angepinntes, aktive Lernpläne, FSRS-5-Karteikarten und Reader-Markierungen werden niemals automatisch archiviert oder gelöscht.") {
                FlowPicker(selection: $vm.settings.artifactAutoArchiveDays, options: Self.archiveOptions)
                    .flowRow("Automatisch archivieren nach", caption: "Artefakte und Chats, die so lange nicht benutzt wurden")
                FlowPicker(selection: $vm.settings.artifactAutoDeleteDays, options: Self.deleteOptions)
                    .flowRow("Archiv & Papierkorb automatisch löschen nach", caption: "Endgültig – danach nicht wiederherstellbar")
                FlowRow("Jetzt prüfen & bereinigen", caption: cleanupText) {
                    Button { cleanupResult = vm.sweepArtifacts() } label: {
                        Text(flow: "Bereinigen").frame(width: actionWidth)
                    }
                    .buttonStyle(.flowCompact)
                    .disabled(vm.settings.artifactAutoArchiveDays == 0 && vm.settings.artifactAutoDeleteDays == 0)
                }
            }

            FlowAdvancedSection("Erweitert", subtitle: "Speicherort der Daten und Ersteinrichtung") {
                FlowGroup("Speicherort", footer: storageFooter) {
                    FlowRow("Ordner", caption: HippoPaths.appSupport.path) {
                        Button { NSWorkspace.shared.open(HippoPaths.appSupport) } label: {
                            Text(flow: "Im Finder zeigen").frame(width: actionWidth)
                        }
                        .buttonStyle(.flowCompact)
                    }
                    FlowRow("Belegt") {
                        Text(storageSize).flowFont(.callout, monospacedDigit: true).foregroundStyle(.secondary)
                    }
                    FlowRow("Anderer Ordner", caption: "Gilt nach einem Neustart; vorhandene Daten werden nicht verschoben") {
                        HStack(spacing: 6) {
                            if !vm.settings.customStorageDirectory.isEmpty {
                                Button("Standard") { vm.settings.customStorageDirectory = "" }
                                    .buttonStyle(.flowCompact)
                            }
                            Button { chooseDirectory() } label: {
                                Text(flow: "Wählen …").frame(width: actionWidth)
                            }
                            .buttonStyle(.flowCompact)
                        }
                    }
                }
                FlowGroup("Ersteinrichtung") {
                    FlowRow("Ersteinrichtungs-Assistent", caption: "Modelle laden, Server einrichten, Bibliothek anlegen") {
                        Button { vm.showSetupAssistant = true } label: {
                            Text(flow: "Öffnen …").frame(width: actionWidth)
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
            }
        }
        .onAppear(perform: measure)
    }

    private static func dayOptions(_ days: [Int]) -> [FlowOption<Int>] {
        [FlowOption(0, "Nie (Standard)")] + days.map { FlowOption($0, String(format: "%ld Tage".flowLocalized, $0)) }
    }
    private static let archiveOptions = dayOptions([14, 30, 90, 180])
    private static let deleteOptions = dayOptions([30, 90, 365])

    private var cleanupText: String {
        guard vm.settings.artifactAutoArchiveDays > 0 || vm.settings.artifactAutoDeleteDays > 0 else {
            return "Wähle oben zuerst einen Zeitraum".flowLocalized
        }
        guard let result = cleanupResult else { return "Läuft sonst automatisch beim Start und alle sechs Stunden".flowLocalized }
        guard !result.isEmpty else { return "Nichts zu bereinigen".flowLocalized }
        return String(format: "%ld archiviert · %ld gelöscht · %@ freigegeben".flowLocalized, result.archived, result.deleted,
                      ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))
    }

    private var storageFooter: String? {
        let custom = vm.settings.customStorageDirectory
        if !custom.isEmpty && custom != HippoPaths.appSupport.path {
            return "Der neue Speicherort wird nach einem Neustart von Hippo verwendet."
        }
        return nil
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Verwenden"
        if panel.runModal() == .OK, let url = panel.url {
            vm.settings.customStorageDirectory = url.path
        }
    }

    private func measure() {
        let url = HippoPaths.appSupport
        Task.detached(priority: .utility) {
            let text = ByteCountFormatter.string(fromByteCount: Self.folderSize(url), countStyle: .file)
            await MainActor.run { storageSize = text }
        }
    }

    nonisolated private static func folderSize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        while let f = e.nextObject() as? URL {
            total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
