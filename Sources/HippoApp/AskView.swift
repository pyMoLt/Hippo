import SwiftUI
import FlowUI
import AppKit
import UniformTypeIdentifiers
import HippoCore

struct AskView: View {
    @Bindable var vm: AppViewModel
    @FocusState private var searchFocused: Bool
    @FocusState private var resultsFocused: Bool
    @Namespace private var heroSpace
    /// Hit shown in the space-bar preview.
    @State private var peekItem: SearchResultItem?
    @State private var suppressNextHighlightScroll = false
    @State private var resultsPosition = ScrollPosition()
    @State private var followsOffset = false
    /// Answer round (question + turn) for which the view already jumped up to the answer once.
    @State private var answerJumpDone = ""
    /// The user has scrolled since the last question: from then on the view never jumps by itself.
    @State private var userHasScrolled = false
    @State private var keyMonitor: Any? = nil

    @State private var followUpOpen = false
    @State private var followUpText = ""
    @FocusState private var followUpFocused: Bool
    @State private var isImageDropTargeted = false

    private var hasResults: Bool { !vm.lastSubmittedQuery.isEmpty || vm.lastSubmittedImageURL != nil }

    private var canFollowUp: Bool {
        let st = vm.synthesisState
        return vm.settings.enableAISynthesis && !st.isGenerating && !st.answerText.isEmpty && st.errorMessage == nil
    }

    private var followUpStyle: AppearanceFollowUp { vm.settings.appearance.followUp }

    /// Line and pill stay while an answer is open, also while the next one is being written: a field that comes and goes
    /// would take the text along that is being typed.
    private var showsFollowUpField: Bool {
        let state = vm.synthesisState
        return followUpStyle != .button && vm.settings.enableAISynthesis && state.errorMessage == nil && (state.isGenerating || !state.answerText.isEmpty)
    }

    private func sendFollowUp() {
        let text = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canFollowUp else { return }
        followUpText = ""
        followUpOpen = false
        followUpFocused = false
        vm.submitFollowUp(text)
    }

    private func closeFollowUp() {
        // A field that stays keeps what was typed.
        if followUpStyle == .button { followUpText = "" }
        followUpOpen = false
        followUpFocused = false
        resultsFocused = true
    }

