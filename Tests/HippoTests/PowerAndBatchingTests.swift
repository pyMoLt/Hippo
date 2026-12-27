import Foundation
import Testing
@testable import HippoApp
@testable import HippoCore

@Suite("PowerBudgetController, PressureGate & LLM Continuous Batching")
struct PowerAndBatchingTests {

    @Test("PowerBudgetController applies proportional Watt-cap duty cycle on battery and skips remote servers")
    func wattCapDutyCycle() {
        let onBatteryHigh = SystemPowerTelemetry(
            systemLoadWatts: 36,
            batteryPowerWatts: 30,
            hippoFootprintMB: 420,
            thermalState: .nominal,
            vmPressureLevel: 1,
            isOnBattery: true
        )
        // 30 W measured vs 15 W cap => ratio 2.0 => pause = work * (2 - 1) = 1.0 s
        let pause = PowerBudgetController.recommendedPauseSeconds(
            afterWork: 1.0,
            telemetry: onBatteryHigh,
            baselineSystemWatts: nil,
            batteryCapWatts: 15,
            acCapWatts: 0,
            isRemoteServer: false
        )
        #expect(abs(pause - 1.0) < 0.01)

        // Remote server never pauses for local Mac Watt cap
        let remotePause = PowerBudgetController.recommendedPauseSeconds(
            afterWork: 1.0,
            telemetry: onBatteryHigh,
            baselineSystemWatts: nil,
            batteryCapWatts: 15,
            acCapWatts: 15,
            isRemoteServer: true
        )
        #expect(remotePause == 0)

        // Below Watt cap => 0 pause
        let calm = SystemPowerTelemetry(
            systemLoadWatts: 14,
            batteryPowerWatts: 11,
            hippoFootprintMB: 200,
            thermalState: .nominal,
            vmPressureLevel: 1,
            isOnBattery: true
        )
        let calmPause = PowerBudgetController.recommendedPauseSeconds(
            afterWork: 1.0,
            telemetry: calm,
            baselineSystemWatts: nil,
            batteryCapWatts: 15,
            acCapWatts: 0,
            isRemoteServer: false
        )
        #expect(calmPause == 0)

        // Baseline subtraction on AC avoids falsely penalizing high display/other-app idle load
        let acWithOtherApps = SystemPowerTelemetry(
            systemLoadWatts: 75,
            batteryPowerWatts: nil,
            hippoFootprintMB: 300,
            thermalState: .nominal,
            vmPressureLevel: 1,
            isOnBattery: false
        )
        // 75 W total - 65 W baseline = 10 W delta <= 25 W AC cap => 0 pause
        let acPause = PowerBudgetController.recommendedPauseSeconds(
            afterWork: 1.0,
            telemetry: acWithOtherApps,
            baselineSystemWatts: 65,
            batteryCapWatts: 15,
            acCapWatts: 25,
            isRemoteServer: false
        )
        #expect(acPause == 0)

        // Thermal critical always enforces safety pause even when Watt cap is off
        let hot = SystemPowerTelemetry(thermalState: .critical, vmPressureLevel: 1, isOnBattery: false)
        let hotPause = PowerBudgetController.recommendedPauseSeconds(
            afterWork: 0.5,
            telemetry: hot,
            baselineSystemWatts: nil,
            batteryCapWatts: 0,
            acCapWatts: 0,
            isRemoteServer: false
        )
        #expect(hotPause >= 3.0)
    }

