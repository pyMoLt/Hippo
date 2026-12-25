import AppKit
import FlowUI
import HippoCore
import SwiftUI

/// Start page of the reader while no document is open: continue, open a file, start studying.
struct ReaderStartView: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    let onFile: (URL) -> Void
    @Environment(\.flowTheme) private var theme

    /// Documents with a position first, then the ones opened last.
    private var recent: [LibraryDocument] {
        let started = vm.documentProgress.values
            .filter { $0.status != .unread && !$0.isLearned }
            .sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { vm.document(id: $0.documentID) }
        var seen = Set<String>()
        return Array((started + vm.recentDocuments).filter { seen.insert($0.id).inserted }.prefix(5))
    }

    private var collections: [(collection: LibraryCollection, progress: GroupProgress)] {
        let byCollection = Dictionary(grouping: vm.documents, by: \.collectionID)
        return vm.collections.compactMap { collection in
            guard let documents = byCollection[collection.id], !documents.isEmpty else { return nil }
            return (collection, vm.progress(of: documents))
        }
        // What is being worked on comes first.
        .sorted { ($0.progress.fraction > 0 ? 1 : 0, $0.progress.total) > ($1.progress.fraction > 0 ? 1 : 0, $1.progress.total) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: WorkspaceTab.reader.title, subtitle: "Dokumente lesen, durcharbeiten und direkt an der Stelle nachfragen", symbol: "book.pages")
                if let queue = vm.studyQueue { resume(queue) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) { recentCard.frame(minWidth: 330); fileCard.frame(minWidth: 290) }.fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 14) { recentCard; fileCard }
                }
                studyCard
            }
            .padding(.horizontal, FlowMetrics.pagePadding - 12)
            .padding(.top, 26)
            .padding(.bottom, 24)
        }
    }

    private func card(_ title: String, symbol: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(LocalizedStringKey(title), systemImage: symbol).flowFont(.headline)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .flowCard()
    }

    // MARK: Continue

    private func resume(_ queue: StudyQueueState) -> some View {
        let done = queue.doneCount(vm.documentProgress), total = queue.documentIDs.count
        return HStack(spacing: 14) {
            Image(systemName: "graduationcap.fill").flowFont(.title3).foregroundStyle(theme.accentText)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: queue.title).flowFont(.callout, weight: .semibold).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 8) {
                    ProgressLine(fraction: total > 0 ? Double(done) / Double(total) : 0).frame(maxWidth: 220)
                    Text(verbatim: "%@ / %@ gelernt".localizedText("\(done)", "\(total)")).flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
                }
            }
            Spacer(minLength: 8)
            Button { vm.studyQueue = nil } label: { Text(flow: "Runde beenden") }.buttonStyle(.flow)
            Button { vm.openQueueDocument(in: session) } label: { Label("Weiterlernen", systemImage: "play.fill") }.buttonStyle(.flowPrimary)
        }
        .padding(16)
        .flowCard(highlighted: true)
    }

    private var recentCard: some View {
        card("Weiterlesen", symbol: "clock.arrow.circlepath") {
            if recent.isEmpty {
                Text(flow: "Hier erscheinen Dokumente, die du geöffnet hast.").flowFont(.callout).foregroundStyle(.secondary).frame(minHeight: 60)
            } else {
                VStack(spacing: 4) { ForEach(recent) { recentRow($0) } }
            }
        }
    }

    private func recentRow(_ doc: LibraryDocument) -> some View {
        let progress = vm.documentProgress[doc.id]
        return Button { vm.openReader(document: doc) } label: {
            HStack(spacing: 11) {
                DocumentThumbnail(doc: doc).frame(width: 30, height: 40)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: HippoTextSanitizer.displayTitle(doc.title)).flowFont(.callout, weight: .medium).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 8) {
                        ProgressLine(fraction: progress?.fraction ?? 0, status: progress?.status ?? .unread).frame(maxWidth: 150)
                        DocumentProgressLabel(progress: progress, pageCount: doc.pageCount, isRecording: DocumentFormats.isAudioOrVideo(doc.filePath))
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").flowFont(.caption2, weight: .semibold).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 52)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(ReaderRowStyle())
    }

    // MARK: Single file

    private var fileCard: some View {
        card("Einzelne Datei öffnen", symbol: "doc.badge.plus") {
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.doc").font(.system(size: 30, weight: .light)).foregroundStyle(theme.accentText)
                Text(flow: "Datei hierher ziehen oder auswählen").flowFont(.callout, weight: .medium)
                Text(flow: "PDF, Word, PowerPoint, Excel, EPUB, Markdown, Audio und Video")
                    .flowFont(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button { if let url = vm.chooseFileForReader() { onFile(url) } } label: { Label("Datei öffnen …", systemImage: "folder") }
                    .buttonStyle(.flowPrimary)
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
        }
    }

    // MARK: Study mode

    private var studyCard: some View {
        card("Im Lernmodus durcharbeiten", symbol: "graduationcap") {
            if collections.isEmpty {
                Text(flow: "Importiere Dokumente in eine Sammlung, um sie der Reihe nach zu lernen.").flowFont(.callout).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 4) {
                    ForEach(collections.prefix(8), id: \.collection.id) { entry in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: entry.collection.name).flowFont(.callout, weight: .medium).lineLimit(1).truncationMode(.middle)
                                HStack(spacing: 8) {
                                    ProgressLine(fraction: entry.progress.fraction).frame(maxWidth: 220)
                                    Text(verbatim: "%@ / %@ gelernt".localizedText("\(entry.progress.learned)", "\(entry.progress.total)"))
                                        .flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
                                }
                            }
                            Spacer(minLength: 8)
                            Button { vm.startStudyQueue(collection: entry.collection) } label: { Label("Starten", systemImage: "play") }.buttonStyle(.flowCompact)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 48)
                    }
                }
            }
        }
    }
}

/// Row that lights up under the pointer.
struct ReaderRowStyle: ButtonStyle {
    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.10 : (hovering ? 0.06 : 0)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onHover { hovering = $0 }
        }
    }

    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }
}
