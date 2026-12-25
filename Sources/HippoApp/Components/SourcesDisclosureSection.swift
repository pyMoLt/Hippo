import FlowUI
import HippoCore
import SwiftUI

/// Evidence of an answer or artifact: one quiet line, which opens into the sources grouped by document.
struct SourcesDisclosureSection: View {
    @Bindable var vm: AppViewModel
    let anchors: [SourceAnchor]
    let owner: SourceOwner
    @State private var isExpanded = false
    @Environment(\.flowTheme) private var theme

    private struct DocumentGroup: Identifiable {
        let id: String
        let title: String
        var anchors: [SourceAnchor]
    }

    /// Documents in the order in which they are first cited.
    private var groups: [DocumentGroup] {
        var result: [DocumentGroup] = []
        for anchor in anchors {
            if let i = result.firstIndex(where: { $0.id == anchor.documentID }) {
                result[i].anchors.append(anchor)
            } else {
                result.append(DocumentGroup(id: anchor.documentID, title: anchor.documentTitle, anchors: [anchor]))
            }
        }
        return result
    }

    var body: some View {
        if !anchors.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                summary
                if isExpanded {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(groups) { group in documentGroup(group) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
            }
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
                guard let command = note.object as? String, command.hasPrefix("sources-") else { return }
                isExpanded = command.hasPrefix("sources-open")
            }
        }
    }

    private var summary: some View {
        let checked = anchors.filter(\.verifiedByUser).count
        return Button {
            withAnimation(Theme.quick) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10)
                Text(flow: "Belege & Quellen")
                    .flowFont(.callout, weight: .semibold)
                Text(verbatim: Self.summaryText(anchors: anchors.count, documents: groups.count))
                    .flowFont(.caption, monospacedDigit: true)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Label {
                    Text(verbatim: String(format: "%ld/%ld geprüft".flowLocalized, checked, anchors.count))
                } icon: {
                    Image(systemName: checked == anchors.count ? "checkmark.seal.fill" : "checkmark.seal")
                }
                .flowFont(.caption, weight: .medium, monospacedDigit: true)
                .foregroundStyle(checked > 0 ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.secondary))
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isExpanded ? "Einklappen" : "Ausklappen")
    }

    static func summaryText(anchors: Int, documents: Int) -> String {
        let places = anchors == 1 ? "1 Fundstelle".flowLocalized : String(format: "%ld Fundstellen".flowLocalized, anchors)
        let sources = documents == 1 ? "1 Dokument".flowLocalized : String(format: "%ld Dokumenten".flowLocalized, documents)
        return String(format: "%@ aus %@".flowLocalized, places, sources)
    }

    private func documentGroup(_ group: DocumentGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(theme.accentText)
                Text(verbatim: "\(group.title) (\(group.anchors.count))")
                    .flowFont(.caption, weight: .semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.bottom, 2)
            ForEach(group.anchors) { anchor in
                SourceRow(vm: vm, anchor: anchor, owner: owner)
            }
        }
    }
}

private struct SourceRow: View {
    @Bindable var vm: AppViewModel
    let anchor: SourceAnchor
    let owner: SourceOwner

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            CitationNumber(index: anchor.index)
            Text(verbatim: anchor.timestampSeconds == nil ? HippoFormat.page(anchor.pageNumber) : anchor.locationLabel)
                .flowFont(.caption, weight: .semibold, monospacedDigit: true)
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            Text(verbatim: anchor.excerpt.isEmpty ? anchor.sectionTitle : anchor.excerpt.replacingOccurrences(of: "\n", with: " "))
                .flowFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            VerifiedToggle(isOn: anchor.verifiedByUser, compact: true) { owner.setVerified(anchor, !anchor.verifiedByUser, vm: vm) }
            Button { vm.openInReader(anchor: anchor) } label: {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accentText)
            .help("Im Reader öffnen")
        }
        .padding(.vertical, 5)
        .padding(.leading, 2)
    }
}
