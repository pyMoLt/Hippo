import AppKit
import FlowUI
import HippoCore
import SwiftUI
import UniformTypeIdentifiers

/// "Wissen & Audio" subtab:
/// - Grounded study sheets, high-yield summaries, comparison tables, dosage cheat sheets & source diff (with A4-PDF / MD / LaTeX export)
/// - Model-free Domain Lexicon directly from Graph-Store
/// - Interactive Source Mindmap (clickable Canvas + nodes jumping into Reader)
/// - Interactive Podcast Studio (script generation, MD/TXT/JSON export, dual-voice local playback & live "Einwerfen & Nachfragen")
struct CreateKnowledgeView: View {
    @Bindable var vm: AppViewModel
    @Bindable var player: PodcastPlayerController
    @Environment(\.flowTheme) private var theme

    // Sheets & Diff
    @State private var sheetKind: StudyArtifactKind = .studySheet
    @State private var sheetDepth: StudyGenerationDepth = .focus
    @State private var enableCoverageCheck: Bool = true
    @AppStorage("hippo.slideStyle") private var slideStyle: SlideDeckStyle = .presenting
    @State private var sheetTopic = ""
    @State private var sheetFocus = ""
    @State private var showSheetFocus = false

    // Lexicon
    @State private var lexiconQuery = ""

    // Mindmap
    @State private var mindMapTopic = ""

    @AppStorage("hippo.mindMapUsesAI") private var mindMapUsesAI = true

    // Podcast
    @State private var podcastStyle: PodcastStyle = .deepDive
    @State private var podcastTopic = ""
    @State private var podcastFocus = ""
    @State private var showPodcastFocus = false
    @State private var interruptionInput = ""

    /// Three flush rows: to read, to compare, to show.
    private static let sheetKindRows: [[StudyArtifactKind]] = [
        [.studySheet, .highYield, .examFAQ],
        [.comparisonTable, .dosageCheatSheet, .sourceDiff],
        [.timeline, .infographic, .slideDeck],
    ]

