import FlowUI
import SwiftUI

/// Small button next to a topic field that opens the optional emphasis line.
struct FocusPromptButton: View {
    @Binding var isShown: Bool
    let hasText: Bool

    var body: some View {
        Button {
            withAnimation(Theme.quick) { isShown.toggle() }
        } label: {
            Label("Fokus", systemImage: hasText ? "pencil.circle.fill" : "pencil")
                .foregroundStyle(hasText ? AnyShapeStyle(Theme.accentText) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.flow)
        .help("Optionalen Schwerpunkt für die Erstellung angeben")
    }
}

struct FocusPromptEditor: View {
    @Binding var text: String

    var body: some View {
        TextField("Optional: Schwerpunkt, z. B. M2-Prüfungsfallen, Nebenwirkungen, Stichpunkte …".flowLocalized, text: $text, axis: .vertical)
            .lineLimit(1...2)
            .textFieldStyle(.roundedBorder)
            .transition(.opacity)
    }
}