    @Test("LLMWorkScheduler resolves concurrency by energy tier, profile cap, and VM PressureGate")
    func concurrencyResolution() {
        var settings = HippoSettings()
        settings.llmBatchingMode = .automatic
        settings.batteryWattCap = 15
        settings.acWattCap = 0

        let localProfile = LLMServerProfile.defaultLocal()
        let remoteProfile = LLMServerProfile.defaultRemote()
        let normalAC = SystemPowerTelemetry(systemLoadWatts: 18, thermalState: .nominal, vmPressureLevel: 1, isOnBattery: false)
        let warningPressure = SystemPowerTelemetry(systemLoadWatts: 18, thermalState: .nominal, vmPressureLevel: 2, isOnBattery: false)

        // Local automatic: Saver=1, Balanced=2, Max=4
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: localProfile, energyTier: .saver, telemetry: normalAC) == 1)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: localProfile, energyTier: .balanced, telemetry: normalAC) == 2)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: localProfile, energyTier: .maximum, telemetry: normalAC) == 4)

        // Remote automatic: Balanced=4, Max=6
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: remoteProfile, energyTier: .balanced, telemetry: normalAC) == 4)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: remoteProfile, energyTier: .maximum, telemetry: normalAC) == 6)

        // Memory pressure brake drops concurrency to 1 even in Maximum mode
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: localProfile, energyTier: .maximum, telemetry: warningPressure) == 1)

        // Disabled mode always forces 1
        settings.llmBatchingMode = .disabled
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: remoteProfile, energyTier: .maximum, telemetry: normalAC) == 1)
    }

    @Test("LLMWorkScheduler.runBounded preserves order, enforces maxConcurrency, and serializes under PressureGate")
    func runBoundedOrderAndPressureGate() async throws {
        let scheduler = LLMWorkScheduler()
        let items = Array(0..<8)
        let tracker = ConcurrencyTracker()
        let normalTelemetry = SystemPowerTelemetry(thermalState: .nominal, vmPressureLevel: 1, isOnBattery: false)

        let outputs: [Int] = try await scheduler.runBounded(
            items: items,
            maxConcurrency: 3,
            isRemote: true,
            telemetryProvider: { normalTelemetry }
        ) { value in
            tracker.enter()
            defer { tracker.leave() }
            // Stagger durations so later indices finish earlier; output order must still match input!
            let delayMs = UInt64((8 - value) * 8)
            try await Task.sleep(nanoseconds: delayMs * 1_000_000)
            return value * 10
        }

        #expect(outputs == [0, 10, 20, 30, 40, 50, 60, 70])
        #expect(tracker.peak <= 3)
        #expect(tracker.peak >= 2)

        // Under VM pressure WARNING (2), peak concurrency MUST stay strictly 1!
        let pressureTracker = ConcurrencyTracker()
        let warningTelemetry = SystemPowerTelemetry(thermalState: .nominal, vmPressureLevel: 2, isOnBattery: false)
        let pressureOutputs: [Int] = try await scheduler.runBounded(
            items: [1, 2, 3, 4],
            maxConcurrency: 4,
            isRemote: true,
            telemetryProvider: { warningTelemetry }
        ) { value in
            pressureTracker.enter()
            defer { pressureTracker.leave() }
            try await Task.sleep(nanoseconds: 25_000_000)
            return value
        }
        #expect(pressureOutputs == [1, 2, 3, 4])
        #expect(pressureTracker.peak == 1)
    }

    @Test("LLMRepetitionGuard trims runaway generation loops while preserving normal Markdown tables")
    func repetitionGuard() {
        let loopedSentence = "Die Präeklampsie ist definiert als Hypertonie nach der 20. SSW mit Proteinurie oder Endorganschaden. "
        let degenerate = "Einleitung: Wichtige Fakten.\n\n" + String(repeating: loopedSentence, count: 16)
        let sanitized = LLMRepetitionGuard.sanitize(degenerate)
        #expect(sanitized.wasTruncated == true)
        #expect(sanitized.text.count < degenerate.count / 2)
        #expect(sanitized.text.contains("Einleitung: Wichtige Fakten."))
        #expect(sanitized.text.contains("Hypertonie nach der 20. SSW"))

        // Legitimate varied Markdown table must remain completely untouched
        var tableLines = ["| Medikament | Dosis | Indikation |", "|---|---|---|"]
        for i in 1...40 {
            tableLines.append("| Wirkstoff \(i) | \(i * 5) mg/d | Klinische Indikation Nummer \(i) |")
        }
        let table = tableLines.joined(separator: "\n")
        let clean = LLMRepetitionGuard.sanitize(table)
        #expect(clean.wasTruncated == false)
        #expect(clean.text == table)
    }

    @Test("HippoSettings and LLMServerProfile decode legacy JSON with the defaults of the power settings")
    func settingsAndProfileBackwardCompatibility() throws {
        let legacySettings = #"{"enableAISynthesis":true}"#
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: Data(legacySettings.utf8))
        #expect(decoded.batteryWattCap == 15)
        #expect(decoded.acWattCap == 0)
        #expect(decoded.llmBatchingMode == .automatic)

        let legacyLocalProfile = #"{"id":"p1","name":"oMLX","endpointURL":"http://127.0.0.1:8000/v1","isRemote":false}"#
        let pLocal = try JSONDecoder().decode(LLMServerProfile.self, from: Data(legacyLocalProfile.utf8))
        #expect(pLocal.maxParallelRequests == 4)

        let legacyRemoteProfile = #"{"id":"p2","name":"Cluster","endpointURL":"http://10.0.0.2:8000/v1","isRemote":true}"#
        let pRemote = try JSONDecoder().decode(LLMServerProfile.self, from: Data(legacyRemoteProfile.utf8))
        #expect(pRemote.maxParallelRequests == 6)

        let legacyOllama = #"{"id":"p3","name":"Ollama","preset":"ollama","endpointURL":"http://127.0.0.1:11434/v1","isRemote":false}"#
        let pOllama = try JSONDecoder().decode(LLMServerProfile.self, from: Data(legacyOllama.utf8))
        #expect(pOllama.maxParallelRequests == 2)
    }
}

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private var maxSeen = 0

    func enter() {
        lock.withLock {
            current += 1
            if current > maxSeen { maxSeen = current }
        }
    }

    func leave() {
        lock.withLock { current = max(0, current - 1) }
    }

    var peak: Int { lock.withLock { maxSeen } }
}

