import SwiftUI
import FlowUI
import QuickLookThumbnailing
import AppKit
import HippoCore

// MARK: - Figures

struct FigureDetailSheet: View {
    @Bindable var vm: AppViewModel
    let fig: FigureResultItem
    let onClose: () -> Void

    static func latex(_ fig: FigureResultItem) -> String {
        """
        \\begin{figure}[htbp]
          \\centering
          \\includegraphics[width=0.85\\textwidth]{\(fig.croppedImagePath)}
          \\caption{\(fig.caption.isEmpty ? fig.label.shownFigureLabel : fig.caption.shownFigureCaption) (Quelle: \(HippoTextSanitizer.displayTitle(fig.documentTitle)), S.~\(fig.pageNumber))}
        \\end{figure}
        """
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fig.label.shownFigureLabel).font(.system(size: 16, weight: .bold, design: .rounded))
                    Text("\(HippoTextSanitizer.displayTitle(fig.documentTitle)) · " + String(format: "Seite %ld".flowLocalized, fig.pageNumber))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Schließen", action: onClose).keyboardShortcut(.cancelAction)
                    .buttonStyle(.flowCompact)
            }
            AssetImage(path: fig.croppedImagePath, maxHeight: 520, cornerRadius: 14, documentPath: fig.documentPath, pageNumber: fig.pageNumber, figure: fig)
                .frame(maxWidth: .infinity)
            if !fig.caption.isEmpty {
                Text(fig.caption.shownFigureCaption).font(.system(size: 13)).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button {
                    onClose()
                    vm.openReader(figure: fig)
                } label: { Label("Im Reader zeigen", systemImage: "text.viewfinder") }
                .buttonStyle(.flowPrimary)
                Button { NSPasteboard.copy(fig.croppedImagePath); vm.showToast("Pfad kopiert") } label: { Label("Pfad", systemImage: "doc.on.doc") }
                    .buttonStyle(.flow)
                Button { NSPasteboard.copy(Self.latex(fig)); vm.showToast("LaTeX kopiert") } label: { Label("LaTeX", systemImage: "curlybraces") }
                    .buttonStyle(.flow)
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: fig.croppedImagePath)]) } label: { Label("Finder", systemImage: "folder") }
                    .buttonStyle(.flow)
                Spacer()
            }
        }
        .padding(22)
        .frame(width: 760)
    }
}

// MARK: - Library (Desk + Area Shelves + Cover Cards + Index Status)

struct LibraryView: View {
    @Bindable var vm: AppViewModel
    @State private var filter = ""
    @State private var sort: Sort = .title
    @State private var kindFilter: DocumentKind? = nil
    @State private var contentMode: ContentFilter = .all
    @State private var galleryFigures: [FigureResultItem] = []
    /// All that match; the grid shows them in steps.
    @State private var galleryTotal = 0
    @State private var galleryLimit = Self.galleryStep
    private static let galleryStep = 240
    @State private var selectedFigure: FigureResultItem? = nil
    @Environment(\.flowTheme) private var theme
    private let columns = [GridItem(.adaptive(minimum: 260), spacing: 12)]
    private let figureColumns = [GridItem(.adaptive(minimum: 220), spacing: 12)]

    enum ContentFilter: String, Hashable, CaseIterable {
        case all, text, figures, tables

        var title: String {
            switch self {
            case .all: return "Alle"
            case .text: return "Text"
            case .figures: return "Bilder"
            case .tables: return "Tabellen"
            }
        }

