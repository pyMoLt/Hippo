import AppKit
import FlowUI
import HippoCore
import SwiftUI

/// Where the check mark of a source is stored: with an artifact or with the current chat.
@MainActor
enum SourceOwner: @MainActor Equatable {
    case artifact(id: String)
    case conversation
    case readerDialog(ReaderDialog)
    /// An answer that is not kept: nothing to mark as verified.
    case passing

    static func == (a: SourceOwner, b: SourceOwner) -> Bool {
        switch (a, b) {
        case let (.artifact(x), .artifact(y)): return x == y
        case (.conversation, .conversation): return true
        case let (.readerDialog(x), .readerDialog(y)): return x === y
        case (.passing, .passing): return true
        default: return false
        }
    }

    @MainActor
    func setVerified(_ anchor: SourceAnchor, _ verified: Bool, vm: AppViewModel) {
        switch self {
        case .artifact(let id): vm.setSourceVerified(artifactID: id, index: anchor.index, verified)
        case .conversation: vm.setConversationSourceVerified(index: anchor.index, verified)
        case .readerDialog(let dialog): dialog.setVerified(index: anchor.index, verified)
        case .passing: break
        }
    }
}

/// Original wording behind a `[n]` reference, without leaving the text: excerpt, page or time, figure, check mark.
struct CitationPreviewPopover: View {
    @Bindable var vm: AppViewModel
    let anchor: SourceAnchor
    let owner: SourceOwner
    /// Reader the reference was clicked in; the source can then be opened next to its document.
    var session: ReaderSession?
    let close: () -> Void
    @Environment(\.flowTheme) private var theme

    private var isAvailable: Bool { vm.hasDocument(anchor) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !isAvailable {
                FlowNote("Quelldokument wurde entfernt – gespeicherter Originalauszug wird angezeigt", systemImage: "doc.questionmark", tone: .warning)
            }
            if let figure = vm.figure(of: anchor) {
                AssetImage(path: figure.croppedImagePath, maxHeight: 130, cornerRadius: 8,
                           documentPath: figure.documentPath, pageNumber: figure.pageNumber, figure: figure)
                    .frame(maxWidth: .infinity)
            }
            if !anchor.excerpt.isEmpty { excerpt }
            footer
        }
        .padding(16)
        .frame(width: 380)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            CitationNumber(index: anchor.index)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: anchor.documentTitle)
                    .flowFont(.callout, weight: .semibold)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .flowFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            SourceLocationPill(anchor: anchor)
        }
    }

    private var subtitle: String {
        [vm.collectionName(anchor.collectionID), anchor.sectionTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var excerpt: some View {
        ScrollView {
            Text(verbatim: anchor.excerpt)
                .flowFont(.callout)
                .lineSpacing(2.5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(maxHeight: 190)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if owner != .passing {
                VerifiedToggle(isOn: anchor.verifiedByUser) { owner.setVerified(anchor, !anchor.verifiedByUser, vm: vm) }
            }
            Spacer(minLength: 0)
            if let session, !session.isRecording, session.target != nil {
                Button {
                    session.openSplit(anchor)
                    close()
                } label: {
                    Label("Im Split-View", systemImage: "rectangle.split.2x1")
                }
                .buttonStyle(.flowPrimary)
                .disabled(!isAvailable)
            } else {
                Button {
                    if vm.openInReader(anchor: anchor) { close() }
                } label: {
                    Label("Im Reader öffnen", systemImage: "text.viewfinder")
                }
                .buttonStyle(.flowPrimary)
                .disabled(!isAvailable)
            }
        }
    }
}

/// "Geprüft": the user has compared the statement with the source.
struct VerifiedToggle: View {
    let isOn: Bool
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if compact {
                Image(systemName: isOn ? "checkmark.seal.fill" : "checkmark.seal")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isOn ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.tertiary))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            } else {
                Label("Geprüft", systemImage: isOn ? "checkmark.seal.fill" : "checkmark.seal")
                    .foregroundStyle(isOn ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.primary))
            }
        }
        .modifier(VerifiedToggleStyle(compact: compact))
        .help("Als mit dem Original verglichen markieren")
        .accessibilityLabel("Geprüft".flowLocalized)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct VerifiedToggleStyle: ViewModifier {
    let compact: Bool
    func body(content: Content) -> some View {
        if compact { content.buttonStyle(.plain) } else { content.buttonStyle(.flow) }
    }
}

