import FlowUI
import HippoCore
import SwiftUI

/// Says which documents everything in the study area is made from, and changes it. Same selection as in the sidebar.
struct StudyScopeMenu: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme

    var body: some View {
        Menu {
            Section("Quellen für Suche und Lernen") {
                MenuChoice("Ganze Bibliothek".flowLocalized, isOn: !vm.hasSelection) { vm.clearSelection() }
                ForEach(vm.collections) { collection in
                    MenuChoice(collection.name, isOn: vm.selectedCollectionIDs.contains(collection.id)) { vm.toggleCollection(collection.id) }
                }
            }
            Section { Text(flow: "Ordner und einzelne Dokumente hakst du in der Seitenleiste an.") }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: vm.hasSelection ? "scope" : "books.vertical").flowFont(size: 10.5, weight: .semibold)
                Text(verbatim: title).flowFont(.caption, weight: .medium, monospacedDigit: true).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").flowFont(size: 8, weight: .bold).opacity(0.7)
            }
            .foregroundStyle(vm.hasSelection ? AnyShapeStyle(theme.accentText) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 9)
            .frame(height: 22 * max(1, theme.textScale))
            .background(vm.hasSelection ? theme.accent.opacity(0.13) : Color.primary.opacity(0.05), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(vm.hasSelection ? "Alles hier entsteht nur aus den ausgewählten Dokumenten" : "Nichts ausgewählt: Hippo sucht in allen Dokumenten nach passenden Stellen")
    }

    private var title: String {
        let count = vm.scopedDocuments.count == 1 ? "1 Dokument".localizedText() : "%@ Dokumente".localizedText(vm.scopedDocuments.count.formatted())
        return vm.hasSelection ? "\("Nur aus: %@".localizedText(vm.scopeSummary)) · \(count)" : "\("Aus der ganzen Bibliothek".localizedText()) · \(count)"
    }
}
