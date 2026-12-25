import FlowUI
import HippoCore
import SwiftUI

/// Small ring that fills with the share of learned documents; invisible until something is learned.
struct LearnedRing: View {
    let learned: Int
    let total: Int

    var body: some View {
        if learned > 0, total > 0 {
            let share = Double(learned) / Double(total)
            Circle()
                .stroke(Color.primary.opacity(0.12), lineWidth: 2)
                .overlay(Circle().trim(from: 0, to: share).stroke(Theme.success, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)))
                .frame(width: 10, height: 10)
                .help("%@ / %@ gelernt".localizedText("\(learned)", "\(total)"))
                .accessibilityLabel("%@ / %@ gelernt".localizedText("\(learned)", "\(total)"))
        }
    }
}

/// Checking off from context menus, for one document or a whole folder.
struct ProgressMenuItems: View {
    @Bindable var vm: AppViewModel
    let title: String
    let documentIDs: [String]

    var body: some View {
        Button { vm.startStudyQueue(title: title, documentIDs: documentIDs, ordering: .folderOrder) } label: { Label("Im Lernmodus starten", systemImage: "graduationcap") }
        Menu {
            Button("Gelernt") { vm.setProgressStatus(.learned, documentIDs: documentIDs) }
            Button("Nochmal wiederholen") { vm.setProgressStatus(.reviewAgain, documentIDs: documentIDs) }
            Button("In Arbeit") { vm.setProgressStatus(.inProgress, documentIDs: documentIDs) }
            Divider()
            Button("Fortschritt zurücksetzen") { vm.setProgressStatus(.unread, documentIDs: documentIDs) }
        } label: { Label("Lernfortschritt", systemImage: "checkmark.circle") }
        Button { vm.exportStudyBundle(title: title, documents: vm.documents.filter { documentIDs.contains($0.id) }) } label: { Label("Als Lernpaket exportieren …", systemImage: "shippingbox") }
    }
}

/// "18 / 39 gelernt (46 %)" with bar and the start of the study mode, in the header of a collection.
struct CollectionProgressHeader: View {
    @Bindable var vm: AppViewModel
    let collection: LibraryCollection

    var body: some View {
        let group = vm.progress(of: vm.documents.filter { $0.collectionID == collection.id })
        HStack(spacing: 10) {
            ProgressLine(fraction: group.fraction, status: group.learned == group.total && group.total > 0 ? .learned : .inProgress).frame(width: 90)
            Text(verbatim: "%@ / %@ gelernt (%@ %%)".localizedText("\(group.learned)", "\(group.total)", "\(group.learnedPercent)"))
                .flowFont(.caption, monospacedDigit: true)
                .foregroundStyle(.secondary)
                .fixedSize()
            Button { vm.startStudyQueue(collection: collection) } label: { Label("Im Lernmodus starten", systemImage: "graduationcap") }
                .buttonStyle(.flowCompact)
                .fixedSize()
            Menu {
                Button { plan() } label: { Label("Lernplan erstellen …", systemImage: "map") }
                Button { vm.exportStudyBundle(title: collection.name, documents: vm.documents.filter { $0.collectionID == collection.id }) } label: { Label("Als Lernpaket exportieren …", systemImage: "shippingbox") }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button)
                .buttonStyle(.flowCompact)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Weitere Aktionen")
        }
    }

    private func plan() {
        vm.selectOnly(collectionID: collection.id)
        vm.openPlanID = nil
        vm.activeCreateSubtab = .plan
        vm.activeTab = .create
    }
}