    private func shortPillTitle(_ kind: StudyArtifactKind) -> String {
        switch kind {
        case .studySheet: return "Lernblatt"
        case .highYield: return "High-Yield"
        case .comparisonTable: return "Vergleich"
        case .dosageCheatSheet: return "Dosierungen"
        case .sourceDiff: return "Quellen-Diff"
        default: return kind.displayName
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                FlowSegmented(selection: $vm.knowledgeMode, options: KnowledgeWorkspaceMode.allCases.map { FlowOption($0, $0.title) }, compact: true, width: nil)
                Spacer()
            }
            .frame(maxWidth: 880)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch vm.knowledgeMode {
                    case .sheets: sheetsSection
                    case .lexicon: lexiconSection
                    case .mindmap: mindMapSection
                    case .podcast: podcastSection
                    }
                }
                .frame(maxWidth: 880, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
        }
        .onAppear {
            loadOpenEpisode()
            followOpenSheet()
        }
        .onChange(of: vm.openSheet?.id) { _, _ in followOpenSheet() }
        .onChange(of: vm.openPodcast?.id) { _, _ in loadOpenEpisode() }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let msg = note.object as? String, msg.hasPrefix("knowledge-mode ") else { return }
            let target = String(msg.dropFirst("knowledge-mode ".count)).trimmingCharacters(in: .whitespaces)
            if let m = KnowledgeWorkspaceMode(rawValue: target) { vm.knowledgeMode = m }
        }
    }

    /// The format of the open sheet is the selected one, so "create again" makes the same kind.
    private func followOpenSheet() {
        if let kind = vm.openSheet?.kind, Self.sheetKindRows.joined().contains(kind) { sheetKind = kind }
    }

    /// Puts the open episode into the player, unless it is already there (and maybe playing).
    private func loadOpenEpisode() {
        guard let script = vm.openPodcast?.payload(PodcastScript.self), player.script != script else { return }
        player.load(script)
    }

    // MARK: - 1. Study Sheets & Source Diff

    private var sheetsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowGroup("Format wählen", grouped: false) {
                VStack(spacing: 6) {
                    ForEach(Self.sheetKindRows, id: \.self) { row in
                        HStack(spacing: 6) {
                            ForEach(row) { kind in formatPill(kind) }
                        }
                    }
                }
            }

            FlowGroup("Aus deinen Quellen erstellen", footer: sheetFooter) {
                VStack(alignment: .leading, spacing: 10) {
                    if sheetKind.hasDepth { HStack(spacing: 10) {
                        FlowSegmented(
                            selection: $sheetDepth,
                            options: StudyGenerationDepth.allCases.map { FlowOption($0, $0.displayName) },
                            compact: true,
                            width: nil
                        )
                        Spacer(minLength: 6)
                        if sheetKind == .slideDeck {
                            FlowSegmented(selection: $slideStyle, options: SlideDeckStyle.allCases.map { FlowOption($0, $0.displayName) }, compact: true, width: nil)
                        } else if sheetDepth == .thorough, sheetKind != .examFAQ {
                            Toggle(isOn: $enableCoverageCheck) {
                                Text(flow: "Vollständigkeit prüfen")
                                    .flowFont(.caption, weight: .medium)
                            }
                            .toggleStyle(.checkbox)
                            .help("Vergleicht den fertigen Text mit den wichtigsten Fakten der Quellen und ergänzt, was fehlt")
                        }
                    } }

                    HStack(spacing: 10) {
                        TextField("Thema (leer = gesamter gewählter Bereich)".flowLocalized, text: $sheetTopic)
                            .textFieldStyle(.roundedBorder)
                        FocusPromptButton(isShown: $showSheetFocus, hasText: !sheetFocus.isEmpty)
                        Button {
                            Task {
                                if let art = await vm.generateStudyDocument(
                                    kind: sheetKind,
                                    topic: sheetTopic,
                                    depth: sheetKind.hasDepth ? sheetDepth : .focus,
                                    focus: sheetFocus,
                                    enableCoverageCheck: sheetDepth == .thorough ? enableCoverageCheck : false,
                                    slideStyle: slideStyle
                                ) {
                                    vm.openSheet = art
                                }
                            }
                        } label: {
                            Label("Erstellen", systemImage: "sparkles")
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(vm.isGeneratingStudyContent)
                    }
                    if showSheetFocus { FocusPromptEditor(text: $sheetFocus) }
                }
                .padding(14)
            }

            // Live section-by-section preview during parallel Map-Reduce generation
            if vm.isGeneratingStudyContent && !vm.studyLivePreviewMarkdown.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "text.badge.star")
                            .foregroundStyle(theme.accentText)
                        Text(flow: "Live-Vorschau")
                            .flowFont(.headline)
                        if !vm.studyActiveSlotsText.isEmpty {
                            Badge(text: vm.studyActiveSlotsText, style: .accent)
                        }
                        Spacer()
                    }
                    Divider().opacity(0.4)
                    MarkdownView(text: StudyTextFinisher.withoutTags(vm.studyLivePreviewMarkdown), baseSize: 13.5, scalesWithTextSize: true, isStreaming: true)
                        .equatable()
                }
                .padding(18)
                .flowCard(highlighted: true)
            }

            if let artifact = vm.openSheet {
                ArtifactSheetView(vm: vm, artifact: artifact)
            }
        }
    }

    private func formatPill(_ kind: StudyArtifactKind) -> some View {
        let selected = sheetKind == kind
        return Button {
            withAnimation(Theme.quick) { sheetKind = kind }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(flow: shortPillTitle(kind))
                    .flowFont(.caption, weight: selected ? .semibold : .medium)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .foregroundStyle(selected ? .white : .primary)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(selected ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.primary.opacity(0.05)), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 2. Model-free Domain Lexicon (from Graph-Store)

    private var lexiconSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowGroup("Fachbegriffe deiner Unterlagen", footer: "Zeigt die wichtigsten Fachbegriffe, Querverbindungen und Fundstellen deines aktiven Bereichs – komplett lokal und sofort ohne Sprachmodell.") {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Fachbegriff filtern …".flowLocalized, text: $lexiconQuery)
                        .textFieldStyle(.plain)
                        .onChange(of: lexiconQuery) { _, q in
                            vm.searchStudyLexicon(q)
                        }
                    if !lexiconQuery.isEmpty {
                        Button { lexiconQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(FlowMetrics.rowInsets)
            }

            if vm.studyLexicon.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(flow: vm.graphStats.isBuilt ? "Keine Begriffe für diesen Filter gefunden" : "Graph-Store noch nicht aufgebaut")
                        .flowFont(.headline)
                    Text(flow: vm.graphStats.isBuilt
                         ? "Passe den Suchbegriff an oder erweitere deine Auswahl links."
                         : "Das Lexikon braucht einmal das Begriffsnetz deiner Dokumente. Ein Klick genügt, ein Sprachmodell ist nicht nötig.")
                        .flowFont(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    if !vm.graphStats.isBuilt && !vm.documents.isEmpty {
                        Button {
                            vm.buildGraphStore(scopedOnly: false)
                        } label: {
                            Label("Graph-Store jetzt aufbauen", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                        .buttonStyle(.flowPrimary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .flowCard()
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(vm.studyLexicon) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(entry.term)
                                    .flowFont(.headline)
                                Badge(text: entry.typeName, style: .neutral)
                                Badge(text: String.documentCount(entry.docFreq), style: .accent)
                                Spacer()
                                Button {
                                    vm.openStudySource(documentID: entry.sampleDocumentID, page: entry.samplePage, highlight: entry.term)
                                } label: {
                                    Label(HippoFormat.page(entry.samplePage), systemImage: "text.viewfinder")
                                }
                                .buttonStyle(.flowCompact)
                            }
                            if !entry.sampleExcerpt.isEmpty {
                                Text(entry.sampleExcerpt)
                                    .flowFont(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                            if !entry.relatedTerms.isEmpty {
                                FlowLayout(spacing: 6) {
                                    ForEach(entry.relatedTerms, id: \.self) { rel in
                                        Button {
                                            lexiconQuery = rel
                                        } label: {
                                            Text(rel)
                                                .flowFont(.caption2, weight: .medium)
                                                .foregroundStyle(theme.accentText)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(theme.accent.opacity(0.10), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(14)
                        .flowCard()
                    }
                }
            }
        }
    }

    private var sheetFooter: String {
        switch sheetKind {
        case .slideDeck: "„High-Yield“ ergibt etwa 6 Folien, „Fokus“ 9 und „Gründlich“ 14. Zum Vortragen stehen wenige Worte auf der Folie und der Sprechtext in den Notizen, zum Nachlesen erklärt sich jede Folie selbst."
        case .examFAQ: "„High-Yield“ ergibt 6 Fragen, „Fokus“ 9 und „Gründlich“ 18. Ohne Thema kommen sie aus dem ganzen Bereich."
        case .timeline, .infographic: "Entsteht aus den besten Fundstellen zu deinem Thema. Ohne Thema nimmt Hippo Stellen aus dem ganzen Bereich."
        default: "„Fokus“ nutzt die besten Fundstellen und ist schnell. „Gründlich“ geht durch alle Dokumente im Bereich, mit einem Thema durch alle, die davon handeln, und ergänzt am Ende, was noch fehlt."
        }
    }

    // MARK: - 3. Interactive Source Mindmap

    private var mindMapSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowGroup("Interaktive Quellen-Mindmap", footer: "Klicke auf einen Knoten, um direkt zur passenden Stelle im Reader zu springen.") {
                HStack(spacing: 10) {
                    TextField("Thema oder leer für Überblick über deine Auswahl".flowLocalized, text: $mindMapTopic)
                        .flowField()
                    FlowSegmented(selection: $mindMapUsesAI, options: [FlowOption(true, "Mit KI".localizedText()), FlowOption(false, "Ohne KI".localizedText())], width: 170)
                        .help("Mit KI benennt das Sprachmodell die Äste. Ohne KI entstehen sie sofort aus Kapiteln und Fachbegriffen des Index.")
                    Button {
                        Task { await vm.buildScopedMindMap(topic: mindMapTopic, usesAI: mindMapUsesAI) }
                    } label: {
                        Label("Mindmap aufbauen", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .buttonStyle(.flowPrimary)
                    .disabled(vm.isGeneratingStudyContent)
                }
                .padding(14)
            }

            if let open = vm.openMindMap, !open.payload.nodes.isEmpty {
                HStack(spacing: 6) {
                    Text(verbatim: open.artifact.title).flowFont(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    Button { vm.exportMindMap(open.artifact, asPDF: false) } label: { Label("Bild (PNG)", systemImage: "photo") }
                    Button { vm.exportMindMap(open.artifact, asPDF: true) } label: { Label("PDF", systemImage: "doc.richtext") }
                }
                .buttonStyle(.flowCompact)
                InteractiveMindMapView(graph: open.payload) { node in
                    if let anchor = open.artifact.anchors.first(where: { $0.index == node.citationIndex }) {
                        vm.openInReader(anchor: anchor)
                    } else if !node.documentID.isEmpty {
                        vm.openStudySource(documentID: node.documentID, page: node.pageNumber, highlight: node.label)
                    }
                }
                .flowCard()
                SourcesDisclosureSection(vm: vm, anchors: open.artifact.anchors, owner: .artifact(id: open.id))
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(flow: "Visualisiere Zusammenhänge deiner Unterlagen")
                        .flowFont(.headline)
                    Button {
                        Task { await vm.buildScopedMindMap(topic: mindMapTopic, usesAI: mindMapUsesAI) }
                    } label: {
                        Label("Mindmap jetzt erzeugen", systemImage: "sparkles")
                    }
                    .buttonStyle(.flowPrimary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .flowCard()
            }
        }
    }

    // MARK: - 4. Interactive Podcast Studio

    private var podcastSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowChoiceCards(selection: $podcastStyle, choices: PodcastStyle.allCases.map {
                FlowChoice($0, $0.displayName, caption: $0.subtitle, symbol: $0 == .briefing ? "bolt.fill" : ($0 == .deepDive ? "person.2.wave.2" : "questionmark.bubble"))
            })

            FlowGroup("Podcast-Skript erstellen & exportieren", footer: "Das Skript lässt sich sauber als Markdown, TXT oder JSON exportieren oder direkt hier mit dem interaktiven „Nachfragen“-Modus anhören.") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("Episoden-Thema (leer = aktuelle Auswahl)".flowLocalized, text: $podcastTopic)
                            .textFieldStyle(.roundedBorder)
                        FocusPromptButton(isShown: $showPodcastFocus, hasText: !podcastFocus.isEmpty)
                        Button {
                            Task { await vm.generatePodcastEpisode(style: podcastStyle, topic: podcastTopic, focus: podcastFocus) }
                        } label: {
                            Label("Episode erstellen", systemImage: "headphones")
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(vm.isGeneratingStudyContent)
                    }
                    if showPodcastFocus { FocusPromptEditor(text: $podcastFocus) }
                }
                .padding(14)
            }

            // TTS Engine & 2-Speaker Voice Selection Card
            let activeTTSModel = ModelCatalog.model(id: vm.settings.ttsModelID)
            let voices = activeTTSModel?.availableVoices ?? []
            FlowGroup("Sprachausgabe & Stimmen", footer: "Host A und Host B bekommen zwei verschiedene Stimmen. Natürlicher klingende Stimmen lädst du unter Einstellungen → Modelle → Sprachausgabe.") {
                FlowRow(
                    "Stimme",
                    caption: (activeTTSModel?.name ?? "Apple Systemstimmen").flowLocalized,
                    systemImage: "speaker.wave.2"
                ) {
                    HStack(spacing: 8) {
                        if let m = activeTTSModel, !m.isBuiltIn && !ModelStore.isInstalled(m) {
                            Badge(text: "Nicht geladen", style: .caution)
                        }
                        Button("Stimmen & Modelle …") {
                            vm.openSettings(.models)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                NotificationCenter.default.post(name: .init("HippoDebug"), object: "models-role tts")
                            }
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
                if voices.count >= 2 && vm.settings.ttsModelID != "tts-apple-system" {
                    FlowRow("Host A / Host B", caption: "Getrennte Stimmen für Dialog-Beiträge & .m4a-Export", systemImage: "person.2") {
                        HStack(spacing: 8) {
                            FlowPicker(selection: $vm.settings.ttsVoiceHostA, options: voices.map { FlowOption($0, "A: \($0)") }, width: 128)
                            FlowPicker(selection: $vm.settings.ttsVoiceHostB, options: voices.map { FlowOption($0, "B: \($0)") }, width: 128)
                        }
                    }
                }
            }

            if let script = player.script {
                // Playback + Export Control Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Button { player.stepTurn(-1, settings: vm.settings) } label: { Image(systemName: "backward.fill") }
                            .buttonStyle(.flowCompact)
                        Button { player.togglePlayPause(settings: vm.settings) } label: {
                            if player.isSynthesizingTurn {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label(player.isPlaying && !player.isPaused ? "Pause" : "Abspielen",
                                      systemImage: player.isPlaying && !player.isPaused ? "pause.fill" : "play.fill")
                            }
                        }
                        .buttonStyle(.flowPrimary)
                        Button { player.stepTurn(1, settings: vm.settings) } label: { Image(systemName: "forward.fill") }
                            .buttonStyle(.flowCompact)
                        Button { player.stop() } label: { Image(systemName: "stop.fill") }
                            .buttonStyle(.flowCompact)

                        Spacer()

                        Button {
                            exportPodcastM4A(script)
                        } label: {
                            if player.isExportingAudio {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("Audio (.m4a)", systemImage: "waveform.badge.plus")
                            }
                        }
                        .buttonStyle(.flowCompact)
                        .disabled(player.isExportingAudio)
                        .help("Kompletten 2-Sprecher-Podcast als AAC-Audio (.m4a) exportieren")

                        Menu {
                            Button("Als Audio (.m4a) exportieren") { exportPodcastM4A(script) }
                            Divider()
                            Button("Als Markdown (.md) exportieren") { vm.exportPodcastScript(script, format: "md") }
                            Button("Als Textskript (.txt) exportieren") { vm.exportPodcastScript(script, format: "txt") }
                            Button("Als strukturiertes JSON (.json) exportieren") { vm.exportPodcastScript(script, format: "json") }
                        } label: {
                            Label("Skript exportieren", systemImage: "square.and.arrow.up")
                        }
                        .menuStyle(.button)
                        .buttonStyle(.flowCompact)
                    }

                    if player.isExportingAudio {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(player.audioExportStatus)
                                .flowFont(.caption)
                                .foregroundStyle(.secondary)
                            ProgressView(value: player.audioExportProgress, total: 1.0)
                                .progressViewStyle(.linear)
                                .tint(theme.accent)
                        }
                    }

                    if let err = player.playbackError {
                        FlowNote(err, systemImage: "exclamationmark.triangle", tone: .warning)
                    }

                    // Interactive "Einwerfen & Nachfragen" Bar
                    Divider().opacity(0.35)
                    HStack(spacing: 8) {
                        TextField("Einwerfen & Nachfragen zu dieser Stelle …".flowLocalized, text: $interruptionInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { sendPodcastQuestion() }

                        Button {
                            if player.isRecordingVoice {
                                Task {
                                    let glossary = vm.studyLexicon.map(\.term)
                                    if let spoken = await player.stopAndTranscribeVoice(settings: vm.settings, glossaryTerms: glossary) {
                                        interruptionInput = spoken
                                        sendPodcastQuestion()
                                    }
                                }
                            } else {
                                player.startVoiceRecording()
                            }
                        } label: {
                            Image(systemName: player.isRecordingVoice ? "stop.circle.fill" : "mic.fill")
                        }
                        .buttonStyle(.flowCompact)
                        .help("Zwischenfrage per Sprache stellen (lokale Transkription)")

                        Button { sendPodcastQuestion() } label: {
                            Label("Nachfragen", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(player.isAnsweringInterruption || interruptionInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if !player.lastInterruptionAnswer.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Zwischenfrage: \(player.lastInterruptionQuestion)")
                                .flowFont(.caption, weight: .semibold)
                                .foregroundStyle(theme.accentText)
                            CitationHost(vm: vm, anchors: player.lastInterruptionAnchors, owner: .passing) { showCitation in
                                MarkdownView(text: player.lastInterruptionAnswer, baseSize: 13, scalesWithTextSize: true, onCitation: showCitation).equatable()
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(16)
                .flowCard(highlighted: player.isPlaying)

                if let episode = vm.openPodcast {
                    SourcesDisclosureSection(vm: vm, anchors: episode.anchors, owner: .artifact(id: episode.id))
                }

                // Synchronized transcript; the numbers open the sources of a contribution.
                CitationHost(vm: vm, anchors: vm.openPodcast?.anchors ?? [], owner: .artifact(id: vm.openPodcast?.id ?? "")) { showCitation in
                    FlowGroup(String(format: "Transkript · %@".flowLocalized, script.title)) {
                        ForEach(Array(script.turns.enumerated()), id: \.element.id) { idx, turn in
                            transcriptRow(turn, index: idx, showCitation: showCitation)
                        }
                    }
                }
            }
        }
    }

    private func transcriptRow(_ turn: PodcastTurn, index: Int, showCitation: @escaping (Int) -> Void) -> some View {
        let active = index == player.currentTurnIndex && player.isPlaying
        return HStack(alignment: .top, spacing: 10) {
            Button {
                player.jumpToTurn(index, settings: vm.settings)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Badge(text: turn.speaker, style: turn.speaker.contains("B") ? .neutral : .accent)
                        if !turn.section.isEmpty {
                            Text(turn.section)
                                .flowFont(.caption2, weight: .semibold)
                                .foregroundStyle(.secondary)
                        }
                        if active {
                            Image(systemName: "waveform")
                                .foregroundStyle(theme.accentText)
                                .font(.system(size: 11))
                        }
                    }
                    Text(turn.text)
                        .flowFont(.callout)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 4) {
                ForEach(turn.citationIndices, id: \.self) { n in
                    Button { showCitation(n) } label: { CitationNumber(index: n) }
                        .buttonStyle(.plain)
                        .help("Quelle anzeigen")
                }
            }
        }
        .padding(12)
        .background(active ? theme.accent.opacity(0.09) : Color.clear)
    }

    private func sendPodcastQuestion() {
        let q = interruptionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        interruptionInput = ""
        player.pauseForInterruption()
        player.isAnsweringInterruption = true
        player.lastInterruptionQuestion = q
        Task {
            defer { player.isAnsweringInterruption = false }
            let extra = await vm.retrieveStudyPassages(topic: q, limit: 6)
            // Without new hits the sources of the episode itself answer the question.
            let combined = extra.isEmpty ? (vm.openPodcast?.anchors ?? []).map { SearchResultItem(anchor: $0) } : extra
            let turn = player.script?.turns.indices.contains(player.currentTurnIndex) == true
                ? player.script?.turns[player.currentTurnIndex]
                : nil
            do {
                let answer = try await StudyStudioService.answerPodcastQuestion(
                    question: q,
                    currentTurn: turn,
                    passages: combined,
                    settings: vm.settings
                )
                player.lastInterruptionAnchors = combined.enumerated().map { SourceAnchor(hit: $1, index: $0 + 1) }
                player.lastInterruptionAnswer = answer
                player.speakInterruptionReply(answer, settings: vm.settings)
            } catch {
                vm.studyError = error.localizedDescription
            }
        }
    }

    private func exportPodcastM4A(_ script: PodcastScript) {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let stem = script.title.unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        guard let url = ExportPanel.destination("\(stem.isEmpty ? "Hippo-Podcast" : String(stem.prefix(48))).m4a", types: [.mpeg4Audio], title: "Als Audio (.m4a) exportieren".flowLocalized) else { return }
        Task {
            if await player.exportEpisodeToM4A(settings: vm.settings, to: url) {
                vm.showToast("Podcast als Audio (.m4a) exportiert")
            }
        }
    }
}

// MARK: - Interactive mind map

private extension String {
    /// Long compounds may break at syllables ("Schwangerschafts-erkrankungen") instead of anywhere.
    var withSoftHyphens: String {
        let locale = CFLocaleCreate(nil, CFLocaleIdentifier("de_DE" as CFString))
        return components(separatedBy: " ").map { word in
            guard word.count > 13 else { return word }
            var result = word
            var index = word.utf16.count - 3
            while index > 3 {
                let place = CFStringGetHyphenationLocationBeforeIndex(word as CFString, index, CFRange(location: 0, length: word.utf16.count), 0, locale, nil)
                guard place != kCFNotFound, place > 3 else { break }
                result.insert("\u{00AD}", at: String.Index(utf16Offset: place, in: result))
                index = place
            }
            return result
        }.joined(separator: " ")
    }
}

/// Topic in the middle, branches left and right of it, details outside. Every node has its own cell, so nothing overlaps
/// or leaves the card, whatever the length of the names.
struct InteractiveMindMapView: View {
    let graph: MindMapGraph
    let onSelectNode: (MindMapNode) -> Void
    @Environment(\.flowTheme) private var theme

    nonisolated private static let leafHeight: CGFloat = 44
    nonisolated private static let branchHeight: CGFloat = 60
    nonisolated private static let branchGap: CGFloat = 12
    nonisolated private static let margin: CGFloat = 16

    struct Branch: Identifiable {
        let node: MindMapNode
        let leaves: [MindMapNode]
        var id: String { node.id }
    }

    struct Layout {
        var frames: [String: CGRect] = [:]
        /// Child → parent, for the connecting lines.
        var links: [(child: String, parent: String, level: Int)] = []
        var height: CGFloat = 0
    }

    /// Height the map needs; independent of the width.
    var idealHeight: CGFloat { Self.layout(graph, width: 800).height }

    var body: some View {
        GeometryReader { geo in
            let layout = Self.layout(graph, width: geo.size.width)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for link in layout.links {
                        guard let child = layout.frames[link.child], let parent = layout.frames[link.parent] else { continue }
                        let isRight = child.midX > parent.midX
                        let from = CGPoint(x: isRight ? parent.maxX : parent.minX, y: parent.midY)
                        let to = CGPoint(x: isRight ? child.minX : child.maxX, y: child.midY)
                        let middle = (from.x + to.x) / 2
                        var path = Path()
                        path.move(to: from)
                        path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
                        context.stroke(path, with: .color(theme.accent.opacity(link.level == 1 ? 0.45 : 0.25)), lineWidth: link.level == 1 ? 2 : 1.2)
                    }
                }
                ForEach(graph.nodes) { node in
                    if let frame = layout.frames[node.id] {
                        nodeButton(node)
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
        .frame(height: idealHeight)
    }

    private func nodeButton(_ node: MindMapNode) -> some View {
        let shape = RoundedRectangle(cornerRadius: node.level == 0 ? 16 : 11, style: .continuous)
        return Button { onSelectNode(node) } label: {
            VStack(spacing: 1) {
                Text(verbatim: node.label.withSoftHyphens)
                    .flowFont(node.level == 0 ? .callout : .caption, weight: node.level == 0 ? .bold : .semibold)
                    .lineLimit(node.level == 2 ? 2 : 3)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.85)
                if !node.subtitle.isEmpty {
                    Text(verbatim: node.subtitle)
                        .flowFont(.caption2)
                        .foregroundStyle(node.level == 0 ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(node.level == 0 ? .white : .primary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(node.level == 0 ? theme.accent : (node.level == 1 ? theme.accent.opacity(0.14) : Color.primary.opacity(0.05)), in: shape)
            .overlay(shape.strokeBorder(node.level == 0 ? .clear : theme.accent.opacity(node.level == 1 ? 0.35 : 0.14), lineWidth: 0.75))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(node.documentID.isEmpty ? node.label : String(format: "%@ — im Reader öffnen (S. %d)".flowLocalized, node.label, node.pageNumber))
    }

    /// Five columns of equal width: details, branches, topic, branches, details.
    nonisolated static func layout(_ graph: MindMapGraph, width: CGFloat) -> Layout {
        var result = Layout()
        guard let root = graph.nodes.first(where: { $0.level == 0 }) else { return result }
        let branches = graph.nodes.filter { $0.level == 1 }
            .map { node in Branch(node: node, leaves: graph.nodes.filter { $0.parentID == node.id }) }
        // Alternating keeps both sides about equally tall and the most important branches on top.
        let sides = [branches.enumerated().filter { $0.offset % 2 == 0 }.map(\.element), branches.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)]
        func height(_ side: [Branch]) -> CGFloat {
            side.reduce(0) { $0 + max(branchHeight, CGFloat($1.leaves.count) * leafHeight) } + CGFloat(max(0, side.count - 1)) * branchGap
        }
        let gap = max(14, width * 0.028)
        let column = (width - 2 * margin - 4 * gap) / 5
        result.height = max(sides.map(height).max() ?? 0, 3 * leafHeight) + 2 * margin
        result.frames[root.id] = CGRect(x: margin + 2 * (column + gap), y: result.height / 2 - 34, width: column, height: 68)

        for (index, side) in sides.enumerated() {
            let isRight = index == 0
            let branchX = margin + (isRight ? 3 : 1) * (column + gap)
            let leafX = margin + (isRight ? 4 : 0) * (column + gap)
            var y = (result.height - height(side)) / 2
            for branch in side {
                let leaves = CGFloat(branch.leaves.count) * leafHeight
                let block = max(branchHeight, leaves)
                result.frames[branch.id] = CGRect(x: branchX, y: y + (max(block, branchHeight) - branchHeight) / 2, width: column, height: branchHeight)
                result.links.append((branch.id, root.id, 1))
                for (row, leaf) in branch.leaves.enumerated() {
                    result.frames[leaf.id] = CGRect(x: leafX, y: y + (block - leaves) / 2 + CGFloat(row) * leafHeight + 3, width: column, height: leafHeight - 6)
                    result.links.append((leaf.id, branch.id, 2))
                }
                y += block + branchGap
            }
        }
        return result
    }
}
