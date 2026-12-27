import HippoCore
import FlowUI
import HippoEmbedders
import SwiftUI

/// Settings → Energy & Performance: sleek single-row energy mode selector, Apple Silicon hardware & RAM profile,
/// concise live status, MacBook Watt cap / Desktop load budget, and granular engine controls under "Advanced".
struct EnergyPage: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme
    @State private var recommendationsApplied = false

    private var hardware: HippoHardwareProfile {
        HippoHardwareProfile.current
    }

    private var resolvedMemoryClass: HardwareMemoryClass {
        vm.settings.resolvedMemoryClass(for: hardware)
    }

    private var availableModes: [HippoEnergyMode] {
        HippoEnergyMode.availableCases(hasInternalBattery: vm.hasInternalBattery)
    }

    private var displayedMode: HippoEnergyMode {
        let raw = HippoEnergyMode.from(vm.settings) ?? vm.settings.energyMode
        if !vm.hasInternalBattery && raw == .auto {
            switch vm.settings.throttlingMode {
            case .ecoSilent: return .saver
            case .balanced: return .balanced
            case .turbo: return .maximum
            }
        }
        return raw
    }

    private var mode: Binding<HippoEnergyMode> {
        Binding(
            get: { displayedMode },
            set: { newMode in
                var s = vm.settings
                newMode.apply(to: &s)
                vm.settings = s
            }
        )
    }

    private var effectiveProfile: EffectiveEnergyProfile {
        PowerManager.shared.effectiveProfile(settings: vm.settings)
    }

    private var powerTelemetry: SystemPowerTelemetry {
        PowerBudgetController.shared.currentTelemetry()
    }

    private var telemetryCaption: String {
        let t = powerTelemetry
        var parts: [String] = []
        if let sys = t.systemLoadWatts {
            parts.append(String(format: "Mac gesamt: %.0f W (inkl. Display & anderer Apps)".flowLocalized, sys))
        }
        if let bat = t.batteryPowerWatts, t.isOnBattery {
            parts.append(String(format: "Akku-Entladung: %.0f W".flowLocalized, bat))
        }
        if parts.isEmpty {
            return "Gemessen ohne Admin-Rechte (Thermik, RAM-Druck & Prozess-Fußabdruck)".flowLocalized
        }
        return parts.joined(separator: " · ")
    }

    private var installedCoreMLModels: [ModelDescriptor] {
        ModelCatalog.all.filter { $0.runtime == .coreML && !$0.isBuiltIn && ModelStore.isInstalled($0) }
    }

    private var coreMLStatusCaption: String {
        let installed = installedCoreMLModels
        if installed.isEmpty {
            return "Keine Core-ML-Modelle geladen – im Tab „Modelle“ nach „Core ML · ANE“ filtern".flowLocalized
        }
        return installed.map(\.name).joined(separator: ", ")
    }

    private var dualGPUCaption: String {
        if !hardware.recommendedDualGPUAndANE(memoryClass: resolvedMemoryClass) {
            return "Im 16-GB-/Base-Profil zum RAM-Schutz automatisch deaktiviert".flowLocalized
        }
        return "Verteilt das Indizieren dynamisch gleichzeitig auf Metal-GPU und Neural Engine (~1,5× schneller)".flowLocalized
    }

    private var statusFooter: String {
        if vm.hasInternalBattery {
            return "Wechselt ereignisbasiert ohne Hintergrund-Polling, sobald du das Netzteil anschließt oder den macOS-Stromsparmodus aktivierst."
        }
        return "Reagiert ereignisbasiert ohne Hintergrund-Polling auf den macOS-Stromsparmodus, Thermik und RAM-Druck."
    }

    private var indexingTuningFooter: String {
        if hardware.hasEfficiencyTier {
            return "Maximal nutzt alle Kerne, große Batches mit Flash Attention und Vorab-Aufbereitung des nächsten Dokuments. Ausgewogen halbiert Worker und Batch-Größe, Energiesparen nutzt 1 Hintergrund-Worker auf Effizienzkernen."
        }
        return "Maximal nutzt alle Kerne, große Batches mit Flash Attention und Vorab-Aufbereitung des nächsten Dokuments. Ausgewogen halbiert Worker und Batch-Größe, Energiesparen nutzt 1 Hintergrund-Worker mit niedriger Priorität."
    }

    private var workerOptions: [FlowOption<Int>] {
        hardware.workerPickerOptions(memoryClass: resolvedMemoryClass).map { count in
            if count == 0 {
                return FlowOption(0, "Standard")
            }
            if count == 1 {
                return FlowOption(1, "1 Worker")
            }
            return FlowOption(count, String(format: "%d Worker".flowLocalized, count))
        }
    }

    private var actionWidth: CGFloat { pickerWidth - 20 }
    private var pickerWidth: CGFloat { 164 * max(1, theme.textScale) }
    private var ramSegmentedWidth: CGFloat { 324 }

    var body: some View {
        SettingsFlowPage(page: .energy) {
            FlowGroup(
                "Energiemodus",
                footer: displayedMode.caption(hasEfficiencyTier: hardware.hasEfficiencyTier, isDesktop: !vm.hasInternalBattery)
            ) {
                FlowModeStrip(
                    selection: mode,
                    choices: availableModes.map { item in
                        FlowChoice(
                            item,
                            item.displayName,
                            caption: item.caption(hasEfficiencyTier: hardware.hasEfficiencyTier, isDesktop: !vm.hasInternalBattery),
                            symbol: item.symbol
                        )
                    }
                )
            }

            if HippoEnergyMode.from(vm.settings) == nil || vm.settings.hasAdvancedEngineOverrides {
                FlowNote("Eigene Werte aktiv (siehe „Erweitert“).", systemImage: "slider.horizontal.3")
            }

            FlowGroup(
                "Hardware & RAM-Profil",
                footer: "Erkennt Chip, Kern-Architektur und Unified Memory automatisch. Macs mit mehr als 64 GB nutzen das 64-GB+-Profil."
            ) {
                FlowRow("Erkannter Mac", caption: hardware.summaryLabel) {
                    Button {
                        applyHardwareRecommendations()
                    } label: {
                        HStack(spacing: 5) {
                            if recommendationsApplied {
                                Image(systemName: "checkmark")
                                    .flowFont(.caption, weight: .semibold)
                            }
                            Text(flow: recommendationsApplied ? "Angewendet" : "Empfehlungen anwenden")
                                .lineLimit(1)
                        }
                        .frame(minWidth: actionWidth)
                    }
                    .buttonStyle(.flowCompact)
                }

                FlowRow(
                    "RAM-Profil",
                    caption: String(format: "Aktiv: %@ · Worker, Batches & MLX-Cache".flowLocalized, resolvedMemoryClass.label)
                ) {
                    FlowSegmented(
                        selection: $vm.settings.hardwareMemoryTier,
                        options: HardwareMemoryTierSetting.allCases.map { FlowOption($0, $0.displayName) },
                        width: ramSegmentedWidth
                    )
                }
            }

            FlowGroup("Status", footer: statusFooter) {
                FlowRow(
                    vm.hasInternalBattery ? "Stromquelle & aktives Profil" : "Aktives Profil",
                    caption: activeProfileMetrics
                ) {
                    HStack(spacing: 6) {
                        if vm.hasInternalBattery {
                            Badge(
                                text: vm.isLowPowerMode ? "Stromsparmodus" : (vm.isOnBattery ? "Akku" : "Netzteil"),
                                style: (vm.isLowPowerMode || vm.isOnBattery) ? .caution : .positive
                            )
                        } else {
                            Badge(
                                text: vm.isLowPowerMode ? "Stromsparmodus" : "Desktop",
                                systemImage: vm.isLowPowerMode ? "leaf.fill" : "desktopcomputer",
                                style: vm.isLowPowerMode ? .caution : .positive
                            )
                        }
                        Badge(text: effectiveProfile.tier.displayName, style: .accent)
                    }
                }
                FlowRow("Arbeitsspeicher", caption: "Physischer Fußabdruck von Hippo (Modelle + Suchindex)") {
                    HStack(spacing: 8) {
                        Text("\(Int(vm.memoryUsageMB)) MB")
                            .flowFont(.callout, monospacedDigit: true)
                            .foregroundStyle(.secondary)
                        Button { vm.unloadSearchMemory() } label: {
                            Text(flow: "Speicher freigeben").frame(width: actionWidth)
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
                FlowRow("System-Telemetrie", caption: telemetryCaption) {
                    let t = powerTelemetry
                    HStack(spacing: 6) {
                        Badge(
                            text: t.thermalDisplayName,
                            systemImage: "thermometer.medium",
                            style: t.thermalState == .nominal ? .positive : .caution
                        )
                        Badge(
                            text: t.vmPressureDisplayName,
                            systemImage: "memorychip",
                            style: t.isUnderMemoryPressure ? .caution : .neutral
                        )
                    }
                }
                Toggle(isOn: $vm.settings.pauseOnLowPowerMode) {
                    FlowLabel("Im Stromsparmodus pausieren", caption: "Indizierung ruht, solange macOS Strom spart")
                }
            }

            if vm.hasInternalBattery {
                FlowGroup(
                    "Wattbegrenzung",
                    footer: "Regelt die durchschnittliche Leistungsaufnahme beim Indizieren über kurze Pausen. Für lokale Sprachmodelle gibt es unter „Erweitert“ eine eigene Grenze."
                ) {
                    FlowRow("Limit auf Akku", caption: "Empfohlen: 15 W – verlängert die Akkulaufzeit unterwegs spürbar", systemImage: "battery.75percent") {
                        FlowPicker(selection: $vm.settings.batteryWattCap, options: [
                            FlowOption(0, "Aus"),
                            FlowOption(10, "10 W"),
                            FlowOption(15, "15 W"),
                            FlowOption(20, "20 W"),
                            FlowOption(30, "30 W"),
                            FlowOption(45, "45 W"),
                        ], width: pickerWidth)
                    }
                    FlowRow("Limit am Netzteil", caption: "Optional für leisen, kühlen Dauerbetrieb", systemImage: "powerplug") {
                        FlowPicker(selection: $vm.settings.acWattCap, options: [
                            FlowOption(0, "Aus"),
                            FlowOption(15, "15 W"),
                            FlowOption(25, "25 W"),
                            FlowOption(35, "35 W"),
                            FlowOption(45, "45 W"),
                        ], width: pickerWidth)
                    }
                }
            } else {
                FlowGroup(
                    "Leistungsbegrenzung",
                    footer: "Auf Desktop-Macs ohne Akku-Telemetrie begrenzt Hippo die Dauerlast beim Indizieren über kurze Pausen. Für lokale Sprachmodelle (inkl. oMLX-GPU-Wattlimit) gibt es unter „Erweitert“ eine eigene Einstellung."
                ) {
                    FlowRow(
                        "Dauerlast beim Indizieren",
                        caption: "Optional für besonders leisen, kühlen Dauerbetrieb auf Desktop-Macs",
                        systemImage: "fan"
                    ) {
                        FlowPicker(
                            selection: $vm.settings.desktopLoadBudget,
                            options: DesktopLoadBudget.allCases.map { FlowOption($0, $0.displayName) },
                            width: pickerWidth
                        )
                    }
                }
            }

            FlowAdvancedSection("Erweitert", subtitle: "Leerlauf-Entladen, Neural Engine (Core ML), Batching, Kontext & Cache") {
                FlowGroup(
                    "Speicher & Leerlauf",
                    footer: "Vision-Projektor, Reranker und Transkription werden unabhängig vom Textmodell schneller entladen, um GPU-Speicher sofort wieder freizugeben."
                ) {
                    FlowSegmented(selection: $vm.settings.idleMemoryMode, options: [
                        FlowOption(.standard, "Geladen lassen"), FlowOption(.aggressiveUnloadOnIdle, "Entladen"),
                    ])
                    .flowRow("Textmodell im Leerlauf")
                    if vm.settings.idleMemoryMode == .aggressiveUnloadOnIdle {
                        FlowStepperRow(
                            title: "Entladen nach",
                            valueText: "\(vm.settings.idleTimeoutMinutes) Min.",
                            value: $vm.settings.idleTimeoutMinutes,
                            range: 1...60
                        )
                    }
                    Toggle(isOn: $vm.settings.unloadBeforeSwitchingModel) {
                        FlowLabel("Vorheriges Modell vor dem Laden entladen", caption: "Entlädt inaktive Engines sofort beim Wechsel, damit RAM nicht anwächst")
                    }
                }

                FlowGroup(
                    "Apple Neural Engine (Core ML)",
                    footer: "Core-ML-Modelle (EmbeddingGemma 2, Jina v5 omni nano, Granite, BGE & Qwen3 Reranker) laufen auf der Neural Engine bei 0 % GPU-Last. Im Max-Modus können GPU und ANE gleichzeitig indizieren."
                ) {
                    Toggle(isOn: $vm.settings.preferNeuralEngine) {
                        FlowLabel("Neural Engine (Core ML) nutzen", caption: coreMLStatusCaption)
                    }
                    Toggle(isOn: $vm.settings.allowDualGPUAndANEInMaxMode) {
                        FlowLabel("Dual GPU + ANE im Max-Modus", caption: dualGPUCaption)
                    }
                    .disabled(!hardware.recommendedDualGPUAndANE(memoryClass: resolvedMemoryClass))
                    Toggle(isOn: $vm.settings.allowCoreMLFallbackToLlama) {
                        FlowLabel("Fallback auf llama.cpp erlauben", caption: "Wechselt transparent auf Metal, falls ein Core-ML-Modell fehlt oder nicht lädt")
                    }
                    FlowRow("Core-ML-Ordner", caption: HippoPaths.coreMLModelsDir.path) {
                        Button {
                            try? HippoPaths.ensureDirectories()
                            NSWorkspace.shared.open(HippoPaths.coreMLModelsDir)
                        } label: {
                            Text(flow: "Im Finder zeigen").frame(width: actionWidth)
                        }
                        .buttonStyle(.flowCompact)
                    }
                }

                FlowGroup(
                    "Engine-Parameter (Feinabstimmung)",
                    footer: "Standard übernimmt automatisch die Idealwerte des aktiven Energie- und RAM-Profils. Eigene Werte überschreiben Batches, Kontextlänge, MLX-Cache oder Worker-Anzahl."
                ) {
                    FlowRow("Batch-Größe (Abschnitte)", caption: String(format: "Aktiv: %d Abschnitte pro Durchlauf".flowLocalized, effectiveProfile.embedBatchChunks)) {
                        FlowPicker(selection: $vm.settings.advancedEmbedBatchChunks, options: [
                            FlowOption(0, "Standard"),
                            FlowOption(16, "16"), FlowOption(32, "32"), FlowOption(64, "64"),
                            FlowOption(96, "96"), FlowOption(128, "128"),
                        ], width: pickerWidth)
                    }
                    FlowRow("llama.cpp Kontext / uBatch", caption: String(format: "Aktiv: %d Token (Sweet Spot: 2048)".flowLocalized, effectiveProfile.llamaContextTokens)) {
                        FlowPicker(selection: $vm.settings.advancedLlamaContextTokens, options: [
                            FlowOption(0, "Standard"),
                            FlowOption(512, "512 Token"), FlowOption(1024, "1024 Token"),
                            FlowOption(2048, "2048 Token"), FlowOption(4096, "4096 Token"), FlowOption(8192, "8192 Token"),
                        ], width: pickerWidth)
                    }
                    FlowRow("Max. Token pro Abschnitt", caption: String(format: "Aktiv: %d Token (0 %% Überlauf bei 512)".flowLocalized, effectiveProfile.maxChunkTokens)) {
                        FlowPicker(selection: $vm.settings.advancedMaxChunkTokens, options: [
                            FlowOption(0, "Standard (512)"),
                            FlowOption(512, "512 Token"), FlowOption(1024, "1024 Token"), FlowOption(2048, "2048 Token"),
                        ], width: pickerWidth)
                    }
                    FlowRow("MLX Cache-Limit", caption: String(format: "Aktiv: %d MB Metal-Puffer".flowLocalized, effectiveProfile.mlxCacheLimitBytes / (1024 * 1024))) {
                        FlowPicker(selection: $vm.settings.advancedMLXCacheLimitMB, options: [
                            FlowOption(0, "Standard"),
                            FlowOption(64, "64 MB"), FlowOption(128, "128 MB"), FlowOption(256, "256 MB"),
                            FlowOption(384, "384 MB"), FlowOption(512, "512 MB"), FlowOption(768, "768 MB"),
                            FlowOption(1024, "1024 MB"),
                        ], width: pickerWidth)
                    }
                    FlowRow("Parallel-Worker (PDF & Vision)", caption: String(format: "Aktiv: %d von %d Kernen".flowLocalized, effectiveProfile.renderWorkers, hardware.totalCores)) {
                        FlowPicker(selection: $vm.settings.advancedRenderWorkers, options: workerOptions, width: pickerWidth)
                    }
                    if vm.settings.hasAdvancedEngineOverrides {
                        FlowRow("Eigene Engine-Werte aktiv") {
                            Button {
                                var s = vm.settings
                                s.resetAdvancedEngineOverrides()
                                vm.settings = s
                            } label: {
                                Text(flow: "Auf Standard zurücksetzen").frame(width: actionWidth)
                            }
                            .buttonStyle(.flowCompact)
                        }
                    }
                }

                FlowGroup("Feinabstimmung Indizierung", footer: indexingTuningFooter) {
                    FlowSegmented(selection: $vm.settings.throttlingMode, options: [
                        FlowOption(.ecoSilent, "Sparsam"), FlowOption(.balanced, "Ausgewogen"), FlowOption(.turbo, "Maximal"),
                    ], width: 300)
                    .flowRow(vm.hasInternalBattery ? "Tempo am Netzteil" : "Tempo beim Indizieren")
                    if vm.hasInternalBattery {
                        FlowSegmented(selection: $vm.settings.indexOnlyOnACPower, options: [
                            FlowOption(true, "Pausieren".localizedText()), FlowOption(false, "Weiter".localizedText()),
                        ], width: 300)
                        .flowRow("Auf Akku")
                        FlowSegmented(selection: $vm.settings.batteryThrottlingMode, options: [
                            FlowOption(.ecoSilent, "Sparsam"), FlowOption(.balanced, "Ausgewogen"), FlowOption(.turbo, "Maximal"),
                        ], width: 300)
                        .flowRow("Tempo auf Akku")
                        .disabled(vm.settings.indexOnlyOnACPower)
                    }
                }

                FlowGroup(
                    "Wattgrenze für Sprachmodelle",
                    footer: "Gilt für Modelle auf diesem Mac (oMLX, LM Studio, Ollama, Core AI), nicht für Server im Netz. Hippo stellt Anfragen dann nacheinander mit Pausen; bei lokalem oMLX wird zusätzlich das offizielle GPU-Wattlimit je Anfrage übergeben (wirkt auch auf Desktop-Macs)."
                ) {
                    FlowSegmented(selection: $vm.settings.llmWattCapMode, options: [
                        FlowOption(.off, "Aus"), FlowOption(.energySaver, "Energiesparen"), FlowOption(.always, "Immer"),
                    ], width: 300)
                    .flowRow("Begrenzen", caption: "„Energiesparen“ folgt dem Energiesparmodus")
                    FlowPicker(selection: $vm.settings.llmWattCap, options: [10, 15, 20, 30, 45].map { FlowOption($0, "\($0) W") }, width: 300)
                        .flowRow("Limit", caption: "Leistung über dem Ruheverbrauch des Mac")
                        .disabled(vm.settings.llmWattCapMode == .off)
                }

                if let active = vm.settings.activeLLMProfile,
                   !AnswerProviderID.isBuiltIn(vm.settings.provider(for: .answers)),
                   active.supportsUnload {
                    FlowGroup("Lokales Sprachmodell", footer: "Große lokale Modelle belegen viele GB Arbeitsspeicher. Beim nächsten Antwortwunsch werden sie automatisch wieder geladen.") {
                        FlowRow(active.model.isEmpty ? active.displayTitle : "\(active.displayTitle) · \(active.model)") {
                            Button { vm.unloadActiveModel() } label: {
                                Text(flow: "Jetzt entladen").frame(width: actionWidth)
                            }
                            .buttonStyle(.flowCompact)
                            .disabled(active.model.isEmpty)
                        }
                    }
                }
            }
        }
    }

    private func applyHardwareRecommendations() {
        var s = vm.settings
        s.applyRecommendedPerformance(for: hardware)
        vm.settings = s
        withAnimation(theme.animation(.smooth(duration: 0.2))) {
            recommendationsApplied = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation(theme.animation(.smooth(duration: 0.2))) {
                recommendationsApplied = false
            }
        }
    }

    private var activeProfileMetrics: String {
        let p = effectiveProfile
        return String(
            format: "%ld Worker · %lder Batch · %ld MB MLX-Limit · Flash Attention".flowLocalized,
            p.renderWorkers,
            p.embedBatchChunks,
            p.mlxCacheLimitBytes / (1024 * 1024)
        )
    }
}