        var icon: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .text: return "text.alignleft"
            case .figures: return "photo"
            case .tables: return "tablecells"
            }
        }
    }

    enum Sort: Hashable, CaseIterable {
        case title, newest, pages, chunks

        var title: String {
            switch self {
            case .title: return "Titel"
            case .newest: return "Neueste"
            case .pages: return "Seiten"
            case .chunks: return "Abschnitte"
            }
        }

        var icon: String {
            switch self {
            case .title: return "textformat"
            case .newest: return "clock"
            case .pages: return "book.pages"
            case .chunks: return "text.alignleft"
            }
        }
    }

    private var baseDocs: [LibraryDocument] {
        vm.hasSelection ? vm.scopedDocuments : vm.documents
    }

    private var filteredDocs: [LibraryDocument] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let hits = baseDocs.filter { doc in
            if let kindFilter, doc.documentKind != kindFilter { return false }
            if contentMode == .text && doc.chunkCount == 0 { return false }
            if f.isEmpty { return true }
            return HippoTextSanitizer.displayTitle(doc.title).lowercased().contains(f)
                || vm.collectionName(doc.collectionID).lowercased().contains(f)
        }
        switch sort {
        case .title:
            return hits.sorted { HippoTextSanitizer.displayTitle($0.title).localizedStandardCompare(HippoTextSanitizer.displayTitle($1.title)) == .orderedAscending }
        case .newest:
            return hits.sorted { ($0.indexedAt ?? 0) > ($1.indexedAt ?? 0) }
        case .pages:
            return hits.sorted { $0.pageCount > $1.pageCount }
        case .chunks:
            return hits.sorted { $0.chunkCount > $1.chunkCount }
        }
    }

    private var showDesk: Bool {
        contentMode == .all && filter.trimmingCharacters(in: .whitespaces).isEmpty && !vm.hasSelection && kindFilter == nil && !vm.recentDocuments.isEmpty
    }

    private var isVisualGalleryMode: Bool {
        contentMode == .figures || contentMode == .tables
    }

    private func resetGallery() {
        galleryLimit = Self.galleryStep
        reloadGalleryFigures()
    }

    private func reloadGalleryFigures() {
        guard isVisualGalleryMode else {
            galleryFigures = []
            return
        }
        let limit = galleryLimit
        let allowedIDs: [String]? = (vm.hasSelection || kindFilter != nil)
            ? baseDocs.filter { kindFilter == nil || $0.documentKind == kindFilter }.map(\.id)
            : nil
        let tablesOnly = (contentMode == .tables)
        let q = filter
        let db = vm.service.db
        Task.detached(priority: .userInitiated) {
            let found = (try? db.figures(documentIDs: allowedIDs, tablesOnly: tablesOnly, filterText: q, limit: limit)) ?? (items: [], total: 0)
            await MainActor.run {
                galleryFigures = found.items
                galleryTotal = found.total
            }
        }
    }

    /// Shelves grouped by Area (Module) → Collection.
    private var areaShelves: [(areaName: String?, collections: [(collection: LibraryCollection, docs: [LibraryDocument])])] {
        let docsByCol = Dictionary(grouping: filteredDocs, by: \.collectionID)
        var groups: [(String?, [(LibraryCollection, [LibraryDocument])])] = []

        for mod in vm.modules {
            let cols = vm.collections
                .filter { $0.moduleID == mod.id }
                .compactMap { col -> (LibraryCollection, [LibraryDocument])? in
                    guard let docs = docsByCol[col.id], !docs.isEmpty else { return nil }
                    return (col, docs)
                }
            if !cols.isEmpty {
                groups.append((mod.name, cols))
            }
        }

        let knownModIDs = Set(vm.modules.map(\.id))
        let ungroupedCols = vm.collections
            .filter { $0.moduleID.isEmpty || !knownModIDs.contains($0.moduleID) }
            .compactMap { col -> (LibraryCollection, [LibraryDocument])? in
                guard let docs = docsByCol[col.id], !docs.isEmpty else { return nil }
                return (col, docs)
            }
        if !ungroupedCols.isEmpty {
            groups.append((groups.isEmpty ? nil : "Weitere Sammlungen".flowLocalized, ungroupedCols))
        }
        return groups
    }

    private var subtitle: String {
        let pages = vm.documents.reduce(0) { $0 + $1.pageCount }
        let figures = vm.documents.reduce(0) { $0 + $1.figureCount }
        return String(format: "%@ Dokumente · %@ Seiten · %@ Abbildungen".flowLocalized,
                      vm.documents.count.formatted(), pages.formatted(), figures.formatted())
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(title: "Bibliothek", subtitle: subtitle, symbol: "books.vertical", accessory: AnyView(
                    Button { vm.importViaPanel() } label: { Label("Importieren", systemImage: "plus") }
                        .buttonStyle(.flowPrimary)
                        .help("Dokumente, Aufnahmen oder Ordner importieren")
                ))

                // Responsive filter, content-type, document-kind and sort controls (uniform controlHeight, never overflows)
                libraryControlsBar

                if isVisualGalleryMode {
                    visualGalleryBody
                } else if filteredDocs.isEmpty {
                    VStack(spacing: 12) {
                        HippoMascotView(pose: .reading, size: 92)
                        Text(flow: vm.documents.isEmpty ? "Keine Dokumente" : "Keine Treffer")
                            .flowFont(.title3, weight: .semibold)
                        Text(flow: vm.documents.isEmpty ? "Ziehe PDFs, Aufnahmen oder Ordner auf eine Sammlung in der Seitenleiste oder nutze „Importieren“."
                            : "Kein Dokument passt zu Filter und Auswahl.")
                            .flowFont(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            if showDesk {
                                deskSection
                            }

                            ForEach(Array(areaShelves.enumerated()), id: \.offset) { _, area in
                                VStack(alignment: .leading, spacing: 16) {
                                    if let areaName = area.areaName {
                                        HStack(spacing: 8) {
                                            Text(areaName.uppercased())
                                                .flowFont(size: 11, weight: .bold)
                                                .foregroundStyle(.secondary)
                                                .tracking(0.6)
                                            Rectangle()
                                                .fill(Color.primary.opacity(0.08))
                                                .frame(height: 1)
                                        }
                                    }
                                    ForEach(area.collections, id: \.collection.id) { shelf in
                                        VStack(alignment: .leading, spacing: 10) {
                                            HStack(spacing: 6) {
                                                Image(systemName: "books.vertical.fill").foregroundStyle(theme.accentText)
                                                Text(shelf.collection.name).flowFont(.headline)
                                                Text("\(shelf.docs.count)")
                                                    .flowFont(.caption, monospacedDigit: true)
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(Color.primary.opacity(0.06), in: Capsule())
                                                Spacer(minLength: 8)
                                                CollectionProgressHeader(vm: vm, collection: shelf.collection)
                                            }
                                            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                                                ForEach(shelf.docs) { doc in
                                                    DocumentCard(doc: doc, selected: vm.libraryDocumentID == doc.id,
                                                                 inScope: vm.selectedDocumentIDs.contains(doc.id), progress: vm.documentProgress[doc.id])
                                                        .contextMenu {
                                                            Button("Im Reader öffnen") { vm.openReader(document: doc) }
                                                            ProgressMenuItems(vm: vm, title: HippoTextSanitizer.displayTitle(doc.title), documentIDs: [doc.id])
                                                        }
                                                        .onTapGesture { withAnimation(Theme.spring) { vm.libraryDocumentID = doc.id } }
                                                        .simultaneousGesture(TapGesture(count: 2).onEnded { vm.openReader(document: doc) })
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.bottom, 24)
                    }
                    .scrollIndicators(.automatic)
                }
            }
            .padding(.horizontal, FlowMetrics.pagePadding)
            .padding(.top, 26)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if !isVisualGalleryMode, let doc = vm.document(id: vm.libraryDocumentID) {
                DocumentInspector(vm: vm, doc: doc)
                    .frame(width: 288 * max(1, theme.textScale * 0.95))
                    .padding([.top, .bottom, .trailing], 14)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(Theme.spring, value: vm.libraryDocumentID)
        .sheet(item: $selectedFigure) { fig in
            FigureDetailSheet(vm: vm, fig: fig) { selectedFigure = nil }
                .flowThemed(vm.settings.appearance)
        }
        .onChange(of: contentMode) { _, _ in resetGallery() }
        .onChange(of: kindFilter) { _, _ in resetGallery() }
        .onChange(of: filter) { _, _ in resetGallery() }
        .onChange(of: vm.scopedDocuments.count) { _, _ in resetGallery() }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let msg = note.object as? String else { return }
            if msg.hasPrefix("library-filter ") {
                let arg = String(msg.dropFirst("library-filter ".count)).trimmingCharacters(in: .whitespaces)
                filter = (arg == "clear") ? "" : arg
            } else if msg.hasPrefix("library-content ") {
                let arg = String(msg.dropFirst("library-content ".count)).trimmingCharacters(in: .whitespaces)
                contentMode = ContentFilter(rawValue: arg) ?? .all
            }
        }
    }

    @ViewBuilder
    private var visualGalleryBody: some View {
        if galleryFigures.isEmpty {
            VStack(spacing: 12) {
                HippoMascotView(pose: .searching, size: 88)
                Text(flow: contentMode == .tables ? "Keine Tabellen gefunden" : "Keine Abbildungen gefunden")
                    .flowFont(.title3, weight: .semibold)
                Text(flow: "Passe den Filter oder den Suchbereich in der Seitenleiste an.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: galleryTotal == 1
                        ? (contentMode == .tables ? "1 Tabelle" : "1 Abbildung").flowLocalized
                        : String(format: (contentMode == .tables ? "%@ Tabellen" : "%@ Abbildungen").flowLocalized, galleryTotal.formatted()))
                    .flowFont(.caption, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(.secondary)

                    LazyVGrid(columns: figureColumns, alignment: .leading, spacing: 12) {
                        ForEach(galleryFigures) { fig in
                            LibraryFigureTile(fig: fig)
                                .onTapGesture { selectedFigure = fig }
                                .simultaneousGesture(TapGesture(count: 2).onEnded { vm.openReader(figure: fig) })
                        }
                    }
                    if galleryFigures.count < galleryTotal {
                        Button {
                            galleryLimit += Self.galleryStep
                            reloadGalleryFigures()
                        } label: {
                            Label("%@ weitere anzeigen".localizedText("\(min(Self.galleryStep, galleryTotal - galleryFigures.count))"), systemImage: "chevron.down")
                        }
                        .buttonStyle(.flow)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.automatic)
        }
    }

    // MARK: Responsive Filter & Sort Controls

    private var controlHeight: CGFloat { FlowMetrics.controlHeight * max(1, theme.textScale) }

    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Dokumente filtern", text: $filter)
                .textFieldStyle(.plain)
                .flowFont(.callout)
            if !filter.isEmpty {
                Button { filter = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: controlHeight)
        .flowSurface(Capsule())
    }

    private var sortSegmented: some View {
        FlowSegmented(
            selection: $sort,
            options: Sort.allCases.map { FlowOption($0, $0.title, systemImage: $0.icon) },
            compact: false,
            width: nil
        )
        .fixedSize()
    }

    private var sortMenu: some View {
        Menu {
            ForEach(Sort.allCases, id: \.self) { option in
                Button {
                    sort = option
                } label: {
                    HStack {
                        Image(systemName: option.icon)
                        Text(flow: option.title)
                        if sort == option { Spacer(); Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: sort.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(flow: sort.title)
                    .flowFont(.caption, weight: .medium)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: controlHeight)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Sortieren")
    }

    private var contentSegmented: some View {
        FlowSegmented(
            selection: $contentMode,
            options: ContentFilter.allCases.map { FlowOption($0, $0.title, systemImage: $0.icon) },
            compact: false,
            width: nil
        )
        .fixedSize()
    }

    private var libraryControlsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                filterField.frame(minWidth: 165, maxWidth: 220)
                contentSegmented
                kindFilterBar
                Spacer(minLength: 4)
                if !isVisualGalleryMode { sortMenu }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    filterField.frame(minWidth: 170, maxWidth: .infinity)
                    kindFilterBar
                    if !isVisualGalleryMode { sortMenu }
                }
                contentSegmented
            }

            VStack(alignment: .leading, spacing: 8) {
                filterField.frame(maxWidth: .infinity)
                HStack(spacing: 8) {
                    kindFilterBar
                    if !isVisualGalleryMode { sortMenu }
                    Spacer(minLength: 0)
                }
                contentSegmented
            }
        }
    }

    // MARK: "Auf dem Schreibtisch" (desk shelf)

    private var deskSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "lamp.desk.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.accentText)
                Text(flow: "Auf dem Schreibtisch")
                    .flowFont(.headline)
                Text(flow: vm.recentDocumentIDs.isEmpty ? "Zuletzt indiziert" : "Zuletzt geöffnet")
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(vm.recentDocuments) { doc in
                        DeskCoverCard(
                            doc: doc,
                            collectionName: vm.collectionName(doc.collectionID),
                            selected: vm.libraryDocumentID == doc.id
                        )
                        .onTapGesture { withAnimation(Theme.spring) { vm.libraryDocumentID = doc.id } }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { vm.openReader(document: doc) })
                    }
                }
                .padding(.vertical, 2)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var kindFilterBar: some View {
        let counts = Dictionary(grouping: baseDocs, by: \.documentKind).mapValues(\.count)
        return Menu {
            Button {
                kindFilter = nil
            } label: {
                HStack {
                    Text(flow: "Alle Arten")
                    if kindFilter == nil { Spacer(); Image(systemName: "checkmark") }
                }
            }
            Divider()
            ForEach(DocumentKind.allCases, id: \.self) { kind in
                let count = counts[kind] ?? 0
                Button {
                    kindFilter = (kindFilter == kind) ? nil : kind
                } label: {
                    HStack {
                        Image(systemName: kind.icon)
                        Text("\(kind.pluralName.flowLocalized) (\(count))")
                        if kindFilter == kind { Spacer(); Image(systemName: "checkmark") }
                    }
                }
                .disabled(count == 0 && kindFilter != kind)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: kindFilter?.icon ?? "line.3.horizontal.decrease")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(kindFilter != nil ? theme.accentText : .secondary)
                Text(flow: kindFilter?.pluralName ?? "Alle Arten")
                    .flowFont(.caption, weight: .medium)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: controlHeight)
            .background(
                kindFilter != nil ? theme.accent.opacity(0.14) : Color.primary.opacity(0.06),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    kindFilter != nil ? theme.accent.opacity(0.35) : Color.primary.opacity(0.08),
                    lineWidth: 0.6
                )
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Visual tile for browsing figures & tables directly inside LibraryView.
private struct LibraryFigureTile: View {
    let fig: FigureResultItem
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AssetImage(path: fig.croppedImagePath, maxHeight: 140, cornerRadius: 9, documentPath: fig.documentPath, pageNumber: fig.pageNumber, figure: fig)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(fig.label.isEmpty ? "Abbildung".flowLocalized : fig.label.shownFigureLabel)
                        .flowFont(.caption, weight: .semibold)
                        .foregroundStyle(Theme.figure)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(HippoFormat.page(fig.pageNumber))
                        .flowFont(.caption2, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                }
                Text(HippoTextSanitizer.displayTitle(fig.documentTitle))
                    .flowFont(.caption2, weight: .medium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                // Always the room of two lines, so that the cards of a row are equally high.
                Text(verbatim: fig.caption.shownFigureCaption)
                    .flowFont(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
        .padding(10)
        .flowCard(highlighted: hovering)
        .onHover { hovering = $0 }
        .help("Klick: vergrößern · Doppelklick: im Reader öffnen")
    }
}

/// Book-style desk card for "Auf dem Schreibtisch" (cover + title + collection).
private struct DeskCoverCard: View {
    let doc: LibraryDocument
    let collectionName: String
    let selected: Bool
    @State private var hovering = false

    private var fileMissing: Bool { !FileManager.default.fileExists(atPath: doc.filePath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DocumentThumbnail(doc: doc, missing: fileMissing, large: true)
                .frame(width: 116, height: 148)
            VStack(alignment: .leading, spacing: 2) {
                Text(HippoTextSanitizer.displayTitle(doc.title))
                    .flowFont(.caption, weight: .semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(collectionName)
                    .flowFont(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 116, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .flowCard(highlighted: selected || hovering)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Doppelklick öffnet den Reader")
    }
}

struct DocumentCard: View {
    let doc: LibraryDocument
    let selected: Bool
    let inScope: Bool
    var progress: DocumentProgress?
    @State private var hovering = false
    @Environment(\.flowTheme) private var theme

    private var fileMissing: Bool { !FileManager.default.fileExists(atPath: doc.filePath) }
    private var isRecording: Bool { DocumentFormats.isAudioOrVideo(doc.filePath) }

    private var statusBadge: (label: String, color: Color) {
        if fileMissing { return ("Datei fehlt", Theme.warning) }
        if doc.indexStatus == "indexed" { return ("Bereit", Theme.success) }
        return ("Ausstehend", theme.accent)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            DocumentThumbnail(doc: doc, missing: fileMissing)
                .frame(width: 48, height: 64)
            VStack(alignment: .leading, spacing: 5) {
                Text(HippoTextSanitizer.displayTitle(doc.title))
                    .flowFont(.callout, weight: .semibold)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    if !isRecording {
                        Label("\(doc.pageCount)", systemImage: "book.pages").help("Seiten")
                    }
                    Label("\(doc.chunkCount)", systemImage: "text.alignleft").help("Abschnitte")
                    if doc.figureCount > 0 {
                        Label("\(doc.figureCount)", systemImage: "photo").help("Abbildungen")
                    }
                }
                .flowFont(.caption, monospacedDigit: true)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)

                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Circle().fill(statusBadge.color).frame(width: 6, height: 6)
                        Text(flow: statusBadge.label)
                            .flowFont(.caption2, weight: .medium)
                            .foregroundStyle(fileMissing ? Theme.warning : .secondary)
                    }
                    Text("·").flowFont(.caption2).foregroundStyle(.tertiary)
                    Text(flow: doc.documentKind.displayName)
                        .flowFont(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    ProgressLine(fraction: progress?.fraction ?? 0, status: progress?.status ?? .unread)
                    DocumentProgressLabel(progress: progress, pageCount: doc.pageCount, isRecording: isRecording)
                }
            }
            if inScope {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.accentText)
                    .accessibilityLabel("Im Suchbereich")
            }
        }
        .padding(12)
        // Cards of a row are equally high, whatever the length of their titles.
        .frame(maxWidth: .infinity, minHeight: 88, maxHeight: .infinity, alignment: .topLeading)
        .flowCard(highlighted: selected || hovering)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Doppelklick öffnet den Reader")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private extension URL {
    var existing: URL? { FileManager.default.fileExists(atPath: path) ? self : nil }
}

/// First page of a document as a crisp cover (Quick Look thumbnail, cached by macOS and here);
/// a serif monogram cover while loading/missing, or a waveform cover for recordings.
struct DocumentThumbnail: View {
    let doc: LibraryDocument
    var missing = false
    var large = false
    @State private var image: NSImage?
    @Environment(\.flowTheme) private var theme

    private static let cache = NSCache<NSString, NSImage>()
    private var isRecording: Bool { DocumentFormats.isAudioOrVideo(doc.filePath) }

    var body: some View {
        ZStack {
            if isRecording {
                recordingCover
            } else if let image {
                // As an overlay the picture cannot make the cover larger than its place on the shelf.
                // A slide is wider than the cover: it is shown whole instead of cut off at both sides.
                let isWide = image.size.width > image.size.height
                Color(white: isWide ? 0.93 : 1).overlay(alignment: isWide ? .center : .top) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: isWide ? .fit : .fill)
                }
            } else {
                monogram
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: large ? 10 : 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: large ? 10 : 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: large ? 6 : 3, y: large ? 3 : 1)
        .task(id: doc.filePath) { await load() }
        .accessibilityHidden(true)
    }

    private var recordingCover: some View {
        ZStack {
            LinearGradient(
                colors: [theme.accent, theme.companion],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: large ? 8 : 3) {
                Image(systemName: "waveform")
                    .font(.system(size: large ? 30 : 18, weight: .semibold))
                    .foregroundStyle(.white)
                if large {
                    Text(flow: "Aufnahme")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
    }

    private var monogram: some View {
        let letter = HippoTextSanitizer.displayTitle(doc.title).first.map { String($0).uppercased() } ?? "?"
        let hue = Double(abs(doc.id.hashValue % 360)) / 360
        return ZStack {
            LinearGradient(
                colors: [Color(hue: hue, saturation: 0.34, brightness: 0.78), Color(hue: hue, saturation: 0.44, brightness: 0.58)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(letter)
                .font(.system(size: large ? 38 : 20, weight: .semibold, design: .serif))
                .foregroundStyle(.white)
        }
    }

    private func load() async {
        guard !missing, !isRecording else { return }
        let key = doc.filePath as NSString
        if let cached = Self.cache.object(forKey: key) { image = cached; return }
        let request = QLThumbnailGenerator.Request(
            // Word, Markdown and tables: the page as it is shown in the reader, not their raw text.
            fileAt: URL(fileURLWithPath: DocumentFormats.readablePDFPath(for: doc.filePath)).existing ?? URL(fileURLWithPath: doc.filePath),
            size: CGSize(width: 232, height: 296),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail
        )
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            Self.cache.setObject(rep.nsImage, forKey: key)
            image = rep.nsImage
        }
    }
}

struct DocumentInspector: View {
    @Bindable var vm: AppViewModel
    let doc: LibraryDocument
    @State private var confirmDelete = false

    private var fileMissing: Bool { !FileManager.default.fileExists(atPath: doc.filePath) }
    private var isRecording: Bool { DocumentFormats.isAudioOrVideo(doc.filePath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                DocumentThumbnail(doc: doc, missing: fileMissing)
                    .frame(width: 44, height: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text(HippoTextSanitizer.displayTitle(doc.title))
                        .flowFont(.headline, weight: .semibold)
                        .lineLimit(3)
                    HStack(spacing: 6) {
                        Text(vm.collectionName(doc.collectionID))
                            .flowFont(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Badge(
                            text: fileMissing ? "Datei fehlt" : (doc.indexStatus == "indexed" ? "Indiziert" : "Ausstehend"),
                            style: fileMissing ? .caution : (doc.indexStatus == "indexed" ? .positive : .neutral)
                        )
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Button { vm.libraryDocumentID = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Inspektor schließen")
            }

            HStack(spacing: 8) {
                if !isRecording { stat("\(doc.pageCount)", "Seiten") }
                stat("\(doc.chunkCount)", "Abschnitte")
                stat("\(doc.figureCount)", "Abb.")
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    let progress = vm.documentProgress[doc.id]
                    ProgressLine(fraction: progress?.fraction ?? 0, status: progress?.status ?? .unread)
                    DocumentProgressLabel(progress: progress, pageCount: doc.pageCount, isRecording: isRecording)
                }
                Button {
                    vm.setProgressStatus(vm.learnedDocumentIDs.contains(doc.id) ? .inProgress : .learned, documentIDs: [doc.id])
                } label: {
                    Label(vm.learnedDocumentIDs.contains(doc.id) ? "Gelernt" : "Als gelernt abhaken",
                          systemImage: vm.learnedDocumentIDs.contains(doc.id) ? "checkmark.circle.fill" : "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.flowCompact)
            }

            let docAnnotations = vm.annotations(forDocumentID: doc.id)
            if !docAnnotations.isEmpty {
                Divider().opacity(0.45)
                HStack {
                    Text(flow: "MARKIERUNGEN & NOTIZEN").flowFont(size: 10.5, weight: .bold).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(docAnnotations.count)")
                        .flowFont(.caption2, weight: .semibold, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(docAnnotations.prefix(5)) { ann in
                        Button {
                            vm.openReader(document: doc, page: ann.pageNumber,
                                          chunkText: ann.selectedText.isEmpty ? nil : ann.selectedText)
                        } label: {
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(ann.color.swiftUIColor)
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 4)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ann.noteText.isEmpty ? (ann.selectedText.isEmpty ? ann.kind.displayName.flowLocalized : ann.selectedText) : ann.noteText)
                                        .flowFont(.caption)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 4)
                                Text(verbatim: HippoFormat.page(ann.pageNumber))
                                    .flowFont(.caption2, monospacedDigit: true)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 6)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .id(vm.annotationsVersion)
            }

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button { vm.openReader(document: doc) } label: {
                        Label(isRecording ? "Aufnahme öffnen" : "Im Reader öffnen", systemImage: isRecording ? "waveform" : "book.pages")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.flowPrimary)
                    Button { QuickLookPresenter.shared.toggle(URL(fileURLWithPath: doc.filePath)) } label: { Image(systemName: "eye") }
                        .buttonStyle(.flow)
                        .help("Originaldatei in der Übersicht ansehen (Leertaste)")
                        .accessibilityLabel("Vorschau")
                        .background { SpaceKeyMonitor { QuickLookPresenter.shared.toggle(URL(fileURLWithPath: doc.filePath)) } }
                }
                HStack(spacing: 8) {
                    Button {
                        vm.selectOnly(documentID: doc.id)
                        vm.activeTab = .ask
                    } label: { Label("Hier suchen", systemImage: "scope").frame(maxWidth: .infinity) }
                    .buttonStyle(.flowCompact)
                    Button {
                        vm.toggleDocument(doc.id)
                    } label: {
                        Label(vm.selectedDocumentIDs.contains(doc.id) ? "Abwählen" : "Auswählen",
                              systemImage: vm.selectedDocumentIDs.contains(doc.id) ? "minus.circle" : "plus.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.flowCompact)
                }
            }

            Divider().opacity(0.45)

            Text(flow: "INHALT").flowFont(size: 10.5, weight: .bold).foregroundStyle(.secondary)
            if doc.toc.isEmpty {
                Text(flow: "Keine Gliederung erkannt.").flowFont(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(doc.toc) { item in
                            Button { vm.openReader(document: doc, page: item.pageNumber) } label: {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(item.title)
                                        .flowFont(.caption, weight: item.level <= 1 ? .semibold : .regular)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                        .padding(.leading, CGFloat(max(0, item.level - 1)) * 12)
                                    Spacer(minLength: 6)
                                    Text("\(item.pageNumber)").flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 4)
                                .padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
            Divider().opacity(0.45)
            HStack {
                Menu {
                    Button("In Vorschau öffnen") { NSWorkspace.shared.open(URL(fileURLWithPath: doc.filePath)) }
                    Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: doc.filePath)]) }
                    if let deepURL = HippoDeepLink.openDocumentURL(documentID: doc.id) {
                        Button("Deep-Link kopieren (hippo://)") {
                            NSPasteboard.copy(deepURL.absoluteString)
                            vm.showToast("Deep-Link kopiert")
                        }
                    }
                    Button("Dokument-ID kopieren") {
                        NSPasteboard.copy(doc.id)
                        vm.showToast("Dokument-ID kopiert")
                    }
                    Button("Neu indizieren") { vm.reindex([doc]) }
                    Divider()
                    Button("Aus Bibliothek entfernen …", role: .destructive) { confirmDelete = true }
                } label: { Label("Mehr", systemImage: "ellipsis.circle") }
                .menuStyle(.button)
                .buttonStyle(.flowCompact)
                .fixedSize()
                Spacer()
                if let ts = doc.indexedAt {
                    Text(String(format: "Indiziert %@".flowLocalized, Date(timeIntervalSince1970: ts).formatted(.dateTime.day().month(.abbreviated).year())))
                        .flowFont(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
        }
        .padding(16)
        .flowCard()
        .confirmationDialog(
            "„\(HippoTextSanitizer.displayTitle(doc.title))“ aus der Bibliothek entfernen?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Dokument entfernen", role: .destructive) {
                vm.deleteDocument(doc)
            }
        } message: {
            Text("Die Datei auf der Festplatte bleibt erhalten. Gelöscht wird nur, was Hippo daraus für die Suche gespeichert hat.")
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value).flowFont(.headline, weight: .bold, monospacedDigit: true)
            Text(flow: label).flowFont(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
