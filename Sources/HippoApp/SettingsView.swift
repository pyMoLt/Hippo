import SwiftUI
import FlowUI
import AppKit
import HippoCore

/// Settings → AI answers in the Flow layout: concise top controls (provider choice, answers toggle,
/// clean endpoint cards with dropdown presets + Local/Remote + custom names), with task routing,
/// answer tuning, Private Cloud Compute and system prompt neatly folded under "Advanced".
struct AnswersPage: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme
    @State private var subTab: AnswersSubTab = .general
    @State private var selectedProfileModel: String = ""
    @State private var newKwargKey = ""
    @State private var newKwargValue = ""
    @State private var newTemplateName = ""
    @State private var newTemplateSummary = ""
    @State private var newTemplatePrompt = ""
    @State private var showNewTemplateSheet = false

    private enum AnswersSubTab: Hashable { case general, tasks, profiles, templates }
    private enum Who: Hashable { case server, apple, coreAI }

    /// Width of every provider menu, so the column lines up.
    private var menuWidth: CGFloat { 210 * max(1, theme.textScale) }
    private var onDevice: AppleModelStatus { vm.appleStatus() }
    private var coreAIState: CoreAILLMStatus { vm.coreAIStatus() }

    private var who: Binding<Who> {
        Binding(
            get: {
                let id = vm.settings.provider(for: .answers)
                if AnswerProviderID.isCoreAI(id) { return .coreAI }
                if AnswerProviderID.isApple(id) { return .apple }
                return .server
            },
            set: { value in
                switch value {
                case .apple: vm.useAppleForAnswers(AnswerProviderID.appleOnDevice)
                case .coreAI: vm.useCoreAIForAnswers()
                case .server: vm.activateProfile(vm.settings.activeLLMProfileID)
                }
            })
    }

    private var serverCaption: String {
        guard let p = vm.settings.activeLLMProfile else { return "oMLX, LM Studio, Ollama oder eigener Endpunkt".flowLocalized }
        return p.model.isEmpty ? p.displayTitle : "\(p.displayTitle) · \(p.model)"
    }

    private var batchingStatusCaption: String {
        let resolved = LLMWorkScheduler.resolvedConcurrency(for: .create, settings: vm.settings)
        if resolved.limit <= 1 {
            return "Aktiv: Einzel-Stream (1 Anfrage gleichzeitig)".flowLocalized
        }
        return String(format: "Aktiv: bis zu %d parallele Anfragen (Suche bleibt Einzel-Stream)".flowLocalized, resolved.limit)
    }

    private var appleCaption: String {
        onDevice.available
            ? String(format: "Auf diesem Mac, ohne Download · %ld Token Kontext".flowLocalized, onDevice.contextTokens)
            : onDevice.message.flowLocalized
    }

    private var coreAICaption: String {
        coreAIState.available
            ? String(format: "%@ · %ld Token Kontext".flowLocalized, coreAIState.modelName, coreAIState.contextTokens)
            : coreAIState.message.flowLocalized
    }

    var body: some View {
        SettingsFlowPage(page: .answers) {
            FlowPillBar(selection: $subTab, options: [
                FlowOption(.general, "Allgemein", systemImage: "server.rack"),
                FlowOption(.tasks, "Erstellen & Aufgaben", systemImage: "graduationcap"),
                FlowOption(.profiles, "Modellprofile", systemImage: "slider.horizontal.3"),
                FlowOption(.templates, "Vorlagen", systemImage: "doc.text"),
            ])

            switch subTab {
            case .general:
                generalContent
            case .tasks:
                tasksContent
            case .profiles:
                modelProfilesContent
            case .templates:
                templatesContent
            }
        }
        .onAppear {
            if selectedProfileModel.isEmpty {
                selectedProfileModel = vm.settings.llmSelectedModel
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let msg = note.object as? String, msg.hasPrefix("answers-subtab ") else { return }
            let target = String(msg.dropFirst("answers-subtab ".count)).trimmingCharacters(in: .whitespaces)
            switch target {
            case "tasks": subTab = .tasks
            case "profiles": subTab = .profiles
            case "templates": subTab = .templates
            default: subTab = .general
            }
        }
        .sheet(isPresented: $showNewTemplateSheet) {
            newTemplateSheet.flowThemed(vm.settings.appearance)
        }
    }

    @ViewBuilder
    private var generalContent: some View {
            FlowChoiceCards(selection: who, choices: topProviderChoices)
            if who.wrappedValue == .apple {
                FlowNote("Apple Intelligence liest nur Text (keine Abbildungen) und hat ein kleines Kontextfenster: Hippo kürzt die Quellen passend. Für ausführliche Antworten mit Bildern ist ein Server besser.", systemImage: "info.circle")
            } else if who.wrappedValue == .coreAI {
                FlowNote("Experimenteller Core-AI-Anbieter auf der Apple Neural Engine (macOS 27+). Läuft vollständig lokal ohne externen Server und liest Textquellen.", systemImage: "cpu")
            }

            FlowGroup("Antworten") {
                Toggle(isOn: Binding(get: { vm.settings.enableAISynthesis }, set: { vm.setAIEnabled($0) })) {
                    FlowLabel("KI-Antwort zu Suchergebnissen")
                }
                FlowSegmented(selection: $vm.settings.aiSynthesisTrigger, options: [
                    FlowOption(.automatic, "Automatisch"), FlowOption(.onDemand, "Auf Klick"),
                ])
                .flowRow("Erzeugen", caption: "Automatisch bei jeder Suche oder nur auf Klick")
                .disabled(!vm.settings.enableAISynthesis)
                ThinkingRow(value: $vm.settings.enableThinking.optional(), caption: "Gründlicher, aber langsamer; der Gedankengang erscheint einklappbar über der Antwort", width: menuWidth)
                    .disabled(!vm.settings.enableAISynthesis)
                if vm.settings.enableAISynthesis, vm.settings.modelProfile(for: vm.settings.llmSelectedModel).enableThinking != nil {
                    FlowRow("Für dein Modell gilt sein Modellprofil", caption: vm.answerThinking.map { $0 ? "Dort ist Denken an" : "Dort ist Denken aus" } ?? "Dort entscheidet der Server") {
                        Button { selectedProfileModel = vm.settings.llmSelectedModel; subTab = .profiles } label: { Text(flow: "Modellprofil öffnen") }
                            .buttonStyle(.flowCompact)
                    }
                }
            }

            // One card per endpoint, with dropdown preset (oMLX, LM Studio, Ollama, Other OpenAI) + Local/Remote + custom name.
            FlowGroup(
                "Endpunkte",
                footer: "Wähle pro Endpunkt die Vorwahl (oMLX, LM Studio, Ollama oder eigener OpenAI-Endpunkt) sowie Lokal oder Remote. Eigene Namen erscheinen überall in Hippo und im Menüleisten-Menü.",
                grouped: false
            ) {
                ForEach($vm.settings.llmProfiles) { $profile in
                    FlowGroup { ServerProfileRows(vm: vm, profile: $profile) }
                }
                HStack(spacing: 8) {
                    Menu {
                        ForEach(LLMProviderPreset.allCases, id: \.self) { preset in
                            Menu(preset.shortName.flowLocalized) {
                                Button {
                                    vm.addProfile(preset: preset, remote: false)
                                } label: {
                                    Label("Lokal".flowLocalized, systemImage: "desktopcomputer")
                                }
                                Button {
                                    vm.addProfile(preset: preset, remote: true)
                                } label: {
                                    Label("Remote".flowLocalized, systemImage: "network")
                                }
                            }
                        }
                    } label: {
                        Label("Endpunkt hinzufügen".flowLocalized, systemImage: "plus")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.flowCompact)
                    .fixedSize()

                    Spacer()

                    Button { Task { await vm.pingAllProfiles() } } label: {
                        Label("Alle prüfen".flowLocalized, systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(.flowCompact)
                }
            }

            FlowGroup("KI im Reader") {
                Toggle("", isOn: $vm.settings.readerAsksLibrary).labelsHidden().toggleStyle(.switch)
                    .flowRow("Bibliothek bei Bedarf dazunehmen", caption: "Steht etwas nicht im offenen Dokument, sucht die KI selbst in deinen anderen Unterlagen")
                Toggle("", isOn: $vm.settings.readerSuggestsQuestions).labelsHidden().toggleStyle(.switch)
                    .flowRow("Anschlussfragen vorschlagen", caption: "Zwei passende Fragen zum Weiterlesen unter jeder Antwort")
            }

            FlowAdvancedSection("Erweitert", subtitle: "Temperatur, Länge, Bilder, parallele Anfragen, Server-Start, Ersatz-Anbieter, Test & System-Prompt") {
                FlowGroup("Antwortstil", footer: "„Server-Standard“ heißt: Hippo schickt nichts mit, es gilt die Einstellung deines Modellservers. Abbildungen unter den Quellen gehen als Bild mit, wenn das Modell Bilder versteht (etwa Qwen 3.5/3.6). Jedes Bild kostet etwa so viel wie zwei bis drei Textabschnitte.") {
                    FlowStepperRow(title: "Quellen an das Modell", valueText: "\(vm.settings.maxChunksForLLM)",
                                   value: $vm.settings.maxChunksForLLM, range: 1...12)
                    FlowStepperRow(title: "Bilder an das Modell", caption: "0 = keine Bilder",
                                   valueText: "\(vm.settings.maxImagesForLLM)", value: $vm.settings.maxImagesForLLM, range: 0...8)
                    TemperatureRow(value: $vm.settings.llmTemperature.optional(), width: menuWidth)
                    LengthRow(value: $vm.settings.llmMaxTokens.optional(), width: menuWidth)
                    ThinkingReserveRow(tokens: $vm.settings.llmThinkingReserve)
                }

                FlowGroup(
                    "Parallelisierung & Continuous Batching",
                    footer: "Suche („Find“) bleibt für kürzeste Antwortzeit immer ein Einzel-Stream. Lernen („Create“) und Kontext-Veredelung senden mehrere Anfragen gleichzeitig an oMLX / LM Studio (bis ~3–4× schneller) und drosseln bei macOS-Speicherdruck automatisch auf 1."
                ) {
                    FlowRow("Continuous Batching", caption: batchingStatusCaption, systemImage: "square.stack.3d.up") {
                        FlowPicker(selection: $vm.settings.llmBatchingMode, options: LLMBatchingMode.allCases.map {
                            FlowOption($0, $0.displayName)
                        }, width: menuWidth)
                    }
                }

                FlowGroup(
                    "Lokaler Server-Lebenszyklus (oMLX · LM Studio · Ollama)",
                    footer: "Wenn aktiviert, startet Hippo lokale Server (127.0.0.1 / localhost) bei einer Anfrage automatisch, lädt das gewählte Modell und kann es nach Leerlauf wieder entladen. Remote-Endpunkte bleiben unberührt."
                ) {
                    Toggle(isOn: $vm.settings.autoStartLocalEndpoint) {
                        FlowLabel("Server bei Anfrage automatisch starten", caption: "Startet oMLX, LM Studio oder Ollama im Hintergrund, falls nicht aktiv")
                    }
                    Toggle(isOn: $vm.settings.autoLoadEndpointModel) {
                        FlowLabel("Modell vor der Anfrage laden", caption: "Lädt das ausgewählte Modell automatisch in den Speicher des Servers")
                    }
                    Toggle(isOn: $vm.settings.autoUnloadEndpointModelOnIdle) {
                        FlowLabel("Modell nach Leerlauf automatisch entladen", caption: "Entlädt das LLM im lokalen Server (oMLX / LM Studio / Ollama) nach Inaktivität")
                    }
                    if vm.settings.autoUnloadEndpointModelOnIdle {
                        FlowStepperRow(
                            title: "Server-Modell entladen nach",
                            valueText: "\(vm.settings.endpointIdleUnloadMinutes) Min.",
                            value: $vm.settings.endpointIdleUnloadMinutes,
                            range: 1...60
                        )
                    }
                }

                FlowGroup("Ersatz-Anbieter") {
                    FlowRow("Fallback", caption: "Wenn der Anbieter der Antworten nicht antwortet", systemImage: "arrow.uturn.backward") {
                        FlowPicker(selection: $vm.settings.fallbackLLMProfileID, options: fallbackOptions, width: menuWidth)
                    }
                }

                FlowGroup("Testen") {
                    FlowRow("Aktiven Anbieter testen", caption: vm.llmTestMessage, systemImage: "checkmark.message") {
                        HStack(spacing: 6) {
                            Button {
                                Task { await vm.testLLMGeneration() }
                            } label: {
                                if vm.isTestingLLM { ProgressView().controlSize(.small) } else { Text(flow: "Testantwort") }
                            }
                            .buttonStyle(.flowCompact)
                            if AnswerProviderID.isCoreAI(vm.settings.provider(for: .answers)) {
                                Button("Aus Speicher entladen") { vm.unloadActiveModel() }
                                    .buttonStyle(.flowCompact)
                            } else if let active = vm.settings.activeLLMProfile,
                                      !AnswerProviderID.isBuiltIn(vm.settings.provider(for: .answers)),
                                      active.supportsUnload {
                                Button("Aus Speicher entladen") { vm.unloadActiveModel() }
                                    .buttonStyle(.flowCompact)
                                    .disabled(active.model.isEmpty)
                            }
                        }
                    }
                }

                FlowGroup("Apple Private Cloud Compute", footer: "Größeres Kontextfenster (32K) auf Apples Servern. Anfragen mit deinen Quellen verlassen dabei den Mac; Apple speichert sie laut eigener Aussage nicht. Standardmäßig aus.") {
                    Toggle(isOn: $vm.settings.allowPrivateCloudCompute) {
                        FlowLabel("Private Cloud Compute erlauben", caption: vm.appleStatus(privateCloud: true).message)
                    }
                }

                FlowGroup(
                    "Apple Neural Engine (Core AI · Experimentell)",
                    footer: "Führt lokale Core-AI-Sprachmodelle (z. B. Qwen3-4B / Gemma-3-4B als .bundle-Ordner aus coreai-models-zoo) direkt auf der Apple Neural Engine unter macOS 27+ aus. Kein externer Server nötig; standardmäßig aus."
                ) {
                    Toggle(isOn: $vm.settings.allowCoreAILLM) {
                        FlowLabel("Core-AI-Sprachmodell auf Neural Engine aktivieren", caption: coreAIState.message)
                    }
                    if vm.settings.allowCoreAILLM {
                        FlowRow(
                            "Modell-Bundle",
                            caption: vm.settings.coreAILLMModelPath.isEmpty
                                ? "Ordner mit Core-AI-Sprachmodell wählen"
                                : URL(fileURLWithPath: vm.settings.coreAILLMModelPath).lastPathComponent
                        ) {
                            HStack(spacing: 6) {
                                Button("Ordner wählen …") { chooseCoreAIModelFolder() }
                                    .buttonStyle(.flowCompact)
                                if !vm.settings.coreAILLMModelPath.isEmpty {
                                    Button(role: .destructive) { vm.settings.coreAILLMModelPath = "" } label: {
                                        Image(systemName: "xmark")
                                    }
                                    .buttonStyle(.flowQuiet)
                                    .accessibilityLabel("Entfernen")
                                }
                            }
                        }
                    }
                }

                FlowGroup("System-Prompt", footer: "Die KI soll Markdown verwenden und Quellen als [1], [2] zitieren – diese werden in der Antwort anklickbar.") {
                    TextEditor(text: $vm.settings.llmSystemPrompt)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 120)
                        .padding(FlowMetrics.rowInsets)
                    HStack {
                        Spacer()
                        Button("Standard-Prompt wiederherstellen") { vm.settings.llmSystemPrompt = HippoSettings().llmSystemPrompt }
                            .buttonStyle(.flowCompact)
                    }
                    .padding(FlowMetrics.rowInsets)
                }
            }
    }

    // MARK: Sub-tab: Erstellen & Aufgaben

    @ViewBuilder
    private var tasksContent: some View {
        FlowGroup("Erstellen im Tab „Lernen“", footer: "Gilt für Lernblätter, Folien, Infografik, Quiz, Fälle, Karten, Mindmap, Podcast und Lernplan. „Server-Standard“ heißt: Hippo schickt nichts mit, es gilt die Einstellung deines Modellservers.") {
            taskRows(.create)
        }
        FlowAdvancedSection("Hilfsaufgaben", subtitle: "Umformulieren, Bildbeschreibungen und Indizierung") {
            ForEach([AITask.rephrase, .imageDescription, .indexing]) { task in
                FlowGroup(task.displayName, footer: taskCaption(task)) { taskRows(task) }
            }
            FlowNote("Beim Indizieren entstehen oft Tausende kleine Anfragen. Mit Denken dauert das ein Vielfaches.", systemImage: "info.circle")
        }
    }

    @ViewBuilder
    private func taskRows(_ task: AITask) -> some View {
        let parameters = Binding(get: { vm.settings.taskParameters(task) }, set: { vm.settings.setTaskParameters($0, for: task) })
        let isServer = !AnswerProviderID.isBuiltIn(vm.settings.provider(for: task))
        FlowRow("Anbieter", caption: task == .create ? "Wer die Inhalte schreibt" : nil) {
            FlowPicker(selection: providerBinding(task), options: providerOptions(task), width: menuWidth)
        }
        if isServer {
            FlowRow("Modell", caption: "Ein anderes Modell desselben Servers") {
                FlowPicker(selection: parameters.model, options: modelOptions(task, current: parameters.wrappedValue.model), width: menuWidth)
            }
            ThinkingRow(value: parameters.thinking, inherited: "Wie KI-Antworten", caption: task == .create ? "Kann schwierige Themen verbessern, dauert aber deutlich länger" : nil, width: menuWidth)
        }
        LengthRow(value: parameters.maxTokens, inherited: "Automatisch", caption: "Automatisch: so viel, wie die Ausgabe braucht", width: menuWidth)
        if task == .create, isServer, LLMRequestParameters.resolve(vm.settings.routed(for: .create), task: .create, needed: 0).thinking != false {
            ThinkingReserveRow(tokens: $vm.settings.llmThinkingReserve)
        }
        TemperatureRow(value: parameters.temperature, inherited: "Wie KI-Antworten", width: menuWidth)
    }

    private func modelOptions(_ task: AITask, current: String) -> [FlowOption<String>] {
        let id = vm.settings.provider(for: task)
        let usesActiveServer = id.isEmpty || id == vm.settings.activeLLMProfileID
        // Only the active server has been asked for its models.
        var models = usesActiveServer ? (vm.llmPingResult?.models ?? []).filter(\.isChatModel).map(\.id) : []
        if !current.isEmpty, !models.contains(current) { models.append(current) }
        return [FlowOption("", "Wie Endpunkt", systemImage: "equal")] + models.map { FlowOption($0, $0) }
    }

    // MARK: Sub-tab: Modellprofile

    private var knownModelIDs: [String] {
        var ids: [String] = []
        let active = vm.settings.llmSelectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !active.isEmpty { ids.append(active) }
        for p in vm.settings.llmProfiles where !p.model.isEmpty && !ids.contains(p.model) {
            ids.append(p.model)
        }
        for m in (vm.llmPingResult?.models ?? []) where m.isChatModel && !ids.contains(m.id) {
            ids.append(m.id)
        }
        for key in vm.settings.llmModelProfiles.keys.sorted() where !ids.contains(where: { LLMModelProfile.key(for: $0) == key }) {
            ids.append(key)
        }
        return ids
    }

    private var activeProfileTargetModel: String {
        let m = selectedProfileModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return m.isEmpty ? vm.settings.llmSelectedModel : m
    }

    private func profileBinding<T>(
        _ keyPath: WritableKeyPath<LLMModelProfile, T?>,
        default fallback: T
    ) -> Binding<T> {
        let model = activeProfileTargetModel
        return Binding(
            get: { vm.settings.modelProfile(for: model)[keyPath: keyPath] ?? fallback },
            set: { newVal in
                var p = vm.settings.modelProfile(for: model)
                p[keyPath: keyPath] = newVal
                vm.settings.setModelProfile(p, for: model)
            }
        )
    }

    /// Nil is a choice of its own here ("like the general settings" or "not sent").
    private func profileValue<T: Sendable>(_ keyPath: WritableKeyPath<LLMModelProfile, T?>) -> Binding<T?> {
        let model = activeProfileTargetModel
        return Binding(get: { vm.settings.modelProfile(for: model)[keyPath: keyPath] }, set: {
            var profile = vm.settings.modelProfile(for: model)
            profile[keyPath: keyPath] = $0
            vm.settings.setModelProfile(profile, for: model)
        })
    }

    @ViewBuilder
    private var modelProfilesContent: some View {
        let model = activeProfileTargetModel
        let profile = vm.settings.modelProfile(for: model)
        let matchedPreset = LLMModelFamilyPreset.matching(model)

        FlowGroup(
            "Modellprofil",
            footer: "Einstellungen gelten modellbezogen über alle Endpunkte hinweg und auch beim Erstellen. Was du nicht festlegst, entscheidet die allgemeine Einstellung, sonst der Server."
        ) {
            if !knownModelIDs.isEmpty {
                FlowRow("Modell", caption: profile.isEmpty ? "Nutzt allgemeine Einstellungen" : "Eigene Profilwerte aktiv", systemImage: "cpu") {
                    FlowPicker(
                        selection: Binding(
                            get: { activeProfileTargetModel },
                            set: { selectedProfileModel = $0 }
                        ),
                        options: knownModelIDs.map { FlowOption($0, $0) },
                        width: 240
                    )
                }
            } else {
                FlowNote("Noch kein Modell ausgewählt – verbinde zuerst einen Endpunkt unter „Allgemein“.", systemImage: "info.circle")
            }
        }

        if let preset = matchedPreset {
            FlowBlock {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "wand.and.stars")
                        .flowFont(size: 18, weight: .semibold)
                        .foregroundStyle(theme.accentText)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: String(format: "Modellschema erkannt: %@".flowLocalized, preset.name))
                            .flowFont(.headline)
                        Text(flow: preset.summary)
                            .flowFont(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Optimierte Einstellungen laden") {
                        vm.settings.setModelProfile(preset.recommended, for: model)
                        vm.showToast("Empfohlene Werte für \(preset.name) geladen")
                    }
                    .buttonStyle(.flowPrimary)
                }
            }
        }

        if !model.isEmpty {
            FlowGroup("Denken & Sampling") {
                ThinkingRow(value: profileValue(\.enableThinking), inherited: "Wie allgemein", caption: "Für dieses Modell statt der allgemeinen Einstellung", width: menuWidth)
                if let preset = matchedPreset, !preset.effortLevels.isEmpty {
                    FlowRow("Denkstärke (reasoning_effort)") {
                        FlowPicker(
                            selection: profileBinding(\.reasoningEffort, default: ""),
                            options: [FlowOption("", "Standard")] + preset.effortLevels.map { FlowOption($0, $0) },
                            width: 164
                        )
                    }
                }
                Toggle(isOn: profileBinding(\.preserveThinking, default: false)) {
                    FlowLabel("Gedankengang bei Folgefragen behalten", caption: "Sendet chat_template_kwargs.preserve_thinking")
                }
                TemperatureRow(value: profileValue(\.temperature), inherited: "Wie allgemein", width: menuWidth)
                NumberRow(title: "Top-P", caption: "Nur die wahrscheinlichsten Wörter, bis zu diesem Anteil", value: profileValue(\.topP).choice(), start: 0.95, width: menuWidth) { own in
                    FlowSliderRow(title: "Wert", valueText: String(format: "%.2f", own.wrappedValue), value: own, range: 0.05...1, step: 0.05)
                }
                NumberRow(title: "Top-K", caption: "Nur so viele Wörter stehen zur Wahl", value: profileValue(\.topK).choice(), start: 20, width: menuWidth) { own in
                    FlowStepperRow(title: "Wert", valueText: "\(own.wrappedValue)", value: own, range: 1...200, step: 1)
                }
                NumberRow(title: "Min-P", caption: "Lässt unwahrscheinliche Wörter weg", value: profileValue(\.minP).choice(), start: 0.05, width: menuWidth) { own in
                    FlowSliderRow(title: "Wert", valueText: String(format: "%.2f", own.wrappedValue), value: own, range: 0...0.5, step: 0.01)
                }
                LengthRow(value: profileValue(\.maxTokens), inherited: "Wie allgemein", width: menuWidth)
                Toggle(isOn: profileBinding(\.visionEnabled, default: DiscoveredLLMModel.seesImages(model))) {
                    FlowLabel("Bilder an dieses Modell senden", caption: "Abbildungen aus Treffern als Bild mitschicken")
                }
            }

            FlowGroup("Zusatzparameter (chat_template_kwargs)", footer: "Schickt weitere Schalter an den Server, auch solche, die Hippo nicht kennt (z. B. verification = true). Sie haben Vorrang.") {
                ForEach(profile.templateKwargs.keys.sorted(), id: \.self) { key in
                    FlowRow(key, caption: profile.templateKwargs[key]) {
                        Button(role: .destructive) {
                            var p = vm.settings.modelProfile(for: model)
                            p.templateKwargs.removeValue(forKey: key)
                            vm.settings.setModelProfile(p, for: model)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.flowCompact)
                        .accessibilityLabel("Entfernen")
                    }
                }
                HStack(spacing: 8) {
                    TextField("Schlüssel (z. B. verification)", text: $newKwargKey).flowField()
                    TextField("Wert (z. B. true)", text: $newKwargValue).flowField().frame(maxWidth: 140)
                    Button("Hinzufügen") {
                        let k = newKwargKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty else { return }
                        var p = vm.settings.modelProfile(for: model)
                        p.templateKwargs[k] = newKwargValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        vm.settings.setModelProfile(p, for: model)
                        newKwargKey = ""
                        newKwargValue = ""
                    }
                    .buttonStyle(.flowCompact)
                    .disabled(newKwargKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(FlowMetrics.rowInsets)

                if !profile.isEmpty {
                    FlowRow("Modellprofil zurücksetzen") {
                        Button("Zurücksetzen", role: .destructive) {
                            vm.settings.setModelProfile(LLMModelProfile(), for: model)
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
            }
        }
    }

    // MARK: Sub-tab: Vorlagen (Answer Prompt Templates)

    @ViewBuilder
    private var templatesContent: some View {
        FlowGroup(
            "Antwort-Vorlagen",
            footer: "Bestimmt Stil und Struktur aller KI-Antworten in Hippo. Die Quellennummern [1], [2] bleiben immer anklickbar.",
            grouped: false
        ) {
            VStack(spacing: 10) {
                ForEach(vm.settings.allAnswerTemplates) { tpl in
                    let active = vm.settings.activeAnswerTemplateID == tpl.id
                    FlowBlock(padding: 14) {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(flow: tpl.name).flowFont(.headline)
                                    if active { Badge(text: "Aktiv", style: .accent) }
                                }
                                Text(flow: tpl.summary)
                                    .flowFont(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if !tpl.isBuiltIn {
                                Button(role: .destructive) {
                                    vm.settings.customAnswerTemplates.removeAll { $0.id == tpl.id }
                                    if vm.settings.activeAnswerTemplateID == tpl.id {
                                        vm.settings.activeAnswerTemplateID = LLMAnswerTemplate.preciseID
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.flowCompact)
                                .accessibilityLabel("Entfernen")
                            }
                            Button(active ? "Aktiv" : "Verwenden") {
                                vm.settings.activeAnswerTemplateID = tpl.id
                                if tpl.id == LLMAnswerTemplate.preciseID {
                                    vm.settings.llmSystemPrompt = tpl.systemPrompt
                                }
                            }
                            .buttonStyle(active ? .flowCompact : .flowPrimary)
                            .disabled(active)
                        }
                    }
                }
                HStack {
                    Button {
                        newTemplateName = ""
                        newTemplateSummary = ""
                        newTemplatePrompt = vm.settings.resolvedSystemPrompt()
                        showNewTemplateSheet = true
                    } label: {
                        Label("Eigene Vorlage anlegen", systemImage: "plus")
                    }
                    .buttonStyle(.flowCompact)
                    Spacer()
                }
            }
        }
    }

    private var newTemplateSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(flow: "Eigene Antwort-Vorlage").flowFont(.headline, weight: .semibold)
            TextField("Name (z. B. Pharmakologie-Steckbrief)", text: $newTemplateName).flowField()
            TextField("Kurzbeschreibung", text: $newTemplateSummary).flowField()
            TextEditor(text: $newTemplatePrompt)
                .font(.system(size: 12))
                .frame(height: 150)
                .padding(6)
                .flowSurface(RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Spacer()
                Button("Abbrechen") { showNewTemplateSheet = false }.buttonStyle(.flow).keyboardShortcut(.cancelAction)
                Button("Speichern") {
                    let tpl = LLMAnswerTemplate(
                        name: newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines),
                        summary: newTemplateSummary.trimmingCharacters(in: .whitespacesAndNewlines),
                        systemPrompt: newTemplatePrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                        isBuiltIn: false
                    )
                    vm.settings.customAnswerTemplates.append(tpl)
                    vm.settings.activeAnswerTemplateID = tpl.id
                    showNewTemplateSheet = false
                }
                .buttonStyle(.flowPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newTemplatePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    // MARK: Providers

    private func taskCaption(_ task: AITask) -> String {
        switch task {
        case .answers: return task.caption
        case .rephrase: return "Frage für die Suche umformulieren (✨ im Suchfeld) und Suchschritte planen"
        case .create: return task.caption
        case .imageDescription: return "Abbildungen beim Indizieren beschreiben (braucht ein Modell mit Bildern)"
        case .indexing: return "Relationen, Themenbaum-Summaries und Kontext-Veredelung (lokal oder externer API-Endpunkt)"
        }
    }

    private var topProviderChoices: [FlowChoice<Who>] {
        var list = [
            FlowChoice(Who.server, "Endpunkt", caption: serverCaption, symbol: "server.rack"),
            FlowChoice(Who.apple, "Apple Intelligence", caption: appleCaption, symbol: "apple.logo"),
        ]
        if vm.settings.allowCoreAILLM {
            list.append(FlowChoice(Who.coreAI, "Neural Engine", caption: coreAICaption, symbol: "cpu"))
        }
        return list
    }

    private func chooseCoreAIModelFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Core-AI-Sprachmodell-Ordner wählen (mit config.json / .mlpackage)".flowLocalized
        if panel.runModal() == .OK, let url = panel.url {
            vm.settings.coreAILLMModelPath = url.path
        }
    }

    private func providerBinding(_ task: AITask) -> Binding<String> {
        if task == .answers {
            return Binding(
                get: {
                    let id = vm.settings.provider(for: .answers)
                    return AnswerProviderID.isBuiltIn(id) ? id : vm.settings.activeLLMProfileID
                },
                set: { id in
                    if AnswerProviderID.isBuiltIn(id) { vm.useAppleForAnswers(id) } else { vm.activateProfile(id) }
                })
        }
        return Binding(
            get: { vm.settings.taskProviders[task.rawValue] ?? "" },
            set: { vm.settings.taskProviders[task.rawValue] = $0.isEmpty ? nil : $0 })
    }

    private func providerOptions(_ task: AITask) -> [FlowOption<String>] {
        var options: [FlowOption<String>] = []
        if task != .answers { options.append(FlowOption("", "Wie KI-Antworten", systemImage: "equal")) }
        if !task.needsImages {
            options.append(FlowOption(AnswerProviderID.appleOnDevice, "Apple (auf dem Mac)", systemImage: "apple.logo"))
            if vm.settings.allowPrivateCloudCompute {
                options.append(FlowOption(AnswerProviderID.applePrivateCloud, "Private Cloud Compute", systemImage: "icloud"))
            }
            if vm.settings.allowCoreAILLM {
                options.append(FlowOption(AnswerProviderID.coreAINeuralEngine, "Neural Engine (Core AI)", systemImage: "cpu"))
            }
        }
        options += vm.settings.llmProfiles.map { FlowOption($0.id, $0.displayTitle, systemImage: $0.isRemote ? "network" : "desktopcomputer") }
        return options
    }

    private var fallbackOptions: [FlowOption<String>] {
        var opts: [FlowOption<String>] = [
            FlowOption("", "Kein Fallback", systemImage: "minus.circle"),
            FlowOption(AnswerProviderID.appleOnDevice, "Apple (auf dem Mac)", systemImage: "apple.logo"),
        ]
        if vm.settings.allowCoreAILLM {
            opts.append(FlowOption(AnswerProviderID.coreAINeuralEngine, "Neural Engine (Core AI)", systemImage: "cpu"))
        }
        opts += vm.settings.llmProfiles.map { FlowOption($0.id, $0.displayTitle, systemImage: $0.isRemote ? "network" : "desktopcomputer") }
        return opts
    }
}

/// One server endpoint as rows inside the "Endpoints" group: name & status, dropdown preset, Local/Remote, URL, key, model.
private struct ServerProfileRows: View {
    @Bindable var vm: AppViewModel
    @Binding var profile: LLMServerProfile
    @Environment(\.flowTheme) private var theme

    private var ping: LLMPingResult? { vm.profilePings[profile.id] }
    private var answering: Bool {
        !AnswerProviderID.isBuiltIn(vm.settings.provider(for: .answers)) && vm.settings.activeLLMProfileID == profile.id
    }
    private var fieldWidth: CGFloat { 300 * max(1, theme.textScale) }
    private var chatModels: [DiscoveredLLMModel] { (ping?.models ?? []).filter(\.isChatModel) }

    private var divider: some View {
        Divider().opacity(0.45).padding(.leading, FlowMetrics.rowInsets.leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            divider
            FlowRow("Endpunkt-Typ", caption: profile.preset == .customOpenAI ? "Wird unter dem oben vergebenen Namen geführt" : nil) {
                HStack(spacing: 8) {
                    FlowPicker(
                        selection: $profile.preset,
                        options: LLMProviderPreset.allCases.map { FlowOption($0, $0.shortName) },
                        width: 152
                    )
                    FlowSegmented(
                        selection: $profile.isRemote,
                        options: [
                            FlowOption(false, "Lokal".localizedText()),
                            FlowOption(true, "Remote".localizedText()),
                        ],
                        compact: true,
                        width: 140
                    )
                }
            }
            .onChange(of: profile.preset) { oldPreset, preset in
                let oldDefault = oldPreset.defaultProfileName(isRemote: profile.isRemote)
                if profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || profile.name == oldDefault {
                    profile.name = preset.defaultProfileName(isRemote: profile.isRemote)
                }
                guard preset != .customOpenAI, !profile.isRemote else { return }
                profile.endpointURL = preset.defaultEndpointURL
                profile.apiKey = preset.defaultApiKey
            }
            .onChange(of: profile.isRemote) { oldRemote, isRemote in
                let oldDefault = profile.preset.defaultProfileName(isRemote: oldRemote)
                if profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || profile.name == oldDefault {
                    profile.name = profile.preset.defaultProfileName(isRemote: isRemote)
                }
                if !isRemote && profile.preset != .customOpenAI && (profile.endpointURL.isEmpty || profile.endpointURL == oldDefault) {
                    profile.endpointURL = profile.preset.defaultEndpointURL
                    profile.apiKey = profile.preset.defaultApiKey
                }
            }
            divider
            FlowRow("Server-URL") {
                HStack(spacing: 6) {
                    TextField("Server-URL", text: $profile.endpointURL,
                              prompt: Text(verbatim: urlPrompt))
                        .font(.system(size: 12, design: .monospaced))
                        .flowField()
                    if !profile.isRemote && profile.preset != .customOpenAI {
                        Button("Standard") {
                            profile.endpointURL = profile.preset.defaultEndpointURL
                            profile.apiKey = profile.preset.defaultApiKey
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
                .frame(width: fieldWidth)
            }
            divider
            FlowRow("API-Schlüssel", caption: keyCaption) {
                SecureField("API-Schlüssel", text: $profile.usableApiKey)
                    .flowField()
                    .frame(width: fieldWidth)
            }
            divider
            FlowRow("Modell", caption: capabilityCaption) {
                HStack(spacing: 6) {
                    TextField("Modell", text: $profile.model)
                        .font(.system(size: 12, design: .monospaced))
                        .flowField()
                    if !chatModels.isEmpty {
                        Menu {
                            ForEach(chatModels) { m in
                                let marks = (m.likelySeesImages ? " · " + "Versteht Bilder".flowLocalized : "")
                                    + (m.likelyReasons ? " · " + "Denken".flowLocalized : "")
                                MenuChoice(m.displayLabel + marks, isOn: m.id == profile.model) { profile.model = m.id }
                            }
                        } label: {
                            Text(verbatim: "\(chatModels.count)")
                        }
                        .menuStyle(.button)
                        .buttonStyle(.flowCompact)
                        .fixedSize()
                        .help("Modelle des Servers")
                    }
                }
                .frame(width: fieldWidth)
            }
            divider
            FlowStepperRow(
                title: "Parallele Anfragen (Create)",
                caption: profile.isRemote ? "Server im Netz: meist 4–8 gleichzeitig" : "Auf diesem Mac: meist 2–4 gleichzeitig",
                valueText: "\(profile.maxParallelRequests)",
                value: $profile.maxParallelRequests,
                range: 1...8
            )
            if let ping, !ping.ok {
                divider
                HStack {
                    FlowNote(ping.message, systemImage: "exclamationmark.triangle", tone: .warning)
                    if let fix = ping.suggestedEndpointURL {
                        Button(String(format: "Auf %@ umstellen".flowLocalized, fix)) {
                            profile.endpointURL = fix
                            Task { await vm.pingProfile(profile) }
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
                .padding(FlowMetrics.rowInsets)
            }
        }
    }

    private var urlPrompt: String {
        if profile.preset == .customOpenAI {
            return profile.isRemote ? "https://api.example.com/v1" : "http://127.0.0.1:8080/v1"
        }
        return profile.isRemote ? "http://100.x.y.z:8000/v1" : profile.preset.defaultEndpointURL
    }

    private var keyCaption: String? {
        if profile.hasUnreadableKey { return "Auf diesem Mac nicht lesbar – bitte neu eingeben" }
        if profile.hasSecretKey { return "Verschlüsselt, nur auf diesem Mac lesbar" }
        return profile.preset == .ollama ? "Ollama braucht keinen" : nil
    }

    private var capabilityCaption: String? {
        guard !profile.model.isEmpty else { return nil }
        var parts: [String] = []
        if DiscoveredLLMModel.seesImages(profile.model) && !HippoLLMService.isTextOnlyModel(profile.model) {
            parts.append("Versteht Bilder".flowLocalized)
        } else {
            parts.append("Nur Text".flowLocalized)
        }
        if DiscoveredLLMModel.reasons(profile.model) { parts.append("Denken".flowLocalized) }
        return parts.joined(separator: " · ")
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { vm.activateProfile(profile.id) } label: {
                Image(systemName: answering ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(answering ? theme.accentText : .secondary)
            }
            .buttonStyle(.plain)
            .help("Für Antworten verwenden")
            Image(systemName: profile.isRemote ? "network" : "desktopcomputer")
                .foregroundStyle(.secondary)
            TextField("Name des Endpunkts".flowLocalized, text: $profile.name)
                .textFieldStyle(.plain)
                .flowFont(.body, weight: .semibold)
                .frame(maxWidth: 200, alignment: .leading)
            if answering {
                Badge(text: "Aktiv", style: .accent)
            } else if vm.settings.fallbackLLMProfileID == profile.id {
                Badge(text: "Fallback", style: .caution)
            }
            Spacer(minLength: 8)
            Button {
                Task { await vm.pingProfile(profile) }
            } label: {
                HStack(spacing: 5) {
                    if vm.pingingProfiles.contains(profile.id) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(ping == nil ? Color.secondary : (ping!.ok ? Theme.success : Color.red)).frame(width: 7, height: 7)
                    }
                    Text(verbatim: ping?.ok == true ? HippoFormat.duration(ms: ping!.latencyMs) : "Verbinden".flowLocalized)
                }
                .frame(minWidth: 76)
            }
            .buttonStyle(.flowCompact)
            .help(ping?.message ?? "Verbinden & Modelle laden".flowLocalized)
            Button(role: .destructive) { vm.deleteProfile(profile.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.flowQuiet)
                .disabled(vm.settings.llmProfiles.count <= 1)
                .help("Profil löschen")
        }
        .padding(FlowMetrics.rowInsets)
    }
}
