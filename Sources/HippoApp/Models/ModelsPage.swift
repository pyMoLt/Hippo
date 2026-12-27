import AppKit
import FlowUI
import HippoCore
import SwiftUI

/// Settings → Models: the active model per role, the switch notice with re-indexing, and the catalogue of every
/// tested model (search, role and modality filters, sorting by accuracy or usefulness, favourites, downloads).
struct ModelsPage: View {
    @Bindable var vm: AppViewModel
    @State private var search = ""
    @State private var role: ModelRole = .embedding
    @State private var modality: ModalityFilter = .all
    @State private var runtimeFilter: RuntimeFilter = .all
    @State private var sort: CatalogSort = .accuracy
    @State private var chunkCount = 0
    @State private var showAddCustomModelSheet = false
    @State private var hfTokenInput = ""
    @Environment(\.flowTheme) private var theme

    private var center: ModelCenter { vm.models }
    /// Every control in the "Active models" column has this width, so the column lines up.
    private var roleWidth: CGFloat { 168 * theme.textScale }

    var body: some View {
        SettingsFlowPage(page: .models) {
            if center.needsReindex || center.rebuild != nil {
                switchNotice
            }
            searchMode
            activeModels
            catalogue
            if !center.retiredSpaces.isEmpty {
                oldIndexes
            }
            FlowGroup {
                FlowRow("Auf diesem Mac testen", caption: "Tempo und Trefferqualität der geladenen Modelle auf deiner Bibliothek", systemImage: "flask") {
                    Button("Zum Labor") { vm.settingsPage = .lab }.buttonStyle(.flowCompact)
                }
            }
            FlowAdvancedSection("Erweitert", subtitle: "Engine je Energiemodus, Hugging-Face-Token, Matryoshka, eigene Modelle & Speicherort") {
                FlowGroup(
                    "Vektorgröße (Matryoshka)",
                    footer: "Verkürzt Vektoren ohne Neuindizierung bei MRL-fähigen Modellen (z. B. EmbeddingGemma 2) für geringeren RAM-Bedarf."
                ) {
                    FlowRow("Dimension", caption: "Gilt bei MRL-Modellen für Suche und Index", systemImage: "ruler") {
                        FlowPicker(
                            selection: $vm.settings.embeddingDimension,
                            options: MatryoshkaDimension.allCases.map { FlowOption($0, $0.displayName) },
                            width: 240
                        )
                    }
                }

                FlowGroup(
                    "Eigene Hugging-Face-Modelle",
                    footer: "Trage beliebige GGUF-Embedding- oder Reranker-Modelle von Hugging Face ein. Sie erscheinen anschließend direkt im Katalog und lassen sich per 1-Klick laden."
                ) {
                    if vm.settings.customCatalogModels.isEmpty {
                        FlowRow("Noch keine eigenen Modelle", caption: "z. B. ein eigenes GGUF-Repository auf Hugging Face", systemImage: "plus.square.dashed") {
                            Button("Modell hinzufügen …") { showAddCustomModelSheet = true }
                                .buttonStyle(.flowCompact)
                        }
                    } else {
                        ForEach(vm.settings.customCatalogModels) { custom in
                            FlowRow(
                                custom.name,
                                caption: "\(custom.role == .reranker ? "Reranker".flowLocalized : "Embedding".flowLocalized) · \(custom.files.first?.repo ?? "") · \(custom.dimension > 0 ? "\(custom.dimension)D" : custom.pooling.rawValue)",
                                systemImage: custom.role == .reranker ? "arrow.up.arrow.down" : "cube.box"
                            ) {
                                Button("Entfernen", role: .destructive) { center.removeCustomModel(custom) }
                                    .buttonStyle(.flowCompact)
                                    .disabled(custom.id == center.activeEmbeddingID || custom.id == center.rebuild?.modelID)
                            }
                        }
                        FlowRow("Weiteres Hugging-Face-Modell", caption: "Erscheint sofort im Katalog oben", systemImage: "plus.circle") {
                            Button("Modell hinzufügen …") { showAddCustomModelSheet = true }
                                .buttonStyle(.flowCompact)
                        }
                    }
                }

                FlowGroup(
                    "Engine je Energiemodus",
                    footer: "Standard wählt je Modus automatisch die im Labor schnellste bzw. sparsamste Engine (Core ML/ANE für Anfragen & Energiesparen, llama.cpp/Dual GPU+ANE für Indizierung). Nur bei Bedarf umstellen."
                ) {
                    FlowRow("Energiesparen", caption: "Akku & leiser Betrieb", systemImage: "leaf.fill") {
                        FlowPicker(selection: $vm.settings.engineForSaverMode, options: engineOptions(includeDual: false), width: 240)
                    }
                    FlowRow("Ausgewogen", caption: "Alltagsbetrieb", systemImage: "gauge.with.dots.needle.50percent") {
                        FlowPicker(selection: $vm.settings.engineForBalancedMode, options: engineOptions(includeDual: false), width: 240)
                    }
                    FlowRow("Maximal", caption: "Volles Tempo am Netzteil", systemImage: "hare.fill") {
                        FlowPicker(selection: $vm.settings.engineForMaximumMode, options: engineOptions(includeDual: true), width: 240)
                    }
                    Toggle(isOn: $vm.settings.unloadBeforeSwitchingModel) {
                        FlowLabel("Vorheriges Modell vor dem Laden entladen", caption: "Verhindert, dass mehrere Engines oder Modelle gleichzeitig RAM belegen")
                    }
                    Toggle(isOn: $vm.settings.unloadTranscriberImmediately) {
                        FlowLabel("Transkriptionsmodell direkt nach Abschluss entladen", caption: "Lädt Parakeet, Cohere oder Whisper nur während der Audio-Indizierung und gibt RAM sofort wieder frei")
                    }
                    if let loadedID = center.loadedTranscriberID {
                        FlowRow(
                            "Transkription im Speicher",
                            caption: ModelCatalog.model(id: loadedID)?.name ?? loadedID,
                            systemImage: "waveform"
                        ) {
                            Button("Jetzt entladen") { center.unloadTranscriberNow() }
                                .buttonStyle(.flowCompact)
                        }
                    }
                    Toggle(isOn: $vm.settings.unloadTTSImmediately) {
                        FlowLabel("Sprachausgabe-Modell direkt nach Wiedergabe entladen", caption: "Lädt Supertonic, Pocket TTS, Phonon oder MLX-Stimmen nur während der Sprachausgabe und gibt RAM sofort wieder frei")
                    }
                    if let loadedTTS = center.loadedTTSID {
                        FlowRow(
                            "Sprachausgabe im Speicher",
                            caption: ModelCatalog.model(id: loadedTTS)?.name ?? loadedTTS,
                            systemImage: "speaker.wave.2"
                        ) {
                            Button("Jetzt entladen") { center.unloadTTSNow() }
                                .buttonStyle(.flowCompact)
                        }
                    }
                    Toggle(isOn: $vm.settings.allowCoreMLFallbackToLlama) {
                        FlowLabel("Automatischer Fallback auf llama.cpp", caption: "Wenn für das gewählte Modell keine Core-ML-/ANE-Fassung vorliegt")
                    }
                }

                FlowGroup(
                    "Hugging-Face-Token",
                    footer: "Optional – wird nur für geschützte (gated) Modelle wie Phonon 40M Deutsch benötigt. Verschlüsselt gespeichert und nur auf diesem Mac lesbar."
                ) {
                    FlowRow(
                        "Zugriffstoken (Read)",
                        caption: center.hasHFToken
                            ? String(format: "Hinterlegt (%@)".flowLocalized, center.maskedHFToken)
                            : "Nicht hinterlegt – auf huggingface.co/settings/tokens erstellen".flowLocalized,
                        systemImage: "key.fill"
                    ) {
                        HStack(spacing: 6) {
                            SecureField("hf_…", text: $hfTokenInput)
                                .textFieldStyle(.plain)
                                .flowField()
                                .frame(width: 170)
                            Button("Speichern") {
                                center.saveHFToken(hfTokenInput)
                                hfTokenInput = ""
                            }
                            .buttonStyle(.flowCompact)
                            .disabled(hfTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if center.hasHFToken {
                                Button("Entfernen", role: .destructive) {
                                    center.clearHFToken()
                                }
                                .buttonStyle(.flowCompact)
                            }
                        }
                    }
                }

                FlowGroup(
                    "Lokale KI-Server (oMLX · LM Studio · Ollama)",
                    footer: "Gilt nur für lokale Endpunkte (127.0.0.1 / localhost) und lässt sich jederzeit deaktivieren."
                ) {
                    Toggle(isOn: $vm.settings.autoStartLocalEndpoint) {
                        FlowLabel("Server bei Anfrage automatisch starten", caption: "Startet oMLX, LM Studio oder Ollama bei Bedarf im Hintergrund")
                    }
                    Toggle(isOn: $vm.settings.autoLoadEndpointModel) {
                        FlowLabel("Modell automatisch laden", caption: "Lädt das gewählte KI-Modell vor der Antwort in den Server")
                    }
                    Toggle(isOn: $vm.settings.autoUnloadEndpointModelOnIdle) {
                        FlowLabel("Modell im Leerlauf automatisch entladen", caption: "Gibt Unified Memory nach längerer Pause im Server wieder frei")
                    }
                }

                FlowGroup {
                    FlowRow("Speicherort", caption: ModelStore.catalogDir.deletingLastPathComponent().path, systemImage: "folder") {
                        Button("Im Finder zeigen") {
                            let dir = ModelStore.catalogDir.deletingLastPathComponent()
                            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([dir])
                        }
                        .buttonStyle(.flowCompact)
                    }
                    FlowRow("Belegt", caption: "Alle geladenen Modelle zusammen", systemImage: "internaldrive") {
                        Text(verbatim: Self.size(ModelCatalog.all.reduce(Int64(0)) { $0 + ModelStore.bytesOnDisk($1) }))
                            .flowFont(.callout, monospacedDigit: true)
                    }
                }
            }
        }
        .task {
            await center.refresh()
            chunkCount = await center.libraryChunkCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let msg = note.object as? String else { return }
            if msg.hasPrefix("models-add-custom") {
                showAddCustomModelSheet = !msg.contains("close")
            } else if msg.hasPrefix("models-role ") {
                let target = String(msg.dropFirst("models-role ".count)).trimmingCharacters(in: .whitespaces)
                switch target {
                case "reranker": role = .reranker
                case "transcription": role = .transcription
                case "tts": role = .tts
                default: role = .embedding
                }
            }
        }
        .sheet(isPresented: $showAddCustomModelSheet) {
            CustomHFModelSheet { descriptor in
                center.addCustomModel(descriptor)
            }
            .flowThemed(vm.settings.appearance)
        }
    }

    // MARK: Switch notice

    private var switchNotice: some View {
        let target = ModelCatalog.model(id: center.rebuild?.modelID ?? center.selectedEmbeddingID)
        let active = ModelCatalog.model(id: center.activeEmbeddingID)
        return FlowBlock {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .flowFont(size: 20, weight: .semibold)
                    .foregroundStyle(FlowTheme.cautionText)
                VStack(alignment: .leading, spacing: 4) {
                    Text(flow: "Modell gewechselt – Index muss neu angelegt werden").flowFont(.headline)
                    Text(verbatim: String(format: "%@ berechnet die Vektoren für %@ Abschnitte neu. Bis dahin sucht Hippo weiter mit %@.".flowLocalized,
                                          target?.name ?? "–", chunkCount.formatted(), active?.name ?? "–"))
                        .flowFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                noticeAction(target)
            }
            if let rebuild = center.rebuild {
                if let error = rebuild.error {
                    FlowNote(error, systemImage: "exclamationmark.triangle", tone: .warning)
                } else if let p = rebuild.progress {
                    ProgressView(value: p.fraction)
                    Text(verbatim: String(format: "%@ von %@ Abschnitten · %@ von %@ Abbildungen".flowLocalized,
                                          p.chunksDone.formatted(), p.chunksTotal.formatted(), p.figuresDone.formatted(), p.figuresTotal.formatted()))
                        .flowFont(.caption, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private func noticeAction(_ target: ModelDescriptor?) -> some View {
        if let rebuild = center.rebuild {
            if rebuild.error != nil {
                Button("Schließen") { center.dismissRebuildError() }.buttonStyle(.flowCompact)
            } else {
                Button("Pausieren") { center.cancelReindex() }
                    .buttonStyle(.flowCompact)
                    .help("Fertige Vektoren bleiben erhalten; beim nächsten Start geht es dort weiter.")
            }
        } else if let target, let dl = center.downloads[target.id] {
            HStack(spacing: 8) {
                ProgressView(value: dl.fraction).frame(width: 110)
                Text(flow: dl.phase == .verifying ? "Prüfe …" : "Lädt …").flowFont(.caption).foregroundStyle(.secondary)
            }
        } else if let target, !center.isInstalled(target.id) {
            Button { center.download(target) } label: {
                Text(verbatim: String(format: "Laden · %@".flowLocalized, Self.size(Int64(target.downloadSizeMB) << 20)))
            }
            .buttonStyle(.flowPrimary)
        } else {
            HStack(spacing: 8) {
                Button("Zurück") { vm.settings.embeddingModelID = nil }.buttonStyle(.flowCompact)
                Button("Jetzt neu indizieren") { center.startReindex() }.buttonStyle(.flowPrimary)
            }
        }
    }

    // MARK: Search mode

    enum SearchMode: Hashable { case textOnly, textAndImages, all }

    /// What gets indexed: text only, text + images, or text + images + recordings (transcripts).
    private var searchMode: some View {
        let mode = Binding<SearchMode>(
            get: {
                if !vm.settings.imageVectorsEnabled { return .textOnly }
                return vm.settings.directAudioEmbeddingsEnabled ? .all : .textAndImages
            },
            set: { m in
                switch m {
                case .textOnly:
                    vm.settings.imageVectorsEnabled = false
                    vm.settings.directAudioEmbeddingsEnabled = false
                case .textAndImages:
                    vm.settings.imageVectorsEnabled = true
                    vm.settings.directAudioEmbeddingsEnabled = false
                case .all:
                    vm.settings.imageVectorsEnabled = true
                    vm.settings.directAudioEmbeddingsEnabled = true
                }
            }
        )
        let footerText: String = {
            switch mode.wrappedValue {
            case .textOnly:
                return "Abbildungen werden über ihre Beschriftung gefunden (kein Bildmodell nötig). Vorlesungsaufnahmen werden immer transkribiert und als Text durchsuchbar."
            case .textAndImages:
                return "Zusätzlich Bildvektoren für Abbildungen und Folien. Vorlesungsaufnahmen werden immer transkribiert und als Text durchsuchbar."
            case .all:
                return "Zusätzlich Bildvektoren und direktes Audio-Signal neben dem Transkript. Vorlesungsaufnahmen werden immer transkribiert und als Text durchsuchbar."
            }
        }()
        return FlowGroup("Suchumfang", footer: footerText) {
            FlowModeStrip(selection: mode, choices: [
                FlowChoice(.textOnly, "Nur Text", caption: "Abbildungen über Beschriftung, kein Bildmodell", symbol: "text.alignleft"),
                FlowChoice(.textAndImages, "Text + Bilder", caption: "Zusätzlich Bildvektoren für Abbildungen und Folien", symbol: "photo.on.rectangle"),
                FlowChoice(.all, "Text, Bild & Audio", caption: "Plus direktes Audio-Signal neben dem Transkript", symbol: "waveform.and.magnifyingglass"),
            ])
        }
    }

    // MARK: Active models

    private var activeModels: some View {
        FlowGroup("Aktive Modelle", footer: "Qualitätsstandard (Text + Bild): Nemotron 3.5 Embed 1B · Tempo-Standard: EmbeddingGemma 2 · Transkription: Parakeet Ultra (Core ML · Tempo) & Cohere Transcribe 2 (Qualität) oder eingebautes Apple SpeechAnalyzer.") {
            FlowRow("Textsuche", caption: "Findet Abschnitte und Abbildungen zu deiner Frage", systemImage: "text.magnifyingglass") {
                roleMenu(current: ModelCatalog.model(id: center.selectedEmbeddingID),
                         candidates: ModelCatalog.embeddings.filter(\.availability.isAvailable)) { center.useForTextSearch($0) }
            }
            FlowRow("Bilder", caption: "Vektoren für Abbildungen, Folien und Bildsuche", systemImage: "photo") {
                imageRoleMenu
            }
            FlowRow("Nachsortierung", caption: "Ordnet die besten Treffer neu (langsamer, oft genauer)", systemImage: "arrow.up.arrow.down") {
                rerankMenu
            }
            FlowRow("Antworten", caption: "KI-Server für zitierte Antworten", systemImage: "sparkles") {
                Button { vm.settingsPage = .answers } label: {
                    Text(verbatim: vm.settings.activeLLMProfile?.name ?? "Einstellen".flowLocalized)
                        .truncationMode(.middle)
                        .frame(width: roleWidth)
                }
                .buttonStyle(.flowCompact)
            }
            FlowRow("Transkription", caption: "Vorlesungsaufnahmen lokal als Text mit Zeitstempeln", systemImage: "waveform") {
                transcriptionMenu
            }
            FlowRow("Sprachausgabe (TTS)", caption: "Lokale Stimmen für 2-Sprecher-Podcasts & Vorlesen", systemImage: "speaker.wave.2") {
                ttsMenu
            }
        }
    }

    private var imageRoleMenu: some View {
        let current = center.imageModelID.flatMap(ModelCatalog.model(id:))
        let autoLabel: String = {
            if let textModel = ModelCatalog.model(id: center.selectedEmbeddingID), textModel.hasVisionEncoder {
                return "Wie Textsuche".flowLocalized
            }
            return "EmbeddingGemma 2"
        }()
        return Menu {
            MenuChoice("\("Automatisch".flowLocalized) (\(autoLabel))", isOn: current == nil) { center.useForImages(nil) }
            Divider()
            ForEach(ModelCatalog.usableImageModels) { m in
                menuItem(m, current: current) { center.useForImages($0) }
            }
        } label: {
            Text(verbatim: current?.name ?? autoLabel).lineLimit(1).truncationMode(.middle).frame(width: roleWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.flowCompact)
        .fixedSize()
    }

    private var transcriptionMenu: some View {
        let current = ModelCatalog.model(id: center.transcriptionModelID)
        return Menu {
            ForEach(ModelCatalog.usableTranscribers) { m in
                menuItem(m, current: current) { center.useForTranscription($0) }
            }
        } label: {
            Text(verbatim: current?.name ?? "Apple SpeechAnalyzer").lineLimit(1).truncationMode(.middle).frame(width: roleWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.flowCompact)
        .fixedSize()
    }

    private var ttsMenu: some View {
        let current = ModelCatalog.model(id: center.ttsModelID)
        return Menu {
            ForEach(ModelCatalog.usableTTSModels.filter(\.availability.isAvailable)) { m in
                menuItem(m, current: current) { center.useForTTS($0) }
            }
        } label: {
            Text(flow: current?.name ?? "Apple Systemstimmen").lineLimit(1).truncationMode(.middle).frame(width: roleWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.flowCompact)
        .fixedSize()
    }

    /// A role that cannot be changed yet: same shape and width as the menus above, dimmed.
    private func fixedRole(_ text: String, systemImage: String?) -> some View {
        Button {} label: {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage) }
                Text(verbatim: text)
            }
            .frame(width: roleWidth)
        }
        .buttonStyle(.flowCompact)
        .disabled(true)
    }

    private func roleMenu(current: ModelDescriptor?, candidates: [ModelDescriptor],
                          choose: @escaping (ModelDescriptor) -> Void) -> some View {
        Menu {
            let favorites = candidates.filter { center.isFavorite($0.id) }
            if !favorites.isEmpty {
                Section("Favoriten") { ForEach(favorites) { menuItem($0, current: current, choose: choose) } }
            }
            Section("Alle") {
                ForEach(candidates.filter { !center.isFavorite($0.id) }) { menuItem($0, current: current, choose: choose) }
            }
        } label: {
            Text(verbatim: current?.name ?? "–").lineLimit(1).truncationMode(.middle).frame(width: roleWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.flowCompact)
        .fixedSize()
    }

    private func menuItem(_ m: ModelDescriptor, current: ModelDescriptor?, choose: @escaping (ModelDescriptor) -> Void) -> some View {
        let suffix = center.isInstalled(m.id) ? "" : " · " + Self.size(Int64(m.downloadSizeMB) << 20)
        let stars = m.isOwn ? "" : String(repeating: "★", count: m.accuracyStars) + " "
        return MenuChoice(stars + m.name.flowLocalized + suffix, isOn: m.id == current?.id) { choose(m) }
    }

    private var rerankMenu: some View {
        let usable = ModelCatalog.usableRerankers
        let current = center.rerankerID.flatMap(ModelCatalog.model(id:))
        return Menu {
            MenuChoice("Aus".flowLocalized, isOn: current == nil) { center.disableReranker() }
            Divider()
            ForEach(usable) { m in menuItem(m, current: current) { center.useAsReranker($0) } }
        } label: {
            Text(verbatim: current?.name ?? "Aus".flowLocalized).lineLimit(1).truncationMode(.middle).frame(width: roleWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.flowCompact)
        .fixedSize()
    }

    // MARK: Catalogue

    enum ModalityFilter: Hashable { case all, text, image, audio, video }
    enum RuntimeFilter: Hashable { case all, llamaGGUF, coreML, mlx }
    enum CatalogSort: Hashable { case accuracy, usefulness, speed, size }

    private func engineOptions(includeDual: Bool) -> [FlowOption<EnergyEnginePreference>] {
        var opts: [FlowOption<EnergyEnginePreference>] = [
            FlowOption(.automatic, "Standard", systemImage: "sparkles"),
            FlowOption(.coreML, "Core ML · ANE", systemImage: "cpu"),
            FlowOption(.llamaMetal, "llama.cpp · Metal", systemImage: "bolt"),
            FlowOption(.mlxSwift, "MLX", systemImage: "memorychip"),
        ]
        if includeDual {
            opts.insert(FlowOption(.dualGPUAndANE, "Dual (GPU + ANE)", systemImage: "bolt.horizontal.fill"), at: 1)
        }
        return opts
    }

    private var filteredModels: [ModelDescriptor] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let base: [ModelDescriptor]
        switch role {
        case .embedding: base = ModelCatalog.embeddings
        case .reranker: base = ModelCatalog.rerankers
        case .transcription: base = ModelCatalog.transcribers
        case .tts: base = ModelCatalog.ttsModels
        }
        let filtered = base.filter { m in
            let matchesQuery = query.isEmpty || m.name.lowercased().contains(query) || m.vendor.lowercased().contains(query)
                || m.license.lowercased().contains(query) || m.runtime.displayName.lowercased().contains(query)
            let matchesModality: Bool
            switch modality {
            case .all: matchesModality = true
            case .text: matchesModality = m.modalities.contains(.text)
            case .image: matchesModality = m.modalities.contains(.image)
            case .audio: matchesModality = m.modalities.contains(.audio)
            case .video: matchesModality = m.modalities.contains(.video)
            }
            let matchesRuntime: Bool
            switch runtimeFilter {
            case .all: matchesRuntime = true
            case .llamaGGUF: matchesRuntime = m.runtime == .llamaGGUF
            case .coreML: matchesRuntime = m.runtime == .coreML
            case .mlx: matchesRuntime = m.runtime == .mlx
            }
            return matchesQuery && matchesModality && matchesRuntime
        }
        func key(_ m: ModelDescriptor) -> (Int, Int, Double) {
            let available = m.availability.isAvailable ? 0 : 1
            let favorite = center.isFavorite(m.id) ? 0 : 1
            switch sort {
            case .accuracy: return (available, favorite, -m.labScore)
            case .usefulness: return (available, favorite, -ModelCatalog.usefulness(m))
            case .speed: return (available, favorite, -Double(m.speed.rawValue) - Double(m.accuracyStars) / 10)
            case .size: return (available, favorite, Double(m.downloadSizeMB))
            }
        }
        return filtered.sorted { key($0) < key($1) }
    }

    private var catalogue: some View {
        FlowGroup("Modellkatalog", footer: "Genauigkeit, Tempo und Speicher sind gerundete Stufen aus Hippos Labor (Textsuche auf einer echten Bibliothek, M5 Pro). Auf anderen Macs ist das Tempo anders, die Reihenfolge bleibt.", grouped: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    FlowPillBar(selection: $role, options: [
                        FlowOption(.embedding, "Text & Bild", systemImage: "text.magnifyingglass"),
                        FlowOption(.reranker, "Nachsortierung", systemImage: "arrow.up.arrow.down"),
                        FlowOption(.transcription, "Transkription", systemImage: "waveform"),
                        FlowOption(.tts, "Sprachausgabe", systemImage: "speaker.wave.2"),
                    ])
                    Spacer(minLength: 8)
                    FlowSearchField(text: $search, prompt: "Modell, Hersteller, Lizenz")
                        .frame(maxWidth: 240)
                }
                HStack(spacing: 8) {
                    FlowFilterChip(title: "Modalität", selection: $modality, options: [
                        FlowOption(.all, "Alle"), FlowOption(.text, "Text", systemImage: "text.alignleft"),
                        FlowOption(.image, "Bild", systemImage: "photo"), FlowOption(.audio, "Audio", systemImage: "waveform"),
                        FlowOption(.video, "Video", systemImage: "film"),
                    ], defaultValue: .all)
                    FlowFilterChip(title: "Engine", selection: $runtimeFilter, options: [
                        FlowOption(.all, "Alle"),
                        FlowOption(.llamaGGUF, "Metal (GGUF)", systemImage: "bolt"),
                        FlowOption(.coreML, "Core ML · ANE", systemImage: "cpu"),
                        FlowOption(.mlx, "MLX", systemImage: "memorychip"),
                    ], defaultValue: .all)
                    Spacer(minLength: 8)
                    Text(flow: "Sortieren").flowFont(.caption).foregroundStyle(.secondary)
                    FlowSegmented(selection: $sort, options: [
                        FlowOption(.accuracy, "Genauigkeit"), FlowOption(.usefulness, "Nutzen"),
                        FlowOption(.speed, "Tempo"), FlowOption(.size, "Größe"),
                    ], compact: true, width: nil)
                }
                let models = filteredModels
                if models.isEmpty {
                    FlowBrowseEmptyState { search = ""; modality = .all; runtimeFilter = .all }
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(models) { m in
                            ModelCatalogCard(model: m, center: center)
                        }
                    }
                }
            }
        }
    }

    // MARK: Old indexes

    private var oldIndexes: some View {
        FlowGroup("Ältere Indizes", footer: "Ein älterer Index wird nicht mehr durchsucht. Löschen gibt seinen Platz in der Datenbank frei; zurückwechseln geht dann nur mit Neuindizieren.") {
            ForEach(center.retiredSpaces) { space in
                FlowRow(ModelCatalog.model(id: space.modelID)?.name ?? space.modelID,
                        caption: "%@ Dimensionen · %@".localizedText("\(space.dimension)", "\(space.status == .building ? "unvollständig".flowLocalized : "nicht aktiv".flowLocalized)"),
                        systemImage: "archivebox") {
                    Button("Löschen", role: .destructive) { center.deleteSpace(space) }
                        .buttonStyle(.flowCompact)
                }
            }
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Card

/// One catalogue model: stylised tiers (no raw numbers), modalities, licence verbatim, actions.
struct ModelCatalogCard: View {
    let model: ModelDescriptor
    let center: ModelCenter
    @State private var confirmDelete = false
    @Environment(\.flowTheme) private var theme

    private var installed: Bool { center.isInstalled(model.id) }
    private var isTextModel: Bool { model.id == center.selectedEmbeddingID }
    private var isActiveIndex: Bool { model.id == center.activeEmbeddingID }
    private var isReranker: Bool { model.id == center.rerankerID }
    private var isTranscriber: Bool { model.role == .transcription && model.id == center.transcriptionModelID }
    private var isTTS: Bool { model.role == .tts && model.id == center.ttsModelID }
    private var recommendation: String? {
        switch model.id {
        case ModelCatalog.Recommended.textSearch: return "Qualitätsstandard"
        case ModelCatalog.Recommended.speedStandard: return "Tempo-Standard"
        case ModelCatalog.Recommended.thoroughReranker: return "Empfohlen für „Gründlich“"
        case ModelCatalog.Recommended.transcriptionFast: return "Tempo-Standard · ANE"
        case ModelCatalog.Recommended.transcriptionQuality: return "Qualitäts-Maximum DE"
        case ModelCatalog.Recommended.transcriptionQualityMLX: return "Qualität · Kompakt"
        case ModelCatalog.Recommended.transcription: return "System-Fallback"
        case ModelCatalog.Recommended.ttsCoreMLFast: return "Podcast-Standard · ANE"
        case ModelCatalog.Recommended.ttsPhononDE: return "Natürlich DE · ANE"
        case ModelCatalog.Recommended.ttsCoreMLQualityDE: return "Schnell DE · Core ML"
        case ModelCatalog.Recommended.ttsMLXQualityDE: return "MLX · DE & EN"
        case "tts-omlx-speech": return "Server-Audio"
        case ModelCatalog.Recommended.tts: return "System-Fallback"
        case "mistral-multimodal-embed-1b": return "Bild-Spezialist"
        case "jina-reranker-v3": return "Schnell · Listenweise"
        default: return nil
        }
    }

    var body: some View {
        FlowBlock(padding: 14) {
            header
            Text(verbatim: model.summary.flowLocalized)
                .flowFont(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            chips
            if case .pending(let reason) = model.availability {
                FlowNote(reason, systemImage: "hourglass", tone: .secondary)
            }
            if let error = center.downloadErrors[model.id] {
                FlowNote(error, systemImage: "exclamationmark.triangle", tone: .warning)
            }
        }
        .opacity(model.availability.isAvailable ? 1 : 0.72)
        .confirmationDialog(String(format: "%@ entfernen?".flowLocalized, model.name), isPresented: $confirmDelete) {
            Button("Entfernen", role: .destructive) { center.delete(model) }
        } message: {
            Text(verbatim: String(format: "Gibt %@ frei. Du kannst es jederzeit wieder laden.".flowLocalized,
                                  ModelsPage.size(ModelStore.bytesOnDisk(model))))
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Button { center.toggleFavorite(model.id) } label: {
                Image(systemName: center.isFavorite(model.id) ? "star.fill" : "star")
                    .foregroundStyle(center.isFavorite(model.id) ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(center.isFavorite(model.id) ? "Aus Favoriten entfernen".flowLocalized : "Als Favorit merken".flowLocalized)
            .accessibilityLabel(center.isFavorite(model.id) ? "Aus Favoriten entfernen".flowLocalized : "Als Favorit merken".flowLocalized)
            VStack(alignment: .leading, spacing: 1) {
                Text(flow: model.name).flowFont(.headline).lineLimit(1)
                Text(verbatim: model.isBuiltIn || model.isOwn
                     ? "\(model.vendor) · \(model.parameters.flowLocalized)"
                     : "\(model.vendor) · \(model.parameters.flowLocalized) \("Parameter".flowLocalized)")
                    .flowFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if installed {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.accentText)
                    .help("Geladen".flowLocalized)
                    .accessibilityLabel("Geladen".flowLocalized)
            }
            if isActiveIndex { Badge(text: "Textsuche", style: .accent) }
            else if isTextModel { Badge(text: "Gewählt", style: .caution) }
            if isReranker { Badge(text: "Nachsortierung", style: .accent) }
            if isTranscriber { Badge(text: "Transkription", style: .accent) }
            if isTTS { Badge(text: "Sprachausgabe", style: .accent) }
            Spacer(minLength: 8)
            action
        }
    }

    @ViewBuilder
    private var action: some View {
        if let dl = center.downloads[model.id] {
            HStack(spacing: 8) {
                ProgressView(value: dl.fraction).frame(width: 110)
                Button("Abbrechen") { center.cancelDownload(model) }.buttonStyle(.flowCompact)
            }
        } else if !model.availability.isAvailable {
            Label("In Prüfung", systemImage: "hourglass")
                .flowFont(.caption, weight: .medium)
                .foregroundStyle(.secondary)
        } else if !model.isSupportedOnCurrentOS, let req = model.minimumMacOSMajor {
            Label(String(format: "Ab macOS %d".flowLocalized, req), systemImage: "macbook")
                .flowFont(.caption, weight: .medium)
                .foregroundStyle(.secondary)
        } else if installed {
            HStack(spacing: 6) {
                if model.role == .embedding, !isTextModel {
                    Button("Für Textsuche nutzen") { center.useForTextSearch(model) }.buttonStyle(.flowCompact)
                } else if model.role == .reranker, !isReranker {
                    Button("Verwenden") { center.useAsReranker(model) }.buttonStyle(.flowCompact)
                } else if model.role == .transcription, !isTranscriber {
                    Button("Verwenden") { center.useForTranscription(model) }.buttonStyle(.flowCompact)
                } else if model.role == .tts, !isTTS {
                    Button("Verwenden") { center.useForTTS(model) }.buttonStyle(.flowCompact)
                }
                if !model.isBuiltIn {
                    Menu {
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Entfernen …", systemImage: "trash") }
                            .disabled(isActiveIndex || isReranker || isTranscriber || isTTS)
                        if !ModelCatalog.isBuiltInCatalogModel(id: model.id) {
                            Divider()
                            Button(role: .destructive) { center.removeCustomModel(model) } label: {
                                Label("Aus Katalog löschen", systemImage: "minus.circle")
                            }
                            .disabled(isActiveIndex || isReranker || isTranscriber || isTTS)
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 18, height: 14)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.flowCompact)
                    .fixedSize()
                    .accessibilityLabel(String(format: "Weitere Aktionen für %@".flowLocalized, model.name))
                }
            }
        } else {
            Button {
                center.download(model)
            } label: {
                Label(String(format: "Laden · %@".flowLocalized, ModelsPage.size(Int64(model.downloadSizeMB) << 20)),
                      systemImage: "arrow.down.circle")
                    // Same width for every size, so the download buttons line up down the list.
                    .frame(minWidth: 150 * theme.textScale)
            }
            .buttonStyle(.flowPrimary)
        }
    }

    private var chips: some View {
        FlowLayout(spacing: 6) {
            if let recommendation {
                Badge(text: recommendation, systemImage: "hand.thumbsup", style: .positive)
            }
            // An own model has no reference test: no stars and no speed for it.
            if !model.isOwn {
                Badge(text: String(repeating: "★", count: model.accuracyStars) + String(repeating: "☆", count: 3 - model.accuracyStars)
                      + " " + "Genauigkeit".flowLocalized, style: model.accuracyStars == 3 ? .accent : .neutral)
            }
            if let werDE = model.werGerman {
                Badge(text: String(format: "DE %.2f %% WER", werDE).replacingOccurrences(of: ".", with: ","),
                      systemImage: "checkmark.seal", style: werDE <= 3.7 ? .positive : .neutral)
            }
            if let werEN = model.werEnglish {
                Badge(text: String(format: "EN %.2f %% WER", werEN).replacingOccurrences(of: ".", with: ","),
                      systemImage: "globe")
            }
            if !model.isOwn { Badge(text: model.speedHint?.flowLocalized ?? model.speed.displayName, systemImage: model.speed.symbol) }
            Badge(text: model.memory.displayName, systemImage: "memorychip")
            ForEach(model.modalities.sorted(), id: \.self) { m in
                Badge(text: m.displayName, systemImage: m.symbol)
            }
            Badge(text: model.runtime.displayName, systemImage: "cpu")
            if let minOS = model.minimumMacOSMajor {
                Badge(text: "macOS \(minOS)+", systemImage: "macbook", style: model.isSupportedOnCurrentOS ? .neutral : .caution)
            }
            if model.requiresHFToken {
                Badge(
                    text: center.hasHFToken ? "HF-Token bereit" : "HF-Token nötig",
                    systemImage: "key.fill",
                    style: center.hasHFToken ? .positive : .caution
                )
            }
            Badge(text: model.commercialUse ? model.license : "\(model.license) · \("nur privat".flowLocalized)",
                  systemImage: "doc.text", style: model.commercialUse ? .neutral : .caution)
            if model.downloadSizeMB > 0 {
                Badge(text: ModelsPage.size(Int64(model.downloadSizeMB) << 20), systemImage: "arrow.down.circle")
            } else if model.isBuiltIn {
                Badge(text: "Ohne Download", systemImage: "checkmark.seal")
            }
        }
    }
}

// MARK: - Custom Hugging Face Model Sheet

private struct CustomHFModelSheet: View {
    let onSave: (ModelDescriptor) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var role: ModelRole = .embedding
    @State private var repo = ""
    @State private var filePath = ""
    @State private var mmprojPath = ""
    @State private var sizeMB = 500
    @State private var dimension = 768
    @State private var contextTokens = 8192
    @State private var pooling: ModelPooling = .mean
    @State private var queryTemplate = "query: {q}"
    @State private var documentTemplate = "passage: {full}"
    @State private var license = "Apache-2.0"

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && repo.trimmingCharacters(in: .whitespacesAndNewlines).contains("/")
            && !filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(
                title: "Eigenes Hugging-Face-Modell",
                subtitle: "GGUF-Embedding oder Cross-Encoder-Reranker zum Katalog hinzufügen",
                symbol: "shippingbox"
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    FlowGroup("Modell & Repository") {
                        FlowRow("Anzeigename", caption: "z. B. Mein Med-Embedder") {
                            TextField("Name", text: $name)
                                .textFieldStyle(.plain)
                                .flowField()
                                .frame(width: 252)
                        }
                        FlowRow("Rolle") {
                            FlowPicker(selection: $role, options: [
                                FlowOption(.embedding, "Text-/Bild-Embedding", systemImage: "text.magnifyingglass"),
                                FlowOption(.reranker, "Nachsortierung (Reranker)", systemImage: "arrow.up.arrow.down"),
                            ], width: 228)
                        }
                        FlowRow("Hugging-Face-Repo", caption: "Format: benutzer/repository") {
                            TextField("org/model-GGUF", text: $repo)
                                .textFieldStyle(.plain)
                                .flowFont(.callout, monospacedDigit: true)
                                .flowField()
                                .frame(width: 252)
                        }
                        FlowRow("GGUF-Dateipfad", caption: "Pfad innerhalb des Repos") {
                            TextField("model-Q8_0.gguf", text: $filePath)
                                .textFieldStyle(.plain)
                                .flowFont(.callout, monospacedDigit: true)
                                .flowField()
                                .frame(width: 252)
                        }
                        if role == .embedding {
                            FlowRow("Vision-Projektor (optional)", caption: "mmproj-*.gguf für Bildsuche") {
                                TextField("optional", text: $mmprojPath)
                                    .textFieldStyle(.plain)
                                    .flowFont(.callout, monospacedDigit: true)
                                    .flowField()
                                    .frame(width: 252)
                            }
                        }
                        FlowRow("Lizenz", caption: "z. B. Apache-2.0, MIT, CC-BY-NC-4.0") {
                            TextField("Apache-2.0", text: $license)
                                .textFieldStyle(.plain)
                                .flowField()
                                .frame(width: 252)
                        }
                    }

                    FlowGroup("Architektur & Vorlagen") {
                        FlowRow("Pooling") {
                            FlowPicker(selection: $pooling, options: role == .reranker ? [
                                FlowOption(.rank, "Rank (/rerank – BGE / Qwen3)"),
                                FlowOption(.meanLinearHead, "Mean + Linear Head (Nemotron)"),
                            ] : [
                                FlowOption(.mean, "Mean (Standard)"),
                                FlowOption(.last, "Last Token (Qwen / Jina)"),
                                FlowOption(.cls, "CLS (BERT / Granite)"),
                            ], width: 228)
                        }
                        if role == .embedding {
                            FlowStepperRow(title: "Vektor-Dimension", valueText: "\(dimension) D", value: $dimension, range: 128...4096, step: 128)
                            FlowRow("Anfrage-Vorlage", caption: "Platzhalter: {q}") {
                                TextField("query: {q}", text: $queryTemplate)
                                    .textFieldStyle(.plain)
                                    .flowFont(.callout, monospacedDigit: true)
                                    .flowField()
                                    .frame(width: 252)
                            }
                            FlowRow("Dokument-Vorlage", caption: "Platzhalter: {full}, {title}, {body}") {
                                TextField("passage: {full}", text: $documentTemplate)
                                    .textFieldStyle(.plain)
                                    .flowFont(.callout, monospacedDigit: true)
                                    .flowField()
                                    .frame(width: 252)
                            }
                        }
                        FlowStepperRow(title: "Kontextlänge", valueText: "\(contextTokens) Token", value: $contextTokens, range: 512...32768, step: 512)
                        FlowStepperRow(title: "Geschätzte Größe", valueText: "\(sizeMB) MB", value: $sizeMB, range: 50...16000, step: 50)
                    }
                }
            }
            .frame(maxHeight: 420)

            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }
                    .buttonStyle(.flow)
                    .keyboardShortcut(.cancelAction)
                Button("Zum Katalog hinzufügen") {
                    save()
                }
                .buttonStyle(.flowPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onChange(of: role) { _, newRole in
            if newRole == .reranker {
                pooling = .rank
            } else if pooling == .rank || pooling == .meanLinearHead {
                pooling = .mean
            }
        }
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFile = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMM = mmprojPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLicense = license.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Eigenes Modell" : license.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = cleanName.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let id = "custom-\(slug.isEmpty ? UUID().uuidString.prefix(8).lowercased() : slug)"

        var files = [ModelFile(repo: cleanRepo, path: cleanFile, sizeMB: max(1, sizeMB))]
        var modalities: [ModelModality] = [.text]
        if role == .embedding && !cleanMM.isEmpty {
            files.append(ModelFile(repo: cleanRepo, path: cleanMM, sizeMB: 500))
            modalities.append(.image)
        }
        let memory: MemoryTier = sizeMB < 1000 ? .small : (sizeMB < 3000 ? .medium : .large)
        let vendor = cleanRepo.split(separator: "/").first.map(String.init) ?? "Hugging Face"
        let descriptor = ModelDescriptor(
            id: id,
            name: cleanName,
            vendor: vendor,
            role: role,
            modalities: modalities,
            parameters: "Eigenes Modell",
            license: cleanLicense,
            commercialUse: !cleanLicense.localizedCaseInsensitiveContains("nc"),
            summary: "Eigenes Hugging-Face-Modell (%@).".localizedText(cleanRepo),
            accuracyStars: 2,
            speed: sizeMB < 800 ? .fast : .medium,
            memory: memory,
            runtime: .llamaGGUF,
            files: files,
            dimension: role == .embedding ? dimension : 0,
            contextTokens: contextTokens,
            pooling: pooling,
            queryTemplate: role == .embedding ? queryTemplate : "",
            documentTemplate: role == .embedding ? documentTemplate : "",
            availability: .available
        )
        onSave(descriptor)
        dismiss()
    }
}
