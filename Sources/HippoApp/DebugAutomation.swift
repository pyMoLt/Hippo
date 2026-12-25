import AppKit
import SwiftUI
import HippoCore

/// Developer-only UI automation for visual verification without screen-recording permission.
/// Active only when the environment variable `HIPPO_DEBUG_DIR` is set. The app then polls
/// `<dir>/cmd.txt` four times per second and executes one command per line:
///   tab ask|figures|library|agents · query <text> · figquery <text> · select-doc <title> · clear-selection
///   reader-first-result · open-doc <title> · settings · snap <name> · appearance light|dark|system
/// Snapshots are written to `<dir>/<name>-<window>.png`.
@MainActor
enum DebugAutomation {
    private static var timer: Timer?
    /// Menu that is open right now.
    private static weak var openMenu: NSMenu?

    static func startIfRequested(vm: AppViewModel) {
        guard timer == nil, let dir = ProcessInfo.processInfo.environment["HIPPO_DEBUG_DIR"], !dir.isEmpty else { return }
        let cmdURL = URL(fileURLWithPath: dir).appendingPathComponent("cmd.txt")
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated { openMenu = menu }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { openMenu = nil }
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let text = try? String(contentsOf: cmdURL, encoding: .utf8), !text.isEmpty else { return }
                try? FileManager.default.removeItem(at: cmdURL)
                for line in text.split(separator: "\n") {
                    run(String(line), vm: vm, dir: dir)
                }
            }
        }
        // Also while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static func menuLines(_ menu: NSMenu, _ indent: String = "  ") -> [String] {
        menu.items.flatMap { item -> [String] in
            if item.isSeparatorItem { return ["\(indent)—"] }
            let line = "\(indent)\(item.state == .on ? "✓ " : "")\(item.title)\(item.isEnabled ? "" : " (aus)")"
            if let sub = item.submenu { sub.update() }
            return [line] + (item.submenu.map { menuLines($0, indent + "    ") } ?? [])
        }
    }

    private static func menuItem(_ title: String, in menu: NSMenu) -> (NSMenu, Int)? {
        for (i, item) in menu.items.enumerated() {
            if item.title == title || (title.count > 3 && item.title.hasPrefix(title)) { return (menu, i) }
            if let sub = item.submenu, let found = menuItem(title, in: sub) { return found }
        }
        return nil
    }

    private static func run(_ line: String, vm: AppViewModel, dir: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        guard let cmd = parts.first else { return }
        let arg = parts.count > 1 ? parts[1] : ""
        switch cmd {
        case "tab":
            switch arg.lowercased() {
            case "ask", "find", "suche": vm.activeTab = .ask
            case "reader", "lesen": vm.activeTab = .reader
            case "create", "lernen", "study": vm.activeTab = .create
            case "library", "bibliothek": vm.activeTab = .library
            case "agents", "agenten": vm.activeTab = .agents
            default:
                if let tab = WorkspaceTab.allCases.first(where: { "\($0)".lowercased() == arg.lowercased() }) { vm.activeTab = tab }
            }
        case "create-subtab":
            if let sub = CreateSubtab(rawValue: arg.lowercased()) {
                vm.activeTab = .create
                vm.activeCreateSubtab = sub
            }
        case "query":
            vm.activeTab = .ask
            vm.searchQuery = arg
            vm.submitSearch()
        case "content-mode":
            vm.settings.searchContentMode = SearchContentMode(rawValue: arg) ?? .all
        case "doc-kind":
            if arg == "clear" || arg.isEmpty {
                vm.clearDocumentKinds()
            } else if let kind = DocumentKind(rawValue: arg) {
                vm.toggleDocumentKind(kind)
            }
        case "image-search":
            vm.activeTab = .ask
            if arg == "clear" || arg.isEmpty {
                vm.clearSearchImage()
            } else {
                vm.searchQuery = ""
                vm.setSearchImage(URL(fileURLWithPath: arg))
            }
        case "select-doc":
            if let d = vm.documents.first(where: { HippoTextSanitizer.displayTitle($0.title).localizedCaseInsensitiveContains(arg) }) {
                vm.toggleDocument(d.id)
            }
        case "select-col":
            if let c = vm.collections.first(where: { $0.name.localizedCaseInsensitiveContains(arg) }) { vm.toggleCollection(c.id) }
        case "clear-selection":
            vm.clearSelection()
        case "library-doc":
            vm.activeTab = .library
            vm.libraryDocumentID = vm.documents.first(where: { HippoTextSanitizer.displayTitle($0.title).localizedCaseInsensitiveContains(arg) })?.id
        case "focus-result":
            let idx = max(0, (Int(arg) ?? 1) - 1)
            if idx < vm.searchResults.count { vm.highlightedResultID = vm.searchResults[idx].id }
        case "reader-first-result":
            if let r = vm.searchResults.first { vm.openReader(result: r) }
        case "reader-result":
            let idx = max(0, (Int(arg) ?? 1) - 1)
            if idx < vm.searchResults.count { vm.openReader(result: vm.searchResults[idx]) }
        case "reader-citation":
            vm.jumpToCitation(Int(arg) ?? 1)
        case "open-doc":
            if let d = vm.documents.first(where: { HippoTextSanitizer.displayTitle($0.title).localizedCaseInsensitiveContains(arg) }) {
                vm.openReader(document: d)
            }
        case "settings":
            let pages: [SettingsPage] = [.general, .answers, .search, .indexing, .energy, .lab]
            vm.openSettings(Int(arg).flatMap { pages.indices.contains($0) ? pages[$0] : nil } ?? SettingsPage(rawValue: arg) ?? .general)
        case "close-settings":
            vm.settingsPage = nil
        case "followup":
            vm.submitFollowUp(arg)
        case "pages":
            let parts = arg.split(separator: "-").compactMap { Int($0) }
            vm.pageStart = parts.first
            vm.pageEnd = parts.count > 1 ? parts[1] : nil
        case "study-collection":
            if let c = vm.collections.first(where: { $0.name.localizedCaseInsensitiveContains(arg) }) { vm.startStudyQueue(collection: c) }
        case "open-file": vm.openFileInStudio(URL(fileURLWithPath: arg))
        case "bundle-export":
            // bundle-export <folder>: scope of the sidebar
            let documents = vm.scopedDocuments, title = vm.scopeSummary
            Task {
                let result = await vm.writeStudyBundle(title: title, documents: documents, into: URL(fileURLWithPath: arg), reveal: false)
                fputs("bundle: \(result?.folder.path ?? "-") pdf=\(result?.pdf != nil) files=\(result?.files ?? 0)\n", stderr)
            }
        case "plan-state":
            if let plan = vm.openStudyPlan {
                let state = vm.progress(of: plan)
                fputs("plan-state: \(plan.title) steps=\(plan.steps.count) documents=\(plan.documentIDs.count)/\(vm.scopedDocuments.count) missing=\(StudyPlanService.missingDocuments(plan, scope: vm.scopedDocuments.map(\.id)).count) added=\(plan.steps.flatMap(\.documents).filter(\.addedByCheck).count) progress=\(state.percent)% done=\(state.done) model=\(plan.modelUsed) map=\(Int(vm.corpusInventory?.durationMs ?? 0))ms first=\(plan.steps.prefix(4).map { "\($0.title) \(vm.progress(of: $0).percent)%" })\n", stderr)
            } else { fputs("plan-state: - error=\(vm.studyError ?? "-") map=\(Int(vm.corpusInventory?.durationMs ?? 0))ms topics=\(vm.corpusInventory?.clusters.count ?? 0)\n", stderr) }
        case _ where cmd.hasPrefix("plan-"):
            NotificationCenter.default.post(name: .init("HippoDebug"), object: cmd)
        case _ where cmd.hasPrefix("reader-") || cmd.hasPrefix("queue-"):
            // Handled by the open reader.
            NotificationCenter.default.post(name: .init("HippoDebug"), object: arg.isEmpty ? cmd : "\(cmd) \(arg)")
        case "figure-detail", "peek", "advanced-open", "models-add-custom", "setup-step",
             "answers-subtab", "models-role", "library-filter", "library-content", "exam-mode", "knowledge-mode", "cards-mode",
             "citation", "sources-open", "sources-close", "faq-uncover", "slide", "slides-present", "slides-stop", "artifacts-category", "artifacts-status", "artifacts-search":
            // Handled by the respective views (they own the state).
            NotificationCenter.default.post(name: .init("HippoDebug"), object: arg.isEmpty ? cmd : "\(cmd) \(arg)")
        case "generate":
            // generate <artifact kind> <topic>
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if let kind = StudyArtifactKind(rawValue: p.first ?? "") { generate(kind, topic: p.count > 1 ? p[1] : "", vm: vm) }
        case "exam-file":
            Task { await vm.analyzeExamFile(URL(fileURLWithPath: arg)); fputs("exam-file: \(arg.split(separator: ".").last ?? "") questions=\(vm.examCoverageReport?.items.count ?? 0) error=\(vm.studyError ?? "-")\n", stderr) }
        case "podcast":
            // podcast <style> <topic>
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if let style = PodcastStyle(rawValue: p.first ?? "") { Task { await vm.generatePodcastEpisode(style: style, topic: p.count > 1 ? p[1] : "") } }
        case "open-artifact":
            // Newest artifact of a kind.
            if let artifact = vm.studyArtifacts.first(where: { $0.kind.rawValue == arg }) { vm.openArtifact(artifact) }
        case "pin-artifact":
            if let artifact = vm.studyArtifacts.first(where: { $0.kind.rawValue == arg }) { vm.setArtifactPinned(artifact, true) }
        case "answer-quiz":
            vm.updateQuiz { quiz in for (i, q) in quiz.questions.prefix(2).enumerated() { quiz.answers[q.id] = i == 0 ? q.correctIndex : (q.correctIndex + 1) % q.options.count } }
        case "setup-open":
            vm.showSetupAssistant = (arg != "close")
        case "sidebar":
            switch arg {
            case "hide", "off": vm.sidebarVisible = false
            case "show", "on": vm.sidebarVisible = true
            default: vm.toggleSidebar()
            }
        case "sessions":
            switch arg {
            case "open", "on", "show": vm.showSessionsDrawer = true
            case "close", "off", "hide": vm.showSessionsDrawer = false
            default: vm.showSessionsDrawer.toggle()
            }
        case "rag-engine":
            if let eng = RAGStoreEngineKind(rawValue: arg) { vm.settings.ragStoreEngine = eng }
        case "depth":
            if let d = SearchDepthMode(rawValue: arg) { vm.settings.searchDepthMode = d }
        case "scroll":
            scrollLargestScrollView(to: arg)
        case "expand-folders":
            vm.expandAllSidebarFolders()
        case "collapse-folders":
            vm.collapseAllSidebarFolders()
        case "toggle-folder":
            vm.toggleFolderExpansion(arg, defaultExpanded: false)
        case "ai":
            vm.settings.enableAISynthesis = (arg == "on")
        case "ai-images":
            vm.settings.maxImagesForLLM = Int(arg) ?? (arg == "off" ? 0 : 4)
        case "image-mode":
            if let mode = ImageVectorMode(rawValue: arg) { vm.settings.imageVectorMode = mode }
        case "ac-only":
            vm.settings.indexOnlyOnACPower = (arg == "on")
        case "profile-url":
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let i = vm.settings.llmProfiles.firstIndex(where: { $0.id == parts[0] }) {
                vm.settings.llmProfiles[i].endpointURL = parts[1]
            }
        case "profile-model":
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let i = vm.settings.llmProfiles.firstIndex(where: { $0.id == parts[0] }) {
                vm.settings.llmProfiles[i].model = parts[1]
            }
        case "profile-activate":
            vm.activateProfile(arg)
        case "ping-all":
            Task { await vm.pingAllProfiles() }
        case "focus-answer":
            vm.highlightedResultID = nil
            DispatchQueue.main.async { vm.highlightedResultID = "answer" }
        case "dump-state":
            let st = vm.synthesisState
            let obj: [String: Any] = ["model": st.modelUsed, "error": st.errorMessage ?? "", "generating": st.isGenerating,
                                      "answer": String(st.answerText.prefix(600)), "turns": vm.previousTurns.count,
                                      "sources": vm.conversationSources.count,
                                      "figureSources": vm.conversationSources.filter(\.isFigure).count,
                                      "profile": vm.settings.activeLLMProfile?.name ?? "",
                                      "promptTokens": st.promptTokens ?? -1, "cachedTokens": st.cachedPromptTokens ?? -1,
                                      "firstTokenMs": st.firstTokenMs ?? -1, "submitToAIRequestMs": (vm.lastAIRequestAt?.timeIntervalSince(vm.lastSubmitAt ?? .distantFuture)).map { $0 * 1000 } ?? -1,
                                      "searchMs": vm.lastSearchLatencyMs ?? -1, "images": st.promptImages.count, "latencyMs": st.latencyMs,
                                      "pings": vm.profilePings.mapValues { "\($0.ok) \($0.message)" }]
            if let data = try? JSONSerialization.data(withJSONObject: obj, options: .prettyPrinted) {
                try? data.write(to: URL(fileURLWithPath: arg))
            }
        case "accent":
            if let c = AppearanceAccent(rawValue: arg) ?? AccentChoice(rawValue: arg)?.flowAccent { vm.settings.appearance.accent = c }
        case "export":
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { break }
            let text: String
            switch parts[0] {
            case "md": text = ExportFormatter.conversationMarkdown(vm)
            case "latex": text = ExportFormatter.conversationLaTeX(vm)
            case "script": text = ExportFormatter.studyScriptMarkdown(vm)
            case "json": text = ExportFormatter.resultsJSON(vm)
            default: text = ExportFormatter.resultsMarkdownList(vm)
            }
            try? text.write(toFile: parts[1], atomically: true, encoding: .utf8)
        case "reranker":
            vm.settings.rerankerModelID = ModelCatalog.model(id: arg)?.role == .reranker ? arg : nil
        case "toggle-context":
            vm.settings.showSurroundingContextExpanded.toggle()
        case "agents":
            vm.setAgentAccess(arg == "on")
        case "thinking":
            vm.setThinking(arg == "on")
        case "appearance":
            vm.settings.appearance.colorScheme = AppearanceColorScheme(rawValue: arg) ?? .system
        case "followup-style":
            vm.settings.appearance.followUp = AppearanceFollowUp(rawValue: arg) ?? .button
        case "glass":
            vm.settings.appearance.glass = AppearanceGlass(rawValue: arg) ?? .frosted
        case "import":
            vm.beginImport(arg.components(separatedBy: "|").map { URL(fileURLWithPath: $0) })
        case "import-confirm":
            if let p = vm.pendingImport { vm.confirmImport(p, target: p.target) }
        case "import-cancel":
            vm.pendingImport = nil
        case "import-drop":
            // import-drop <topic name>|<path>
            let p = arg.components(separatedBy: "|")
            if p.count == 2, let t = vm.collections.first(where: { $0.name.localizedCaseInsensitiveContains(p[0]) }) {
                vm.importDirect([URL(fileURLWithPath: p[1])], topicID: t.id)
            }
        case "import-cancel-all":
            vm.importer.cancelAll()
        case "import-pause":
            vm.importer.pause()
        case "import-resume":
            vm.importer.resume()
        case "deduplicate":
            vm.deduplicateLibrary()
        case "reindex-doc":
            if let doc = vm.documents.first(where: { $0.title.localizedCaseInsensitiveContains(arg) }) {
                vm.reindex([doc])
            }
        case "battery-mode":
            switch arg {
            case "pause":
                vm.settings.indexOnlyOnACPower = true
            case "minimal":
                vm.settings.indexOnlyOnACPower = false
                vm.settings.batteryThrottlingMode = .ecoSilent
            case "balanced":
                vm.settings.indexOnlyOnACPower = false
                vm.settings.batteryThrottlingMode = .balanced
            case "maximal":
                vm.settings.indexOnlyOnACPower = false
                vm.settings.batteryThrottlingMode = .turbo
            default:
                break
            }
        case "followup-open":
            NotificationCenter.default.post(name: .init("HippoDebug"), object: arg.isEmpty ? "followup-open" : "followup-open \(arg)")
        case "followup-send":
            NotificationCenter.default.post(name: .init("HippoDebug"), object: "followup-send \(arg)")
        case "filter":
            vm.sidebarFilter = arg
        case "select-subfolder":
            vm.toggleSubfolder(arg)
        case "new-area":
            vm.createModule(name: arg)
        case "move-topic":
            // move-topic <topic>|<area or empty>
            let p = arg.components(separatedBy: "|")
            if p.count == 2, let t = vm.collections.first(where: { $0.name.localizedCaseInsensitiveContains(p[0]) }) {
                vm.moveCollection(t.id, toModule: vm.modules.first { $0.name.localizedCaseInsensitiveContains(p[1]) && !p[1].isEmpty }?.id ?? "")
            }
        case "dump-library":
            let obj: [String: Any] = [
                "areas": vm.modules.map(\.name),
                "topics": vm.collections.map { c in ["name": c.name, "area": vm.modules.first { $0.id == c.moduleID }?.name ?? ""] },
                "folders": vm.watchedFolders.map { f in ["name": f.name, "topic": vm.collectionName(f.collectionID), "path": f.path] },
                "documents": vm.documents.map { d in ["title": d.title, "topic": vm.collectionName(d.collectionID),
                                                       "folder": vm.watchedFolders.first { $0.id == d.folderID }?.name ?? "",
                                                       "chunks": d.chunkCount, "figures": d.figureCount] },
                "queue": vm.importer.jobs.map { "\($0.title): \($0.state) (\($0.detail))" },
                "queueRunning": vm.importer.isRunning,
                "pending": vm.pendingImport.map { "\($0.target)" } ?? "",
                "scope": vm.scopeSummary,
                "scoped": vm.scopedDocuments.count,
                "expandedFolders": Array(vm.expandedFolderPaths),
            ]
            if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: arg))
            }
        case "refresh-captions":
            vm.refreshFigureCaptions()
        case "quick-search":
            if arg == "close" {
                vm.closeQuickSearch()
            } else {
                vm.openQuickSearch(initialQuery: arg.isEmpty ? nil : arg, pinForDebug: true)
            }
        case "menubar":
            if arg == "close" {
                vm.closeMenuBarPopover()
            } else {
                vm.openMenuBarPopover(pinForDebug: true)
            }
        case "menubar-drop":
            // menubar-drop <path>: a file dropped on the icon in the menu bar
            func target(_ view: NSView) -> StatusItemDropTargetView? { (view as? StatusItemDropTargetView) ?? view.subviews.lazy.compactMap(target).first }
            let board = NSPasteboard(name: .init("HippoDebug"))
            board.clearContents()
            board.writeObjects([URL(fileURLWithPath: arg) as NSURL])
            let icon = NSApp.windows.lazy.compactMap { $0.contentView.flatMap(target) }.first
            if icon?.drop(from: board) != true { fputs("menubar-drop: nicht angenommen\n", stderr) }
        case "service":
            // service search|ask <text>: the entries of the Services menu
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init)
            let board = NSPasteboard(name: .init("HippoDebug"))
            board.clearContents()
            board.setString(p.count > 1 ? p[1] : "", forType: .string)
            var error: NSString = ""
            let provider = NSApp.servicesProvider as? HippoServicesProvider
            if p.first == "ask" { provider?.askFromService(board, userData: nil, error: &error) } else { provider?.searchFromService(board, userData: nil, error: &error) }
            if error.length > 0 { fputs("service: \(error)\n", stderr) }
        case "open-url":
            if let url = URL(string: arg) {
                vm.handleOpenURL(url)
            }
        case "chat-demo":
            DebugChatBenchmark.loadConversation(rounds: max(1, Int(arg) ?? 6), vm: vm)
        case "chat-stream":
            DebugChatBenchmark.streamAnswer(vm: vm)
        case "window-at-pointer":
            DebugChatBenchmark.placeWindowUnderPointer()
        case "scroll-bench":
            // scroll-bench <seconds> <output.json> [programmatic]
            let p = arg.split(separator: " ").map(String.init)
            if p.count >= 2, let seconds = Double(p[0]) {
                DebugChatBenchmark.measureScrolling(seconds: seconds, output: p[1], asGesture: !p.contains("programmatic"))
            }
        case "snap":
            snapshot(name: arg.isEmpty ? "snap" : arg, dir: dir)
        case "ui-click", "ui-double-click", "ui-right-click", "ui-drag":
            // ui-click <x> <y> [window]: real mouse events; pixels of a picture that is 1300 wide, from the top left
            pointer(cmd, arg.split(separator: " ").map(String.init))
        case "ui-type":
            // Straight to the window: while another app is in front, this one has no key window.
            let responder = inputWindow?.firstResponder
            if responder?.tryToPerform(#selector(NSText.insertText(_:)), with: arg) != true { NSApp.sendAction(#selector(NSText.insertText(_:)), to: nil, from: arg) }
        case "ui-key":
            // ui-key return | esc | tab | space | <letter> [cmd] [shift] [opt]
            key(arg.split(separator: " ").map(String.init))
        case "menu-list": fputs("menu:\n" + (openMenu.map { menuLines($0).joined(separator: "\n") } ?? "  kein Menü offen") + "\n", stderr)
        case "menu-close": openMenu?.cancelTracking()
        case "menu-pick":
            guard let menu = openMenu, let (owner, index) = menuItem(arg, in: menu) else { fputs("menu-pick: „\(arg)“ fehlt\n", stderr); break }
            menu.cancelTracking()
            nonisolated(unsafe) let target = owner
            DispatchQueue.main.async { target.performActionForItem(at: index) }
        case "alert-press":
            // Button of a system dialog, by title or its beginning.
            func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
            let found = NSApp.windows.filter { $0.isVisible && !($0.identifier?.rawValue.hasPrefix("main") ?? false) }
                .flatMap { $0.contentView.map(buttons) ?? [] }.first { $0.title.hasPrefix(arg) }
            if let found { found.performClick(nil) } else { fputs("alert-press: „\(arg)“ fehlt\n", stderr) }
        case "ui-windows":
            for (i, window) in NSApp.windows.enumerated() where window.isVisible {
                fputs("ui-window \(i): \(window.title) \(Int(window.frame.width))x\(Int(window.frame.height)) key=\(window.isKeyWindow) \(type(of: window)) \(window.effectiveAppearance.name.rawValue)\n", stderr)
            }
        case "bench-set":
            // bench-set <key> <value>: settings the benchmark varies
            let p = arg.split(separator: " ", maxSplits: 1).map(String.init), value = p.count > 1 ? p[1] : ""
            switch p.first {
            case "energy":
                // As in the settings: the mode alone would only change its name.
                var settings = vm.settings
                (HippoEnergyMode(rawValue: value) ?? .auto).apply(to: &settings)
                vm.settings = settings
            case "store": vm.settings.ragStoreEngine = RAGStoreEngineKind(rawValue: value) ?? .hybrid
            case "watts": vm.settings.acWattCap = Int(value) ?? 0
            case "rerank":
                vm.settings.enableReranker = value != "off"
                vm.settings.rerankerModelID = ModelCatalog.model(id: value)?.role == .reranker ? value : nil
            default: break
            }
        case "intent":
            // intent <question>: runs the "search" action of the Shortcuts app
            Task {
                var intent = SearchHippoIntent()
                (intent.query, intent.topK, intent.openInApp) = (arg, 3, false)
                do { NSLog("intent: %@", try await intent.perform().value ?? "nil") } catch { NSLog("intent error: %@", "\(error)") }
            }
        case "bench-build": arg == "tree" ? vm.buildTreeStore() : vm.buildGraphStore()
        case "rag-llm":
            // rag-llm graph | tree | enrich: the passes that use a language model, for the selection only
            switch arg {
            case "graph": vm.settings.graphBuildMode = .llmOpenIE; vm.buildGraphStore(scopedOnly: true)
            case "tree": vm.settings.enableTreeRAPTORSummaries = true; vm.buildTreeStore(scopedOnly: true)
            default: vm.enrichContext(scopedOnly: true)
            }
        case "bench-reindex": vm.reindex(arg.split(separator: ",").compactMap { vm.document(id: String($0)) })
        case "bench-state":
            let state: [String: Any] = ["indexing": vm.importer.isRunning, "graph": vm.isBuildingGraph, "tree": vm.isBuildingTree, "error": vm.errorBanner ?? "",
                                        "failed": vm.importer.failedJobs.count, "finished": vm.importer.finishedCount]
            if let data = try? JSONSerialization.data(withJSONObject: state) { try? data.write(to: URL(fileURLWithPath: arg), options: .atomic) }
        case "model-download":
            if let model = ModelCatalog.model(id: arg) { vm.models.download(model) }
        case "window-width":
            if let width = Double(arg), let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
                window.setContentSize(NSSize(width: width, height: window.frame.height))
            }
        case "snapwin":
            windowSnapshot(name: arg.isEmpty ? "snap" : arg, dir: dir)
        default:
            break
        }
    }

    /// Runs the real generators for the current scope.
    private static func generate(_ kind: StudyArtifactKind, topic: String, vm: AppViewModel) {
        Task {
            switch kind {
            case .mcQuiz: await vm.generateMCQuiz(topic: topic, count: 4)
            case .clinicalCase: await vm.generateClinicalCase(topic: topic)
            case .feynmanEval:
                await vm.evaluateFeynman(topic: topic, explanation: "Bluthochdruck in der Schwangerschaft mit Eiweiß im Urin. Man behandelt mit Magnesium.")
            case .mindMap: await vm.buildScopedMindMap(topic: topic)
            case .podcastScript: await vm.generatePodcastEpisode(style: .briefing, topic: topic)
            case .pastExamDiff:
                await vm.analyzeExamQuestionsText("1. Ab welchem Blutdruck spricht man von Präeklampsie?\n2. Welche Laborwerte sind beim HELLP-Syndrom verändert?\n3. Wie wird ein Kompartmentsyndrom am Unterschenkel operiert?")
            default:
                if let artifact = await vm.generateStudyDocument(kind: kind, topic: topic) { vm.openSheet = artifact }
            }
            if let error = vm.studyError { NSLog("generate %@: %@", kind.rawValue, error) }
        }
    }

    /// Largest vertically scrollable view of the front-most visible window.
    static func largestScrollView() -> NSScrollView? {
        func scrollViews(in view: NSView) -> [NSScrollView] {
            var found: [NSScrollView] = []
            if let s = view as? NSScrollView { found.append(s) }
            for sub in view.subviews { found += scrollViews(in: sub) }
            return found
        }
        let windows = NSApp.windows.filter { $0.isVisible && $0.frame.width > 500 }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first,
              let root = window.contentView?.superview ?? window.contentView else { return nil }
        return scrollViews(in: root).filter {
            guard let doc = $0.documentView else { return false }
            return doc.bounds.height > $0.contentView.bounds.height + 20 && $0.bounds.width > 400
        }
        .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    /// `scroll <points|bottom|top>`: scrolls the largest vertically scrollable view of the front-most visible window.
    private static func scrollLargestScrollView(to arg: String) {
        guard let scroll = largestScrollView(), let doc = scroll.documentView else { return }
        let maxY = doc.bounds.height - scroll.contentView.bounds.height
        let fromTop: CGFloat
        switch arg {
        case "bottom": fromTop = maxY
        case "top", "": fromTop = 0
        default: fromTop = min(maxY, max(0, CGFloat(Double(arg) ?? 0)))
        }
        let y = doc.isFlipped ? fromTop : (maxY - fromTop)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private static func snapshot(name: String, dir: String) {
        for (i, window) in NSApp.windows.enumerated() where window.isVisible && window.frame.width > 300 {
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            let bounds = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { continue }
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: bounds, to: rep)
            }
            let label = (window.title.isEmpty ? "window\(i)" : window.title).replacingOccurrences(of: "/", with: "-")
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(label).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    private static func pointer(_ command: String, _ parts: [String]) {
        let numbers = parts.compactMap { Double($0) }
        let isDrag = command == "ui-drag"
        guard numbers.count >= (isDrag ? 4 : 2) else { return }
        let index = numbers.count > (isDrag ? 4 : 2) ? Int(numbers[isDrag ? 4 : 2]) : nil
        let main = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
        guard let window = index.flatMap({ NSApp.windows.indices.contains($0) ? NSApp.windows[$0] : nil }) ?? main else { return }
        NSApp.activate(ignoringOtherApps: true)
        if index == nil { window.makeKeyAndOrderFront(nil) }
        let scale = window.frame.width / 1300
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ clicks: Int) {
            let place = NSPoint(x: x * scale, y: window.frame.height - y * scale)
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        if command == "ui-right-click" {
            event(.rightMouseDown, numbers[0], numbers[1], 1)
            event(.rightMouseUp, numbers[0], numbers[1], 1)
            return
        }
        event(.leftMouseDown, numbers[0], numbers[1], 1)
        if isDrag {
            for step in 1...8 {
                let f = Double(step) / 8
                event(.leftMouseDragged, numbers[0] + (numbers[2] - numbers[0]) * f, numbers[1] + (numbers[3] - numbers[1]) * f, 1)
            }
            event(.leftMouseUp, numbers[2], numbers[3], 1)
        } else {
            event(.leftMouseUp, numbers[0], numbers[1], 1)
            if command == "ui-double-click" {
                event(.leftMouseDown, numbers[0], numbers[1], 2)
                event(.leftMouseUp, numbers[0], numbers[1], 2)
            }
        }
    }

    private static var inputWindow: NSWindow? {
        let main = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
        return main?.attachedSheet ?? NSApp.keyWindow ?? main
    }

    private static func key(_ parts: [String]) {
        guard let name = parts.first, let window = inputWindow else { return }
        let codes: [String: (UInt16, String)] = ["return": (36, "\r"), "esc": (53, "\u{1B}"), "tab": (48, "\t"), "space": (49, " "), "delete": (51, "\u{7F}"), "left": (123, "\u{F702}"), "right": (124, "\u{F703}")]
        let letters: [Character: UInt16] = ["a": 0, "d": 2, "f": 3, "k": 40, "o": 31, "r": 15, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "0": 29, ",": 43]
        let (code, text) = codes[name] ?? (letters[name.first ?? "a"] ?? 0, name)
        var flags: NSEvent.ModifierFlags = []
        if parts.contains("cmd") { flags.insert(.command) }
        if parts.contains("shift") { flags.insert(.shift) }
        if parts.contains("opt") { flags.insert(.option) }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) {
                if NSApp.isActive, window.isKeyWindow { NSApp.postEvent(event, atStart: false); continue }
                if type == .keyDown, window.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
                window.sendEvent(event)
            }
        }
    }

    /// Takes the app's own windows as the window server shows them. Unlike `snapshot` this includes marks on PDF pages,
    /// which PDFKit draws in its own layers. Own windows need no permission.
    private static func windowSnapshot(name: String, dir: String) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        // All own windows together, as they lie above each other: a popover alone has no background to shine through.
        typealias Compose = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray"),
           let main = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }), let screen = NSScreen.screens.first {
            let compose = unsafeBitCast(symbol, to: Compose.self)
            var ids = NSApp.orderedWindows.filter(\.isVisible).map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
            let f = main.frame
            if let list = CFArrayCreate(nil, &ids, ids.count, nil),
               let image = compose(CGRect(x: f.minX, y: screen.frame.height - f.maxY, width: f.width, height: f.height), list, 0)?.takeRetainedValue() {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-all.png"))
            }
        }
        for (i, window) in NSApp.windows.enumerated() where window.isVisible && window.frame.width > 200 {
            guard let image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { continue }
            let label = (window.title.isEmpty ? "window\(i)" : window.title).replacingOccurrences(of: "/", with: "-")
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(label).png")
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
