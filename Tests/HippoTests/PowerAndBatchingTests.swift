import Foundation
import Testing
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
