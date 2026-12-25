import AppKit
import HippoCore
import SwiftUI

/// Developer automation of an open reader (see `DebugAutomation`).
struct ReaderDebugCommands: ViewModifier {
    let vm: AppViewModel
    let session: ReaderSession

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let line = note.object as? String else { return }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            run(parts.first ?? "", parts.count > 1 ? parts[1] : "")
        }
    }

    private func mouse(from start: CGPoint, to end: CGPoint, flags: NSEvent.ModifierFlags) {
        let view = session.controller.pdfView
        guard let window = view.window else { return }
        func place(_ p: CGPoint) -> CGPoint {
            view.convert(CGPoint(x: p.x * view.bounds.width, y: (view.isFlipped ? p.y : 1 - p.y) * view.bounds.height), to: nil)
        }
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: place(p), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let steps = start == end ? [] : [event(.leftMouseDragged, middle), event(.leftMouseDragged, end)]
        for next in [event(.leftMouseDown, start)] + steps + [event(.leftMouseUp, end)] { if let next { NSApp.postEvent(next, atStart: false) } }
    }

    private func run(_ command: String, _ argument: String) {
        let controller = session.controller
        switch command {
        case "reader-find": session.find(argument)
        case "reader-search":
            // exact|meaning|others <words>
            let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let scope = ReaderFinder.Scope(rawValue: parts[0]) { session.findRelated(parts[1], in: scope) }
        case "reader-hits":
            let finder = session.finder
            let list = (finder.hits[finder.scope] ?? []).map { "\n  \($0.item.documentTitle)@\($0.item.pageNumber) | \($0.title) | \($0.excerpt)" }.joined()
            fputs("reader-hits: \(finder.scope) \(finder.count) searching=\(finder.isSearching) progress=\(finder.fileIndex?.progress ?? -1) ready=\(finder.fileIndex?.isReady ?? false) error=\(finder.error ?? "-")\(list)\n", stderr)
        case "reader-chapter":
            if let item = session.outline.first(where: { $0.title.localizedCaseInsensitiveContains(argument) }) {
                session.ask("Fasse das Kapitel „%@“ zusammen.".localizedText(item.title), about: item)
            }
        case "reader-sources":
            fputs("reader-sources:" + session.dialog.anchors.map { "\n  [\($0.index)] \($0.documentTitle)@\($0.pageNumber) \($0.sectionTitle) (\($0.excerpt.count))" }.joined() + "\n", stderr)
        case "reader-mode": if let mode = ReaderSidebarMode.allCases.first(where: { "\($0)" == argument }) { session.sidebarMode = mode }
        case "reader-workspace": if let mode = ReaderWorkspaceMode(rawValue: argument) { session.mode = mode }
        case "reader-studio-tab": if let tab = ReaderStudioTab(rawValue: argument) { session.studioTab = tab }
        case "reader-context": if let mode = ReaderContextMode(rawValue: argument) { session.dialog.mode = mode }
        case "reader-two": session.setTwoPages(!controller.twoPages)
        case "reader-page": if let page = Int(argument) { controller.go(toPage: page) }
        case "reader-paper": if let mode = ReaderPaperMode(rawValue: argument) { session.setPaper(mode) }
        case "reader-status": if let status = DocumentProgressStatus(rawValue: argument) { session.setStatus(status) }
        case "reader-ai": session.toggleAI()
        case "reader-panel": session.showsPanel = argument != "off"
        case "reader-sidebar": session.showsSidebar = argument != "off"
        case "reader-ask": session.ask(argument)
        case "reader-area":
            // x y width height in 0…1 from the top left
            let n = argument.split(separator: " ").compactMap { Double($0) }
            if n.count == 4 {
                controller.isSelectingArea = true
                controller.addArea(NormalizedRect(x: n[0], y: n[1], width: n[2], height: n[3]), page: controller.currentPage)
            }
        case "reader-area-save": session.createOcclusionCard(front: argument)
        case "reader-area-ask": session.askAboutArea()
        case "reader-area-end": session.endAreaSelection()
        case "reader-recall": session.toggleRecall()
        case "reader-recall-toggle":
            if let mark = controller.persistentAnnotations.first(where: \.isHighlight) {
                _ = controller.toggleCover(at: CGPoint(x: mark.annotation.bounds.midX, y: mark.annotation.bounds.midY), on: mark.page)
            }
        case "reader-speak": session.toggleReadAloud()
        case "reader-speak-silent":
            // reader-speak-silent <model id> <energy mode>
            let parts = argument.split(separator: " ").map(String.init)
            if let id = parts.first { vm.settings.ttsModelID = id }
            if parts.count > 1, let mode = HippoEnergyMode(rawValue: parts[1]) { mode.apply(to: &vm.settings) }
            session.speaker.volume = 0
            session.stopReading()
            session.readAloud(page: controller.currentPage, from: 0)
        case "reader-speak-pause": session.speaker.toggle()
        case "reader-split": if let reference = session.references.first { session.openSplit(reference.anchor) } else { session.toggleSplit() }
        case "reader-detach": if !session.isDetached { vm.detachReader() }
        case "reader-dock": if session.isDetached { vm.dockReader(session) }
        case "reader-close": session.closeDocument()
        case "reader-play":
            session.recording.player?.isMuted = true
            session.recording.toggle()
        case "reader-drag":
            // x1 y1 x2 y2 [shift] in 0…1 of the view from the top left: real mouse events through the event queue
            let parts = argument.split(separator: " "), n = parts.compactMap { Double($0) }
            if n.count == 4 { mouse(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), flags: parts.last == "shift" ? .shift : []) }
        case "reader-click-mark":
            // Real click on the first highlight.
            if let mark = controller.persistentAnnotations.first(where: \.isHighlight) {
                let view = controller.pdfView, rect = view.convert(mark.annotation.bounds, from: mark.page)
                let y = view.isFlipped ? rect.midY : view.bounds.height - rect.midY
                let place = CGPoint(x: rect.midX / view.bounds.width, y: y / view.bounds.height)
                fputs("reader-click-mark: \(place) flipped=\(view.isFlipped)\n", stderr)
                mouse(from: place, to: place, flags: [])
            }
        case "reader-key":
            guard let window = controller.pdfView.window else { return }
            window.makeFirstResponder(controller.pdfView)
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: argument, charactersIgnoringModifiers: argument, isARepeat: false, keyCode: argument == "esc" ? 53 : 0) {
                window.sendEvent(event)
            }
        case "reader-seek": if let seconds = Double(argument) { session.recording.seek(to: seconds) }
        case "reader-figure":
            if let figure = session.figures.first(where: { $0.pageNumber > 1 }) ?? session.figures.first {
                session.sidebarMode = .figures
                controller.highlightFigure(bbox: figure.bbox, page: figure.pageNumber)
            }
        case "reader-quicklook": if let path = session.target?.documentPath { QuickLookPresenter.shared.show(URL(fileURLWithPath: path)) }
        case "reader-select":
            // Selects 160 characters of the current page from the given position.
            if let page = controller.document?.page(at: max(0, controller.currentPage - 1)), let text = page.string, text.count > 40 {
                let length = (text as NSString).length, start = min(length - 1, max(0, Int(argument) ?? 0))
                if let selection = page.selection(for: NSRange(location: start, length: min(160, length - start))) {
                    controller.pdfView.setCurrentSelection(selection, animate: false)
                    controller.selectedText = selection.string ?? ""
                }
            }
        case "reader-similar":
            if let row = session.rows.first(where: { $0.page == controller.currentPage }) ?? session.rows.first, let target = session.target {
                vm.findSimilarFromReader(chunkID: row.id, target: target, page: row.page, preview: row.preview)
            }
        case "reader-highlight", "reader-bookmark", "reader-note":
            guard let id = session.documentID else { return }
            let kind: AnnotationKind = command == "reader-highlight" ? .highlight : (command == "reader-bookmark" ? .bookmark : .note)
            vm.saveAnnotation(ReaderAnnotation(
                documentID: id, pageNumber: controller.currentPage, kind: kind, color: AnnotationColor(rawValue: argument) ?? .yellow,
                selectedText: kind == .bookmark ? "" : controller.selectedText, noteText: kind == .highlight ? "" : argument,
                bbox: kind == .highlight ? controller.currentSelectionBBox() : nil
            ))
        case "reader-state":
            let progress = session.progress
            fputs("""
            reader-state: page=\(controller.currentPage)/\(controller.pageCount) status=\(progress?.status.rawValue ?? "-") read=\(progress?.pagesRead ?? []) \
            last=\(progress?.lastPage ?? 0) seconds=\(Int(progress?.readSeconds ?? 0)) time=\(progress?.lastTimestamp ?? 0) references=\(session.references.map { "\($0.anchor.documentTitle)@\($0.anchor.pageNumber)" }) \
            areas=\(controller.areas.count) recall=\(controller.isRecalling)/\(controller.uncoveredIDs.count) selected=\(controller.selectedText.count) speech=\(session.speaker.state) sentence=\(session.speaker.index)/\(session.speaker.sentences.count) buffered=\(session.speaker.bufferedAhead) \
            dialog=\(session.dialog.messages.count) sources=\(session.dialog.anchors.count) busy=\(session.dialog.isBusy) error=\(session.dialog.error ?? "-") speechError=\(session.speaker.errorText ?? "-") queue=\(vm.studyQueue.map { "\($0.currentIndex + 1)/\($0.documentIDs.count)" } ?? "-")\n
            """, stderr)
        default: break
        }
    }
}
