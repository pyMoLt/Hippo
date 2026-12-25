import AppKit
import HippoCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Readers, reading progress and study queue

extension AppViewModel {
    // MARK: Where a document opens

    /// A separate window that already shows the document moves; else the separate window used last, else the tab.
    /// A click inside the tab stays in the tab.
    func readerSession(for documentID: String?) -> ReaderSession {
        if let documentID, let open = detachedReaders.first(where: { $0.documentID == documentID }) { return open }
        if activeTab == .reader, settingsPage == nil { return mainReader }
        return detachedReaders.last ?? mainReader
    }

    func show(_ target: ReaderTarget, in session: ReaderSession? = nil, mode: ReaderWorkspaceMode? = nil) {
        recordRecentDocument(target.documentID)
        let session = session ?? readerSession(for: target.documentID)
        if session === mainReader, settingsPage == nil, activeTab != .reader { session.origin = activeTab }
        session.open(target)
        if let mode { session.mode = mode }
        bringForward(session)
    }

    /// Back to the page the document was opened from, the search at the same place as before.
    func leaveReader() {
        guard let origin = mainReader.origin else { return }
        returnsToResults = origin == .ask
        activeTab = origin
    }

    func bringForward(_ session: ReaderSession) {
        if session === mainReader {
            settingsPage = nil
            activeTab = .reader
            showMainWindow()
        } else {
            session.window?.makeKeyAndOrderFront(nil)
        }
    }

    /// Moves the open document into its own window; the tab shows its start page again.
    func detachReader() {
        guard mainReader.target != nil else { return }
        let session: ReaderSession = mainReader
        session.isDetached = true
        mainReader = ReaderSession(vm: self)
        detachedReaders.append(session)
        openWindowAction?(id: "reader", value: session.id)
    }

    func dockReader(_ session: ReaderSession) {
        guard let i = detachedReaders.firstIndex(where: { $0 === session }) else { return }
        detachedReaders.remove(at: i)
        mainReader.end()
        session.isDetached = false
        let window = session.window
        session.window = nil
        mainReader = session
        bringForward(session)
        window?.close()
    }

    /// The window was closed by the user.
    func readerWindowClosed(_ id: UUID) {
        guard let i = detachedReaders.firstIndex(where: { $0.id == id }) else { return }
        detachedReaders[i].end()
        detachedReaders.remove(at: i)
    }

    // MARK: Opening single files

    /// Opens a file without adding it to the library.
    func openFileInStudio(_ url: URL, in session: ReaderSession? = nil) {
        let path = url.standardizedFileURL.path
        let title = HippoTextSanitizer.displayTitle(url.deletingPathExtension().lastPathComponent)
        if let known = documents.first(where: { $0.filePath == path }) {
            return show(ReaderTarget(documentID: known.id, documentPath: path, title: title, pageNumber: 1, isExplicitPlace: false), in: session, mode: .studio)
        }
        show(ReaderTarget(documentID: nil, documentPath: path, title: title, pageNumber: 1, isExplicitPlace: false), in: session, mode: .studio)
    }

    /// Imports a file and shows it as soon as it is indexed.
    func importAndOpen(_ url: URL) {
        openAfterImport = Self.canonicalPath(url)
        beginImport([url])
    }

    /// Same form as the import queue uses, also for files behind a symbolic link.
    static func canonicalPath(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// Called for each imported file; the document can be an older one with the same content.
    func openImportedDocument(_ url: URL, documentID: String) {
        guard let path = openAfterImport, path == Self.canonicalPath(url) else { return }
        openAfterImport = nil
        refreshLibrary()
        if let document = document(id: documentID) { openReader(document: document) }
    }

    /// Documents were removed from the library: readers, study queue and progress must not hold on to them.
    func forgetDocuments(_ ids: Set<String>) {
        for id in ids {
            documentProgress[id] = nil
            unsavedProgress.remove(id)
        }
        if !learnedDocumentIDs.isDisjoint(with: ids) { learnedDocumentIDs.subtract(ids) }
        if var queue = studyQueue, queue.documentIDs.contains(where: ids.contains) {
            queue.remove(ids)
            studyQueue = queue.documentIDs.isEmpty ? nil : queue
        }
        for session in [mainReader].compactMap({ $0 }) + detachedReaders {
            if let id = session.splitDocumentID, ids.contains(id) { session.splitDocumentID = nil }
            if let id = session.documentID, ids.contains(id) { session.closeDocument() }
        }
    }

    static let readableTypes: [UTType] = DocumentFormats.supportedExtensions.compactMap { UTType(filenameExtension: $0) }

    func chooseFileForReader() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Datei öffnen".localizedText()
        panel.prompt = "Öffnen".localizedText()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = Self.readableTypes
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Progress

    func loadProgress() {
        flushProgress()
        documentProgress = (try? service.db.allDocumentProgress()) ?? [:]
        learnedDocumentIDs = Set(documentProgress.values.filter(\.isLearned).map(\.documentID))
    }

    /// Changes the progress at once everywhere it is shown and stores it at most every five seconds.
    func updateProgress(_ documentID: String, _ change: (inout DocumentProgress) -> Void) {
        // A removed document must not get a new entry when its reader closes.
        guard document(id: documentID) != nil else { return }
        let old = documentProgress[documentID] ?? DocumentProgress(documentID: documentID, totalPages: document(id: documentID)?.pageCount ?? 0)
        var new = old
        change(&new)
        guard new != old else { return }
        new.updatedAt = Date().timeIntervalSince1970
        documentProgress[documentID] = new
        if new.isLearned != learnedDocumentIDs.contains(documentID) {
            if new.isLearned { learnedDocumentIDs.insert(documentID) } else { learnedDocumentIDs.remove(documentID) }
        }
        unsavedProgress.insert(documentID)
        guard progressSaveTask == nil else { return }
        progressSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.flushProgress()
        }
    }