@Suite("The watt cap is the mean the Mac really settles at")
struct WattCapControlTests {
    /// Minute by minute: work and pauses follow the rule, and the rule learns from the mean of the minute before.
    /// Returns the power of Hippo in the last minute; `others`: power of other programs in each minute.
    private func settledPower(full: Double, cap: Int, baseline: Double = 6, others: [Double] = Array(repeating: 0, count: 6)) -> Double {
        var readings: [Double] = [], own = 0.0
        for other in others {
            let work = 2.0, learned = PowerBudgetController.estimatedFullPower(readings)
            let share = work / (work + PowerBudgetController.pause(afterWork: work, fullPowerWatts: learned, capWatts: cap))
            own = full * share
            readings = readings.suffix(9) + [PowerBudgetController.fullPower(meanWatts: baseline + own + other, baselineWatts: baseline, seconds: 60, workSeconds: 60 * share)!]
        }
        return own
    }

    @Test("Other programs never bring indexing to a standstill, and it recovers when they stop")
    func otherPrograms() {
        #expect(abs(settledPower(full: 38, cap: 15, others: [0, 0] + Array(repeating: 40, count: 6)) - 15) < 0.1)
        #expect(settledPower(full: 38, cap: 15, others: Array(repeating: 40, count: 12)) > 4)
        #expect(abs(settledPower(full: 38, cap: 15, others: [40, 40, 40, 0, 0]) - 15) < 0.1)
    }

    @Test("Any Mac settles at the cap, not at the mean between cap and full power", arguments: [20.0, 37.5, 80.0])
    func settles(full: Double) {
        #expect(abs(settledPower(full: full, cap: 15) - 15) < 0.1)
    }

