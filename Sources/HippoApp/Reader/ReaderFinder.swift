import FlowUI
import HippoCore
import HippoEmbedders
import SwiftUI

/// Search inside the reader: the exact words, passages with the same meaning, and what other documents say about it.
@MainActor
@Observable
final class ReaderFinder {
    enum Scope: String, CaseIterable, Identifiable {
        case exact, meaning, others
        var id: String { rawValue }
        var title: String {
            switch self {
            case .exact: "Wörtlich"
            case .meaning: "Sinngemäß"
            case .others: "Andere"
            }
        }
        var help: String {
            switch self {
            case .exact: "Genau diese Wörter in diesem Dokument"
            case .meaning: "Stellen dieses Dokuments, die davon handeln, auch mit anderen Worten"
            case .others: "Stellen in anderen Dokumenten der Bibliothek"
            }
        }
    }

    struct Hit: Identifiable {
        var id: String { item.chunkID }
        let item: SearchResultItem
        let title: String
        let excerpt: String
    }

    var scope: Scope = .exact { didSet { if scope != oldValue { load() } } }
    private(set) var query = ""
    private(set) var hits: [Scope: [Hit]] = [:]
    var selected = 0
    private(set) var isSearching = false
    private(set) var error: String?
    /// Vectors of a file that is not in the library, only in memory.
    private(set) var fileIndex: TemporaryDocumentIndex?

    @ObservationIgnored private weak var session: ReaderSession?
    @ObservationIgnored private var task: Task<Void, Never>?

    func attach(_ session: ReaderSession) { self.session = session }

    func reset() {
        task?.cancel()
        fileIndex?.cancel()
        (query, hits, selected, isSearching, error, fileIndex) = ("", [:], 0, false, nil, nil)
        scope = .exact
    }

    /// New search. Words that do not occur literally are looked for by their meaning at once.
    func start(_ text: String, scope wanted: Scope? = nil) {
        guard let session else { return }
        task?.cancel()
        (query, hits, selected, isSearching, error) = (text, [:], 0, false, nil)
        session.controller.clearFind()
        let first = wanted ?? scope
        if first == .exact {
            session.controller.find(text)
            if !session.controller.findResults.isEmpty || session.isRecording { return scope = .exact }
        }
        let next: Scope = first == .exact ? .meaning : first
        if scope == next { load() } else { scope = next }
    }

    var count: Int { scope == .exact ? session?.controller.findResults.count ?? 0 : hits[scope]?.count ?? 0 }

    func step(_ delta: Int) {
        guard let session else { return }
        if scope == .exact { return session.controller.stepFind(delta) }
        guard count > 0 else { return }
        show((selected + delta + count) % count)
    }

    func show(_ index: Int) {
        guard let session, let list = hits[scope], list.indices.contains(index) else { return }
        selected = index
        let hit = list[index].item
        if scope == .others {
            session.openSplit(SourceAnchor(hit: hit, index: 0))
        } else {
            // The sentence that fits; a passage can fill the whole page.
            session.controller.jump(page: hit.pageNumber, text: list[index].excerpt.trimmingCharacters(in: CharacterSet(charactersIn: "… ")), exactly: true)
            if !session.controller.lastJumpMatchedExactly { session.controller.jump(page: hit.pageNumber, text: hit.matchedContent) }
        }
    }

    private func load() {
        guard let session, !query.isEmpty, !session.isRecording else { return }
        selected = 0
        if scope == .exact {
            if session.controller.findResults.isEmpty { session.controller.find(query) }
            return
        }
        session.controller.clearFind()
        guard hits[scope] == nil else { return }
        let scope = scope, query = query
        task?.cancel()
        isSearching = true
        error = nil
        task = Task { [weak self] in
            do {
                let found = try await self?.search(query, in: scope) ?? []
                guard let self, !Task.isCancelled else { return }
                hits[scope] = found.map { item in
                    // The innermost section: the list is narrow, and the chapter is the same for many hits.
                    var place = ReaderWindowView.sectionName(item.breadcrumb, page: item.pageNumber).components(separatedBy: " › ").last ?? ""
                    if place.isEmpty, scope == .meaning { place = session.outline.last { $0.pageNumber <= item.pageNumber }?.title ?? "" }
                    let title = scope == .others ? HippoTextSanitizer.displayTitle(item.documentTitle) : place
                    return Hit(item: item, title: title, excerpt: DocumentExplorer.excerpt(HippoTextSanitizer.cleanText(item.matchedContent), query: query))
                }
                isSearching = false
                // Like the literal search: go to the first place. Another document is only opened on request.
                if scope == .meaning { show(0) }
            } catch is CancellationError {
            } catch {
                self?.isSearching = false
                self?.error = error.localizedDescription
            }
        }
    }

