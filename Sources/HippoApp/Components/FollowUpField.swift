import FlowUI
import HippoCore
import SwiftUI

/// Input for a question about the answer above. One field in the sizes of `AppearanceFollowUp`.
struct FollowUpField: View {
    enum Size {
        /// Opened from the small button.
        case compact
        /// Slim line at the lower edge.
        case line
        /// Large floating pill.
        case large

        var text: CGFloat { self == .large ? 14 : 12.5 }
        var send: CGFloat { self == .large ? 32 : 24 }
        var radius: CGFloat { self == .large ? 26 : (self == .line ? 17 : 22) }
    }

    @Bindable var vm: AppViewModel
    let size: Size
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding
    /// The answer is still being written: typing is fine, sending has to wait.
    var isAnswering = false
    let onSend: () -> Void
    /// Escape, and the closing button where there is one.
    let onClose: () -> Void

    @Environment(\.flowTheme) private var theme

    private var canSend: Bool { !isAnswering && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: size == .large ? 10 : 8) {
            sourcesMenu
            TextField(isAnswering ? "Antwort wird geschrieben …" : "Nachfrage zur Antwort stellen …", text: $text)
                .textFieldStyle(.plain)
                .flowFont(size: size.text)
                .focused(isFocused)
                .onSubmit { if canSend { onSend() } }
                .onExitCommand(perform: onClose)
                .frame(minWidth: 100, maxWidth: .infinity)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").flowFont(size: size.text - 1).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Eingabe leeren")
            }
            if size == .compact {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .flowFont(size: 10, weight: .bold)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Schließen (Esc)")
            }
            Button(action: onSend) {
                Image(systemName: "arrow.up")
                    .flowFont(size: size == .large ? 14 : 11, weight: .bold)
                    .foregroundStyle(.white)
                    .frame(width: size.send, height: size.send)
                    .background(Theme.accentGradient, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .opacity(canSend ? 1 : 0.4)
            .help("Nachfrage senden")
        }
        .padding(.leading, size == .large ? 14 : 10)
        .padding(.trailing, size == .line ? 5 : (size == .large ? 8 : 6))
        .padding(.vertical, size == .line ? 5 : (size == .large ? 8 : 6))
        .glassSurface(cornerRadius: size.radius, interactive: true)
        .overlay(RoundedRectangle(cornerRadius: size.radius, style: .continuous).strokeBorder(theme.accent.opacity(isFocused.wrappedValue || size == .compact ? 0.4 : 0.18), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: size.radius, style: .continuous))
        .onTapGesture { isFocused.wrappedValue = true }
        .background {
            // The small button brings the same shortcut along.
            if size != .compact {
                Button("") { isFocused.wrappedValue = true }.keyboardShortcut("n", modifiers: [.command, .shift]).hidden()
            }
        }
    }

    private var sourcesMenu: some View {
        Menu {
            Picker("Quellen", selection: $vm.followUpSearchMode) {
                ForEach(FollowUpSearchMode.allCases, id: \.self) { mode in
                    Label(LocalizedStringKey(mode.label), systemImage: mode.icon).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: vm.followUpSearchMode.icon).flowFont(size: size == .large ? 12.5 : 11, weight: .semibold)
                Image(systemName: "chevron.down").flowFont(size: 8, weight: .bold)
            }
            .foregroundStyle(vm.followUpSearchMode == .auto ? Color.secondary : theme.accentText)
            .padding(.horizontal, size == .large ? 8 : 6)
            .padding(.vertical, size == .large ? 6 : 4)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help(vm.followUpSearchMode.label)
    }
}