    var body: some View {
        VStack(spacing: 0) {
            if hasResults {
                searchHeader
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    .padding(.bottom, 10)
                resultsScroll
                if followUpStyle == .line, showsFollowUpField {
                    followUpField(.line)
                        .frame(maxWidth: 920)
                        .padding(.horizontal, 24)
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            } else {
                emptyState
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .trailing) {
            if vm.showSessionsDrawer {
                ZStack(alignment: .trailing) {
                    Color.black.opacity(0.08)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(Theme.quick) { vm.showSessionsDrawer = false }
                        }
                    SessionsDrawer(vm: vm)
                        .padding(.vertical, 10)
                        .padding(.trailing, 10)
                        .shadow(color: .black.opacity(0.16), radius: 18, x: -4, y: 6)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(Theme.spring, value: hasResults)
        .animation(Theme.spring, value: vm.showSessionsDrawer)
        .onAppear {
            if vm.returnsToResults, !vm.searchResults.isEmpty {
                DispatchQueue.main.async { resultsFocused = true }
            } else {
                searchFocused = true
            }
            vm.returnsToResults = false
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    handleKeyDown(event)
                }
            }
        }
        .onDisappear {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }
        .overlay {
            if let peek = peekItem {
                GeometryReader { geo in
                    ZStack {
                        Color.black.opacity(0.18)
                            .ignoresSafeArea()
                            .onTapGesture { closePeek() }
                        let padH: CGFloat = geo.size.width < 900 ? 12 : 24
                        let padV: CGFloat = geo.size.height < 700 ? 12 : 24
                        let targetW = max(420, min(1400, geo.size.width - padH * 2))
                        let targetH = max(360, min(960, geo.size.height - padV * 2))

                        PeekView(vm: vm, item: peek, onClose: closePeek, onStep: stepPeek)
                            .frame(width: targetW, height: targetH)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(Theme.quick, value: peekItem?.id)
        .onChange(of: vm.lastSubmittedQuery) { _, _ in
            peekItem = nil
            vm.highlightedResultID = nil
        }
        .onChange(of: vm.searchResults) { _, results in
            if !results.isEmpty && (vm.highlightedResultID == nil || !results.contains(where: { $0.id == vm.highlightedResultID })) {
                // Default selection for the keyboard (space = preview) must not scroll the list away from the answer or header.
                suppressNextHighlightScroll = true
                vm.highlightedResultID = results.first?.id
            }
        }
        .background {
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let msg = note.object as? String else { return }
            if msg == "peek" || msg.hasPrefix("peek ") {
                let arg = msg == "peek" ? "" : String(msg.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if arg == "close" || arg == "off" {
                    closePeek()
                } else if let idx = Int(arg), idx >= 1, idx <= vm.searchResults.count {
                    let item = vm.searchResults[idx - 1]
                    vm.highlightedResultID = item.id
                    peekItem = item
                } else {
                    togglePeek()
                }
            } else if msg == "followup-open" || msg.hasPrefix("followup-open ") {
                let text = msg == "followup-open" ? "" : String(msg.dropFirst("followup-open ".count))
                followUpOpen = true
                followUpText = text
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { followUpFocused = true }
            } else if msg.hasPrefix("followup-send ") {
                let text = String(msg.dropFirst("followup-send ".count))
                followUpText = text
                sendFollowUp()
            }
        }
    }

    // MARK: Keyboard: selection, space-bar preview

    private var isEditingText: Bool {
        if searchFocused || followUpFocused { return true }
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if let tv = responder as? NSTextView {
            return tv.isEditable
        }
        if let tf = responder as? NSTextField {
            return tf.isEditable
        }
        let desc = String(describing: type(of: responder))
        if desc.contains("PDF") { return false }
        if responder is NSText || responder is NSTextInputClient {
            return true
        }
        return desc.contains("Text") || desc.contains("Field") || desc.contains("Editor")
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        // The monitor sees the keys of every window: those of a reader, a sheet or the quick search are not meant for the results.
        guard event.window?.identifier?.rawValue.hasPrefix("main") == true else { return event }
        // 0. If follow-up text field is currently open:
        if followUpOpen || followUpFocused {
            if event.keyCode == 53 { // Escape
                closeFollowUp()
                return nil
            }
            return event
        }

        // 1. If Peek preview is currently open:
        if peekItem != nil {
            // Space (49) or Escape (53): Close preview
            if event.keyCode == 49 || event.keyCode == 53 {
                closePeek()
                return nil
            }
            // Down Arrow (125)
            if event.keyCode == 125 {
                stepPeek(1)
                return nil
            }
            // Up Arrow (126)
            if event.keyCode == 126 {
                stepPeek(-1)
                return nil
            }
            // Return (36) without Cmd/Ctrl: open in Reader
            if event.keyCode == 36 && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                if let peek = peekItem {
                    closePeek()
                    if let fig = peek.figure { vm.openReader(figure: fig) } else { vm.openReader(result: peek) }
                }
                return nil
            }
            return event
        }

        // 2. Peek preview is NOT open:
        // If the user is actively typing in a text field, let all keys pass through untouched.
        if isEditingText {
            return event
        }

        // Space (49): Toggle peek preview on current or first hit
        if event.keyCode == 49 {
            guard !vm.searchResults.isEmpty else { return event }
            togglePeek()
            return nil
        }

        // Down Arrow (125)
        if event.keyCode == 125 {
            guard !vm.searchResults.isEmpty else { return event }
            moveSelection(1)
            return nil
        }

        // Up Arrow (126)
        if event.keyCode == 126 {
            guard !vm.searchResults.isEmpty else { return event }
            moveSelection(-1)
            return nil
        }

        // Return (36) without Cmd/Ctrl: open in Reader
        if event.keyCode == 36 && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            guard !vm.searchResults.isEmpty, let i = selectedIndex else { return event }
            let item = vm.searchResults[i]
            if let fig = item.figure { vm.openReader(figure: fig) } else { vm.openReader(result: item) }
            return nil
        }

        return event
    }

    private var selectedIndex: Int? {
        vm.searchResults.firstIndex { $0.id == vm.highlightedResultID }
    }

    private func select(_ item: SearchResultItem) {
        searchFocused = false
        vm.highlightedResultID = item.id
        resultsFocused = true
    }

    private func togglePeek() {
        if peekItem != nil { closePeek(); return }
        guard !vm.searchResults.isEmpty else { return }
        let item = selectedIndex.map { vm.searchResults[$0] } ?? vm.searchResults[0]
        vm.highlightedResultID = item.id
        peekItem = item
    }

    private func closePeek() {
        peekItem = nil
        resultsFocused = true
    }

    private func stepPeek(_ delta: Int) {
        moveSelection(delta)
        if peekItem != nil, let i = selectedIndex { peekItem = vm.searchResults[i] }
    }

    private func moveSelection(_ delta: Int) {
        guard !vm.searchResults.isEmpty else { return }
        let next = max(0, min(vm.searchResults.count - 1, (selectedIndex ?? -1) + delta))
        vm.highlightedResultID = vm.searchResults[next].id
    }

    // MARK: Search field + controls

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: vm.searchImageURL != nil ? "photo.fill" : (vm.settings.enableAISynthesis ? "sparkle.magnifyingglass" : "magnifyingglass"))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.accentGradient)
                .contentTransition(.symbolEffect(.replace))
            if let imgURL = vm.searchImageURL {
                searchImageChip(imgURL)
            }
            TextField(vm.searchImageURL != nil ? "Optional: Suchbegriff zum Bild …".flowLocalized : vm.searchPlaceholder,
                      text: $vm.searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .medium, design: .rounded))
                .focused($searchFocused)
                .onSubmit {
                    searchFocused = false
                    resultsFocused = true
                    vm.submitSearch()
                }
            if !vm.searchQuery.isEmpty {
                // ✨ Rewordings (technical terms, other words, other language) searched together with the question.
                Button { vm.rephraseQuery() } label: {
                    if vm.isRephrasing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "wand.and.sparkles").foregroundStyle(Theme.accentText)
                    }
                }
                .buttonStyle(.plain)
                .disabled(vm.isRephrasing)
                .accessibilityLabel("Frage umformulieren")
                .help("Frage umformulieren und Varianten mitsuchen")
            }
            if vm.supportsImageSearch {
                Button { vm.pickSearchImage() } label: {
                    Image(systemName: "photo.badge.plus")
                        .foregroundStyle(vm.searchImageURL != nil ? Theme.accentText : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Bildsuche")
                .help("Bild oder Folie auswählen oder hierher ziehen")
            }
            if vm.isSearching {
                ProgressView().controlSize(.small)
            } else if !vm.searchQuery.isEmpty || vm.searchImageURL != nil {
                Button {
                    vm.searchQuery = ""
                    vm.searchImageURL = nil
                    vm.submitSearch()
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Suche leeren")
            }
            Button { vm.submitSearch() } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(.white)
                    .background(Theme.accentGradient, in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(vm.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty && vm.searchImageURL == nil)
            .opacity(vm.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty && vm.searchImageURL == nil ? 0.4 : 1)
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
        .glassSurface(cornerRadius: 26, tint: isImageDropTargeted ? Theme.accent : nil, interactive: true)
        .overlay {
            if isImageDropTargeted {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .overlay(alignment: .center) {
                        Text("Bild zum Suchen ablegen")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accentText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                    }
            }
        }
        .onDrop(of: [.fileURL, .image, .png, .jpeg, .tiff], isTargeted: $isImageDropTargeted) { providers in
            handleImageDrop(providers)
        }
        .matchedGeometryEffect(id: "search", in: heroSpace)
    }

    @ViewBuilder
    private func searchImageChip(_ url: URL) -> some View {
        HStack(spacing: 6) {
            if let img = NSImage(contentsOf: url) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            Text(verbatim: url.lastPathComponent)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 120)
            Button { vm.clearSearchImage() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Bild entfernen")
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .frame(height: 28)
        .background(Theme.accent.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.32), lineWidth: 1))
    }

    private func handleImageDrop(_ providers: [NSItemProvider]) -> Bool {
        guard vm.supportsImageSearch else {
            vm.errorBanner = "Bildsuche braucht ein installiertes multimodales Suchmodell (EmbeddingGemma 2).".flowLocalized
            return false
        }
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "gif", "bmp"]
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, imageExts.contains(url.pathExtension.lowercased()) else { return }
                    Task { @MainActor in vm.setSearchImage(url) }
                }
                return true
            }
            for type in [UTType.png, UTType.jpeg, UTType.tiff, UTType.image] {
                if p.hasItemConformingToTypeIdentifier(type.identifier) {
                    p.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                        guard let data else { return }
                        Task { @MainActor in vm.setSearchImageData(data) }
                    }
                    return true
                }
            }
        }
        return false
    }

    @State private var showAdvancedHeaderControls = false

    private var searchHeaderControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !vm.queryVariants.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(vm.queryVariants, id: \.self) { v in
                        ToggleChip(verbatim: v, icon: vm.activeVariants.contains(v) ? "checkmark" : "plus",
                                   isOn: vm.activeVariants.contains(v), help: "Variante mitsuchen") { vm.toggleVariant(v) }
                    }
                }
            }
            FlowLayout(spacing: 6) {
                ContentModePicker(vm: vm)
                SearchDepthPicker(vm: vm)
                ScopeBadge(vm: vm)
                DocumentKindMenu(vm: vm)
                if vm.settings.enableAISynthesis {
                    Button {
                        withAnimation(Theme.quick) { showAdvancedHeaderControls.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5))
                            Text(shortModelName(vm.answerModelLabel))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .frame(maxWidth: 110)
                            Image(systemName: showAdvancedHeaderControls ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(Theme.accentText)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Theme.accent.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("KI-Einstellungen ein-/ausblenden")
                }
                SearchOptionsButton(vm: vm)
                sessionsDrawerCompactButton
            }
            if showAdvancedHeaderControls {
                FlowLayout(spacing: 8) {
                    aiToggleChips
                }
                .padding(.top, 2)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One row of controls when it fits; otherwise two clean centred rows (AI on top, search filters below).
    private var emptyStateControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { emptyStateControlItems(iconsOnly: false) }
            HStack(spacing: 8) { emptyStateControlItems(iconsOnly: true) }
            VStack(spacing: 8) {
                if vm.settings.enableAISynthesis {
                    aiToggleChips
                }
                HStack(spacing: 8) {
                    if !vm.settings.enableAISynthesis {
                        ToggleChip(title: "KI-Antwort", icon: "sparkles", isOn: false,
                                   help: "Antwort aus den Fundstellen über dein lokales Sprachmodell erzeugen") {
                            vm.setAIEnabled(true)
                        }
                    }
                    ContentModePicker(vm: vm)
                    SearchDepthPicker(vm: vm)
                    ScopeBadge(vm: vm).fixedSize()
                    DocumentKindMenu(vm: vm).fixedSize()
                    SearchOptionsButton(vm: vm)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func emptyStateControlItems(iconsOnly: Bool) -> some View {
        Group {
            ToggleChip(title: "KI-Antwort", icon: "sparkles", isOn: vm.settings.enableAISynthesis,
                       help: "Antwort aus den Fundstellen über dein lokales Sprachmodell erzeugen") {
                vm.setAIEnabled(!vm.settings.enableAISynthesis)
            }
            if vm.settings.enableAISynthesis {
                ToggleChip(title: vm.answerThinking == nil ? "Denken: Server" : "Denken", icon: "brain", isOn: vm.answerThinking == true, tint: Theme.thinking,
                           help: vm.answerThinking == nil ? "Der Modellserver entscheidet, ob das Modell nachdenkt. Klick schaltet Denken ein." : "Ausführliches Nachdenken des Modells (langsamer, oft gründlicher)") {
                    vm.setThinking(vm.answerThinking != true)
                }
                modelMenu
            }
            ContentModePicker(vm: vm, iconsOnly: iconsOnly)
            SearchDepthPicker(vm: vm)
            ScopeBadge(vm: vm).fixedSize()
            DocumentKindMenu(vm: vm).fixedSize()
            SearchOptionsButton(vm: vm)
        }
    }

    @ViewBuilder
    private var aiToggleChips: some View {
        HStack(spacing: 8) {
            ToggleChip(title: "KI-Antwort", icon: "sparkles", isOn: vm.settings.enableAISynthesis,
                       help: "Antwort aus den Fundstellen über dein lokales Sprachmodell erzeugen") {
                vm.setAIEnabled(!vm.settings.enableAISynthesis)
            }
            if vm.settings.enableAISynthesis {
                ToggleChip(title: vm.answerThinking == nil ? "Denken: Server" : "Denken", icon: "brain", isOn: vm.answerThinking == true, tint: Theme.thinking,
                           help: vm.answerThinking == nil ? "Der Modellserver entscheidet, ob das Modell nachdenkt. Klick schaltet Denken ein." : "Ausführliches Nachdenken des Modells (langsamer, oft gründlicher)") {
                    vm.setThinking(vm.answerThinking != true)
                }
                modelMenu
            }
        }
    }

    private var usesBuiltIn: Bool { AnswerProviderID.isBuiltIn(vm.settings.provider(for: .answers)) }
    private var usesCoreAI: Bool { AnswerProviderID.isCoreAI(vm.settings.provider(for: .answers)) }

    private var modelMenu: some View {
        Menu {
            Section("Apple") {
                let onDevice = vm.appleStatus()
                let provider = vm.settings.provider(for: .answers)
                MenuChoice("Apple Intelligence (auf dem Mac)".flowLocalized, isOn: provider == AnswerProviderID.appleOnDevice) {
                    vm.useAppleForAnswers(AnswerProviderID.appleOnDevice)
                }
                .disabled(!onDevice.available)
                if vm.settings.allowPrivateCloudCompute {
                    MenuChoice("Private Cloud Compute", isOn: provider == AnswerProviderID.applePrivateCloud) {
                        vm.useAppleForAnswers(AnswerProviderID.applePrivateCloud)
                    }
                    .disabled(!vm.appleStatus(privateCloud: true).available)
                }
                if vm.settings.allowCoreAILLM {
                    MenuChoice("Neural Engine (Core AI)", isOn: usesCoreAI) { vm.useCoreAIForAnswers() }
                    .disabled(!vm.coreAIStatus().available)
                }
            }
            Section("Server") {
                ForEach(vm.settings.llmProfiles) { p in
                    let away = vm.profilePings[p.id]?.ok == false ? " – " + "nicht erreichbar".flowLocalized : ""
                    MenuChoice(p.name + away, isOn: !usesBuiltIn && p.id == vm.settings.activeLLMProfileID) { vm.activateProfile(p.id) }
                }
            }
            Divider()
            if let models = vm.llmPingResult?.models, !models.isEmpty {
                ForEach(models) { m in
                    MenuChoice(m.displayLabel, isOn: m.id == vm.settings.llmSelectedModel) { vm.selectModel(m.id) }
                }
                Divider()
            } else {
                Text(vm.llmPingResult?.message ?? "Server wird geprüft …")
                Divider()
            }
            Button("Verbindung erneut prüfen") { Task { await vm.pingLLMEndpoint() } }
            Button("Modell aus Speicher entladen") { vm.unloadActiveModel() }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill((usesCoreAI ? vm.coreAIStatus().available
                           : usesBuiltIn ? vm.appleStatus(privateCloud: vm.settings.provider(for: .answers) == AnswerProviderID.applePrivateCloud).available
                           : vm.llmPingResult?.ok == true) ? Theme.success : Theme.warning)
                    .frame(width: 6, height: 6)
                if usesCoreAI {
                    Image(systemName: "cpu")
                        .font(.system(size: 10))
                } else if usesBuiltIn {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 10))
                } else if let p = vm.settings.activeLLMProfile, vm.settings.llmProfiles.count > 1 {
                    Image(systemName: p.isRemote ? "network" : "desktopcomputer")
                        .font(.system(size: 10))
                }
                Text(shortModelName(vm.answerModelLabel))
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 120)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless).tint(Theme.accentText)
        .frame(height: 28)
        .fixedSize()
        .help(usesBuiltIn ? vm.answerModelLabel
              : "Server & Sprachmodell · \(vm.settings.activeLLMProfile?.name ?? "") · \(vm.settings.llmSelectedModel) · \(vm.llmPingResult?.message ?? "")")
    }

    /// Model name without the server prefix ("local/…"), at most 20 characters; the full id is in the tooltip.
    private func shortModelName(_ id: String) -> String {
        guard !id.isEmpty else { return "Kein Modell" }
        let name = id.split(separator: "/").last.map(String.init) ?? id
        return name.count > 20 ? String(name.prefix(19)) + "…" : name
    }

    private var searchHeader: some View {
        VStack(spacing: 8) {
            searchField
            searchHeaderControls
        }
        .frame(maxWidth: 920)
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            Spacer()
            VStack(spacing: 10) {
                HippoMascotView(pose: .welcome, size: 92)
                Text("Was möchtest du wissen?")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(verbatim: String(
                    format: (vm.hasSelection ? "Durchsucht deine Auswahl · %@ Dokumente" : "Durchsucht die ganze Bibliothek · %@ Dokumente").flowLocalized,
                    vm.scopedDocuments.count.formatted()
                ))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                searchField
                emptyStateControls
            }
            .frame(maxWidth: 720)
            if !recentQueries.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(recentQueries, id: \.self) { q in
                        Button {
                            vm.searchQuery = q
                            vm.submitSearch()
                        } label: {
                            Label(q, systemImage: "clock.arrow.circlepath")
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                        }
                        .glassButton()
                    }
                }
                .frame(maxWidth: 720)
            }
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 24)
        .overlay(alignment: .topTrailing) {
            sessionsDrawerButton
                .padding(.top, 14)
                .padding(.trailing, 20)
        }
    }

    private var sessionsDrawerButton: some View {
        Button {
            withAnimation(Theme.quick) { vm.showSessionsDrawer.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    .font(.system(size: 11, weight: .medium))
                Text(flow: "Verlauf")
                    .font(.system(size: 11.5, weight: .medium))
                if !vm.savedSessions.isEmpty {
                    Text("\(vm.savedSessions.count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(vm.showSessionsDrawer ? Theme.accent.opacity(0.22) : Color.primary.opacity(0.08), in: Capsule())
                }
            }
            .foregroundStyle(vm.showSessionsDrawer ? Theme.accentText : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(vm.showSessionsDrawer ? Theme.accent.opacity(0.12) : Color.primary.opacity(0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(vm.showSessionsDrawer ? Theme.accent.opacity(0.32) : Color.primary.opacity(0.08), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Gespeicherte Fragesitzungen ein-/ausblenden")
    }

    private var sessionsDrawerCompactButton: some View {
        Button {
            withAnimation(Theme.quick) { vm.showSessionsDrawer.toggle() }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(vm.showSessionsDrawer ? Theme.accentText : .primary)
                    .frame(width: 28, height: 28)
                if !vm.savedSessions.isEmpty {
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 6, height: 6)
                        .offset(x: -4, y: 4)
                }
            }
        }
        .buttonStyle(.plain)
        .background(vm.showSessionsDrawer ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(vm.showSessionsDrawer ? Theme.accent.opacity(0.32) : .clear, lineWidth: 0.75))
        .accessibilityLabel("Verlauf")
        .help("Gespeicherte Fragesitzungen ein-/ausblenden")
    }

    /// "840 ms" below one second, locale-formatted "2,1 s" / "2.1 s" above.
    static func latencyText(_ ms: Double) -> String {
        HippoFormat.duration(ms: ms)
    }

    private var recentQueries: [String] {
        var seen = Set<String>()
        return vm.agentEvents
            .filter { $0.source == "ui" && $0.operation == "search" }
            .map(\.query)
            // Skip throwaway inputs ("hi", "a") – they are no useful shortcuts.
            .filter { $0.trimmingCharacters(in: .whitespaces).count >= 3 }
            .filter { seen.insert($0.lowercased()).inserted }
            .prefix(4)
            .map { $0 }
    }

    // MARK: Results

    private var resultsScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                ResultStack(isLazy: vm.searchResults.count > ResultStackLimits.eagerHits) {
                    if vm.settings.enableAISynthesis && vm.similarSource == nil && !vm.lastSubmittedQuery.isEmpty {
                        AIAnswerCard(vm: vm)
                            .id("answer")
                    }
                    resultsHeader
                        .id("resultsHeader")
                    if vm.searchResults.isEmpty && !vm.isSearching {
                        VStack(spacing: 12) {
                            HippoMascotView(pose: .searching, size: 84)
                            Text(flow: "Keine Fundstellen")
                                .flowFont(.title3, weight: .semibold)
                            Text(flow: "Versuche andere Begriffe oder erweitere den Suchbereich in der Seitenleiste.")
                                .flowFont(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 360)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 34)
                    }
                    ForEach(vm.searchResults) { item in
                        ResultCard(vm: vm, item: item, onPeek: { select(item); togglePeek() })
                            .id(item.id)
                            .simultaneousGesture(TapGesture().onEnded { select(item) })
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.bottom, followUpStyle == .pill ? 96 : (followUpStyle == .line ? 20 : 60))
            }
            .scrollContentBackground(.hidden)
            .scrollPosition($resultsPosition)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                if followsOffset { vm.resultsOffset = offset }
            }
            .onAppear { returnToPlace(proxy) }
            .focusable()
            .focused($resultsFocused)
            .focusEffectDisabled()
            .overlay(alignment: .bottomTrailing) {
                if canFollowUp, followUpStyle == .button {
                    floatingFollowUpWidget
                        .padding(.trailing, 24)
                        .padding(.bottom, 20)
                }
            }
            .overlay(alignment: .bottom) {
                if followUpStyle == .pill, showsFollowUpField {
                    followUpField(.large)
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
                        .frame(maxWidth: 640)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Theme.spring, value: showsFollowUpField)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .tracking { userHasScrolled = true }
            }
            .onChange(of: vm.highlightedResultID) { _, id in
                let topAnchor = (vm.settings.enableAISynthesis && vm.similarSource == nil) ? "answer" : "resultsHeader"
                if suppressNextHighlightScroll {
                    suppressNextHighlightScroll = false
                    proxy.scrollTo(topAnchor, anchor: .top)
                    return
                }
                if let id {
                    // When this is the initial default selection, stay at the top answer or header
                    if id == vm.searchResults.first?.id && !resultsFocused {
                        proxy.scrollTo(topAnchor, anchor: .top)
                    } else {
                        withAnimation(Theme.spring) { proxy.scrollTo(id, anchor: .top) }
                    }
                }
            }
            .onChange(of: vm.similarSource?.id) { _, _ in
                let topAnchor = (vm.settings.enableAISynthesis && vm.similarSource == nil) ? "answer" : "resultsHeader"
                proxy.scrollTo(topAnchor, anchor: .top)
            }
            .onChange(of: vm.lastSubmittedQuery) { _, _ in
                userHasScrolled = false
                if vm.settings.enableAISynthesis {
                    proxy.scrollTo("answer", anchor: .top)
                }
            }
            // A new follow-up: bring its round to the top, once, when it is sent.
            .onChange(of: vm.previousTurns.count) { old, new in
                guard new > old, new > 0 else { return }
                userHasScrolled = false
                answerJumpDone = "\(vm.lastSubmittedQuery)#\(new)"
                // The new round exists only after this update.
                DispatchQueue.main.async {
                    withAnimation(Theme.quick) { proxy.scrollTo(AIAnswerCard.currentRoundID, anchor: .top) }
                }
            }
            // First answer: when its text starts (after the thinking part), bring it into view. Only once, and never
            // against the user, who may already be reading the passages.
            .onChange(of: vm.synthesisState.answerText.isEmpty) { _, isEmpty in
                let round = "\(vm.lastSubmittedQuery)#\(vm.previousTurns.count)"
                guard !isEmpty, vm.settings.enableAISynthesis, answerJumpDone != round else { return }
                answerJumpDone = round
                guard !userHasScrolled else { return }
                withAnimation(Theme.quick) { proxy.scrollTo("answer", anchor: .top) }
            }
        }
    }

    /// Coming back from another page, the results are where they were.
    private func returnToPlace(_ proxy: ScrollViewProxy) {
        let offset = vm.resultsOffset
        DispatchQueue.main.async {
            if offset > 0 {
                if vm.searchResults.count > ResultStackLimits.eagerHits, let id = vm.highlightedResultID {
                    // A lazy list does not know the height of cards it has not built yet.
                    proxy.scrollTo(id, anchor: .top)
                } else {
                    resultsPosition.scrollTo(y: offset)
                }
            }
            DispatchQueue.main.async { followsOffset = true }
        }
    }

    private func followUpField(_ size: FollowUpField.Size) -> some View {
        FollowUpField(vm: vm, size: size, text: $followUpText, isFocused: $followUpFocused, isAnswering: vm.synthesisState.isGenerating, onSend: sendFollowUp, onClose: closeFollowUp)
    }

    @ViewBuilder
    private var floatingFollowUpWidget: some View {
        Group {
            if followUpOpen {
                GeometryReader { geo in
                    followUpField(.compact)
                    .shadow(color: .black.opacity(0.20), radius: 14, y: 5)
                    .frame(maxWidth: max(220, min(geo.size.width - 48, 460)), alignment: .trailing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
                .frame(height: 48)
                .transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
                .onAppear { followUpFocused = true }
            } else {
                Button {
                    withAnimation(Theme.spring) {
                        followUpOpen = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.text.bubble.right.fill")
                            .font(.system(size: 11))
                        Text("Nachfragen")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6.5)
                    .foregroundStyle(.white)
                    .background(Theme.accentGradient, in: Capsule())
                    .shadow(color: Theme.accent.opacity(0.38), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .help("Nachfrage stellen (⇧⌘N)")
                .transition(.scale(scale: 0.8, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(Theme.spring, value: followUpOpen)
    }

    private var resultsHeader: some View {
        HStack(spacing: 8) {
            if let source = vm.similarSource {
                // "Similar passages" list: where it comes from, and the way back to the search.
                Button { vm.leaveSimilar() } label: { Label("Zurück zur Suche", systemImage: "chevron.left") }
                    .glassButton()
                    .controlSize(.small)
                Text(String(format: "Ähnlich zu %@, S. %ld".flowLocalized,
                            HippoTextSanitizer.displayTitle(source.documentTitle), source.pageNumber))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if vm.lastSubmittedImageURL != nil && vm.lastSubmittedQuery.isEmpty {
                Text("Bildsuche")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            } else {
                Text("Fundstellen")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            InfoPill(text: "\(vm.searchResults.count)", tint: Theme.accentText)
            if let ms = vm.lastSearchLatencyMs {
                InfoPill(text: LocalizedStringKey(Self.latencyText(ms)), icon: "bolt.fill", tint: .secondary, monospaced: true)
                    .help("Dauer der Suche")
            }
            if vm.similarSource == nil && !(vm.lastSubmittedImageURL != nil && vm.lastSubmittedQuery.isEmpty) {
                if let reranker = vm.settings.activeReranker {
                    InfoPill(text: LocalizedStringKey(reranker.name), icon: "arrow.up.arrow.down", tint: Theme.figure)
                        .help("Mit Reranker-Modell nachsortiert")
                } else if vm.settings.enableReranker {
                    InfoPill(text: "nachsortiert", icon: "arrow.up.arrow.down", tint: Theme.figure)
                        .help("Mit der Wortregel nachsortiert")
                }
            }
            Spacer()
            if !vm.searchResults.isEmpty {
                Menu {
                    Section("Kopieren") {
                        Button("Als Liste (Markdown)") { ExportFormatter.copy(ExportFormatter.resultsMarkdownList(vm), vm: vm, label: "Trefferliste") }
                        Button("Als JSON") { ExportFormatter.copy(ExportFormatter.resultsJSON(vm), vm: vm, label: "JSON") }
                    }
                    Section("Speichern") {
                        Button("Markdown-Datei …") {
                            ExportFormatter.save(ExportFormatter.resultsMarkdownList(vm), suggestedName: ExportFormatter.fileName(vm.lastSubmittedQuery) + "_Treffer.md", type: .init(filenameExtension: "md") ?? .plainText, vm: vm)
                        }
                        Button("JSON-Datei …") {
                            ExportFormatter.save(ExportFormatter.resultsJSON(vm), suggestedName: ExportFormatter.fileName(vm.lastSubmittedQuery) + "_Treffer.json", type: .json, vm: vm)
                        }
                    }
                } label: {
                    Label("Exportieren", systemImage: "square.and.arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .menuStyle(.button)
                .buttonStyle(.borderless).tint(Theme.accentText)
                .fixedSize()
                .help("Fundstellen als Liste oder JSON exportieren")
            }
        }
        .padding(.top, 4)
    }
}

enum ResultStackLimits {
    /// Up to this many hits all cards are laid out at once.
    static let eagerHits = 16
}

/// Column of the answer and its hits. A lazy stack removes and rebuilds the tall cards at the edge of the window while
/// scrolling, which takes longer than a frame (measured: ~95 instead of 120 fps). For the usual number of hits it is
/// cheaper to keep all cards; only long lists stay lazy.
private struct ResultStack<Content: View>: View {
    let isLazy: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if isLazy {
            LazyVStack(alignment: .leading, spacing: 14) { content }
        } else {
            VStack(alignment: .leading, spacing: 14) { content }
        }
    }
}

// MARK: - Scope badge & options

struct ScopeBadge: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: vm.hasSelection || vm.hasPageRange ? "scope" : "books.vertical")
                .font(.system(size: 10.5, weight: .semibold))
            Text(vm.hasSelection || vm.hasPageRange ? LocalizedStringKey(vm.scopeSummary) : "Ganze Bibliothek")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(minWidth: 26, maxWidth: 200)
        .frame(height: 28)
        .foregroundStyle(vm.hasSelection || vm.hasPageRange ? Theme.accentText : .secondary)
        .padding(.horizontal, 9)
        .background((vm.hasSelection || vm.hasPageRange ? Theme.accent : Color.primary).opacity(0.07), in: Capsule())
        .help("Suchbereich – in der Seitenleiste per Häkchen wählen")
    }
}

/// Filter by document kind (slides, scripts, books, recordings).
struct DocumentKindMenu: View {
    @Bindable var vm: AppViewModel

    private var labelText: String {
        guard !vm.selectedDocumentKinds.isEmpty else { return "Alle Arten".flowLocalized }
        let ordered = DocumentKind.allCases.filter { vm.selectedDocumentKinds.contains($0) }
        return ordered.map { $0.pluralName.flowLocalized }.joined(separator: " · ")
    }

    var body: some View {
        let active = vm.hasDocumentKindFilter
        let counts = vm.documentKindCounts
        Menu {
            MenuChoice("Alle Arten".flowLocalized, isOn: !active) { vm.clearDocumentKinds() }
            Divider()
            ForEach(DocumentKind.allCases, id: \.self) { kind in
                let count = counts[kind, default: 0]
                let selected = vm.selectedDocumentKinds.contains(kind)
                MenuChoice("\(kind.pluralName.flowLocalized) (\(count))", isOn: selected) { vm.toggleDocumentKind(kind) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(verbatim: labelText)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 160)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(active ? Theme.accentText : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background((active ? Theme.accent : Color.primary).opacity(0.07), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Theme.accent.opacity(0.35) : .clear, lineWidth: 1))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .help("Nach Dokumentart filtern (Folien, Skripte, Bücher, Aufnahmen)")
    }
}

struct SearchOptionsButton: View {
    @Bindable var vm: AppViewModel
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12.5, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .help("Suchoptionen")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Form {
                Stepper("Treffer: \(vm.settings.maxDisplayedResults)", value: $vm.settings.maxDisplayedResults, in: 3...30)
                Stepper("Kontext: ±\(vm.settings.defaultContextRadius) Abschnitte", value: $vm.settings.defaultContextRadius, in: 0...4)
                if vm.settings.enableAISynthesis {
                    Stepper("Quellen für KI: \(vm.settings.maxChunksForLLM)", value: $vm.settings.maxChunksForLLM, in: 1...12)
                }
                Toggle("Treffer nachsortieren (Präzision)", isOn: $vm.settings.enableReranker)
                LabeledContent("Seiten") {
                    HStack(spacing: 6) {
                        TextField("von", value: $vm.pageStart, format: .number)
                            .frame(width: 52)
                        Text("–").foregroundStyle(.secondary)
                        TextField("bis", value: $vm.pageEnd, format: .number)
                            .frame(width: 52)
                        if vm.hasPageRange {
                            Button { vm.pageStart = nil; vm.pageEnd = nil } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).tint(Theme.accentText)
                                .foregroundStyle(.tertiary)
                                .help("Seitenbereich entfernen")
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                }
                .help("Nur Fundstellen in diesem Seitenbereich (gilt für alle Dokumente im Suchbereich)")
                Picker("Text", selection: $vm.settings.chunkDisplayMode) {
                    Text("Lesetext").tag(ChunkDisplayMode.cleaned)
                    Text("Original").tag(ChunkDisplayMode.raw)
                }
                .pickerStyle(.segmented)
            }
            .formStyle(.grouped)
            .frame(width: 320)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - AI answer card

struct AIAnswerCard: View {
    /// Scroll target of the newest round.
    static let currentRoundID = "current-turn"

    @Bindable var vm: AppViewModel
    @State private var thinkingExpanded = false
    @State private var researchStepsExpanded = false
    @State private var expandedTurns: Set<UUID> = []
    @State private var copied = false

    private var st: AISynthesisStreamState { vm.synthesisState }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            // The rounds are plain children of the page: one scroll view for conversation, sources and hits.
            CitationHost(vm: vm, anchors: vm.conversationAnchors, owner: .conversation) { showCitation in
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(vm.previousTurns) { turn in
                        previousTurnRow(turn, showCitation: showCitation)
                    }
                    currentRound(showCitation: showCitation)
                        .id(Self.currentRoundID)
                }
            }
            if !st.isGenerating || !st.answerText.isEmpty {
                SourcesDisclosureSection(vm: vm, anchors: vm.conversationAnchors, owner: .conversation)
            }
        }
        .padding(18)
        .contentCard(cornerRadius: Theme.radiusLarge, highlighted: true)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            IconTile(systemName: vm.isConversation ? "bubble.left.and.text.bubble.right" : "sparkles", tint: Theme.accent, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(vm.isConversation ? "Antwort · \(vm.previousTurns.count + 1) Runden" : "Antwort")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Text(st.modelUsed.isEmpty ? vm.answerModelLabel : st.modelUsed)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if st.isGenerating || vm.isFollowUpSearching {
                ProgressView().controlSize(.small)
                if vm.isFollowUpSearching {
                    Text("Sucht …").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                smallIcon("stop.fill", help: "Stoppen") { vm.cancelAISynthesis() }
            } else {
                if st.latencyMs > 0 {
                    Text(String(format: "%.1f s", st.latencyMs / 1000))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                if !st.answerText.isEmpty {
                    smallIcon(copied ? "checkmark" : "doc.on.doc", help: "Antwort mit Quellen kopieren") {
                        NSPasteboard.copy(ExportFormatter.conversationMarkdown(vm))
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                    }
                    exportMenu
                }
                if vm.isConversation {
                    smallIcon("arrow.uturn.backward", help: "Nachfragen verwerfen – zurück zur ersten Antwort") { vm.resetToFirstAnswer() }
                }
                if st.answerText.isEmpty && !vm.searchResults.isEmpty {
                    Button { vm.triggerAISynthesis() } label: { Label("Antworten", systemImage: "sparkles") }
                        .glassButton(prominent: true)
                        .controlSize(.small)
                } else {
                    smallIcon("arrow.clockwise", help: "Antwort neu erzeugen") { vm.triggerAISynthesis() }
                        .disabled(vm.searchResults.isEmpty)
                }
            }
        }
    }

    private func smallIcon(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentTransition(.symbolEffect(.replace))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(Color.primary.opacity(0.05), in: Circle())
        .help(help)
    }

    private var exportMenu: some View {
        Menu {
            Section("Kopieren") {
                Button("Als Markdown") { ExportFormatter.copy(ExportFormatter.conversationMarkdown(vm), vm: vm, label: "Markdown") }
                Button("Als LaTeX") { ExportFormatter.copy(ExportFormatter.conversationLaTeX(vm), vm: vm, label: "LaTeX") }
                Button("Für Lernskript (mit Belegstellen & Abbildungen)") {
                    ExportFormatter.copy(ExportFormatter.studyScriptMarkdown(vm), vm: vm, label: "Lernskript-Markdown")
                }
            }
            Section("Speichern") {
                Button("Markdown-Datei …") {
                    ExportFormatter.save(ExportFormatter.studyScriptMarkdown(vm), suggestedName: ExportFormatter.fileName(vm.lastSubmittedQuery) + ".md", type: .init(filenameExtension: "md") ?? .plainText, vm: vm)
                }
                Button("LaTeX-Datei …") {
                    ExportFormatter.save(ExportFormatter.conversationLaTeX(vm), suggestedName: ExportFormatter.fileName(vm.lastSubmittedQuery) + ".tex", type: .init(filenameExtension: "tex") ?? .plainText, vm: vm)
                }
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Color.primary.opacity(0.05), in: Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("Exportieren")
    }

    // MARK: Rounds

    @ViewBuilder
    private func currentRound(showCitation: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if vm.isConversation {
                questionBubble(vm.currentQuestion, added: vm.currentAddedSources, note: vm.currentStrategyNote)
            }
            if !st.researchSteps.isEmpty {
                researchStepsSection(st.researchSteps)
            }
            if !st.thinkingText.isEmpty {
                thinkingSection(st)
            }
            if let err = st.errorMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(FlowTheme.cautionText)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(err).font(.system(size: 12.5))
                        Button("KI-Einstellungen öffnen") { vm.openSettings(.answers) }
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .padding(12)
                .background(Theme.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if !st.answerText.isEmpty {
                MarkdownView(text: st.answerText, baseSize: 13.5, isStreaming: st.isGenerating, onCitation: showCitation)
                    .equatable()
            } else if st.isGenerating && st.thinkingText.isEmpty {
                if let note = st.waitNote {
                    Label { Text(flow: note) } icon: { Image(systemName: "hourglass") }
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                ShimmerLines()
            } else if !st.isGenerating && st.errorMessage == nil {
                Text(vm.settings.aiSynthesisTrigger == .onDemand ? "Antwort auf Klick erzeugen." : "Noch keine Antwort.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func researchStepsSection(_ steps: [AgenticResearchStep]) -> some View {
        let running = steps.contains(where: \.isRunning)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(Theme.quick) { researchStepsExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if running {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.accentText)
                    }
                    Text(String(format: "Recherche-Schritte (%ld)".flowLocalized, steps.count))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if let last = steps.last, !last.summary.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(last.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: researchStepsExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            if researchStepsExpanded || running {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(steps) { step in
                        HStack(spacing: 8) {
                            if step.isRunning {
                                ProgressView().controlSize(.mini).frame(width: 14)
                            } else {
                                Image(systemName: Self.toolIcon(step.tool))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.accentText)
                                    .frame(width: 14)
                            }
                            Text(flow: Self.toolLabel(step.tool))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(step.query)
                                .font(.system(size: 11))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if !step.summary.isEmpty {
                                Text(step.summary)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private static func toolIcon(_ tool: String) -> String {
        switch tool {
        case "search_graph": return "point.3.connected.trianglepath.dotted"
        case "browse_tree": return "list.bullet.indent"
        case "get_toc": return "book.pages"
        case "read_pages": return "doc.text"
        case "expand_context": return "rectangle.expand.vertical"
        case "search_figures": return "photo"
        default: return "magnifyingglass"
        }
    }

    private static func toolLabel(_ tool: String) -> String {
        switch tool {
        case "initial": return "Erstsuche"
        case "search_hybrid": return "Hybrid-Suche"
        case "search_graph": return "Graph-Suche"
        case "browse_tree": return "Baum-Navigation"
        case "get_toc": return "Gliederung"
        case "read_pages": return "Seiten lesen"
        case "expand_context": return "Kontext erweitern"
        case "search_figures": return "Abbildungen"
        default: return tool
        }
    }

    private func questionBubble(_ q: String, added: Int?, note: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrowshape.turn.up.right.fill")
                .font(.system(size: 10))
                .foregroundStyle(Theme.accentText)
            Text(q).font(.system(size: 13, weight: .semibold)).textSelection(.enabled)
            Spacer(minLength: 6)
            if let added {
                Group {
                    if note == "aus bisherigen Quellen" {
                        Text("aus bisherigen Quellen")
                    } else {
                        Text(LocalizedStringKey(note ?? "")) + Text(verbatim: " · ") + (added > 0 ? Text("+\(added) neue Quellen") : Text("keine neuen Quellen"))
                    }
                }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .help("Automatik: reine Anweisungen nutzen die bisherigen Quellen, kurze Ergänzungen werden an die erste Frage angehängt, eigenständige Fragen bekommen eine eigene Suche.")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func previousTurnRow(_ turn: ConversationTurn, showCitation: @escaping (Int) -> Void) -> some View {
        let expanded = expandedTurns.contains(turn.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(Theme.quick) {
                    if expanded { expandedTurns.remove(turn.id) } else { expandedTurns.insert(turn.id) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(turn.question).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        if !expanded {
                            Text(turn.state.answerText
                                .replacingOccurrences(of: #"[*#_`>|]+"#, with: "", options: .regularExpression)
                                .replacingOccurrences(of: "\n", with: " "))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                MarkdownView(text: turn.state.answerText, baseSize: 12.5, onCitation: showCitation)
                    .equatable()
                    .padding(.leading, 17)
                    .transition(.opacity)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func thinkingSection(_ st: AISynthesisStreamState) -> some View {
        let isLive = st.isGenerating && st.answerText.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(Theme.quick) { thinkingExpanded.toggle() } } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .rotationEffect(.degrees(thinkingExpanded ? 90 : 0))
                    Image(systemName: "brain")
                        .symbolEffect(.pulse, isActive: isLive)
                    Text(isLive ? "Denkt nach …" : "Gedankengang")
                        .font(.system(size: 12, weight: .semibold))
                    Text("\(st.thinkingText.split(whereSeparator: { $0.isWhitespace }).count) Wörter")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .foregroundStyle(Theme.thinking)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if thinkingExpanded {
                ScrollView {
                    MarkdownView(text: st.thinkingText, baseSize: 12, isStreaming: isLive)
                        .equatable()
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
                .frame(maxHeight: 280)
                .background(Theme.thinking.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

struct ShimmerLines: View {
    @State private var phase = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([1.0, 0.92, 0.75], id: \.self) { w in
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(phase ? 0.10 : 0.04))
                        .frame(width: geo.size.width * w, height: 11)
                }
                .frame(height: 11)
            }
        }
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { phase = true } }
    }
}

// MARK: - Result card

struct ResultCard: View {
    @Bindable var vm: AppViewModel
    let item: SearchResultItem
    var onPeek: (() -> Void)? = nil
    @State private var showContext: Bool
    @State private var showPage = false
    @State private var figureDetail: FigureResultItem?

    init(vm: AppViewModel, item: SearchResultItem, onPeek: (() -> Void)? = nil) {
        self.vm = vm
        self.item = item
        self.onPeek = onPeek
        _showContext = State(initialValue: vm.settings.showSurroundingContextExpanded && vm.settings.defaultContextRadius > 0)
    }

    private var citationIndex: Int? {
        vm.synthesisState.citations.first(where: { $0.chunkID == item.chunkID })?.index
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 9) {
                Text(citationIndex.map { "\($0)" } ?? "#\(item.rank)")
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(citationIndex != nil ? .white : Theme.accentText)
                    .frame(minWidth: 22, minHeight: 22)
                    .padding(.horizontal, citationIndex != nil ? 0 : 3)
                    .background(citationIndex != nil ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.accent.opacity(0.12)), in: Capsule())
                    .help(citationIndex != nil ? "Quelle [\(citationIndex!)] der KI-Antwort" : "Rang")
                VStack(alignment: .leading, spacing: 1) {
                    Text(HippoTextSanitizer.displayTitle(item.documentTitle))
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text(sectionPath)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let merged = item.mergedNeighborCount, merged > 0 {
                    InfoPill(text: "+\(merged)", icon: "rectangle.stack", tint: .secondary)
                        .help(merged == 1 ? "1 angrenzende Stelle dieses Dokuments ist mit enthalten" : "\(merged) angrenzende Stellen dieses Dokuments sind mit enthalten")
                }
                if DocumentFormats.isAudioOrVideo(item.documentPath),
                   let timeLabel = item.breadcrumb.components(separatedBy: " > ").last,
                   timeLabel.contains(":") {
                    InfoPill(text: LocalizedStringKey(timeLabel), icon: "waveform", tint: Theme.accentText, monospaced: true)
                } else {
                    InfoPill(text: LocalizedStringKey(HippoFormat.page(item.pageNumber)), icon: "book.pages", tint: Theme.accentText)
                }
                RelevanceMeter(score: item.score)
            }

            if let header = item.contextHeader, !header.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "text.badge.star")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.accentText)
                        .padding(.top, 2)
                    Text(header)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if let treeCtx = item.treeContext, !treeCtx.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.accentText)
                        .padding(.top, 2)
                    Text(treeCtx)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if let paths = item.graphPaths, !paths.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(paths, id: \.self) { chain in
                        HStack(spacing: 4) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Theme.accentText)
                            Text(chain)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.08), in: Capsule())
                    }
                }
            }

            if let fig = item.figure {
                figureContent(fig)
            } else {
            if showContext && !item.contextBefore.isEmpty {
                contextBlock(vm.displayText(item.contextBefore, documentID: item.documentID), edge: .top)
            }

            Text(vm.displayText(item.matchedContent, documentID: item.documentID, page: item.pageNumber))
                .font(.system(size: 13.2))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if showContext && !item.contextAfter.isEmpty {
                contextBlock(vm.displayText(item.contextAfter, documentID: item.documentID), edge: .bottom)
            }

            if !item.figuresOnPage.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(item.figuresOnPage) { fig in
                            Button { vm.openReader(figure: fig) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    AssetImage(path: fig.croppedImagePath, maxHeight: 96, cornerRadius: 8,
                                               documentPath: fig.documentPath, pageNumber: fig.pageNumber, figure: fig)
                                        .frame(maxWidth: 170)
                                    Text(fig.label.shownFigureLabel).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.figure)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(fig.caption.isEmpty ? fig.label.shownFigureLabel : fig.caption.shownFigureCaption)
                        }
                    }
                }
            }
            }

            if showPage {
                AssetImage(path: item.fullPageImagePath, maxHeight: 460, cornerRadius: 12, documentPath: item.documentPath, pageNumber: item.pageNumber)
                    .frame(maxWidth: .infinity)
                    .onTapGesture { vm.openReader(result: item) }
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }

            HStack(spacing: 8) {
                Button {
                    if let fig = item.figure { vm.openReader(figure: fig) } else { vm.openReader(result: item) }
                } label: {
                    Label("An Fundstelle öffnen", systemImage: "text.viewfinder")
                }
                .glassButton(prominent: true)

                if item.figure == nil && (!item.contextBefore.isEmpty || !item.contextAfter.isEmpty) {
                    Button { withAnimation(Theme.spring) { showContext.toggle() } } label: {
                        Label(showContext ? "Weniger" : "Kontext", systemImage: showContext ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                    }
                    .glassButton()
                }
                if !DocumentFormats.isAudioOrVideo(item.documentPath) {
                    Button { withAnimation(Theme.spring) { showPage.toggle() } } label: {
                        Label(showPage ? "Seite ausblenden" : "Seite", systemImage: "doc.richtext")
                    }
                    .glassButton()
                }
                if let onPeek {
                    Button(action: onPeek) { Label("Vorschau", systemImage: "eye") }
                        .glassButton()
                        .help("Vorschau mit Dokument und Kontext (Leertaste)")
                }
                if item.figure == nil {
                    Button { vm.findSimilar(to: item) } label: { Label("Ähnliche", systemImage: "square.on.square") }
                        .glassButton()
                        .help("Stellen in der Bibliothek, die Ähnliches sagen")
                }

                Spacer()
                Menu {
                    Button("Text mit Quelle kopieren") {
                        NSPasteboard.copy("\(vm.displayText(item.matchedContent, documentID: item.documentID, page: item.pageNumber))\n— \(HippoTextSanitizer.displayTitle(item.documentTitle)), \(HippoFormat.page(item.pageNumber))")
                    }
                    Button("chunk_id kopieren") { NSPasteboard.copy(item.chunkID) }
                    Divider()
                    Button("Nur in diesem Dokument suchen") { vm.selectOnly(documentID: item.documentID) }
                    Button("In Vorschau öffnen") { NSWorkspace.shared.open(URL(fileURLWithPath: item.documentPath)) }
                    Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.documentPath)]) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.borderless).tint(Theme.accentText)
                .fixedSize()
            }
            .controlSize(.small)
        }
        .padding(16)
        .contentCard(highlighted: vm.highlightedResultID == item.id)
    }

    /// Figure hit: crisp full-width preview above caption & context (avoids LazyVStack/ViewThatFits height glitches).
    private func figureContent(_ fig: FigureResultItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            figureImage(fig)
            figureText(fig)
        }
        .sheet(item: $figureDetail) { f in
            FigureDetailSheet(vm: vm, fig: f) { figureDetail = nil }
        }
    }

    private func figureImage(_ fig: FigureResultItem) -> some View {
        Button { figureDetail = fig } label: {
            AssetImage(path: fig.croppedImagePath, maxHeight: 280, cornerRadius: 10,
                       documentPath: fig.documentPath, pageNumber: fig.pageNumber, figure: fig)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
        }
        .buttonStyle(.plain)
        .help("Abbildung groß anzeigen")
    }

    private func figureText(_ fig: FigureResultItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(fig.label.shownFigureLabel, systemImage: "photo")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.figure)
            if !fig.caption.isEmpty && fig.caption != fig.label {
                Text(fig.caption.shownFigureCaption)
                    .font(.system(size: 13))
                    .lineLimit(6)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showContext, !fig.surroundingContext.isEmpty {
                contextBlock(vm.displayText(fig.surroundingContext, documentID: item.documentID), edge: .bottom)
            }
        }
    }

    private var sectionPath: String {
        let parts = HippoTextSanitizer.displayTitle(item.breadcrumb).components(separatedBy: " > ")
        let inner = parts.count > 1 ? parts.dropFirst().joined(separator: " › ") : ""
        return [item.collectionName, inner].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func contextBlock(_ content: String, edge: VerticalEdge) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 3)
            Text(content)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .lineLimit(5, reservesSpace: false)
                .truncationMode(edge == .top ? .head : .tail)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .transition(.opacity.combined(with: .move(edge: edge == .top ? .top : .bottom)))
    }
}

/// Schnell · Vernetzt · Tiefenrecherche – retrieval depth mode for the active query.
struct SearchDepthPicker: View {
    @Bindable var vm: AppViewModel

    private var mode: SearchDepthMode { vm.settings.searchDepthMode }
    private var effectiveMode: SearchDepthMode { mode == .fast && vm.settings.ragStoreEngine == .connected ? .connected : mode }
    /// "Schnell" searches the store chosen in the settings: its name says more, unless it is the ordinary one.
    private var title: String {
        guard mode == .fast else { return mode.displayName }
        switch vm.settings.ragStoreEngine {
        case .hybrid: return mode.displayName
        case .graph: return "Graph"
        case .tree: return "Baum"
        case .connected: return SearchDepthMode.connected.displayName
        }
    }

    var body: some View {
        Menu {
            ForEach(SearchDepthMode.allCases) { item in
                MenuChoice(item.displayName.flowLocalized, isOn: item == effectiveMode) {
                    // "Fast" would otherwise go on searching the connected store of the settings.
                    if item == .fast, vm.settings.ragStoreEngine == .connected { vm.settings.ragStoreEngine = .hybrid }
                    vm.settings.searchDepthMode = item
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode == .fast && vm.settings.ragStoreEngine != .hybrid ? vm.settings.ragStoreEngine.symbol : mode.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(flow: title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(mode == .fast ? Color.secondary : Theme.accentText)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(mode == .fast ? Color.primary.opacity(0.05) : Theme.accent.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(mode == .fast ? Color.primary.opacity(0.08) : Theme.accent.opacity(0.32), lineWidth: 0.75))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help(LocalizedStringKey(mode.subtitle))
    }
}

/// Alles · Text · Bilder · Tabellen – what the search returns.
struct ContentModePicker: View {
    @Bindable var vm: AppViewModel
    var iconsOnly = false

    var body: some View {
        FlowSegmented(selection: $vm.settings.searchContentMode, options: SearchContentMode.allCases.map {
            FlowOption($0, $0.displayName, systemImage: $0.icon)
        }, compact: true, width: nil, showsTitles: !iconsOnly)
        .frame(height: 28)
        .fixedSize()
        .help("Suchen in: Alles, Text, Bilder oder Tabellen")
    }
}

struct RelevanceMeter: View {
    let score: Double

    var body: some View {
        let clamped = max(0, min(1, score))
        HStack(spacing: 2) {
            ForEach(0..<5) { i in
                Capsule()
                    .fill(Double(i) < clamped * 5 - 0.2 ? Theme.accent : Color.primary.opacity(0.12))
                    .frame(width: 4, height: 6 + CGFloat(i) * 2)
            }
        }
        .frame(height: 14, alignment: .bottom)
        .help(String(format: "Relevanz %.0f %%", clamped * 100))
    }
}

// MARK: - Saved Sessions Drawer

struct SessionsDrawer: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme

    private var pinned: [SavedSearchSession] { vm.savedSessions.filter(\.pinned) }
    private var recent: [SavedSearchSession] { vm.savedSessions.filter { !$0.pinned } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label("Sitzungen", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    .flowFont(.headline, weight: .semibold)
                Spacer(minLength: 0)
                Button {
                    vm.startNewSession()
                } label: {
                    Label("Neu", systemImage: "plus")
                        .flowFont(.caption, weight: .medium)
                }
                .buttonStyle(.flowCompact)
                .help("Neue Fragesitzung starten")
                Button {
                    withAnimation(Theme.quick) { vm.showSessionsDrawer = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Verlauf schließen")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.4)

            if vm.savedSessions.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "text.bubble")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text(flow: "Noch keine Sitzungen")
                        .flowFont(.callout, weight: .medium)
                        .foregroundStyle(.secondary)
                    Text(flow: "Abgeschlossene KI-Antworten und Rückfragen werden automatisch hier gespeichert.")
                        .flowFont(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if !pinned.isEmpty {
                            sectionHeader("Angepinnt")
                            ForEach(pinned) { session in sessionRow(session) }
                        }
                        if !recent.isEmpty {
                            sectionHeader("Verlauf")
                            ForEach(recent) { session in sessionRow(session) }
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(width: 276)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: FlowMetrics.sidebarRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlowMetrics.sidebarRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        )
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(flow: title)
            .flowFont(size: 10.5, weight: .semibold)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func sessionRow(_ session: SavedSearchSession) -> some View {
        let active = vm.activeSessionID == session.id
        return Button {
            vm.openSavedSession(session)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    if session.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.accentText)
                            .padding(.top, 3)
                    }
                    Text(session.title)
                        .flowFont(.callout, weight: active ? .semibold : .medium)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                }
                HStack(spacing: 6) {
                    Text(verbatim: session.turns.count == 1 ? "1 Runde".flowLocalized : String(format: "%ld Runden".flowLocalized, session.turns.count))
                        .flowFont(.caption2, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                    if !session.scopeSummary.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(session.scopeSummary)
                            .flowFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(Date(timeIntervalSince1970: session.updatedAt).formatted(.dateTime.day().month(.abbreviated)))
                        .flowFont(.caption2, monospacedDigit: true)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? theme.accent.opacity(0.14) : Color.primary.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                vm.togglePinSession(session)
            } label: {
                Label(session.pinned ? "Lösen" : "Anpinnen", systemImage: session.pinned ? "pin.slash" : "pin")
            }
            Divider()
            Button(role: .destructive) {
                vm.deleteSavedSession(session)
            } label: {
                Label("Löschen", systemImage: "trash")
            }
        }
    }
}