    func flushProgress() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        let waiting = unsavedProgress
        unsavedProgress = []
        for id in waiting {
            // A document that was opened and left untouched needs no entry.
            guard let progress = documentProgress[id] else { continue }
            try? service.db.saveDocumentProgress(progress)
        }
    }

    func setProgressStatus(_ status: DocumentProgressStatus, documentIDs: [String]) {
        for id in documentIDs { updateProgress(id) { $0.setStatus(status) } }
        flushProgress()
    }

    func progress(of documents: [LibraryDocument]) -> GroupProgress { GroupProgress(documentIDs: documents.map(\.id), progress: documentProgress) }

    func studyCards(ofDocument id: String) -> [StudyCard] {
        _ = studyCards.count // follows new and deleted cards
        return (try? service.db.listStudyCards(documentIDs: [id])) ?? []
    }

    // MARK: Study queue

    /// Starts working through documents one after the other, at the first one that is not learned yet.
    func startStudyQueue(title: String, documentIDs: [String], startAt: String? = nil, ordering: StudyQueueOrdering = .planOrder, planStepID: String? = nil,
                         chapters: [String: [ClosedRange<Int>]] = [:]) {
        let known = documentIDs.filter { document(id: $0) != nil }
        guard !known.isEmpty else { return showToast("Hier gibt es keine Dokumente zum Lernen") }
        var queue = StudyQueueState(title: title, documentIDs: known, ordering: ordering, planStepID: planStepID, chapters: chapters)
        queue.select(startAt ?? known.first { !queue.isDone($0, documentProgress[$0]) } ?? known[0])
        studyQueue = queue
        openQueueDocument(in: detachedReaders.last { $0.mode == .study } ?? mainReader)
    }

    func startStudyQueue(collection: LibraryCollection) {
        startStudyQueue(title: collection.name, documentIDs: folderOrder(documents.filter { $0.collectionID == collection.id }), ordering: .folderOrder)
    }

    func folderOrder(_ documents: [LibraryDocument]) -> [String] {
        documents.sorted { $0.filePath.localizedStandardCompare($1.filePath) == .orderedAscending }.map(\.id)
    }

    /// Documents to study together with this one: the closest folder that holds at least three, else the collection.
    /// A collection can have hundreds of documents, a folder is a topic.
    nonisolated static func studyGroup(of document: LibraryDocument, in documents: [LibraryDocument]) -> (folder: String?, documents: [LibraryDocument]) {
        let collection = documents.filter { $0.collectionID == document.collectionID }
        var folder = (document.filePath as NSString).deletingLastPathComponent
        while folder.count > 1 {
            let group = collection.filter { $0.filePath.hasPrefix(folder + "/") }
            if group.count == collection.count { break }
            if group.count >= 3 { return ((folder as NSString).lastPathComponent, group) }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return (nil, collection)
    }

    /// "Lernmodus" without a queue: the folder of the open document.
    func ensureStudyQueue(for session: ReaderSession) {
        guard let document = session.document else { return }
        if let queue = studyQueue, queue.documentIDs.contains(document.id) {
            studyQueue?.select(document.id)
            return
        }
        let group = Self.studyGroup(of: document, in: documents)
        let title = group.folder.map { ImportSuggester.displayName(forFolder: $0) } ?? collectionName(document.collectionID)
        studyQueue = StudyQueueState(title: title, documentIDs: folderOrder(group.documents), startAt: document.id, ordering: .folderOrder)
    }

    func openQueueDocument(in session: ReaderSession) {
        guard let queue = studyQueue, let id = queue.currentDocumentID, let document = document(id: id) else { return }
        // A chapter starts at its first page, unless reading stopped somewhere inside of it.
        let chapters = queue.chapters(of: id), last = documentProgress[id]?.lastPage ?? 0
        let isInside = chapters.isEmpty || chapters.contains { $0.contains(last) }
        show(ReaderTarget(documentID: id, documentPath: document.filePath, title: HippoTextSanitizer.displayTitle(document.title),
                          pageNumber: isInside ? 1 : chapters[0].lowerBound, isExplicitPlace: !isInside), in: session, mode: .study)
    }

    /// "Gelernt & Weiter": the next document that is still open; at the end of the round the queue is finished.
    func learnedAndNext(in session: ReaderSession) {
        if let id = session.documentID, let chapters = studyQueue?.chapters(of: id), !chapters.isEmpty {
            // Only the chapters are done, not the whole book.
            updateProgress(id) { progress in for page in chapters.joined() { progress.markRead(page: page, seconds: 0) } }
            flushProgress()
        } else {
            session.setStatus(.learned)
        }
        guard studyQueue != nil else { return }
        if studyQueue?.advanceToUnlearned(progress: documentProgress) != nil { openQueueDocument(in: session) } else {
            showToast("Geschafft! Alle Dokumente dieser Runde sind gelernt")
        }
    }
}
