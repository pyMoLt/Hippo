import SwiftUI
import FlowUI
import AppKit
import HippoCore
import HippoEmbedders

/// Full-app, skippable setup wizard shown on first launch and re-openable anytime from
/// Settings → General or Help → Setup Assistant.
public struct SetupAssistantView: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme

    private enum Step: Int, CaseIterable, Identifiable {
        case basics = 0
        case models = 1
        case indexes = 2
        case llm = 3
        case operation = 4
        case finish = 5

        var id: Int { rawValue }

        var shortTitle: String {
            switch self {
            case .basics: return "Grundlagen"
            case .models: return "Modelle"
            case .indexes: return "Indizes"
            case .llm: return "KI-Server"
            case .operation: return "Betrieb"
            case .finish: return "Fertig"
            }
        }

        var symbol: String {
            switch self {
            case .basics: return "sparkles"
            case .models: return "cpu"
            case .indexes: return "point.3.connected.trianglepath.dotted"
            case .llm: return "server.rack"
            case .operation: return "bolt.badge.automatic"
            case .finish: return "checkmark.seal"
            }
        }
    }

    private enum MultimodalChoice: Hashable { case textOnly, textAndImages, all }
    private enum LLMChoice: Hashable { case server, apple, disabled }
    private enum RerankChoice: Hashable { case off, rule, model(String) }

    @State private var currentStep: Step = .basics

    // Models
    @State private var setupTextModel: String
    @State private var multimodalChoice: MultimodalChoice = .textAndImages

    // Indexes & Reranker
    @State private var rerankChoice: RerankChoice = .off
    @State private var buildGraphOnFinish: Bool = false
    @State private var buildTreeOnFinish: Bool = false
    @State private var buildTrigramOnFinish: Bool = false

    // LLM Endpoint
    @State private var llmChoice: LLMChoice = .server
    @State private var selectedPreset: LLMProviderPreset = .omlx
    @State private var isRemoteEndpoint: Bool = false
    @State private var profileName: String = ""
    @State private var endpointURL: String = LLMProviderPreset.omlx.defaultEndpointURL
    @State private var apiKey: String = LLMProviderPreset.omlx.defaultApiKey
    @State private var testStatus: String?
    @State private var isTestingConnection: Bool = false

    // Initial folders to import after finish
    @State private var selectedImportFolders: [URL] = []

    public init(vm: AppViewModel) {
        self.vm = vm
        _setupTextModel = State(initialValue: vm.settings.hasCompletedOnboarding
                                ? vm.models.selectedEmbeddingID
                                : ModelCatalog.Recommended.textSearch)
    }

    private var energyMode: Binding<HippoEnergyMode> {
        Binding(
            get: { HippoEnergyMode.from(vm.settings) ?? vm.settings.energyMode },
            set: { newMode in
                var s = vm.settings
                newMode.apply(to: &s)
                vm.settings = s
            }
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.35)

            ScrollView {
                stepBody
                    .padding(.horizontal, 26)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.35)
            footer
        }
        .frame(width: 740, height: 610)
        .background(.regularMaterial)
        .onAppear(perform: loadInitialState)
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let msg = note.object as? String, msg.hasPrefix("setup-step ") else { return }
            let raw = Int(msg.dropFirst("setup-step ".count).trimmingCharacters(in: .whitespaces)) ?? 0
            if let step = Step(rawValue: max(0, min(Step.allCases.count - 1, raw))) {
                currentStep = step
            }
        }
    }

    private func loadInitialState() {
        try? HippoPaths.ensureDirectories()
        vm.refreshEmbeddingModelStatus()
        vm.refreshTrigramState()

        if vm.settings.imageEmbeddingModelID == "" {
            multimodalChoice = .textOnly
        } else if vm.settings.directAudioEmbeddingsEnabled {
            multimodalChoice = .all
        } else {
            multimodalChoice = .textAndImages
        }

        if let id = vm.settings.rerankerModelID {
            rerankChoice = .model(id)
        } else if vm.settings.enableReranker {
            rerankChoice = .rule
        } else {
            rerankChoice = .off
        }

        buildGraphOnFinish = vm.settings.ragStoreEngine == .graph || vm.settings.ragStoreEngine == .connected
        buildTreeOnFinish = vm.settings.ragStoreEngine == .tree || vm.settings.ragStoreEngine == .connected
        buildTrigramOnFinish = vm.hasTrigramIndex

        if !vm.settings.enableAISynthesis {
            llmChoice = .disabled
        } else if AnswerProviderID.isBuiltIn(vm.settings.provider(for: .answers)) {
            llmChoice = .apple
        } else {
            llmChoice = .server
        }

        if let active = vm.settings.activeLLMProfile {
            selectedPreset = active.preset
            isRemoteEndpoint = active.isRemote
            profileName = active.displayTitle
            endpointURL = active.endpointURL
            apiKey = active.usableApiKey
        }
    }

    // MARK: - Header & Stepper

    private var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                HippoPrismSymbol(size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(flow: "Hippo einrichten")
                        .flowFont(.title3, weight: .bold)
                    Text(verbatim: String(format: "Schritt %d von %d · %@".flowLocalized,
                                          currentStep.rawValue + 1, Step.allCases.count, currentStep.shortTitle.flowLocalized))
                        .flowFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    skipSetup()
                } label: {
                    Text(flow: "Überspringen")
                        .flowFont(.callout, weight: .medium)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.flowCompact)
                .help("Mit sinnvollen Standardeinstellungen starten – jederzeit in den Einstellungen änderbar")
            }

            HStack(spacing: 6) {
                ForEach(Step.allCases) { step in
                    let active = step == currentStep
                    let done = step.rawValue < currentStep.rawValue
                    Button {
                        withAnimation(Theme.quick) { currentStep = step }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: done ? "checkmark.circle.fill" : step.symbol)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(active ? .white : (done ? Theme.success : .secondary))
                            Text(flow: step.shortTitle)
                                .flowFont(.caption2, weight: active ? .semibold : .medium)
                                .foregroundStyle(active ? .white : .secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(
                            active ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.primary.opacity(done ? 0.06 : 0.035)),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var stepBody: some View {
        switch currentStep {
        case .basics: stepBasics
        case .models: stepModels
        case .indexes: stepIndexes
        case .llm: stepLLM
        case .operation: stepOperation
        case .finish: stepFinish
        }
    }

    // MARK: - Step 0: Basics (Language, Appearance, Storage)

    private var stepBasics: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                HippoMascotView(pose: .welcome, size: 70)
                VStack(alignment: .leading, spacing: 5) {
                    Text(flow: "Willkommen bei Hippo")
                        .flowFont(size: 20, weight: .bold)
                    Text(flow: "Richte in wenigen Schritten Sprache, Suchmodelle, Indizes, KI-Server und Energieprofil ein. Jeder Schritt ist optional – du kannst den Assistenten jederzeit überspringen oder später unter Einstellungen → Allgemein neu öffnen.")
                        .flowFont(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            FlowGroup("Sprache & Erscheinungsbild") {
                FlowPicker(selection: $vm.settings.interfaceLanguage, options: [
                    FlowOption(.system, "Systemsprache (macOS)", systemImage: "globe"),
                    FlowOption(.german, "Deutsch", systemImage: "character.bubble"),
                    FlowOption(.english, "English", systemImage: "textformat.abc"),
                ])
                .flowRow("Oberflächensprache", caption: "Folgt standardmäßig automatisch deiner macOS-Systemsprache")

                FlowPicker(selection: $vm.settings.contentLanguage, options: ContentLanguage.allCases.map {
                    FlowOption($0, $0.displayName)
                })
                .flowRow("Sprache der Dokumente", caption: "Bei gemischten Unterlagen „Gemischt“ wählen")

                FlowSegmented(selection: $vm.settings.appearance.colorScheme, options: [
                    FlowOption(.system, "System", systemImage: "circle.lefthalf.filled"),
                    FlowOption(.light, "Hell", systemImage: "sun.max"),
                    FlowOption(.dark, "Dunkel", systemImage: "moon"),
                ])
                .flowRow("Erscheinungsbild")

                FlowRow("Akzentfarbe", caption: vm.settings.appearance.accent.germanName) {
                    HStack(spacing: 7) {
                        ForEach(AppearanceAccent.allCases, id: \.self) { accent in
                            let colors = FlowTheme.colors(for: accent)
                            let selected = vm.settings.appearance.accent == accent
                            Button {
                                vm.settings.appearance.accent = accent
                            } label: {
                                Circle()
                                    .fill(LinearGradient(colors: [colors.accent, colors.companion], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.75 : 0), lineWidth: 2).padding(-3))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help(accent.germanName)
                        }
                    }
                }
            }

            FlowGroup("Speicherort", footer: "Datenbank, Abbildungen und lokale KI-Modelle bleiben zu 100 % auf diesem Mac.") {
                FlowRow("Bibliotheksordner", caption: HippoPaths.appSupport.path, systemImage: "folder.badge.gearshape") {
                    HStack(spacing: 6) {
                        Button { NSWorkspace.shared.open(HippoPaths.appSupport) } label: {
                            Text(flow: "Im Finder zeigen")
                        }
                        .buttonStyle(.flowCompact)
                        Button { chooseCustomStorageDirectory() } label: {
                            Text(flow: "Ändern …")
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
            }
        }
    }

    // MARK: - Step 1: Search Models & Multimodal

    private static let setupChoices: [(id: String, title: String, caption: String, symbol: String)] = [
        ("nemotron-3.5-embed-1b", "Qualitätsstandard", "Nemotron 3.5 Embed 1B – beste Treffer für Text und Bilder", "scope"),
        ("embeddinggemma-2", "Tempo-Standard", "EmbeddingGemma 2 – schnell, sparsam, frei nutzbar (Text, Bild, Audio)", "hare"),
        ("jina-v5-omni-nano", "Kompakt (Text)", "Jina v5 omni nano – klein und genau für Text, nur private Nutzung", "bolt.fill"),
    ]

    private var setupModels: [ModelDescriptor] {
        var ids = [setupTextModel]
        if multimodalChoice != .textOnly && setupTextModel != "embeddinggemma-2" {
            ids.append("embeddinggemma-2")
        }
        let asrID = vm.settings.transcriptionModelID
        if let asr = ModelCatalog.model(id: asrID), !asr.isBuiltIn, !ids.contains(asrID) {
            ids.append(asrID)
        }
        let ttsID = vm.settings.ttsModelID
        if let tts = ModelCatalog.model(id: ttsID), !tts.isBuiltIn, !ids.contains(ttsID) {
            ids.append(ttsID)
        }
        return ids.compactMap(ModelCatalog.model(id:))
    }

    private var setupDownloadMB: Int {
        setupModels.filter { !vm.models.isInstalled($0.id) }.reduce(0) { $0 + $1.downloadSizeMB }
    }

    private var stepModels: some View {
        let center = vm.models
        let missing = setupModels.filter { !center.isInstalled($0.id) }
        let downloading = setupModels.compactMap { center.downloads[$0.id] }

        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(flow: "Suchmodell & Medien")
                    .flowFont(size: 19, weight: .bold)
                Text(flow: "Das Suchmodell verwandelt deine Dokumente lokal auf diesem Mac in Vektoren. Du kannst später jederzeit unter Einstellungen → Modelle wechseln.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowChoiceCards(selection: $setupTextModel, choices: Self.setupChoices.map {
                FlowChoice($0.id, $0.title, caption: $0.caption, symbol: $0.symbol)
            })

            FlowGroup("Modell-Download") {
                if missing.isEmpty {
                    FlowRow("Suchmodelle bereit", caption: setupModels.map(\.name).joined(separator: " + "), systemImage: "checkmark.seal.fill") {
                        Badge(text: "Bereit", style: .positive)
                    }
                } else if !downloading.isEmpty {
                    let received = downloading.reduce(Int64(0)) { $0 + $1.receivedBytes }
                    let total = downloading.reduce(Int64(0)) { $0 + $1.totalBytes }
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: total > 0 ? Double(received) / Double(total) : 0)
                        Text(verbatim: "\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                            .flowFont(.caption, monospacedDigit: true)
                            .foregroundStyle(.secondary)
                    }
                    .padding(FlowMetrics.rowInsets)
                } else {
                    FlowRow("Noch nicht heruntergeladen", caption: missing.map(\.name).joined(separator: " + "), systemImage: "arrow.down.circle") {
                        Button {
                            for m in missing { center.download(m) }
                        } label: {
                            Text(verbatim: String(format: "Laden · %@".flowLocalized,
                                                  ByteCountFormatter.string(fromByteCount: Int64(setupDownloadMB) << 20, countStyle: .file)))
                        }
                        .buttonStyle(.flowPrimary)
                    }
                }
                ForEach(setupModels.compactMap { center.downloadErrors[$0.id] }, id: \.self) { error in
                    FlowNote(error, systemImage: "exclamationmark.triangle", tone: .warning)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                }
            }

            FlowGroup("Multimodale Indizierung & Audio") {
                FlowPicker(selection: $multimodalChoice, options: [
                    FlowOption(.textOnly, "Nur Text", systemImage: "text.alignleft"),
                    FlowOption(.textAndImages, "Text + Bilder", systemImage: "photo.on.rectangle"),
                    FlowOption(.all, "Text, Bild & Audio", systemImage: "waveform"),
                ])
                .flowRow("Erfasste Medien", caption: "Bilder und Folien werden mit EmbeddingGemma 2 indiziert")

                FlowPicker(selection: $vm.settings.transcriptionModelID, options: ModelCatalog.usableTranscribers.map {
                    FlowOption($0.id, $0.name)
                })
                .flowRow("Audio-Transkription", caption: "Parakeet Ultra (Core ML · ANE) für Tempo, Cohere Transcribe 2 für beste DE-Genauigkeit; wird nach dem Indizieren sofort entladen")

                FlowPicker(selection: $vm.settings.ttsModelID, options: ModelCatalog.usableTTSModels.map {
                    FlowOption($0.id, $0.name)
                })
                .flowRow("Sprachausgabe (TTS)", caption: "Supertonic 3 (ANE) für Tempo, Pocket TTS / Phonon / ZONOS3-Mini (MLX) für natürliche Podcast-Stimmen")
            }
        }
        .onChange(of: setupTextModel) { _, _ in applySetupModel() }
        .onChange(of: missing.isEmpty) { _, ready in if ready { applySetupModel() } }
        .onChange(of: multimodalChoice) { _, choice in applyMultimodalChoice(choice) }
    }

    private func applySetupModel() {
        guard let model = ModelCatalog.model(id: setupTextModel), vm.models.isInstalled(model.id) else { return }
        vm.models.useForTextSearch(model)
    }

    private func applyMultimodalChoice(_ choice: MultimodalChoice) {
        switch choice {
        case .textOnly:
            vm.settings.imageEmbeddingModelID = ""
            vm.settings.directAudioEmbeddingsEnabled = false
        case .textAndImages:
            vm.settings.imageEmbeddingModelID = nil
            vm.settings.directAudioEmbeddingsEnabled = false
        case .all:
            vm.settings.imageEmbeddingModelID = nil
            vm.settings.directAudioEmbeddingsEnabled = true
        }
    }

    // MARK: - Step 2: RAG-Store, Indexes & Reranker

    private var stepIndexes: some View {
        let engines = RAGStoreEngineKind.allCases
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(flow: "RAG-Store, Indizes & Nachsortierung")
                    .flowFont(size: 19, weight: .bold)
                Text(flow: "Wähle deine bevorzugte Such-Architektur und welche Indizes Hippo pflegen soll. Alle Varianten teilen dieselbe SQLite-Datenbank und sind jederzeit umschaltbar.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: engines.count, by: 2)), id: \.self) { i in
                    GridRow {
                        compactEngineCard(engines[i])
                        if i + 1 < engines.count {
                            compactEngineCard(engines[i + 1])
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            FlowGroup("Indizes & Kontext", footer: vm.documents.isEmpty
                      ? "Gewählte Indizes werden automatisch beim Dokumentenimport gepflegt."
                      : "Aktive Indizes, die noch fehlen, werden beim Klick auf „Hippo starten“ im Hintergrund aufgebaut.") {
                Toggle(isOn: $buildGraphOnFinish) {
                    FlowLabel("Graph-Store (HippoRAG 2 + PathRAG)", caption: vm.graphStats.isBuilt ? "Bereits aufgebaut · verbindet Fachbegriffe über Dokumente" : "Verbindet Fachbegriffe ohne LLM über Dokumente hinweg (+8–16 % Multi-Hop)")
                }
                Toggle(isOn: $buildTreeOnFinish) {
                    FlowLabel("Baum-Store (PageIndex Smart-TOC)", caption: vm.treeStats.isBuilt ? "Bereits aufgebaut · Kapitel-Navigation für Lehrbücher" : "Hierarchische Kapitel-Struktur für Lehrbücher (~1 s Aufbau)")
                }
                Toggle(isOn: $buildTrigramOnFinish) {
                    FlowLabel("Teilwort-Index", caption: vm.hasTrigramIndex ? "Bereits angelegt · findet Wortteile & Komposita" : "Findet Wortstämme in langen Fachbegriffen (z. B. „Präeklampsie“)")
                }
                Toggle(isOn: $vm.settings.enableAutoMerging) {
                    FlowLabel("Parent-Section Auto-Merging", caption: "Verschmilzt benachbarte Treffer zu einem zusammenhängenden Kontextblock")
                }
            }

            FlowGroup("Nachsortierung (Reranker)") {
                FlowPicker(selection: $rerankChoice, options: [
                    FlowOption(RerankChoice.off, "Keine Nachsortierung (Schnell)"),
                    FlowOption(RerankChoice.rule, "Wortregel (0 MB, ohne Zusatzmodell)"),
                    FlowOption(RerankChoice.model(ModelCatalog.Recommended.thoroughReranker), "Nemotron 3.5 Rerank 1B (Empfohlen · ★★★)"),
                    FlowOption(RerankChoice.model("qwen3-vl-reranker-2b"), "Qwen3-VL-Reranker-2B (Top für EG2)"),
                    FlowOption(RerankChoice.model("bge-reranker-v2-m3"), "BGE Reranker v2-M3 (Kompakt)"),
                ])
                .flowRow("Reranker", caption: rerankStatusCaption)

                if case .model(let id) = rerankChoice, let model = ModelCatalog.model(id: id), !vm.models.isInstalled(id) {
                    if let dl = vm.models.downloads[id] {
                        ProgressView(value: dl.fraction)
                            .padding(FlowMetrics.rowInsets)
                    } else {
                        FlowRow(model.name, caption: "Noch nicht geladen", systemImage: "arrow.down.circle") {
                            Button { vm.models.download(model) } label: {
                                Text(verbatim: String(format: "Laden · %@".flowLocalized, ModelsPage.size(Int64(model.downloadSizeMB) << 20)))
                            }
                            .buttonStyle(.flowPrimary)
                        }
                    }
                }
            }
        }
        .onChange(of: vm.settings.ragStoreEngine) { _, engine in
            if engine == .graph || engine == .connected { buildGraphOnFinish = true }
            if engine == .tree || engine == .connected { buildTreeOnFinish = true }
        }
        .onChange(of: rerankChoice) { _, choice in
            applyRerankChoice(choice)
        }
    }

    private var rerankStatusCaption: String {
        switch rerankChoice {
        case .off: return "Direkte Treffer ohne Zusatzlatenz – mit Nemotron/Jina schon sehr stark".flowLocalized
        case .rule: return "Prüft exakte Begriffe, Zahlen und Wortnähe im Arbeitsspeicher".flowLocalized
        case .model(let id):
            if vm.models.isInstalled(id) { return "Modell ist lokal installiert und bereit".flowLocalized }
            return "Verbessert auch Top-Embeddings weiter (~1–3 s pro Suche)".flowLocalized
        }
    }

    private func applyRerankChoice(_ choice: RerankChoice) {
        switch choice {
        case .off:
            vm.settings.enableReranker = false
            vm.settings.rerankerModelID = nil
        case .rule:
            vm.settings.enableReranker = true
            vm.settings.rerankerModelID = nil
        case .model(let id):
            vm.settings.enableReranker = true
            vm.settings.rerankerModelID = id
        }
    }

    private func compactEngineCard(_ engine: RAGStoreEngineKind) -> some View {
        let selected = vm.settings.ragStoreEngine == engine
        return Button {
            withAnimation(Theme.quick) { vm.settings.ragStoreEngine = engine }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: engine.symbol)
                        .flowFont(size: 12.5, weight: .semibold)
                        .foregroundStyle(selected ? Color.white : theme.accentText)
                        .frame(width: 24, height: 24)
                        .background(selected ? AnyShapeStyle(theme.accent) : AnyShapeStyle(theme.accent.opacity(0.14)),
                                    in: .rect(cornerRadius: 7, style: .continuous))
                    Text(flow: engine.displayName)
                        .flowFont(.callout, weight: .semibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Badge(text: engine.recommendationBadge, style: selected || engine == .hybrid ? .accent : .neutral)
                }
                Text(flow: engine.subtitle)
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        ForEach(0..<3, id: \.self) { i in
                            Image(systemName: i < engine.accuracyStars ? "star.fill" : "star")
                                .font(.system(size: 8.5))
                                .foregroundStyle(i < engine.accuracyStars ? theme.accentText : .secondary.opacity(0.4))
                        }
                    }
                    HStack(spacing: 3) {
                        Image(systemName: engine.speedSymbol)
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        Text(flow: engine.speedLabel)
                            .flowFont(.caption2, weight: .medium)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 4) {
                    Image(systemName: engine.modelSuitabilitySymbol)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                    Text(flow: engine.modelSuitability)
                        .flowFont(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .flowCard(highlighted: selected)
    }

    // MARK: - Step 3: LLM Endpoint & AI Answers

    private var stepLLM: some View {
        let appleStatus = vm.appleStatus()
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(flow: "KI-Antworten & LLM-Endpunkt")
                    .flowFont(size: 19, weight: .bold)
                Text(flow: "Für quellenbelegte Antworten, Lernblätter, Prüfungsfragen und Tiefenrecherche. Komplett optional – die Suche funktioniert auch ohne Sprachmodell.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowChoiceCards(selection: $llmChoice, choices: [
                FlowChoice(.server, "KI-Server", caption: "oMLX, LM Studio, Ollama oder OpenAI-API", symbol: "server.rack"),
                FlowChoice(.apple, "Apple Intelligence", caption: appleStatus.available ? "Direkt auf diesem Mac bereit" : appleStatus.message, symbol: "apple.logo"),
                FlowChoice(.disabled, "Später / Aus", caption: "Nur Suche & direkte Quellen", symbol: "magnifyingglass"),
            ])

            if llmChoice == .server {
                FlowGroup("Endpunkt konfigurieren") {
                    FlowPicker(selection: $selectedPreset, options: LLMProviderPreset.allCases.map {
                        FlowOption($0, $0.displayName)
                    })
                    .flowRow("Anbieter-Vorlage")

                    FlowSegmented(selection: $isRemoteEndpoint, options: [
                        FlowOption(false, "Dieser Mac".localizedText(), systemImage: "desktopcomputer"),
                        FlowOption(true, "Netzwerk".localizedText(), systemImage: "network"),
                    ])
                    .flowRow("Standort")

                    FlowRow("Profilname") {
                        TextField("z. B. oMLX (Lokal)", text: $profileName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: FlowMetrics.controlWidth)
                    }

                    FlowRow("Endpunkt-URL") {
                        TextField("http://127.0.0.1:8000/v1", text: $endpointURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: FlowMetrics.controlWidth)
                    }

                    FlowRow("API-Schlüssel (optional)") {
                        SecureField("admin", text: $apiKey)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: FlowMetrics.controlWidth)
                    }

                    FlowRow("Verbindung prüfen", caption: testStatus ?? "Prüft Erreichbarkeit und liest verfügbare Modelle aus".flowLocalized) {
                        Button {
                            testConnection()
                        } label: {
                            if isTestingConnection {
                                ProgressView().controlSize(.small).frame(width: 120)
                            } else {
                                Label("Verbindung testen", systemImage: "network")
                            }
                        }
                        .buttonStyle(.flowCompact)
                        .disabled(isTestingConnection || endpointURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if let models = vm.llmPingResult?.models, !models.isEmpty {
                        FlowPicker(selection: Binding(
                            get: { vm.settings.llmSelectedModel.isEmpty ? (models.first?.id ?? "") : vm.settings.llmSelectedModel },
                            set: { vm.selectModel($0) }
                        ), options: models.map { FlowOption($0.id, $0.displayLabel) })
                        .flowRow("Sprachmodell")
                    }

                    if !isRemoteEndpoint && selectedPreset != .customOpenAI {
                        Toggle(isOn: $vm.settings.autoStartLocalEndpoint) {
                            FlowLabel("Lokalen Server automatisch starten", caption: "Startet oMLX/Ollama/LM Studio bei Bedarf für Anfragen")
                        }
                        Toggle(isOn: $vm.settings.autoUnloadEndpointModelOnIdle) {
                            FlowLabel("Modell im Leerlauf entladen", caption: "Gibt Arbeitsspeicher automatisch wieder frei")
                        }
                    }
                }
                .onChange(of: selectedPreset) { _, newPreset in
                    if !isRemoteEndpoint && newPreset != .customOpenAI {
                        endpointURL = newPreset.defaultEndpointURL
                        apiKey = newPreset.defaultApiKey
                    }
                    profileName = newPreset.defaultProfileName(isRemote: isRemoteEndpoint)
                    testStatus = nil
                }
                .onChange(of: isRemoteEndpoint) { _, remote in
                    profileName = selectedPreset.defaultProfileName(isRemote: remote)
                    if !remote && selectedPreset != .customOpenAI && endpointURL.isEmpty {
                        endpointURL = selectedPreset.defaultEndpointURL
                    }
                }
            } else if llmChoice == .apple && !appleStatus.available {
                FlowNote(appleStatus.message, systemImage: "info.circle", tone: .warning)
            }
        }
    }

    private func applyLLMChoice() {
        switch llmChoice {
        case .disabled:
            vm.settings.enableAISynthesis = false
        case .apple:
            vm.settings.enableAISynthesis = true
            vm.useAppleForAnswers(AnswerProviderID.appleOnDevice)
        case .server:
            vm.settings.enableAISynthesis = true
            let trimmedURL = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedName = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = trimmedName.isEmpty ? selectedPreset.defaultProfileName(isRemote: isRemoteEndpoint) : trimmedName
            if let idx = vm.settings.llmProfiles.firstIndex(where: { $0.id == vm.settings.activeLLMProfileID }) {
                vm.settings.llmProfiles[idx].preset = selectedPreset
                vm.settings.llmProfiles[idx].isRemote = isRemoteEndpoint
                vm.settings.llmProfiles[idx].name = resolvedName
                if !trimmedURL.isEmpty { vm.settings.llmProfiles[idx].endpointURL = trimmedURL }
                // An empty field does not replace a key that only cannot be decrypted at the moment.
                if !apiKey.isEmpty || !vm.settings.llmProfiles[idx].hasUnreadableKey { vm.settings.llmProfiles[idx].apiKey = apiKey }
                vm.activateProfile(vm.settings.llmProfiles[idx].id)
            } else if !trimmedURL.isEmpty {
                let profile = LLMServerProfile(name: resolvedName, preset: selectedPreset, endpointURL: trimmedURL, apiKey: apiKey, isRemote: isRemoteEndpoint)
                vm.settings.llmProfiles.append(profile)
                vm.activateProfile(profile.id)
            }
        }
    }

    private func testConnection() {
        isTestingConnection = true
        testStatus = "Verbinde …".flowLocalized
        Task {
            applyLLMChoice()
            await vm.pingLLMEndpoint()
            isTestingConnection = false
            if let ping = vm.llmPingResult, ping.ok {
                testStatus = ping.models.count == 1 ? "✓ Erreichbar · 1 Modell".flowLocalized : String(format: "✓ Erreichbar · %ld Modelle".flowLocalized, ping.models.count)
                if let first = ping.models.first, vm.settings.llmSelectedModel.isEmpty {
                    vm.selectModel(first.id)
                }
            } else {
                testStatus = "Nicht erreichbar (kann später eingerichtet werden)".flowLocalized
            }
        }
    }

    // MARK: - Step 4: Energy, Integration & First Folder

    private var stepOperation: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(flow: "Energie, Integration & Unterlagen")
                    .flowFont(size: 19, weight: .bold)
                Text(flow: vm.hasInternalBattery
                     ? "Bestimme das Leistungsprofil für Indizierung und Akku-Betrieb sowie Systemfunktionen wie die globale Schnellsuche."
                     : "Bestimme das Leistungsprofil für Indizierung sowie Systemfunktionen wie die globale Schnellsuche.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowChoiceCards(selection: energyMode, choices: vm.hasInternalBattery ? [
                FlowChoice(.auto, "Auto", caption: "Netzteil: Maximal · Akku: Sparsam", symbol: "bolt.badge.automatic"),
                FlowChoice(.saver, "Energiesparen", caption: "1 Worker, minimaler RAM", symbol: "leaf.fill"),
                FlowChoice(.balanced, "Ausgewogen", caption: "Mittlere Batches & GPU-Last", symbol: "gauge.with.dots.needle.50percent"),
                FlowChoice(.maximum, "Maximal", caption: "Volle Parallelisierung & Tempo", symbol: "hare.fill"),
            ] : [
                FlowChoice(.saver, "Energiesparen", caption: "1 Worker, minimaler RAM", symbol: "leaf.fill"),
                FlowChoice(.balanced, "Ausgewogen", caption: "Mittlere Batches & GPU-Last", symbol: "gauge.with.dots.needle.50percent"),
                FlowChoice(.maximum, "Maximal", caption: "Volle Parallelisierung & Tempo", symbol: "hare.fill"),
            ])

            FlowGroup("Systemintegration & Komfort") {
                if vm.hasInternalBattery {
                    Toggle(isOn: $vm.settings.indexOnlyOnACPower) {
                        FlowLabel("Nur am Netzteil indizieren", caption: "Schont den Akku unterwegs beim Import großer PDF-Sammlungen")
                    }
                }
                Toggle(isOn: $vm.settings.quickSearchEnabled) {
                    FlowLabel("Globale Schnellsuche (⌥⌘Leertaste)", caption: "Schwebendes Suchfenster aus jeder App heraus öffnen")
                }
                Toggle(isOn: $vm.settings.showMenuBarItem) {
                    FlowLabel("Symbol in der Menüleiste", caption: "Schnellzugriff, Endpunkt-Status & Drag-and-Drop-Import")
                }
                Toggle(isOn: Binding(get: { vm.settings.agentAccessEnabled }, set: { vm.setAgentAccess($0) })) {
                    FlowLabel("Agenten-Zugriff (CLI & MCP)", caption: "Erlaubt lokalen Coding-Agenten die Suche in deiner Auswahl")
                }
                TerminalCommandRow(symbol: nil)
            }

            FlowGroup("Erste Unterlagen (Optional)") {
                FlowRow("Ordner oder Dateien zum Importieren",
                        caption: selectedImportFolders.isEmpty
                            ? "Du kannst PDFs, Folien, Markdown oder Audio auch jederzeit in die Seitenleiste ziehen".flowLocalized
                            : selectedImportFolders.map(\.lastPathComponent).joined(separator: ", "),
                        systemImage: "folder.badge.plus") {
                    HStack(spacing: 6) {
                        if !selectedImportFolders.isEmpty {
                            Button { selectedImportFolders.removeAll() } label: { Image(systemName: "xmark") }
                                .buttonStyle(.flowQuiet)
                                .help("Auswahl entfernen")
                        }
                        Button { pickImportFolder() } label: {
                            Text(flow: "Ordner wählen …")
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
            }
        }
    }

    // MARK: - Step 5: Summary & Start

    private var stepFinish: some View {
        let modelName = ModelCatalog.model(id: setupTextModel)?.name ?? setupTextModel
        let modelInstalled = vm.models.isInstalled(setupTextModel)
        let rerankLabel: String = {
            switch rerankChoice {
            case .off: return "Aus (Schnell)".flowLocalized
            case .rule: return "Wortregel".flowLocalized
            case .model(let id): return ModelCatalog.model(id: id)?.name ?? id
            }
        }()
        let indexParts: [String] = [
            "Vektor + FTS5".flowLocalized,
            buildGraphOnFinish ? "Graph-Store".flowLocalized : nil,
            buildTreeOnFinish ? "Baum-Store".flowLocalized : nil,
            buildTrigramOnFinish ? "Teilwort".flowLocalized : nil,
        ].compactMap { $0 }
        let llmLabel: String = {
            switch llmChoice {
            case .disabled: return "Aus (später änderbar)".flowLocalized
            case .apple: return "Apple Intelligence".flowLocalized
            case .server:
                let title = profileName.trimmingCharacters(in: .whitespaces).isEmpty ? selectedPreset.shortName : profileName
                return vm.settings.llmSelectedModel.isEmpty ? title : "\(title) · \(vm.settings.llmSelectedModel)"
            }
        }()

        return VStack(spacing: 18) {
            VStack(spacing: 8) {
                HippoMascotView(pose: .reading, size: 74)
                Text(flow: "Hippo ist startklar!")
                    .flowFont(size: 22, weight: .bold)
                Text(flow: "Alle gewählten Einstellungen werden jetzt übernommen und lassen sich jederzeit in den Einstellungen anpassen.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }

            FlowGroup("Übersicht") {
                summaryRow("Sprache & Design", "\(vm.settings.interfaceLanguage.displayName.flowLocalized) · \(vm.settings.appearance.accent.germanName.flowLocalized)", ok: true)
                summaryRow("Suchmodell", modelInstalled ? modelName : "\(modelName) – \("noch nicht geladen".flowLocalized)", ok: modelInstalled)
                summaryRow("RAG-Store", vm.settings.ragStoreEngine.displayName.flowLocalized, ok: true)
                summaryRow("Indizes", indexParts.joined(separator: " · "), ok: true)
                summaryRow("Nachsortierung", rerankLabel, ok: true)
                summaryRow("KI-Antworten", llmLabel, ok: true)
                summaryRow("Energiemodus", (HippoEnergyMode.from(vm.settings) ?? vm.settings.energyMode).displayName.flowLocalized, ok: true)
                if !selectedImportFolders.isEmpty {
                    summaryRow("Import nach Start", selectedImportFolders.map(\.lastPathComponent).joined(separator: ", "), ok: true)
                }
            }
        }
    }

    private func summaryRow(_ label: String, _ value: String, ok: Bool) -> some View {
        HStack(spacing: 10) {
            Text(flow: label)
                .flowFont(.callout, weight: .medium)
            Spacer(minLength: 12)
            Text(value)
                .flowFont(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: ok ? "checkmark.circle.fill" : "info.circle")
                .foregroundStyle(ok ? Theme.success : Theme.warning)
                .font(.system(size: 12.5))
        }
        .padding(FlowMetrics.rowInsets)
    }

    // MARK: - Footer & Actions

    private var footer: some View {
        HStack {
            if currentStep != .basics {
                Button {
                    if let prev = Step(rawValue: currentStep.rawValue - 1) {
                        withAnimation(Theme.quick) { currentStep = prev }
                    }
                } label: {
                    Label("Zurück", systemImage: "chevron.left")
                }
                .buttonStyle(.flowCompact)
            } else {
                Button {
                    skipSetup()
                } label: {
                    Text(flow: "Später einrichten")
                }
                .buttonStyle(.flowQuiet)
            }

            Spacer()

            if currentStep != .finish {
                Button {
                    if currentStep == .llm { applyLLMChoice() }
                    if let next = Step(rawValue: currentStep.rawValue + 1) {
                        withAnimation(Theme.quick) { currentStep = next }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(flow: "Weiter")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .frame(minWidth: 96)
                }
                .buttonStyle(.flowPrimary)
            } else {
                Button {
                    finishSetup()
                } label: {
                    Label("Hippo starten", systemImage: "checkmark")
                        .frame(minWidth: 140)
                }
                .buttonStyle(.flowPrimary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func skipSetup() {
        vm.completeOnboarding()
    }

    private func finishSetup() {
        applySetupModel()
        applyMultimodalChoice(multimodalChoice)
        applyRerankChoice(rerankChoice)
        applyLLMChoice()

        let pendingImport = selectedImportFolders
        let shouldBuildGraph = buildGraphOnFinish && !vm.graphStats.isBuilt && !vm.documents.isEmpty
        let shouldBuildTree = buildTreeOnFinish && !vm.treeStats.isBuilt && !vm.documents.isEmpty
        let shouldBuildTrigram = buildTrigramOnFinish && !vm.hasTrigramIndex && !vm.documents.isEmpty

        vm.completeOnboarding()

        if shouldBuildGraph { vm.buildGraphStore(scopedOnly: false) }
        if shouldBuildTree { vm.buildTreeStore(scopedOnly: false) }
        if shouldBuildTrigram { vm.buildTrigramIndex() }
        if !pendingImport.isEmpty { vm.beginImport(pendingImport) }
    }

    private func chooseCustomStorageDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Verwenden".flowLocalized
        if panel.runModal() == .OK, let url = panel.url {
            vm.settings.customStorageDirectory = url.path
        }
    }

    private func pickImportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Auswählen".flowLocalized
        if panel.runModal() == .OK {
            for url in panel.urls where !selectedImportFolders.contains(url) {
                selectedImportFolders.append(url)
            }
        }
    }
}