/// Round number of a source.
struct CitationNumber: View {
    let index: Int
    var tint: Color?
    @Environment(\.flowTheme) private var theme

    var body: some View {
        Text(verbatim: "\(index)")
            .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, index > 99 ? 5 : 0)
            .frame(minWidth: 20, minHeight: 20)
            .background(tint ?? theme.accent, in: Capsule())
    }
}

/// "S. 12" or the position in a recording.
struct SourceLocationPill: View {
    let anchor: SourceAnchor

    var body: some View {
        Badge(text: anchor.timestampSeconds == nil ? HippoFormat.page(anchor.pageNumber) : anchor.locationLabel,
              systemImage: anchor.timestampSeconds == nil ? "book.pages" : "waveform", style: .accent)
    }
}

/// Makes the `[n]` references of its content open a preview at the place that was clicked.
struct CitationHost<Content: View>: View {
    @Bindable var vm: AppViewModel
    let anchors: [SourceAnchor]
    let owner: SourceOwner
    /// Reader the text belongs to: references to its own document move the page instead of showing a preview.
    var session: ReaderSession?
    /// Pass the closure on as `onCitation`.
    @ViewBuilder let content: (@escaping (Int) -> Void) -> Content

    @State private var shownIndex: Int?
    @State private var place = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Converts the click into this view's coordinates on demand; tracking the frame would cost a pass per scroll step.
    @State private var probe = ClickProbe()

    private var isShown: Binding<Bool> {
        Binding(get: { anchors.contains { $0.index == shownIndex } }, set: { if !$0 { shownIndex = nil } })
    }

    var body: some View {
        content(show)
            .background(ClickProbeView(probe: probe))
            .popover(isPresented: isShown, attachmentAnchor: .rect(.rect(place)), arrowEdge: .bottom) {
                // Read from the list, so that the check mark follows the stored state.
                if let anchor = anchors.first(where: { $0.index == shownIndex }) {
                    CitationPreviewPopover(vm: vm, anchor: anchor, owner: owner, session: session) { shownIndex = nil }
                        .flowThemed(vm.settings.appearance)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
                guard let command = note.object as? String, command.hasPrefix("citation ") else { return }
                if let index = Int(command.dropFirst("citation ".count)) { show(index) }
            }
    }

    /// Equatable text views keep the closure they got first, so this must not depend on `anchors` of that moment.
    private func show(_ index: Int) {
        // The dialog has the current list, also when this closure is older than its last sources.
        if case .readerDialog(let dialog) = owner, let session, let anchor = dialog.anchors.first(where: { $0.index == index }), session.jump(to: anchor) { return }
        place = probe.clickedRect
        shownIndex = index
    }
}

@MainActor
final class ClickProbe {
    fileprivate weak var view: NSView?

    /// Small area around the current mouse event.
    var clickedRect: CGRect {
        guard let view, let event = NSApp.currentEvent, event.window === view.window else { return CGRect(x: 20, y: 0, width: 1, height: 1) }
        let point = view.convert(event.locationInWindow, from: nil)
        return CGRect(x: point.x - 6, y: point.y - 8, width: 12, height: 16)
    }
}

private struct ClickProbeView: NSViewRepresentable {
    let probe: ClickProbe

    /// Same orientation as SwiftUI, and never in the way of clicks.
    private final class ProbeView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        probe.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { probe.view = view }
}
