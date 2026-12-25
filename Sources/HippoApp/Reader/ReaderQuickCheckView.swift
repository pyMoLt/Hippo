import FlowUI
import HippoCore
import SwiftUI

/// Two or three questions before a document or chapter is checked off. Gaps are made from the numbers of the text without
/// a model; open questions come from the language model on request.
struct ReaderQuickCheckView: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    let close: () -> Void

    @State private var cards: [StudyCard] = []
    @State private var index = 0
    @State private var isRevealed = false
    @State private var known = 0
    @State private var isLoading = true
    @State private var usesAI = false
    @State private var error: String?
    @Environment(\.flowTheme) private var theme

    private var isDone: Bool { !cards.isEmpty && index >= cards.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(flow: "Kurz abfragen").flowFont(.headline)
                Spacer()
                if !cards.isEmpty, !isDone { Text(verbatim: "\(index + 1) / \(cards.count)").flowFont(.caption, monospacedDigit: true).foregroundStyle(.secondary) }
            }
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(flow: "Fragen werden vorbereitet …").flowFont(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 90)
            } else if isDone {
                result
            } else if let card = cards.indices.contains(index) ? cards[index] : nil {
                question(card)
            } else {
                Text(verbatim: error ?? "In diesem Abschnitt gibt es keine klaren Zahlen für einen Lückentext.".flowLocalized)
                    .flowFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider().opacity(0.4)
            HStack {
                Button { load(ai: !usesAI) } label: { Label(usesAI ? "Zahlen-Lückentext" : "Fragen von der KI", systemImage: usesAI ? "number" : "sparkles") }
                    .buttonStyle(.flow)
                    .disabled(isLoading)
                Spacer()
                Button {
                    session.setStatus(.learned)
                    close()
                } label: { Label("Als gelernt abhaken", systemImage: "checkmark") }
                    .buttonStyle(.flowPrimary)
            }
        }
        .padding(16)
        .frame(width: 420)
        .task { load(ai: false) }
    }

    private func question(_ card: StudyCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: card.shownFront(revealed: isRevealed)).flowFont(.callout, weight: .medium).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if isRevealed {
                Text(verbatim: card.back)
                    .flowFont(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.success.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack(spacing: 8) {
                    Button { answer(false) } label: { Text(flow: "Nicht gewusst").frame(maxWidth: .infinity) }.buttonStyle(.flow)
                    Button { answer(true) } label: { Text(flow: "Gewusst").frame(maxWidth: .infinity) }.buttonStyle(.flowPrimary)
                }
            } else {
                Button { isRevealed = true } label: { Text(flow: "Antwort zeigen").frame(maxWidth: .infinity) }
                    .buttonStyle(.flow)
                    .keyboardShortcut(.space, modifiers: [])
            }
        }
    }

    private var result: some View {
        HStack(spacing: 12) {
            Image(systemName: known == cards.count ? "checkmark.seal.fill" : "arrow.counterclockwise.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(known == cards.count ? Theme.success : Theme.warning)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "%@ von %@ gewusst".localizedText("\(known)", "\(cards.count)")).flowFont(.callout, weight: .semibold)
                Text(flow: known == cards.count ? "Das sitzt." : "Lies die Stellen noch einmal oder merke das Dokument zum Wiederholen vor.")
                    .flowFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if known < cards.count {
                Button("Wiederholen") {
                    session.setStatus(.reviewAgain)
                    close()
                }
                .buttonStyle(.flow)
            }
        }
    }

    private func answer(_ right: Bool) {
        if right { known += 1 }
        isRevealed = false
        index += 1
    }

    private func load(ai: Bool) {
        usesAI = ai
        isLoading = true
        cards = []
        index = 0
        known = 0
        isRevealed = false
        error = nil
        let passages = session.chapterPassages(limit: ai ? 8 : 40)
        let collection = session.collectionID, title = session.target?.title ?? "", settings = vm.settings
        Task {
            if ai {
                do { cards = try await StudyStudioService.generateFlashcards(topic: title, count: 3, passages: passages, collectionID: collection, settings: settings) } catch {
                    self.error = error.localizedDescription
                }
            } else {
                let all = await Task.detached { StudyStudioService.generateNumericClozeCards(from: passages, collectionID: collection, limit: 24) }.value
                cards = Array(all.shuffled().prefix(3))
            }
            isLoading = false
        }
    }
}

extension ReaderSession {
    /// Passages of the open chapter; without chapters or with a short one, of the whole document.
    func chapterPassages(limit: Int) -> [SearchResultItem] {
        guard let target else { return [] }
        let page = controller.currentPage
        var part = rows
        if !isRecording, let i = outline.lastIndex(where: { $0.pageNumber <= page }) {
            let end = outline[(i + 1)...].first { $0.level <= outline[i].level }?.pageNumber ?? Int.max
            let chapter = rows.filter { $0.page >= outline[i].pageNumber && $0.page < max(end, outline[i].pageNumber + 1) }
            if chapter.count >= 4 { part = chapter }
        }
        // Spread over the text instead of only its beginning.
        let step = max(1, part.count / max(1, limit))
        return stride(from: 0, to: part.count, by: step).prefix(limit).enumerated().map { i, position in
            let row = part[position]
            return SearchResultItem(
                rank: i + 1, score: 1, vectorScore: 0, keywordScore: 0, chunkID: row.id, documentID: target.documentID ?? "", documentTitle: target.title,
                documentPath: target.documentPath, collectionID: collectionID, collectionName: "", moduleID: "", moduleName: "", pageNumber: row.page,
                breadcrumb: "\(target.title) > \(row.section)", contextBefore: "", matchedContent: row.content, contextAfter: "", fullPageImagePath: "", figuresOnPage: []
            )
        }
    }
}