    @Test("Below the cap nothing is slowed down; short work says nothing about the power")
    func limits() {
        #expect(abs(settledPower(full: 10, cap: 15) - 10) < 0.1)
        #expect(PowerBudgetController.pause(afterWork: 2, fullPowerWatts: 40, capWatts: 0) == 0)
        #expect(PowerBudgetController.fullPower(meanWatts: 30, baselineWatts: 6, seconds: 60, workSeconds: 1) == nil)
        #expect(PowerBudgetController.pause(afterWork: 100, fullPowerWatts: 90, capWatts: 10) == 20)
    }

    @Test("Every energy mode changes what indexing does, not only its name")
    func modes() {
        func profile(_ mode: HippoEnergyMode) -> IndexingThrottleMode {
            var settings = HippoSettings()
            mode.apply(to: &settings)
            #expect(settings.energyMode == mode && HippoEnergyMode.from(settings) == mode)
            return settings.throttlingMode
        }
        #expect(profile(.saver) == .ecoSilent && profile(.balanced) == .balanced && profile(.maximum) == .turbo)
    }
}

@Suite("Apple Silicon hardware profiles, Desktop support, oMLX limit & relaunch")
struct HardwareProfileAndDesktopTests {

    private let m1Base16 = HippoHardwareProfile(
        chipName: "Apple M1",
        physicalMemoryGB: 16,
        coreTiers: [CoreTier(name: "Performance", count: 4), CoreTier(name: "Efficiency", count: 4)],
        totalCores: 8,
        isDesktop: false
    )

    private let m1Pro2E = HippoHardwareProfile(
        chipName: "Apple M1 Pro",
        physicalMemoryGB: 16,
        coreTiers: [CoreTier(name: "Performance", count: 8), CoreTier(name: "Efficiency", count: 2)],
        totalCores: 10,
        isDesktop: false
    )

    private let m3Base24 = HippoHardwareProfile(
        chipName: "Apple M3",
        physicalMemoryGB: 24,
        coreTiers: [CoreTier(name: "Performance", count: 4), CoreTier(name: "Efficiency", count: 4)],
        totalCores: 8,
        isDesktop: false
    )

    private let m4Pro24 = HippoHardwareProfile(
        chipName: "Apple M4 Pro",
        physicalMemoryGB: 24,
        coreTiers: [CoreTier(name: "Performance", count: 10), CoreTier(name: "Efficiency", count: 4)],
        totalCores: 14,
        isDesktop: false
    )

    private let m5Base16 = HippoHardwareProfile(
        chipName: "Apple M5",
        physicalMemoryGB: 16,
        coreTiers: [CoreTier(name: "Super", count: 4), CoreTier(name: "Efficiency", count: 6)],
        totalCores: 10,
        isDesktop: false
    )

    private let m5Pro48 = HippoHardwareProfile(
        chipName: "Apple M5 Pro",
        physicalMemoryGB: 48,
        coreTiers: [CoreTier(name: "Super", count: 5), CoreTier(name: "Performance", count: 10)],
        totalCores: 15,
        isDesktop: false
    )

    private let m5Ultra256Desktop = HippoHardwareProfile(
        chipName: "Apple M5 Ultra",
        physicalMemoryGB: 256,
        coreTiers: [CoreTier(name: "Super", count: 10), CoreTier(name: "Performance", count: 22)],
        totalCores: 32,
        isDesktop: true
    )

    private let m6MaxThreeTier = HippoHardwareProfile(
        chipName: "Apple M6 Max",
        physicalMemoryGB: 64,
        coreTiers: [
            CoreTier(name: "Super", count: 6),
            CoreTier(name: "Performance", count: 8),
            CoreTier(name: "Efficiency", count: 4)
        ],
        totalCores: 18,
        isDesktop: false
    )

