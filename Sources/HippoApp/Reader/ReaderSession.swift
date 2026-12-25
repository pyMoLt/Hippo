import AppKit
import FlowUI
import HippoAudio
import HippoCore
import HippoVision
import PDFKit
import SwiftUI

enum ReaderWorkspaceMode: String, CaseIterable, Identifiable {
    case read, study, studio
    var id: String { rawValue }

    var title: String {
        switch self {
        case .read: return "Lesen"
        case .study: return "Lernmodus"
        case .studio: return "Dokument-Studio"
        }
    }

    var symbol: String {
        switch self {
        case .read: return "book.pages"
        case .study: return "graduationcap"
        case .studio: return "sparkles.rectangle.stack"
        }
    }
}

enum ReaderStudioTab: String, CaseIterable, Identifiable {
    case dialog, structure, notes
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dialog: return "KI-Dialog"
        case .structure: return "Struktur"
        case .notes: return "Notizen"
        }
    }

    var symbol: String {
        switch self {
        case .dialog: return "sparkles"
        case .structure: return "list.bullet.indent"
        case .notes: return "note.text"
        }
    }
}

/// Everything that belongs to one open reader: document, position, conversation, reading aloud. The tab in the main window
/// and each separate window show one session; undocking hands the session over, so nothing is loaded twice or lost.
@MainActor
@Observable
final class ReaderSession: Identifiable {
    let id = UUID()
    @ObservationIgnored unowned let vm: AppViewModel
    let controller = ReaderController()
    let splitController = ReaderController()
    let dialog: ReaderDialog
    let speaker = ReaderTTSPlayer()
    let recording = RecordingController()
    let finder = ReaderFinder()

    private(set) var target: ReaderTarget?
    var mode: ReaderWorkspaceMode = .read {
        didSet { if mode != oldValue { modeChanged(from: oldValue) } }
    }
    var isDetached = false
    @ObservationIgnored weak var window: NSWindow?

    // Side panels
    var showsSidebar = true
    var showsPanel = false
    var sidebarMode: ReaderSidebarMode = .sections
    var studioTab: ReaderStudioTab = .dialog
    var showsQuickAsk = false
    /// The question field of the side panel should take the keyboard as soon as it is there.
    var wantsComposerFocus = false
    /// First message shown in the small question field, and the marked text it belongs to. The field closes with every
    /// click elsewhere; opened again at the same text it goes on where it was.
    @ObservationIgnored var quickAsk: (text: String, firstMessage: Int)?

    // Contents of the document
    private(set) var rows: [ReaderSectionRow] = []
    private(set) var outline: [TOCItem] = []
    private(set) var figures: [FigureResultItem] = []
    private(set) var sectionProgress: [String: SectionProgressStatus] = [:]
    var activeChunkID: String?
    var findQuery = ""

    var splitDocumentID: String?
    private(set) var references: [CrossReferenceRadar.Reference] = []
    /// The file is still being converted (Word, PowerPoint …).
    private(set) var isPreparing = false
    private(set) var loadError: String?
    /// The page the document was opened from; the reader in the main window leads back there.
    var origin: WorkspaceTab?

    @ObservationIgnored private var dwellTask: Task<Void, Never>?
    @ObservationIgnored private var dwellStart: Date?
    @ObservationIgnored private var countedSeconds = 0.0
    @ObservationIgnored private var radarTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    private(set) var isVisible = false

    /// Time on a page before it counts as read.
    static let dwellSeconds = 4.5
    static let radarDelay = 1.5

