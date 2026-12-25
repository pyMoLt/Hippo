import AppKit
import HippoCore
import SwiftUI

/// Part of a page chosen for a question.
struct ReaderAreaPicture: Equatable {
    var path: String
    var page: Int
    var region: NormalizedRect
}

/// Conversation about the open document. Sources keep their number for the whole conversation, so that every `[n]`
/// stays valid, also in a dialogue that is continued days later.
@MainActor
@Observable
final class ReaderDialog {
    private(set) var chatID = UUID().uuidString
    private(set) var documentID: String?
    var messages: [ReaderChatMessage] = []
    var anchors: [SourceAnchor] = []
    var mode: ReaderContextMode = .passage
    var draft = ""
    /// nil = follow the recommendation for the open page.
    var picturePreference: Bool?
    var area: ReaderAreaPicture?
    var live: AISynthesisStreamState?
    /// "Suche in diesem Dokument …"
    var status: String?
    @ObservationIgnored var isStored = true
    @ObservationIgnored private var sources: [SearchResultItem] = []
    @ObservationIgnored private var firstVisibleSource = 0
    @ObservationIgnored private var exchanges: [ConversationExchange] = []
    @ObservationIgnored private var coalescer = StreamCoalescer<AISynthesisStreamState>()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private weak var vm: AppViewModel?

    init(vm: AppViewModel) { self.vm = vm }

    var isBusy: Bool { live != nil || status != nil }

    // MARK: Conversations of a document

    func load(documentID id: String?) {
        stop()
        documentID = id
        picturePreference = nil
        area = nil
        draft = ""
        if let id, let chat = try? vm?.service.db.readerChats(documentID: id).first { show(chat) } else { startNew() }
    }

    func startNew() {
        stop()
        chatID = UUID().uuidString
        messages = []
        anchors = []
        sources = []
        firstVisibleSource = 0
        exchanges = []
    }

    func show(_ chat: ReaderChat) {
        startNew()
        chatID = chat.id
        mode = chat.mode
        messages = chat.messages
        anchors = chat.anchors
        sources = anchors.map { SearchResultItem(anchor: $0, documentPath: vm?.document(id: $0.documentID)?.filePath ?? "") }
        var question: String?
        for message in messages {
            if message.role == .user { question = message.text } else if let q = question {
                // The first round carries the stored excerpts, so that the model knows the sources again.
                exchanges.append(ConversationExchange(question: q, answer: message.text, fullPrompt: exchanges.isEmpty ? ReaderContextBuilder.restoredPrompt(q, anchors) : nil))
                question = nil
            }
        }
    }

    func setVerified(index: Int, _ verified: Bool) {
        guard let i = anchors.firstIndex(where: { $0.index == index }) else { return }
        anchors[i].verifiedByUser = verified
        save()
    }

    private func save() {
        guard isStored, let documentID, !messages.isEmpty else { return }
        // The last answer carries the complete list of sources.
        if let last = messages.lastIndex(where: { $0.role == .assistant }) { messages[last].anchors = anchors }
        try? vm?.service.db.saveReaderChat(ReaderChat(id: chatID, documentID: documentID, mode: mode, messages: messages))
    }

    // MARK: Questions

    func stop() {
        task?.cancel()
        task = nil
        if let live, !live.answerText.isEmpty { finish(live) }
        live = nil
        status = nil
    }