    @Test("Dynamic perflevel labels and efficiency-tier detection cover M1 through M6+ accurately")
    func summaryLabelsAndTiers() {
        #expect(m5Pro48.summaryLabel == "Apple M5 Pro · 48 GB · 5 Super + 10 Performance")
        #expect(m5Pro48.hasEfficiencyTier == false)
        #expect(m5Pro48.lowestTierCoreCount == 10)
        #expect(m5Pro48.detectedMemoryClass == .gb48)

        #expect(m5Base16.summaryLabel == "Apple M5 · 16 GB · 4 Super + 6 Efficiency")
        #expect(m5Base16.hasEfficiencyTier == true)
        #expect(m5Base16.chipTier == .base)

        #expect(m1Pro2E.lowestTierCoreCount == 2)
        #expect(m1Pro2E.hasEfficiencyTier == true)

        #expect(m6MaxThreeTier.summaryLabel == "Apple M6 Max · 64 GB · 6 Super + 8 Performance + 4 Efficiency")
        #expect(m6MaxThreeTier.hasEfficiencyTier == true)
        #expect(m6MaxThreeTier.chipTier == .max)

        // > 64 GB maps cleanly to 64 GB+
        #expect(m5Ultra256Desktop.detectedMemoryClass == .gb64)
        #expect(m5Ultra256Desktop.chipTier == .ultra)
        #expect(m5Ultra256Desktop.isDesktop == true)

        // Host Mac snapshot is non-empty and reports exact physical cores
        let host = HippoHardwareProfile.current
        #expect(!host.chipName.isEmpty)
        #expect(host.physicalMemoryGB >= 8)
        #expect(host.totalCores >= 1)
        #expect(host.summaryLabel.contains("\(host.physicalMemoryGB) GB"))
    }

    @Test("EffectiveEnergyProfile scales workers, batches, context, MLX cache & Dual GPU+ANE by RAM and chip tier")
    func ramAndChipScaledProfiles() {
        let p16Base = EffectiveEnergyProfile.forTier(.maximum, hardware: m1Base16)
        let p24Base = EffectiveEnergyProfile.forTier(.maximum, hardware: m3Base24)
        let p24Pro = EffectiveEnergyProfile.forTier(.maximum, hardware: m4Pro24)
        let p48Pro = EffectiveEnergyProfile.forTier(.maximum, hardware: m5Pro48)
        let p256Ultra = EffectiveEnergyProfile.forTier(.maximum, hardware: m5Ultra256Desktop)

        // 16 GB disables Dual GPU + ANE and keeps safe worker/batch/cache bounds
        #expect(p16Base.enableDualGPUAndANE == false)
        #expect(p16Base.renderWorkers == 4)
        #expect(p16Base.embedBatchChunks == 48)
        #expect(p16Base.llamaContextTokens == 1024)
        #expect(p16Base.mlxCacheLimitBytes == 256 * 1024 * 1024)
        #expect(p16Base.maxConcurrentASRWorkers == 1)

        // 24 GB differentiates Base vs Pro (Base stays conservative without Dual GPU + ANE)
        #expect(p24Base.enableDualGPUAndANE == false)
        #expect(p24Base.renderWorkers == 6)
        #expect(p24Pro.enableDualGPUAndANE == true)
        #expect(p24Pro.renderWorkers == 8)
        #expect(p24Pro.mlxCacheLimitBytes == 384 * 1024 * 1024)

        // 48 GB Pro unlocks 14 workers, 96 batch, 512 MB MLX cache
        #expect(p48Pro.renderWorkers == 14)
        #expect(p48Pro.embedBatchChunks == 96)
        #expect(p48Pro.llamaContextTokens == 2048)
        #expect(p48Pro.mlxCacheLimitBytes == 512 * 1024 * 1024)
        #expect(p48Pro.enableDualGPUAndANE == true)

        // 64 GB+ Ultra scales to 20 workers, 128 batch, 768 MB MLX cache, 4 ASR workers
        #expect(p256Ultra.renderWorkers == 20)
        #expect(p256Ultra.embedBatchChunks == 128)
        #expect(p256Ultra.mlxCacheLimitBytes == 768 * 1024 * 1024)
        #expect(p256Ultra.maxConcurrentASRWorkers == 4)

        // Manual RAM override on a 48 GB Mac down to 16 GB takes effect immediately
        var forced16 = HippoSettings()
        forced16.hardwareMemoryTier = .gb16
        let pForced16 = EffectiveEnergyProfile.forTier(.maximum, hardware: m5Pro48, settings: forced16)
        #expect(pForced16.enableDualGPUAndANE == false)
        #expect(pForced16.renderWorkers == 6)
        #expect(pForced16.mlxCacheLimitBytes == 256 * 1024 * 1024)

        // Dynamic worker picker reaches 14 on M5 Pro and 20 on Ultra
        #expect(m5Pro48.workerPickerOptions(memoryClass: .gb48).contains(14))
        #expect(m5Ultra256Desktop.workerPickerOptions(memoryClass: .gb64).contains(20))
        #expect(m1Base16.workerPickerOptions(memoryClass: .gb16).max() == 4)
    }