    private func search(_ query: String, in scope: Scope) async throws -> [SearchResultItem] {
        guard let session else { return [] }
        let vm = session.vm, id = session.documentID
        if scope == .others {
            let area = vm.hasSelection ? vm.currentScopeFilter : ScopeFilter(useUISelection: false)
            let found = try await vm.service.search(query: query, scope: area, contextChunks: 0, includeFigures: false, topK: 30, source: "reader", content: .text).results
            return Array(found.filter { $0.documentID != id }.prefix(12))
        }
        if let id {
            return try await vm.service.search(query: query, scope: ScopeFilter(documentIDs: [id], useUISelection: false), contextChunks: 0,
                                               includeFigures: false, topK: 12, source: "reader", content: .text).results
        }
        return ReaderContextBuilder.sources(try await index(for: session).search(query, limit: 12), of: session.passage)
    }

    /// Index of a single file; built on the first search by meaning or the first question.
    func index(for session: ReaderSession) -> TemporaryDocumentIndex {
        if let fileIndex { return fileIndex }
        let pages = session.pageTexts
        let new = TemporaryDocumentIndex(passages: DocumentExplorer.passages(pages: pages, documentID: "", title: session.target?.title ?? ""), vm: session.vm)
        fileIndex = new
        return new
    }
}

/// Vectors of a file outside the library. They are computed on this Mac, kept in memory and gone with the document.
@MainActor
@Observable
final class TemporaryDocumentIndex {
    let passages: [DocumentExplorer.Passage]
    /// 0…1 while the vectors are being computed.
    private(set) var progress: Double?
    @ObservationIgnored private var vectors: [[Float]] = []
    @ObservationIgnored private var preparation: Task<Void, any Error>?
    @ObservationIgnored private weak var vm: AppViewModel?

    init(passages: [DocumentExplorer.Passage], vm: AppViewModel) {
        self.passages = passages
        self.vm = vm
    }

    var isReady: Bool { !passages.isEmpty && vectors.count == passages.count }

    func cancel() { preparation?.cancel() }

    /// Joins a preparation that is already running.
    private func prepare() async throws {
        if isReady || passages.isEmpty { return }
        let running = preparation ?? Task { [weak self] in
            defer { self?.progress = nil; self?.preparation = nil }
            while let self, !isReady {
                try Task.checkCancellation()
                let batch = passages[vectors.count..<min(vectors.count + 8, passages.count)]
                progress = Double(vectors.count) / Double(passages.count)
                let engine = try await engine()
                vectors += try await engine.embedDocuments(batch.map { (title: $0.breadcrumb, body: $0.text) }, dimension: vm?.settings.embeddingDimension ?? .d768)
            }
        }
        preparation = running
        try await running.value
    }

    /// Waits for the vectors, but not longer than this; the work goes on for the next question.
    func prepare(within seconds: Double) async {
        guard !isReady, !passages.isEmpty else { return }
        let work = Task { try? await prepare() }
        let start = Date()
        while !isReady, !Task.isCancelled, Date().timeIntervalSince(start) < seconds, preparation != nil || Date().timeIntervalSince(start) < 0.5 {
            try? await Task.sleep(for: .milliseconds(100))
        }
        _ = work
    }

    func search(_ query: String, limit: Int) async throws -> [DocumentExplorer.Passage] {
        try await prepare()
        try Task.checkCancellation()
        return try await ranked(query, limit: limit)
    }

