import AppKit
import FlowUI
import HippoCore
import SwiftUI

/// Sets up the short name of the command-line tool, in the setup assistant and on the Agents page.
struct TerminalCommandRow: View {
    /// Nil in a group whose other rows have no symbol, so that all titles start at the same place.
    var symbol: String? = "terminal"
    @State private var name = TerminalCommand.Name.hippoCLI
    @State private var state = TerminalCommand.State.missing
    @State private var isWorking = false
    @State private var problem: String?
    private let command = TerminalCommand()

    var body: some View {
        FlowRow("Kurzbefehl im Terminal", caption: caption, systemImage: symbol) {
            HStack(spacing: 8) {
                FlowSegmented(selection: $name, options: TerminalCommand.Name.allCases.map { FlowOption($0, $0.rawValue) }, compact: true, width: 170)
                Button { change() } label: {
                    Text(flow: state == .installed ? "Entfernen" : "Einrichten").frame(minWidth: 62)
                }
                .buttonStyle(.flowCompact)
                .disabled(isWorking || state == .taken || (state == .missing && command.isInTemporaryLocation))
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: name) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !isWorking { state = command.state(name) }
        }
    }

    private var caption: String {
        if let problem { return problem }
        switch state {
        case .installed: return "Eingerichtet. Probiere im Terminal: %@ --help".localizedText(name.rawValue)
        case .taken: return "„%@“ gehört auf diesem Mac schon einem anderen Programm".localizedText(name.rawValue)
        case .missing:
            if command.isInTemporaryLocation { return "Verschiebe Hippo zuerst in den Programme-Ordner".flowLocalized }
            return (command.needsPassword(name) ? "Für Suchen im Terminal. macOS fragt einmal nach dem Administratorpasswort" : "Für Suchen im Terminal").flowLocalized
        }
    }

    private func refresh() {
        problem = nil
        state = command.state(name)
    }

    private func change() {
        let (command, name, installs) = (command, name, state != .installed)
        let reason = (installs ? "Hippo möchte den Kurzbefehl für das Terminal einrichten." : "Hippo möchte den Kurzbefehl für das Terminal entfernen.").flowLocalized
        isWorking = true
        Task {
            let failure = await Task.detached { () -> Error? in
                do { if installs { try command.install(name, reason: reason) } else { try command.remove(name, reason: reason) }; return nil } catch { return error }
            }.value
            isWorking = false
            refresh()
            if let failure, failure as? TerminalCommand.Failure != .cancelled { problem = "Das hat nicht geklappt. Der volle Pfad funktioniert weiterhin.".flowLocalized }
        }
    }
}
