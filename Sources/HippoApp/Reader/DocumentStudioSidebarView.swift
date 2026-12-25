import FlowUI
import HippoCore
import SwiftUI

/// Side panel of the document studio: conversation, structure and terms, notes and cards of one document.
struct DocumentStudioSidebarView: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession

    var body: some View {
        VStack(spacing: 0) {
            FlowSegmented(selection: $session.studioTab, options: ReaderStudioTab.allCases.map { FlowOption($0, $0.title, systemImage: $0.symbol) }, compact: false, width: nil)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.top, 10)
            switch session.studioTab {
            case .dialog: ReaderAIPanelView(vm: vm, session: session, showsClose: false)
            case .structure: ReaderStructureView(vm: vm, session: session)
            case .notes: ReaderNotesView(vm: vm, session: session)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Chapters with check marks, technical terms and figures – all without a language model.
private struct ReaderStructureView: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    @State private var terms: [String] = []

    private var columns: [GridItem] { [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Kapitel", detail: chapterDetail) {
                    if session.outline.isEmpty { hint("Dieses Dokument enthält keine Gliederung.") } else {
                        VStack(spacing: 1) { ForEach(session.outline.prefix(400)) { ReaderChapterRow(session: session, item: $0, asksAI: true) } }
                    }
                }
                section("Fachbegriffe", detail: nil) {
                    if terms.isEmpty { hint("Keine Fachbegriffe gefunden.") } else {
                        FlowLayout(spacing: 6) {
                            ForEach(terms, id: \.self) { term in
                                Button {
                                    session.showsSidebar = true
                                    session.find(term)
                                } label: { Text(verbatim: term) }
                                    .buttonStyle(.flowCompact)
                                    .disabled(session.isRecording)
                                    .help("Alle Vorkommen im Dokument zeigen")
                            }
                        }
                    }
                }
                if !session.figures.isEmpty {
                    section("Abbildungen & Tabellen", detail: "\(session.figures.count)") {
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(session.figures) { figure in
                                Button { session.controller.highlightFigure(bbox: figure.bbox, page: figure.pageNumber) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        AssetImage(path: figure.croppedImagePath, maxHeight: 84, cornerRadius: 6, documentPath: figure.documentPath,
                                                   pageNumber: figure.pageNumber, figure: figure)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 84)
                                        Text(verbatim: "\(figure.label.isEmpty ? "Abbildung".flowLocalized : figure.label.shownFigureLabel) · \(HippoFormat.page(figure.pageNumber))")
                                            .flowFont(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .padding(7)
                                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .task(id: session.target?.token) { await loadTerms() }
    }

    private var chapterDetail: String? {
        guard !session.outline.isEmpty, session.documentID != nil else { return nil }
        let learned = session.outline.filter { session.sectionStatus($0) == .learned }.count
        return "%@ / %@ gelernt".localizedText("\(learned)", "\(session.outline.count)")
    }

    /// From the graph store; before it has been built, from the words of the document.
    private func loadTerms() async {
        let db = vm.service.db, id = session.documentID, texts = session.rows.map(\.content)
        terms = await Task.detached(priority: .utility) {
            if let id, let entries = try? StudyStudioService.buildLexicon(db: db, documentIDs: [id], limit: 28), !entries.isEmpty { return entries.map(\.term) }
            return CrossReferenceRadar.characteristicTerms(db: db, texts: texts, limit: 24)
        }.value
    }

    private func hint(_ text: String) -> some View { Text(flow: text).flowFont(.caption).foregroundStyle(.secondary) }

    private func section(_ title: String, detail: String?, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(flow: title).flowFont(.headline)
                Spacer()
                if let detail { Text(verbatim: detail).flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary) }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Highlights, notes and cards that belong to the document.
private struct ReaderNotesView: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    @State private var showsCards = false

    var body: some View {
        let cards = session.documentID.map { id in vm.studyCards(ofDocument: id) } ?? []
        VStack(spacing: 8) {
            if session.documentID == nil {
                FlowEmptyState(symbol: "note.text", title: "Noch keine Notizen", message: "Importiere die Datei, um Notizen und Karten zu speichern.".localizedText())
            } else {
                FlowSegmented(selection: $showsCards, options: [
                    FlowOption(false, "Notizen & Markierungen".localizedText()), FlowOption(true, "Karten".localizedText()),
                ], compact: true, width: nil)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                if !showsCards {
                    ReaderAnnotationList(vm: vm, session: session)
                } else if cards.isEmpty {
                    FlowEmptyState(symbol: "rectangle.on.rectangle", title: "Noch keine Karten", message: "Lege Karten aus einer KI-Antwort oder mit „Bereich markieren“ direkt auf der Seite an.".localizedText())
                } else {
                    ScrollView {
                        VStack(spacing: 6) { ForEach(cards) { row($0) } }.padding(.horizontal, 10).padding(.bottom, 10)
                    }
                }
            }
        }
        .padding(.top, 10)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ card: StudyCard) -> some View {
        Button {
            if session.isRecording { return }
            session.controller.go(toPage: card.pageNumber)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: card.kind == .occlusion ? "rectangle.dashed" : "rectangle.on.rectangle").foregroundStyle(Theme.accentText)
                    Text(verbatim: card.front).flowFont(.callout, weight: .semibold).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if !session.isRecording { Text(verbatim: HippoFormat.page(card.pageNumber)).flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary) }
                }
                if !card.back.isEmpty { Text(verbatim: card.back).flowFont(.caption).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Karte löschen", role: .destructive) { vm.deleteStudyCard(id: card.id) } }
    }
}
