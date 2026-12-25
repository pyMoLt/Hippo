import FlowUI
import HippoCore
import SwiftUI

/// Searchable list of documents for popovers. A menu cannot hold a library of hundreds.
struct DocumentPicker: View {
    @Bindable var vm: AppViewModel
    /// Documents of this collection come first.
    var collectionID = ""
    var excluded: Set<String> = []
    var current: String?
    var readableOnly = false
    let onPick: (LibraryDocument) -> Void

    @State private var query = ""
    @State private var hovered: String?
    @FocusState private var isSearching: Bool
    @Environment(\.flowTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private var matches: [LibraryDocument] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        let found = vm.documents.filter { document in
            guard !excluded.contains(document.id), !readableOnly || !DocumentFormats.isAudioOrVideo(document.filePath) else { return false }
            let name = "\(HippoTextSanitizer.displayTitle(document.title)) \(vm.collectionName(document.collectionID))".lowercased()
            return words.allSatisfy(name.contains)
        }
        return found.filter { $0.collectionID == collectionID } + found.filter { $0.collectionID != collectionID }
    }

    var body: some View {
        let matches = matches
        VStack(alignment: .leading, spacing: 8) {
            TextField("Dokument suchen".flowLocalized, text: $query)
                .flowField()
                .focused($isSearching)
                .onSubmit { if let first = matches.first { pick(first) } }
            if matches.isEmpty {
                Text(flow: "Kein Dokument gefunden").flowFont(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) { ForEach(matches) { row($0) } }
                }
            }
        }
        .padding(10)
        .frame(width: 360, height: 380)
        .onAppear { isSearching = true }
    }

    private func row(_ document: LibraryDocument) -> some View {
        Button { pick(document) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: HippoTextSanitizer.displayTitle(document.title)).flowFont(.callout).lineLimit(2).multilineTextAlignment(.leading)
                    Text(verbatim: vm.collectionName(document.collectionID)).flowFont(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if document.id == current { Image(systemName: "checkmark").flowFont(.caption, weight: .semibold).foregroundStyle(theme.accentText) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovered == document.id ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovered = $0 ? document.id : (hovered == document.id ? nil : hovered) }
    }

    private func pick(_ document: LibraryDocument) {
        dismiss()
        onPick(document)
    }
}