    init(vm: AppViewModel) {
        self.vm = vm
        dialog = ReaderDialog(vm: vm)
        finder.attach(self)
        controller.onPageChange = { [weak self] page in self?.pageChanged(to: page) }
        controller.pdfView.onKey = { [weak self] key in self?.handleKey(key) ?? false }
        controller.pdfView.onReadFrom = { [weak self] page, position in self?.readAloud(page: page, from: position) }
        recording.onProgress = { [weak self] time, playedSeconds in self?.recordingProgressed(to: time, playedSeconds: playedSeconds) }
        recording.onDuration = { [weak self] seconds in self?.adoptLength(seconds) }
        speaker.onSentence = { [weak self] sentence in
            guard let self else { return }
            if controller.currentPage != sentence.page { controller.go(toPage: sentence.page) }
            controller.markSpoken(page: sentence.page, range: sentence.range, follow: true)
        }
        speaker.onFailure = { [weak self] message in
            self?.controller.clearSpoken()
            self?.vm.errorBanner = "Vorlesen nicht möglich: %@".localizedText(message)
        }
        speaker.nextSentences = { [weak self] in self?.sentencesOfNextPage() }
        speaker.speed = vm.settings.readerSpeechRate
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.settleDwell() }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.startDwell() }
            },
        ]
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Document

    var documentID: String? { target?.documentID }
    var document: LibraryDocument? { vm.document(id: target?.documentID) }
    var isRecording: Bool { target.map { DocumentFormats.isAudioOrVideo($0.documentPath) } ?? false }
    var progress: DocumentProgress? { target?.documentID.flatMap { vm.documentProgress[$0] } }
    var collectionID: String { document?.collectionID ?? "" }

    /// Opens a place. The same document stays loaded and only moves.
    func open(_ new: ReaderTarget) {
        let isNew = target?.documentPath != new.documentPath || target?.documentID != new.documentID
        if isNew { leaveDocument() }
        target = new
        loadError = nil
        if isRecording {
            recording.load(new, db: vm.service.db, resumeAt: isNew ? progress?.lastTimestamp : nil)
            if isNew { loadContents(new) }
            return
        }
        let readable = DocumentFormats.readablePDFPath(for: new.documentPath)
        if !FileManager.default.fileExists(atPath: readable), FileManager.default.fileExists(atPath: new.documentPath) {
            prepare(new)
        } else {
            show(new, isNew: isNew)
        }
    }

    /// A single file is opened to work with it: its vectors are computed while the first page is being read. Long files
    /// wait for the first question, reading all their pages would hold up the window.
    private func prepareQuestions(_ new: ReaderTarget) {
        guard vm.settings.enableAISynthesis else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, target?.token == new.token, (1...150).contains(controller.pageCount) else { return }
            await finder.index(for: self).prepare(within: 0)
        }
    }

    /// Converts a Word, PowerPoint or table file that has no PDF rendition yet.
    private func prepare(_ new: ReaderTarget) {
        isPreparing = true
        let url = URL(fileURLWithPath: new.documentPath)
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try DocumentConverter.pdfURL(for: url) } }.value
            guard target?.token == new.token else { return }
            isPreparing = false
            switch result {
            case .success: show(new, isNew: true)
            case .failure(let error): loadError = error.localizedDescription
            }
        }
    }

    private func show(_ new: ReaderTarget, isNew: Bool) {
        if isNew {
            controller.load(path: new.documentPath)
            loadContents(new)
            guard !controller.loadFailed else { return loadError = "Die Datei ist beschädigt oder keine PDF-Datei.".flowLocalized }
            if new.documentID == nil { prepareQuestions(new) }
        }
        let saved = progress
        // Without a requested place reading goes on where it stopped.
        let page = new.isExplicitPlace ? new.pageNumber : max(1, min(saved?.lastPage ?? 1, max(1, controller.pageCount)))
        controller.ready { [self] in
            if isNew {
                controller.setTwoPages(saved?.twoPages ?? false)
                if let zoom = saved?.zoomScale, zoom > 0 {
                    controller.fitsAutomatically = false
                    controller.pdfView.scaleFactor = zoom
                    controller.updateZoom()
                } else {
                    controller.refit()
                }
            }
            if let id = new.documentID { controller.renderSavedAnnotations(vm.annotations(forDocumentID: id)) }
            if let bbox = new.figureBBox {
                controller.highlightFigure(bbox: bbox, page: page)
            } else {
                controller.jump(page: page, text: new.chunkText)
            }
            activeChunkID = new.chunkText.flatMap { text in rows.first { $0.content == text }?.id }
            pageChanged(to: controller.currentPage)
        }
        if isNew, let mode = saved?.paperMode { controller.setPaper(mode) } else if isNew { controller.setPaper(.normal) }
    }

    private func loadContents(_ new: ReaderTarget) {
        let db = vm.service.db
        let chunks = new.documentID.flatMap { try? db.listChunks(documentID: $0) } ?? []
        if let id = new.documentID { vm.ensureTextProfiles(for: [id]) }
        // Display texts are computed once per document, not on every render.
        rows = chunks.map { c in
            ReaderSectionRow(id: c.id, page: c.pageNumber, section: ReaderWindowView.sectionName(c.breadcrumb, page: c.pageNumber),
                             preview: String(vm.displayText(c.content, documentID: new.documentID ?? "", page: c.pageNumber).prefix(240)), content: c.content)
        }
        let own = isRecording ? [] : controller.outlineItems()
        outline = own.isEmpty ? vm.document(id: new.documentID)?.toc ?? [] : own
        figures = new.documentID.flatMap { try? db.getDocumentOverview(titleOrID: $0)?.figures } ?? []
        controller.paper.figures = Dictionary(grouping: figures, by: { $0.pageNumber - 1 }).mapValues { $0.map(\.bbox) }
        sectionProgress = new.documentID.flatMap { try? db.sectionProgress(documentID: $0) } ?? [:]
        findQuery = ""
        finder.reset()
        references = []
        if new.chunkText == nil, new.figureBBox == nil, sidebarMode == .search { sidebarMode = .pages }
        if rows.isEmpty, sidebarMode == .sections { sidebarMode = .pages }
        dialog.isStored = new.documentID != nil
        dialog.load(documentID: new.documentID)
        if dialog.messages.isEmpty { dialog.mode = mode == .studio ? .document : .passage }
        if let id = new.documentID, !isRecording { vm.updateProgress(id) { $0.adopt(totalPages: self.controller.pageCount) } }
    }

    private func leaveDocument() {
        settleDwell()
        radarTask?.cancel()
        dialog.stop()
        speaker.stop()
        controller.clearSpoken()
        controller.stopRecall()
        recording.unload()
        splitDocumentID = nil
        vm.flushProgress()
    }

    /// Back to the start page of the reader.
    func closeDocument() {
        leaveDocument()
        target = nil
        rows = []
        outline = []
        figures = []
        references = []
    }

    /// The window or the app closes.
    func end() {
        leaveDocument()
        settleDwell()
    }

    func refreshAnnotations() {
        guard let id = target?.documentID, !isRecording else { return }
        controller.renderSavedAnnotations(vm.annotations(forDocumentID: id))
    }

    // MARK: Search in the document

    /// Return in the search field: a new search, or the next hit of the same one.
    func find() {
        let query = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return clearFind() }
        sidebarMode = .search
        if finder.query == query, finder.count > 0 { finder.step(1) } else { finder.start(query) }
    }

    /// Every place where a term is written.
    func find(_ term: String) {
        findQuery = term
        sidebarMode = .search
        finder.start(term, scope: .exact)
    }

    /// Places that deal with the same as a marked text.
    func findRelated(_ text: String, in scope: ReaderFinder.Scope) {
        let query = DocumentExplorer.excerpt(text, query: "", limit: 400)
        findQuery = query
        showsSidebar = true
        sidebarMode = .search
        finder.start(query, scope: scope)
    }

    func clearFind() {
        controller.clearFind()
        finder.reset()
        findQuery = ""
        if sidebarMode == .search { sidebarMode = rows.isEmpty ? .pages : .sections }
    }

    // MARK: Reading progress

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible { startDwell() } else {
            settleDwell()
            vm.flushProgress()
        }
    }

    private func pageChanged(to page: Int) {
        settleDwell()
        if let id = target?.documentID, !isRecording { vm.updateProgress(id) { $0.lastPage = page } }
        if controller.areaPage != page, !controller.areas.isEmpty { controller.clearAreas() }
        startDwell()
        scanReferences()
    }

    /// One single timer per page instead of polling.
    private func startDwell() {
        dwellTask?.cancel()
        guard isVisible, NSApp.isActive, !isRecording, let id = target?.documentID, controller.pageCount > 0 else { return }
        dwellStart = Date()
        countedSeconds = 0
        dwellTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.dwellSeconds))
            guard !Task.isCancelled, let self else { return }
            countedSeconds = Self.dwellSeconds
            let pages = controller.visiblePages
            vm.updateProgress(id) { progress in
                for (i, page) in pages.enumerated() { progress.markRead(page: page, seconds: i == 0 ? Self.dwellSeconds : 0) }
            }
        }
    }

    /// Adds the time since the page was marked. A page left open over lunch counts five minutes at most.
    private func settleDwell() {
        dwellTask?.cancel()
        defer { dwellStart = nil }
        guard let dwellStart, countedSeconds > 0, let id = target?.documentID else { return }
        let extra = min(300, Date().timeIntervalSince(dwellStart) - countedSeconds)
        countedSeconds = 0
        if extra > 1 { vm.updateProgress(id) { $0.readSeconds += extra } }
    }

    private func recordingProgressed(to time: Double, playedSeconds: Double) {
        guard let id = target?.documentID else { return }
        vm.updateProgress(id) { progress in
            progress.lastTimestamp = time
            if playedSeconds > 0 { progress.markRead(page: Int(time / 60) + 1, seconds: playedSeconds) }
        }
    }

    private func adoptLength(_ seconds: Double) {
        guard let id = target?.documentID, seconds > 0 else { return }
        vm.updateProgress(id) { $0.adopt(totalPages: max(1, Int((seconds / 60).rounded(.up)))) }
    }

    func setStatus(_ status: DocumentProgressStatus) {
        guard let id = target?.documentID else { return }
        vm.setProgressStatus(status, documentIDs: [id])
    }

    func setSection(_ item: TOCItem, _ status: SectionProgressStatus) {
        guard let id = target?.documentID else { return }
        let section = ReaderContextBuilder.sectionID(title: item.title, page: item.pageNumber, level: item.level)
        try? vm.service.db.setSectionProgress(documentID: id, sectionID: section, status: status)
        sectionProgress[section] = status == .unread ? nil : status
    }

    func sectionStatus(_ item: TOCItem) -> SectionProgressStatus {
        sectionProgress[ReaderContextBuilder.sectionID(title: item.title, page: item.pageNumber, level: item.level)] ?? .unread
    }

    func go(to chapter: TOCItem) {
        if isRecording { recording.seek(to: recording.segments.first { $0.id == chapter.pageNumber }?.startSeconds ?? 0) } else { controller.go(toPage: chapter.pageNumber) }
    }

    // MARK: Appearance per document

    func setPaper(_ mode: ReaderPaperMode) {
        controller.setPaper(mode)
        if let id = target?.documentID { vm.updateProgress(id) { $0.paperMode = mode } }
    }

    func setTwoPages(_ on: Bool) {
        controller.setTwoPages(on)
        if let id = target?.documentID { vm.updateProgress(id) { $0.twoPages = on } }
    }

    /// 0 = fit automatically.
    func rememberZoom() {
        guard let id = target?.documentID else { return }
        let zoom = controller.fitsAutomatically ? 0 : Double(controller.pdfView.scaleFactor)
        vm.updateProgress(id) { $0.zoomScale = zoom }
    }

    // MARK: Cross references

    private func scanReferences() {
        radarTask?.cancel()
        references = []
        guard isVisible, let id = target?.documentID, !isRecording else { return }
        let page = controller.currentPage, db = vm.service.db
        radarTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.radarDelay))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .utility) { (try? CrossReferenceRadar.references(db: db, documentID: id, page: page)) ?? [] }.value
            guard !Task.isCancelled, let self, controller.currentPage == page else { return }
            references = found
        }
    }

    /// Opens a second document next to the first one.
    func openSplit(_ anchor: SourceAnchor) {
        guard let document = vm.document(id: anchor.documentID) else {
            vm.openInReader(anchor: anchor)
            return
        }
        guard !DocumentFormats.isAudioOrVideo(document.filePath), !isRecording, target != nil else {
            vm.openInReader(anchor: anchor)
            return
        }
        splitDocumentID = document.id
        splitController.load(path: document.filePath)
        let text = anchor.chunkID.flatMap { vm.service.db.chunkContent(id: $0) } ?? anchor.excerpt.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        splitController.ready { [splitController] in
            if let bbox = anchor.bbox { splitController.highlightFigure(bbox: bbox, page: anchor.pageNumber) } else {
                splitController.jump(page: anchor.pageNumber, text: text)
            }
        }
    }

    func openSplit(documentID: String) {
        guard let document = vm.document(id: documentID) else { return }
        splitDocumentID = documentID
        splitController.load(path: document.filePath)
        let page = vm.documentProgress[documentID]?.lastPage ?? 1
        splitController.ready { [splitController] in splitController.go(toPage: page) }
    }

    func toggleSplit() {
        if splitDocumentID != nil { return splitDocumentID = nil }
        // The best partner is the document that deals with the same topic.
        let readable = vm.documents.filter { $0.id != target?.documentID && !DocumentFormats.isAudioOrVideo($0.filePath) }
        if let reference = references.first { return openSplit(reference.anchor) }
        if let other = readable.first(where: { $0.collectionID == collectionID }) ?? readable.first { openSplit(documentID: other.id) }
    }

    /// Reference inside a conversation: own document moves, another one is offered by the caller.
    func jump(to anchor: SourceAnchor) -> Bool {
        guard anchor.documentID == (target?.documentID ?? "") else { return false }
        if isRecording {
            recording.seek(to: anchor.timestampSeconds ?? recording.segments.first { $0.id == anchor.pageNumber }?.startSeconds ?? 0)
            return true
        }
        if let bbox = anchor.bbox, bbox.width < 0.98 { controller.highlightFigure(bbox: bbox, page: anchor.pageNumber) } else {
            let text = anchor.chunkID.flatMap { vm.service.db.chunkContent(id: $0) } ?? anchor.excerpt.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
            controller.jump(page: anchor.pageNumber, text: anchor.bbox == nil ? text : nil)
        }
        return true
    }

    // MARK: Questions

    var passage: ReaderContextBuilder.Passage {
        let path = target?.documentPath ?? "", title = target?.title ?? ""
        if isRecording {
            let time = recording.currentTime
            return .init(documentID: target?.documentID ?? "", documentTitle: title, documentPath: path, collectionID: collectionID,
                         page: recording.segment(at: time)?.id ?? 1,
                         pageText: ReaderContextBuilder.recordingWindow(segments: recording.segments, at: time), timestamp: time)
        }
        let page = controller.currentPage
        return .init(documentID: target?.documentID ?? "", documentTitle: title, documentPath: path, collectionID: collectionID, page: page,
                     section: outline.last { $0.pageNumber <= page }?.title ?? rows.first { $0.page == page }?.section ?? "",
                     pageText: text(ofPage: page), previousText: text(ofPage: page - 1), nextText: text(ofPage: page + 1), selection: controller.selectedText)
    }

    /// Text layer, or the recognised text of a scanned page from the index.
    private func text(ofPage page: Int) -> String {
        let text = controller.pageText(page)
        if text.filter(\.isLetter).count >= 40 { return text }
        let indexed = rows.filter { $0.page == page }.map(\.content).joined(separator: "\n")
        return indexed.count > text.count ? indexed : text
    }

    var canSendPicture: Bool { !isRecording && target != nil && ReaderContextBuilder.visionIsAvailable(settings: vm.settings) }

    var sendsPicture: Bool {
        guard canSendPicture else { return false }
        if dialog.area != nil { return dialog.picturePreference ?? true }
        guard dialog.mode == .passage else { return dialog.picturePreference == true }
        let page = controller.currentPage
        return dialog.picturePreference ?? ReaderContextBuilder.recommendsPicture(
            pageText: text(ofPage: page), hasFigures: figures.contains { $0.pageNumber == page }, hasMarkedArea: false)
    }

    /// `chapter`: the answer is based on this chapter instead of a search.
    func ask(_ question: String, about chapter: TOCItem? = nil) {
        guard target != nil else { return }
        if chapter != nil { dialog.mode = .document }
        dialog.error = nil
        var passage = passage
        var picture: ReaderAreaPicture?
        if sendsPicture {
            picture = dialog.area ?? storePicture(region: nil, page: controller.currentPage, dpi: 150)
            if let area = dialog.area { passage.page = area.page }
        }
        dialog.ask(question, passage: passage, picture: picture, material: material(for: chapter ?? DocumentExplorer.chapter(namedIn: question, outline: outline)))
        dialog.area = nil
        dialog.picturePreference = nil
    }

    /// Texts of all pages, for a file that is not in the library.
    var pageTexts: [String] { controller.pageCount > 0 ? (1...controller.pageCount).map(controller.pageText) : [] }

    private func material(for chapter: TOCItem?) -> ReaderDialog.Material {
        let isFile = target?.documentID == nil && dialog.mode != .passage
        // The next question about the file finds its vectors ready.
        if isFile { Task { [index = finder.index(for: self)] in await index.prepare(within: 0) } }
        return .init(outline: outline, chapter: chapter, filePages: isFile ? pageTexts : nil, fileIndex: isFile ? finder.index(for: self) : nil)
    }

    /// ⌘K: with marked text a small field right there, otherwise the side panel.
    func toggleAI() {
        if showsQuickAsk { return showsQuickAsk = false }
        if controller.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4, !panelIsShown { return showsQuickAsk = true }
        if mode == .studio, studioTab != .dialog { return studioTab = .dialog }
        showsPanel.toggle()
    }

    /// "Fragen" at marked text: in the side panel when it is open, else in the small field.
    func askAboutSelection() {
        guard showsPanel else { return showsQuickAsk = true }
        studioTab = .dialog
        dialog.mode = .passage
        wantsComposerFocus = true
    }

    func openPanel() {
        showsQuickAsk = false
        studioTab = .dialog
        showsPanel = true
        wantsComposerFocus = true
    }

    var panelIsShown: Bool { showsPanel }

    private func modeChanged(from old: ReaderWorkspaceMode) {
        switch mode {
        case .studio:
            showsPanel = true
            if dialog.messages.isEmpty { dialog.mode = .document }
        case .study: vm.ensureStudyQueue(for: self)
        case .read: break
        }
        if old == .studio { showsPanel = false }
    }

    // MARK: Areas of a page

    func toggleAreaSelection() {
        controller.isSelectingArea.toggle()
        // The frame of a figure that was jumped to would lie over the areas.
        if controller.isSelectingArea { controller.clearHighlights() } else { controller.clearAreas() }
    }

    func endAreaSelection() {
        controller.isSelectingArea = false
        controller.clearAreas()
    }

    /// Picture of a page or a part of it, stored with the study material.
    func storePicture(region: NormalizedRect?, page: Int, dpi: CGFloat, keep: Bool = false) -> ReaderAreaPicture? {
        guard let image = controller.image(of: region, page: page, dpi: dpi) else { return nil }
        let folder = keep ? HippoPaths.studyMediaDir : FileManager.default.temporaryDirectory.appendingPathComponent("hippo-reader", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(UUID().uuidString).png")
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil else { return nil }
        return ReaderAreaPicture(path: url.path, page: page, region: region ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1))
    }

    func askAboutArea() {
        guard let region = ReaderRegion.union(controller.areas), let picture = storePicture(region: region, page: controller.areaPage, dpi: 150) else { return }
        dialog.area = picture
        dialog.mode = .passage
        endAreaSelection()
        openPanel()
    }

    /// Image card: the marked areas are covered on the figure around them.
    func createOcclusionCard(front: String) {
        let page = controller.areaPage
        let onPage = figures.filter { $0.pageNumber == page }
        let crop = ReaderRegion.crop(areas: controller.areas, figures: onPage.map(\.bbox))
        guard let picture = storePicture(region: crop, page: page, dpi: 200, keep: true) else { return }
        let title = front.trimmingCharacters(in: .whitespacesAndNewlines)
        let covered = controller.areas.compactMap { controller.text(in: $0, page: page) }.joined(separator: " · ")
        vm.saveStudyCard(StudyCard(
            documentID: target?.documentID ?? "", collectionID: collectionID, figureImagePath: picture.path, pageNumber: page,
            sourceTitle: target?.title ?? "", kind: .occlusion,
            front: title.isEmpty ? "Was ist hier abgedeckt?".flowLocalized : title,
            back: covered, occlusions: ReaderRegion.masks(controller.areas, in: crop), tags: ["Image Occlusion"]
        ))
        endAreaSelection()
    }

    var suggestedAreaTitle: String {
        let page = controller.areaPage
        let areas = controller.areas
        // Only a real caption: on pages without one the recognised "caption" is ordinary text.
        let caption = figures.first { figure in
            figure.pageNumber == page && figure.caption.count <= 110 && figure.caption.range(of: #"(?i)^(abb|tab|fig|bild|table)"#, options: .regularExpression) != nil
                && ReaderRegion.masks(areas, in: figure.bbox).contains { $0.x < 1 && $0.y < 1 }
        }?.caption
        if let caption { return caption }
        let chapter = outline.last { $0.pageNumber <= page }?.title ?? rows.first { $0.page == page && !$0.section.isEmpty }?.section
        return chapter.map { "Was ist hier abgedeckt? (%@)".localizedText(String($0.prefix(80))) } ?? ""
    }

    func toggleRecall() {
        if controller.isRecalling { return controller.stopRecall() }
        guard controller.persistentAnnotations.contains(where: \.isHighlight) else {
            return vm.showToast("Noch nichts markiert – markiere zuerst Text, um ihn abzudecken")
        }
        controller.clearHighlights()
        controller.startRecall()
    }

    private func handleKey(_ key: String) -> Bool {
        guard target != nil, !isRecording else { return false }
        switch key {
        case "o": toggleAreaSelection()
        case "r": toggleRecall()
        case "esc":
            if controller.isSelectingArea || !controller.areas.isEmpty { endAreaSelection() } else if controller.isRecalling { controller.stopRecall() } else { return false }
        default: return false
        }
        return true
    }

    // MARK: Reading aloud

    /// The chosen engine, or the voices of macOS when its model is not installed.
    var speechSettings: HippoSettings {
        var settings = vm.settings
        let model = ModelCatalog.model(id: settings.ttsModelID)
        let installed = model.map { $0.isBuiltIn || ModelStore.isInstalled($0) } ?? false
        if !installed { settings.ttsModelID = ReaderTTSPlayer.systemVoiceModelID }
        if let voices = model?.availableVoices, !voices.isEmpty, !voices.contains(settings.ttsVoiceHostA) {
            settings.ttsVoiceHostA = model?.defaultVoiceA ?? voices[0]
        }
        return settings
    }

    /// Starts at the selection, at a place on a page, or at the top of the open page.
    func readAloud(page: Int? = nil, from position: Int? = nil) {
        guard !isRecording, let document = controller.document else { return }
        var page = page ?? controller.currentPage
        var start = position ?? 0
        if position == nil, let selection = controller.pdfView.currentSelection, let first = selection.pages.first, selection.numberOfTextRanges(on: first) > 0 {
            page = document.index(for: first) + 1
            start = selection.range(at: 0, on: first).location
        }
        var sentences = self.sentences(page: page, from: start)
        while sentences.isEmpty, page < controller.pageCount {
            page += 1
            sentences = self.sentences(page: page, from: 0)
        }
        guard !sentences.isEmpty else { return vm.showToast("Auf dieser Seite gibt es keinen Text zum Vorlesen") }
        controller.pdfView.clearSelection()
        let language = SentenceSegmenter.language(of: sentences.map(\.text).joined(separator: " "))
        speaker.start(sentences, language: language, settings: speechSettings)
    }

    func toggleReadAloud() {
        if speaker.isActive { stopReading() } else { readAloud() }
    }

    func stopReading() {
        speaker.stop()
        controller.clearSpoken()
    }

    private func sentences(page: Int, from start: Int) -> [ReaderSentence] {
        SentenceSegmenter.sentences(in: controller.pageTextWithoutRunningLines(page), from: start).map { ReaderSentence(text: $0.text, page: page, range: $0.range) }
    }

    private func sentencesOfNextPage() -> [ReaderSentence]? {
        guard var page = speaker.sentences.last?.page else { return nil }
        while page < controller.pageCount {
            page += 1
            let next = sentences(page: page, from: 0)
            if !next.isEmpty { return next }
        }
        controller.clearSpoken()
        return nil
    }
}

extension ReaderController {
    /// Text inside an area, for the back of an image card.
    func text(in area: NormalizedRect, page number: Int) -> String? {
        guard let page = document?.page(at: number - 1) else { return nil }
        let text = page.selection(for: Self.rect(area, on: page))?.string?.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}