    /// For a question that should not wait: by meaning when the vectors are there, else by words.
    func passagesNow(_ query: String, limit: Int) async -> [DocumentExplorer.Passage] {
        (try? await ranked(query, limit: limit)) ?? DocumentExplorer.rank(passages, query: query, queryVector: nil, vectors: [], limit: limit)
    }

    private func ranked(_ query: String, limit: Int) async throws -> [DocumentExplorer.Passage] {
        let vector = isReady ? try await engine().embedQuery(query, dimension: vm?.settings.embeddingDimension ?? .d768) : nil
        let passages = passages, vectors = isReady ? vectors : []
        return await Task.detached { DocumentExplorer.rank(passages, query: query, queryVector: vector, vectors: vectors, limit: limit) }.value
    }

    private func engine() async throws -> any EmbeddingBackend {
        guard let service = vm?.service else { throw CancellationError() }
        return try await service.queryEngine(for: service.db.activeVectorSpace())
    }
}

/// Hits of the search in the side list.
struct ReaderSearchList: View {
    @Bindable var session: ReaderSession

    private var finder: ReaderFinder { session.finder }
    private var controller: ReaderController { session.controller }

    var body: some View {
        @Bindable var finder = session.finder
        VStack(spacing: 8) {
            if !session.isRecording {
                FlowSegmented(selection: $finder.scope, options: ReaderFinder.Scope.allCases.map { FlowOption($0, $0.title) }, compact: true, width: nil)
                    .frame(maxWidth: .infinity)
                    .help(finder.scope.help)
            }
            if finder.isSearching {
                VStack(spacing: 6) {
                    if let progress = finder.fileIndex?.progress {
                        ProgressView(value: progress).tint(Theme.accent)
                        note("Dokument wird für die Suche vorbereitet …")
                    } else {
                        ProgressView().controlSize(.small)
                        note(finder.scope == .others ? "Suche in der Bibliothek …" : "Suche in diesem Dokument …")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
            } else if let error = finder.error {
                note(error)
            } else if finder.query.isEmpty {
                note("Oben ein Wort, ein Thema oder eine Frage eingeben")
            } else if finder.count == 0 {
                note("Keine Treffer")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if finder.scope == .exact { exactHits } else { meaningHits }
                }
                .padding(.horizontal, 6)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(flow: text).flowFont(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 8)
    }

    @ViewBuilder private var exactHits: some View {
        ForEach(Array(controller.findResults.enumerated()), id: \.offset) { i, selection in
            let page = selection.pages.first.flatMap { controller.document?.index(for: $0) }.map { $0 + 1 } ?? 0
            row(place: HippoFormat.page(page), title: "", text: controller.context(of: selection), isSelected: i == controller.findIndex) {
                controller.findIndex = i
                controller.show(selection)
            }
        }
    }

    @ViewBuilder private var meaningHits: some View {
        ForEach(Array((finder.hits[finder.scope] ?? []).enumerated()), id: \.element.id) { i, hit in
            row(place: HippoFormat.page(hit.item.pageNumber), title: hit.title, text: hit.excerpt,
                isSelected: i == finder.selected && (finder.scope == .meaning || session.splitDocumentID == hit.item.documentID)) { finder.show(i) }
                .help(finder.scope == .others ? "Daneben öffnen" : "Zur Stelle springen")
        }
    }

    private func row(place: String, title: String, text: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: place).font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.accentText).fixedSize()
                    if !title.isEmpty { Text(verbatim: title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Text(verbatim: text).font(.system(size: 11.5)).lineLimit(title.isEmpty ? 2 : 4).multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "2 / 12" with arrows, for the kind of hits that is shown.
struct ReaderFindStepper: View {
    let session: ReaderSession

    var body: some View {
        let finder = session.finder
        if finder.count > 0 {
            HStack(spacing: 2) {
                Text(verbatim: "\((finder.scope == .exact ? session.controller.findIndex : finder.selected) + 1) / \(finder.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                Button { finder.step(-1) } label: { Image(systemName: "chevron.up") }.help("Vorheriger Treffer")
                Button { finder.step(1) } label: { Image(systemName: "chevron.down") }.help("Nächster Treffer (↩)")
            }
        }
    }
}