    /// `picture`: page or area as an image for models that see pictures.
    func ask(_ question: String, passage: ReaderContextBuilder.Passage, picture: ReaderAreaPicture?, material: Material = .init()) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isBusy, let vm else { return }
        let mode = mode
        var material = material
        if passage.selection.isEmpty, picture == nil, let last = messages.last(where: { $0.role == .user }),
           DocumentExplorer.continuesConversation(question, previousPage: last.page, page: passage.page) { material.previousQuestion = last.text }
        let turn = ReaderAnswerExtras.turn(question, previousQuestion: messages.last { $0.role == .user }?.text, quizPrompt: ReaderAnswerExtras.quizPrompt.flowLocalized)
        messages.append(ReaderChatMessage(role: .user, text: question, mode: mode, page: passage.page))
        draft = ""
        status = mode == .passage ? "Lese die Stelle …" : (mode == .library ? "Suche hier und in der Bibliothek …"
            : (material.chapter != nil ? "Lese das Kapitel …" : (material.previousQuestion == nil && DocumentExplorer.asksAboutWhole(question) ? "Lese das ganze Dokument …" : "Suche in diesem Dokument …")))
        task = Task { [weak self] in
            var found: [SearchResultItem] = []
            do {
                found = try await Self.sources(mode, question: question, passage: passage, material: material, vm: vm)
            } catch is CancellationError {
                return
            } catch {
                self?.fail(error.localizedDescription, passage: passage)
                return
            }
            guard let self, !Task.isCancelled else { return }
            if let picture { found.insert(Self.pictureSource(picture, passage: passage), at: 0) }
            guard !found.isEmpty else { return fail("Zu dieser Frage wurde hier nichts gefunden.".flowLocalized, passage: passage) }
            let merged = ReaderContextBuilder.extend(sources, firstVisible: firstVisibleSource, with: found)
            sources = merged.sources
            if merged.firstVisible > firstVisibleSource {
                // Earlier rounds stay as question and answer, without the texts they were based on.
                firstVisibleSource = merged.firstVisible
                exchanges = exchanges.suffix(4).map { ConversationExchange(question: $0.question, answer: $0.answer) }
            }
            rebuildAnchors()
            status = nil
            await answer(question, passage: passage, start: merged.sources.count - merged.added, continues: material.previousQuestion != nil, turn: turn, vm: vm)
        }
    }

    /// What the session knows about the document beyond the open page.
    struct Material {
        var outline: [TOCItem] = []
        var chapter: TOCItem?
        /// Set when the question goes on with the one before it.
        var previousQuestion: String?
        /// Texts of all pages when the file is not in the library, and its vectors once a search has computed them.
        var filePages: [String]?
        var fileIndex: TemporaryDocumentIndex?
    }

    private static func sources(_ mode: ReaderContextMode, question: String, passage: ReaderContextBuilder.Passage, material: Material,
                                vm: AppViewModel) async throws -> [SearchResultItem] {
        let local = ReaderContextBuilder.passageSources(passage)
        if mode == .passage { return local }
        let marked = passage.selection.isEmpty ? [] : Array(local.prefix(1))
        let count = max(4, vm.settings.maxChunksForLLM)
        if mode == .document { return marked + (try await documentSources(question, passage: passage, material: material, count: count, vm: vm)) }
        // Library: the open document has its say first, then the others. Without the split a textbook could push it out.
        // The open page belongs to it only when the question points there; the search then has to know what it is about.
        let refers = material.previousQuestion == nil && DocumentExplorer.refersToPlace(question)
        let own = marked.isEmpty && refers ? Array(local.prefix(1)) : marked
        var query = material.previousQuestion.map { "\($0) \(question)" } ?? question
        if !passage.selection.isEmpty {
            query += " " + passage.selection.prefix(300)
        } else if refers {
            let db = vm.service.db
            let terms = await Task.detached { CrossReferenceRadar.characteristicTerms(db: db, texts: [passage.pageText], limit: 8) }.value
            query = ([passage.section.components(separatedBy: " › ").last ?? ""] + terms).filter { !$0.isEmpty }.joined(separator: " ")
            if query.isEmpty { query = question }
        }
        let found = try await vm.service.search(
            query: query, scope: ReaderContextBuilder.searchScope(.library, documentID: passage.documentID, libraryScope: vm.hasSelection ? vm.currentScopeFilter : nil),
            contextChunks: 0, includeFigures: false, topK: count * 3, source: "reader", content: .text).results
        let others = found.filter { $0.documentID != passage.documentID }.prefix(max(4, count * 2 / 3))
        return own + (try await hits(query, passage: passage, material: material, count: max(3, count / 2), vm: vm)) + others
    }

    /// A chapter or the whole text when the question means that, else the best places.
    private static func documentSources(_ question: String, passage: ReaderContextBuilder.Passage, material: Material, count: Int,
                                        vm: AppViewModel) async throws -> [SearchResultItem] {
        let whole = material.previousQuestion == nil && DocumentExplorer.asksAboutWhole(question)
        let query = material.previousQuestion.map { "\($0) \(question)" } ?? question
        // A question about numbers looks at more places and keeps those that have some.
        if material.chapter == nil, DocumentExplorer.asksForNumbers(question) {
            let found = try await hits(query, passage: passage, material: material, count: 60, vm: vm)
            return DocumentExplorer.richInNumbers(found, limit: max(count, 14), text: \.matchedContent, page: \.pageNumber)
        }
        guard material.chapter != nil || whole else { return try await hits(query, passage: passage, material: material, count: max(count, material.filePages == nil ? 0 : 10), vm: vm) }
        let db = vm.service.db
        return await Task.detached {
            let id = passage.documentID
            var texts = material.filePages.map { DocumentExplorer.passages(pages: $0, documentID: id, title: passage.documentTitle) }
                ?? (try? DocumentExplorer.passages(db: db, documentID: id)) ?? []
            if let chapter = material.chapter { texts = DocumentExplorer.passages(of: chapter, in: texts, outline: material.outline) }
            let chosen = DocumentExplorer.overview(texts, vectors: material.filePages == nil ? DocumentExplorer.vectors(db: db, documentID: id) : [:])
            return ReaderContextBuilder.sources(chosen, of: passage, outline: material.chapter == nil ? DocumentExplorer.outlineText(material.outline) : "")
        }.value
    }

    private static func hits(_ question: String, passage: ReaderContextBuilder.Passage, material: Material, count: Int, vm: AppViewModel) async throws -> [SearchResultItem] {
        if let pages = material.filePages {
            if let index = material.fileIndex, !index.passages.isEmpty {
                // By meaning when the vectors are there in a few seconds, else by words.
                await index.prepare(within: 8)
                let found = await index.passagesNow(question, limit: count)
                if !found.isEmpty { return ReaderContextBuilder.sources(found, of: passage) }
            }
            return await Task.detached { ReaderContextBuilder.unindexedSources(pages: pages, query: question, passage: passage, limit: count) }.value
        }
        return try await vm.service.search(query: question, scope: ReaderContextBuilder.searchScope(.document, documentID: passage.documentID, libraryScope: nil),
                                           contextChunks: 0, includeFigures: false, topK: count, source: "reader", content: .text).results
    }

    private static func pictureSource(_ picture: ReaderAreaPicture, passage: ReaderContextBuilder.Passage) -> SearchResultItem {
        let whole = picture.region.width > 0.98 && picture.region.height > 0.98
        let label = (whole ? "Seite %@ als Bild" : "Ausschnitt von Seite %@ als Bild").localizedText("\(picture.page)")
        let id = "reader:\(passage.documentID):\(picture.page):image:\((picture.path as NSString).lastPathComponent)"
        let figure = FigureResultItem(
            figureID: id, documentID: passage.documentID, documentTitle: passage.documentTitle, documentPath: passage.documentPath,
            collectionName: "", moduleName: "", pageNumber: picture.page, breadcrumb: passage.documentTitle, label: label, caption: "",
            surroundingContext: "", croppedImagePath: picture.path, fullPageImagePath: "", bbox: picture.region, score: 1
        )
        var item = SearchResultItem(
            rank: 1, score: 1, vectorScore: 0, keywordScore: 0, chunkID: id, documentID: passage.documentID, documentTitle: passage.documentTitle,
            documentPath: passage.documentPath, collectionID: passage.collectionID, collectionName: "", moduleID: "", moduleName: "",
            pageNumber: picture.page, breadcrumb: "\(passage.documentTitle) > \(label)", contextBefore: "", matchedContent: label, contextAfter: "",
            fullPageImagePath: "", figuresOnPage: []
        )
        item.figure = figure
        return item
    }

    private func answer(_ question: String, passage: ReaderContextBuilder.Passage, start: Int, continues: Bool, turn: ReaderAnswerExtras.Turn, vm: AppViewModel) async {
        let mayAskLibrary = vm.settings.readerAsksLibrary && mode != .library && turn == .question
        let extras = ReaderAnswerExtras.instruction(turn, suggestsQuestions: vm.settings.readerSuggestsQuestions, mayAskLibrary: mayAskLibrary,
                                                     asked: messages.last { $0.role == .assistant }?.text ?? "")
        let note = ReaderContextBuilder.instruction(mode, title: passage.documentTitle, page: passage.page, timestamp: passage.timestamp,
                                                    hasSelection: !passage.selection.isEmpty,
                                                    aboutPlace: !continues && (!passage.selection.isEmpty || DocumentExplorer.refersToPlace(question)), extras: extras)
        guard let state = await stream("\(question)\n\n(\(note))", sample: question, start: start, passage: passage, vm: vm) else { return }
        if mayAskLibrary, let terms = ReaderAnswerExtras.split(state.answerText).librarySearch {
            await answerFromLibrary(question, terms: terms, passage: passage, vm: vm)
        } else {
            finish(state)
        }
        live = nil
    }

    /// The model has found that the open document does not answer the question, and named what to look for elsewhere.
    private func answerFromLibrary(_ question: String, terms: String, passage: ReaderContextBuilder.Passage, vm: AppViewModel) async {
        live = nil
        status = "Steht nicht im Dokument, suche in der Bibliothek …"
        let scope = vm.hasSelection ? vm.currentScopeFilter : ScopeFilter(useUISelection: false)
        let hits = (try? await vm.service.search(query: terms.isEmpty ? question : "\(question) \(terms)", scope: scope, contextChunks: 0, includeFigures: false, topK: 16, source: "reader", content: .text).results) ?? []
        guard !Task.isCancelled else { return }
        let merged = ReaderContextBuilder.extend(sources, firstVisible: firstVisibleSource, with: Array(hits.filter { $0.documentID != passage.documentID }.prefix(max(4, vm.settings.maxChunksForLLM))))
        guard merged.added > 0 else {
            status = nil
            return finish(AISynthesisStreamState(isGenerating: false, answerText: "Dazu steht weder in den gefundenen Stellen dieses Dokuments noch in deiner Bibliothek etwas.".flowLocalized))
        }
        sources = merged.sources
        rebuildAnchors()
        status = nil
        let note = ReaderAnswerExtras.libraryInstruction(title: passage.documentTitle, suggestsQuestions: vm.settings.readerSuggestsQuestions)
        guard let state = await stream("\(question)\n\n(\(note))", sample: question, start: merged.sources.count - merged.added, passage: passage, vm: vm) else { return }
        finish(state)
    }

    /// One request to the model, shown while it is written. Nil when it was stopped or failed.
    private func stream(_ query: String, sample: String, start: Int, passage: ReaderContextBuilder.Passage, vm: AppViewModel) async -> AISynthesisStreamState? {
        var settings = vm.settings
        // A picture the user has chosen is sent, whatever the limit for pictures of ordinary hits.
        settings.maxImagesForLLM = max(1, settings.maxImagesForLLM)
        let sources = sources, exchanges = exchanges
        live = AISynthesisStreamState(isGenerating: true)
        let last = StreamBox()
        await HippoLLMService.shared.streamRAGSynthesis(
            query: query, chunks: sources, settings: settings, history: exchanges, newSourcesStartIndex: start, useAllChunks: true, languageSample: sample
        ) { state in
            last.set(state)
            var shown = state
            shown.answerText = ReaderAnswerExtras.split(state.answerText).text
            let visible = shown
            Task { @MainActor [weak self] in self?.showStreamed(visible) }
        }
        guard !Task.isCancelled else { return nil }
        guard let state = last.get() else { fail("Keine Antwort erhalten.".flowLocalized, passage: passage); return nil }
        if state.answerText.isEmpty { fail(state.errorMessage ?? "Keine Antwort erhalten.".flowLocalized, passage: passage); return nil }
        self.exchanges.append(ConversationExchange(question: query, answer: state.answerText, fullPrompt: state.fullPrompt,
                                                   promptImages: state.promptImages, rawAnswer: state.rawText))
        return state
    }

    /// Bundles token-level updates to ~28 per second, like the chat.
    private func showStreamed(_ state: AISynthesisStreamState) {
        guard live != nil else { return }
        switch coalescer.submit(state, isBoundary: !state.isGenerating, now: ProcessInfo.processInfo.systemUptime) {
        case .apply: live = state
        case .schedule(let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, live != nil, let pending = coalescer.flush(now: ProcessInfo.processInfo.systemUptime) else { return }
                live = pending
            }
        case .merged: break
        }
    }

    private func finish(_ state: AISynthesisStreamState) {
        let page = messages.last?.page ?? 1
        // Numbers without a source are removed instead of leading nowhere.
        let known = Set(anchors.map(\.index))
        let parts = ReaderAnswerExtras.split(state.answerText)
        guard !parts.text.isEmpty else { return }
        let text = CitationIndexing.rewrite(parts.text) { numbers in
            let valid = numbers.filter(known.contains)
            return valid.isEmpty ? "" : "[\(valid.map(String.init).joined(separator: ", "))]"
        }
        messages.append(ReaderChatMessage(role: .assistant, text: text, mode: mode, page: page, anchors: anchors, modelUsed: state.modelUsed, suggestions: parts.questions))
        save()
    }

    private func fail(_ message: String, passage: ReaderContextBuilder.Passage) {
        status = nil
        live = nil
        error = message
        // The question goes back into the field, so that it can be sent again.
        if let last = messages.last, last.role == .user {
            draft = last.text
            messages.removeLast()
        }
    }

    var error: String?

    private func rebuildAnchors() {
        let verified = Set(anchors.filter(\.verifiedByUser).map(\.id))
        anchors = sources.enumerated().map { offset, hit in
            var anchor = SourceAnchor(hit: hit, index: offset + 1)
            anchor.verifiedByUser = verified.contains(anchor.id)
            return anchor
        }
    }
}