    @Test("LLMWorkScheduler caps automatic local concurrency safely per RAM profile and scales on Ultra")
    func ramScaledLocalLLMConcurrency() {
        var settings = HippoSettings()
        settings.llmBatchingMode = .automatic
        let normalAC = SystemPowerTelemetry(systemLoadWatts: 18, thermalState: .nominal, vmPressureLevel: 1, isOnBattery: false)
        let local4 = LLMServerProfile.defaultLocal()
        var local8 = LLMServerProfile.defaultLocal()
        local8.maxParallelRequests = 8

        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: local4, energyTier: .maximum, telemetry: normalAC, hardware: m1Base16) == 2)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: local4, energyTier: .maximum, telemetry: normalAC, hardware: m3Base24) == 2)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: local4, energyTier: .maximum, telemetry: normalAC, hardware: m4Pro24) == 3)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: local4, energyTier: .maximum, telemetry: normalAC, hardware: m5Pro48) == 4)
        #expect(LLMWorkScheduler.resolvedConcurrency(settings: settings, profile: local8, energyTier: .maximum, telemetry: normalAC, hardware: m5Ultra256Desktop) == 6)
    }

    @Test("Desktop load budget enforces deterministic duty-cycle pauses and respects remote exemption")
    func desktopLoadBudgetAndRecommendations() throws {
        let desktopTelemetry = SystemPowerTelemetry(systemLoadWatts: nil, batteryPowerWatts: nil, thermalState: .nominal, vmPressureLevel: 1, isOnBattery: false)
        #expect(PowerBudgetController.desktopPauseSeconds(afterWork: 1.0, budget: .full, telemetry: desktopTelemetry, isRemoteServer: false) == 0)
        // 65 % duty => pause = 1.0 * 35 / 65 ≈ 0.538 s
        let quietPause = PowerBudgetController.desktopPauseSeconds(afterWork: 1.0, budget: .quiet, telemetry: desktopTelemetry, isRemoteServer: false)
        #expect(abs(quietPause - (35.0 / 65.0)) < 0.01)
        // 40 % duty => pause = 1.0 * 60 / 40 = 1.5 s
        let ultraQuietPause = PowerBudgetController.desktopPauseSeconds(afterWork: 1.0, budget: .ultraQuiet, telemetry: desktopTelemetry, isRemoteServer: false)
        #expect(abs(ultraQuietPause - 1.5) < 0.01)
        // Remote server never pauses
        #expect(PowerBudgetController.desktopPauseSeconds(afterWork: 1.0, budget: .ultraQuiet, telemetry: desktopTelemetry, isRemoteServer: true) == 0)

        // Apply recommendations resets manual RAM/worker overrides and sets Maximum on Desktop / Auto on MacBook
        var desktopSettings = HippoSettings()
        desktopSettings.hardwareMemoryTier = .gb16
        desktopSettings.advancedRenderWorkers = 2
        desktopSettings.applyRecommendedPerformance(for: m5Ultra256Desktop)
        #expect(desktopSettings.hardwareMemoryTier == .auto)
        #expect(desktopSettings.energyMode == .maximum)
        #expect(desktopSettings.advancedRenderWorkers == 0)
        #expect(desktopSettings.allowDualGPUAndANEInMaxMode == true)
        #expect(desktopSettings.desktopLoadBudget == .full)

        var laptop16Settings = HippoSettings()
        laptop16Settings.applyRecommendedPerformance(for: m1Base16)
        #expect(laptop16Settings.energyMode == .auto)
        #expect(laptop16Settings.allowDualGPUAndANEInMaxMode == false)
        #expect(laptop16Settings.batteryWattCap == 15)

        // Legacy JSON decodes new fields with safe defaults
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: Data("{}".utf8))
        #expect(decoded.hardwareMemoryTier == .auto)
        #expect(decoded.desktopLoadBudget == .full)
    }

    @Test("Local oMLX requests send documented gpu_power_limit_w only when LLM Watt cap is active")
    func omlxRequestPowerLimit() {
        var s = HippoSettings()
        s.llmProviderPreset = .omlx
        s.llmEndpointURL = "http://127.0.0.1:8000/v1"
        s.llmSelectedModel = "Qwen3.5-4B-MLX-4bit"
        s.llmWattCap = 20
        s.llmWattCapMode = .off

        // Off by default: never included
        let bodyOff = s.chatPayload(LLMRequestParameters(), messages: [], stream: false)
        #expect(bodyOff["gpu_power_limit_w"] == nil)

        // Active on local oMLX: includes documented gpu_power_limit_w
        s.llmWattCapMode = .always
        let bodyLocal = s.chatPayload(LLMRequestParameters(), messages: [], stream: false)
        #expect(bodyLocal["gpu_power_limit_w"] as? Int == 20)

        // Remote oMLX: never receives local Mac Watt limit
        s.llmEndpointURL = "http://192.168.1.50:8000/v1"
        let bodyRemote = s.chatPayload(LLMRequestParameters(), messages: [], stream: false)
        #expect(bodyRemote["gpu_power_limit_w"] == nil)

        // Local LM Studio / Ollama / Custom: never receives oMLX-only field
        s.llmEndpointURL = "http://127.0.0.1:1234/v1"
        for preset in [LLMProviderPreset.lmStudio, .ollama, .customOpenAI] {
            s.llmProviderPreset = preset
            let body = s.chatPayload(LLMRequestParameters(), messages: [], stream: false)
            #expect(body["gpu_power_limit_w"] == nil, "\(preset)")
        }
    }

    @Test("Relaunch helper waits for old PID, reparents cleanly, and forwards isolated env vars only when set")
    func relaunchHelperArguments() {
        let normal = AppViewModel.relaunchShellArguments(
            pid: 4242,
            targetPath: "/Applications/Hippo.app",
            environment: ["PATH": "/usr/bin:/bin"]
        )
        #expect(normal.count == 5)
        #expect(normal[0] == "-c")
        #expect(normal[1].contains("kill -0"))
        #expect(normal[1].contains("/usr/bin/open -n"))
        #expect(normal[2] == "--")
        #expect(normal[3] == "4242")
        #expect(normal[4] == "/Applications/Hippo.app")

        let isolated = AppViewModel.relaunchShellArguments(
            pid: 9001,
            targetPath: "/tmp/HippoTest.app",
            environment: ["HIPPO_HOME": "/tmp/h", "HIPPO_FAKE_DESKTOP": "1", "UNRELATED": "ignored"]
        )
        #expect(isolated.contains("--env"))
        #expect(isolated.contains("HIPPO_HOME=/tmp/h"))
        #expect(isolated.contains("HIPPO_FAKE_DESKTOP=1"))
        #expect(!isolated.joined(separator: " ").contains("UNRELATED"))
    }
}
