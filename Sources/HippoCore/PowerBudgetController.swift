import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Snapshot of user-space Mac power, thermal, VM pressure, and Hippo-specific memory metrics (no admin rights).
public struct SystemPowerTelemetry: Equatable, Sendable {
    /// Whole-Mac system load in Watts (`AppleSmartBattery → PowerTelemetryData → SystemLoad`), including display & other apps.
    public var systemLoadWatts: Double?
    /// Battery discharge power in Watts when running on battery (positive = discharging).
    public var batteryPowerWatts: Double?
    /// Hippo process physical memory footprint (`ri_phys_footprint`) in MiB.
    public var hippoFootprintMB: Double
    /// macOS thermal state (`.nominal`, `.fair`, `.serious`, `.critical`).
    public var thermalState: ProcessInfo.ThermalState
    /// macOS `kern.memorystatus_vm_pressure_level` (1 = normal, 2 = warning, 4 = critical).
    public var vmPressureLevel: Int
    /// Whether the Mac is currently running on battery power.
    public var isOnBattery: Bool

    public init(
        systemLoadWatts: Double? = nil,
        batteryPowerWatts: Double? = nil,
        hippoFootprintMB: Double = 0,
        thermalState: ProcessInfo.ThermalState = .nominal,
        vmPressureLevel: Int = 1,
        isOnBattery: Bool = false
    ) {
        self.systemLoadWatts = systemLoadWatts
        self.batteryPowerWatts = batteryPowerWatts
        self.hippoFootprintMB = hippoFootprintMB
        self.thermalState = thermalState
        self.vmPressureLevel = vmPressureLevel
        self.isOnBattery = isOnBattery
    }

    public var isUnderMemoryPressure: Bool { vmPressureLevel >= 2 }

    public var thermalDisplayName: String {
        switch thermalState {
        case .nominal: return "Kühl"
        case .fair: return "Warm"
        case .serious: return "Heiß"
        case .critical: return "Kritisch"
        @unknown default: return "Normal"
        }
    }

    public var vmPressureDisplayName: String {
        switch vmPressureLevel {
        case 4...: return "RAM kritisch"
        case 2...3: return "RAM-Druck"
        default: return "RAM normal"
        }
    }
}

/// Closed-loop user-space power & memory-pressure controller (no sudo required).
/// Combines baseline-calibrated `AppleSmartBattery` telemetry, `proc_pid_rusage`, `ProcessInfo.thermalState`,
/// and `kern.memorystatus_vm_pressure_level` (PressureGate) to enforce two configurable Watt caps: one for indexing, one for
/// requests to language models on this Mac (`LLMPowerPacer`). Servers elsewhere are never throttled.
public final class PowerBudgetController: @unchecked Sendable {
    public static let shared = PowerBudgetController()

    private let lock = NSLock()
    private var lastPowerSampleAt: Date = .distantPast
    private var cachedSystemWatts: Double?
    private var cachedBatteryWatts: Double?
    private var lastPressureSampleAt: Date = .distantPast
    private var cachedPressureLevel: Int = 1
    private var baselineSystemWatts: Double?
    private var lastThrottleNotice: String?
    private var indexing = PowerSeries()
    private var languageModel = PowerSeries(estimate: PowerBudgetController.estimatedAnswerPower)

    /// What one kind of work costs: learned from the minute readings and the work reported in between.
    private struct PowerSeries {
        var estimate: ([Double]) -> Double = PowerBudgetController.estimatedFullPower
        /// Last published sum of the per-second system load, and when it was seen.
        var lastLoadReading: (sum: Double, count: Double, at: Date)?
        /// Work reported since that reading.
        var workSinceReading = 0.0
        /// Power above the quiet Mac for every second of work, as if there were no pauses; one value for each of the last minutes.
        var fullPowerReadings: [Double] = []

        mutating func add(work seconds: Double, reading: (sum: Double, count: Double)?, baseline: Double?, name: String) -> Double {
            workSinceReading += seconds
            if let reading, reading.count != lastLoadReading?.count {
                let now = Date()
                if let last = lastLoadReading, reading.count > last.count, let baseline,
                   let full = PowerBudgetController.fullPower(meanWatts: (reading.sum - last.sum) / (reading.count - last.count) / 1000, baselineWatts: baseline,
                                                              seconds: now.timeIntervalSince(last.at), workSeconds: workSinceReading) {
                    fullPowerReadings = fullPowerReadings.suffix(9) + [full]
                    if ProcessInfo.processInfo.environment["HIPPO_DEBUG_DIR"] != nil {
                        fputs("watt-cap \(name): \(Int(full)) W full power, \(Int(workSinceReading)) s work\n", stderr)
                    }
                }
                lastLoadReading = (reading.sum, reading.count, now)
                workSinceReading = 0
            }
            return estimate(fullPowerReadings)
        }
    }

    /// Until the first reading, which macOS publishes only once a minute.
    static let assumedFullPowerWatts = 30.0

    public init() {}

    /// Captures a fresh quiet baseline before a longer indexing or Create workload begins.
    public func beginWorkloadSession() {
        let snap = currentTelemetry(forceRefresh: true)
        lock.withLock {
            if let w = snap.systemLoadWatts, w > 0 {
                if let existing = baselineSystemWatts {
                    baselineSystemWatts = min(existing, w)
                } else {
                    baselineSystemWatts = w
                }
            }
        }
    }

    /// Resets the rolling baseline (useful after major background Mac workload changes or tests).
    public func resetBaseline() {
        lock.withLock { baselineSystemWatts = nil }
    }

    public var currentBaselineWatts: Double? {
        lock.withLock { baselineSystemWatts }
    }

    public var activeThrottleReason: String? {
        lock.withLock { lastThrottleNotice }
    }

    /// Reads current user-space telemetry with short caching (0.8 s IOKit, 1.5 s VM pressure) to avoid overhead.
    public func currentTelemetry(forceRefresh: Bool = false) -> SystemPowerTelemetry {
        let now = Date()
        let onBattery = PowerManager.shared.isOnBattery()
        let thermal = ProcessInfo.processInfo.thermalState
        let footprintMB = Self.readProcessFootprintMB()

        let (sysW, batW): (Double?, Double?) = {
            let needPower = lock.withLock { forceRefresh || now.timeIntervalSince(lastPowerSampleAt) >= 0.8 }
            if needPower {
                let sampled = Self.readBatteryPowerTelemetry()
                lock.withLock {
                    cachedSystemWatts = sampled.systemLoadWatts
                    cachedBatteryWatts = sampled.batteryPowerWatts
                    lastPowerSampleAt = now
                    // Keep rolling lower bound during quiet phases as ambient Mac baseline (display + OS).
                    if let sw = sampled.systemLoadWatts, sw > 1 {
                        if let b = baselineSystemWatts {
                            if sw < b { baselineSystemWatts = sw }
                        } else {
                            baselineSystemWatts = sw
                        }
                    }
                }
                return sampled
            }
            return lock.withLock { (cachedSystemWatts, cachedBatteryWatts) }
        }()

        let pressure: Int = {
            let needPressure = lock.withLock { forceRefresh || now.timeIntervalSince(lastPressureSampleAt) >= 1.5 }
            if needPressure {
                let p = Self.readVMPressureLevel()
                lock.withLock {
                    cachedPressureLevel = p
                    lastPressureSampleAt = now
                }
                return p
            }
            return lock.withLock { cachedPressureLevel }
        }()

        return SystemPowerTelemetry(
            systemLoadWatts: sysW,
            batteryPowerWatts: batW,
            hippoFootprintMB: footprintMB,
            thermalState: thermal,
            vmPressureLevel: pressure,
            isOnBattery: onBattery
        )
    }

    /// Power a second of work costs above the quiet Mac. The measured mean already contains the pauses: a controller that
    /// used it as it is would settle at √(full power × cap) instead of the cap.
    public static func fullPower(meanWatts: Double, baselineWatts: Double, seconds: Double, workSeconds: Double) -> Double? {
        // Too little work to tell it from everything else that runs on the Mac.
        guard seconds >= 10, workSeconds >= 5 else { return nil }
        return max(0, meanWatts - baselineWatts) * seconds / min(workSeconds, seconds)
    }

    /// Other programs can only add to a reading, so the smallest of the last minutes is closest to the truth. Taking the
    /// newest one would let their power lengthen the pauses, which makes every second of work look more expensive still,
    /// until hardly anything is done.
    public static func estimatedFullPower(_ readings: [Double]) -> Double { min(100, readings.min() ?? assumedFullPowerWatts) }

    /// Answers of a language model are seconds long. A minute that begins or ends in the middle of one gives a reading that is
    /// too low, so the smallest is no measure here; the lower quarter still keeps out the power of other programs.
    /// The first readings may be far off as well (a busy Mac at the start looks like its idle state): the assumed value stands
    /// beside them until there are four.
    public static func estimatedAnswerPower(_ readings: [Double]) -> Double {
        if readings.count >= 4 { return min(100, readings.sorted()[readings.count / 4]) }
        let values = (readings + [assumedFullPowerWatts, assumedFullPowerWatts]).sorted()
        return min(100, values[values.count / 2])
    }

    /// Pause after `workSeconds` so that the mean power above the quiet Mac is the cap.
    public static func pause(afterWork workSeconds: Double, fullPowerWatts: Double, capWatts: Int) -> Double {
        guard capWatts > 0, fullPowerWatts > Double(capWatts) else { return 0 }
        return min(20, max(0.02, workSeconds) * (fullPowerWatts / Double(capWatts) - 1))
    }

    /// Learns the full power from a new reading; the work of the caller belongs to the next one.
    private func learnedFullPower(afterWork workSeconds: Double, baseline: Double?) -> Double {
        let reading = Self.readAccumulatedLoad()
        return lock.withLock { indexing.add(work: workSeconds, reading: reading, baseline: baseline, name: "indexing") }
    }

    /// The same for answers of a language model on this Mac.
    public func languageModelPower(afterWork workSeconds: Double) -> Double {
        let reading = Self.readAccumulatedLoad()
        return lock.withLock { languageModel.add(work: workSeconds, reading: reading, baseline: baselineSystemWatts, name: "llm") }
    }

    /// Watt target for language models on this Mac (0 = disabled).
    public static func llmWattCap(settings: HippoSettings, tier: EffectiveEnergyProfile.Tier) -> Int {
        switch settings.llmWattCapMode {
        case .off: return 0
        case .energySaver: return tier == .saver ? max(0, settings.llmWattCap) : 0
        case .always: return max(0, settings.llmWattCap)
        }
    }

    /// Active Watt target for the current power source (0 = disabled).
    public static func activeWattCap(
        onBattery: Bool,
        settings: HippoSettings = HippoSettingsManager.shared.settings
    ) -> Int {
        onBattery ? max(0, settings.batteryWattCap) : max(0, settings.acWattCap)
    }

    /// Pure closed-loop duty-cycle formula (unit-testable without hardware).
    /// Computes how long to pause after a work unit of `workSeconds` so average power stays near `targetWatts`.
    public static func recommendedPauseSeconds(
        afterWork workSeconds: Double,
        telemetry: SystemPowerTelemetry,
        baselineSystemWatts: Double?,
        batteryCapWatts: Int,
        acCapWatts: Int,
        isRemoteServer: Bool
    ) -> Double {
        guard !isRemoteServer else { return 0 }
        let work = max(0.02, workSeconds)
        let cap = telemetry.isOnBattery ? batteryCapWatts : acCapWatts

        // Thermal safety floor (applies regardless of explicit Watt cap).
        let thermalPause: Double = {
            switch telemetry.thermalState {
            case .critical: return 3.0
            case .serious: return min(3.5, max(0.5, work * 1.0))
            case .fair: return cap > 0 ? min(1.5, max(0.05, work * 0.25)) : 0
            default: return 0
            }
        }()

        guard cap > 0 else { return thermalPause }

        let measured: Double? = {
            if telemetry.isOnBattery, let bat = telemetry.batteryPowerWatts, bat > 0 {
                // On battery, BatteryPower directly measures real pack draw; subtract ambient baseline when known
                // so a bright display doesn't freeze Hippo, while still clamping hard above 1.35× cap.
                if let base = baselineSystemWatts, base > 0, bat > base {
                    let delta = bat - base
                    return bat > Double(cap) * 1.35 ? max(delta, bat * 0.75) : delta
                }
                return bat
            }
            if let sys = telemetry.systemLoadWatts, sys > 0 {
                if let base = baselineSystemWatts, base > 0 {
                    return max(0, sys - base)
                }
                return sys
            }
            return nil
        }()

        guard let power = measured, power > Double(cap) else {
            return thermalPause
        }

        // Duty-cycle law: busy_fraction = cap / power => pause = work * (power / cap - 1).
        let ratio = power / Double(cap)
        let wattPause = min(4.0, max(0.05, work * (ratio - 1.0)))
        return max(thermalPause, wattPause)
    }

    /// Pure concurrency limiter combining macOS VM Memory Pressure (`PressureGate`), thermals, and Watt cap.
    public static func effectiveConcurrencyLimit(
        requested: Int,
        telemetry: SystemPowerTelemetry,
        baselineSystemWatts: Double?,
        batteryCapWatts: Int,
        acCapWatts: Int,
        isRemoteServer: Bool
    ) -> Int {
        let base = max(1, requested)
        // Memory pressure brake: drop to 1 concurrent request whenever macOS reports WARNING (2) or CRITICAL (4).
        if telemetry.vmPressureLevel >= 2 {
            return 1
        }
        guard !isRemoteServer else { return base }
        if telemetry.thermalState == .serious || telemetry.thermalState == .critical {
            return 1
        }
        let cap = telemetry.isOnBattery ? batteryCapWatts : acCapWatts
        if cap > 0 {
            let pause = recommendedPauseSeconds(
                afterWork: 1.0,
                telemetry: telemetry,
                baselineSystemWatts: baselineSystemWatts,
                batteryCapWatts: batteryCapWatts,
                acCapWatts: acCapWatts,
                isRemoteServer: false
            )
            if pause >= 0.15 {
                return 1
            }
        }
        return base
    }

    /// Deterministic duty-cycle cooldown for Desktop Macs without battery power telemetry.
    /// Thermal safety pauses always apply on top.
    public static func desktopPauseSeconds(
        afterWork workSeconds: Double,
        budget: DesktopLoadBudget,
        telemetry: SystemPowerTelemetry,
        isRemoteServer: Bool
    ) -> Double {
        guard !isRemoteServer else { return 0 }
        let thermalPause = recommendedPauseSeconds(
            afterWork: workSeconds,
            telemetry: telemetry,
            baselineSystemWatts: nil,
            batteryCapWatts: 0,
            acCapWatts: 0,
            isRemoteServer: false
        )
        return max(thermalPause, budget.pauseSeconds(afterWork: workSeconds))
    }

    /// Computes live recommended pause for the current Mac state and settings.
    public func recommendedPause(
        afterWorkSeconds workSeconds: Double,
        isRemoteServer: Bool = false,
        settings: HippoSettings = HippoSettingsManager.shared.settings
    ) -> Double {
        let telemetry = currentTelemetry()
        let base = lock.withLock { baselineSystemWatts }
        let cap = Self.activeWattCap(onBattery: telemetry.isOnBattery, settings: settings)
        // Heat is judged via thermal state; MacBooks use learned full-power Watt control while
        // Desktop Macs without battery telemetry fall back to the optional Desktop duty-cycle budget.
        var pause = Self.recommendedPauseSeconds(
            afterWork: workSeconds,
            telemetry: telemetry,
            baselineSystemWatts: base,
            batteryCapWatts: 0,
            acCapWatts: 0,
            isRemoteServer: isRemoteServer
        )
        var usedDesktopBudget = false
        if !isRemoteServer {
            if cap > 0, telemetry.systemLoadWatts != nil {
                pause = max(pause, Self.pause(afterWork: workSeconds, fullPowerWatts: learnedFullPower(afterWork: workSeconds, baseline: base), capWatts: cap))
            } else if telemetry.systemLoadWatts == nil, settings.desktopLoadBudget != .full {
                let desktopPause = settings.desktopLoadBudget.pauseSeconds(afterWork: workSeconds)
                if desktopPause > pause {
                    pause = desktopPause
                    usedDesktopBudget = true
                }
            }
        }
        lock.withLock {
            if telemetry.vmPressureLevel >= 2 {
                lastThrottleNotice = "RAM-Bremse aktiv"
            } else if pause > 0.05 {
                if usedDesktopBudget {
                    lastThrottleNotice = "Desktop-Limit \(settings.desktopLoadBudget.dutyCyclePercent) % aktiv"
                } else {
                    lastThrottleNotice = cap > 0 ? "Watt-Limit \(cap) W aktiv" : "Thermik-Drosselung"
                }
            } else {
                lastThrottleNotice = nil
            }
        }
        return pause
    }

    /// Cooperatively sleeps for the recommended Watt/thermal cooldown pause (cancellation-safe).
    public func pauseIfNeeded(
        afterWorkSeconds workSeconds: Double,
        isRemoteServer: Bool = false,
        settings: HippoSettings = HippoSettingsManager.shared.settings
    ) async {
        let pause = recommendedPause(
            afterWorkSeconds: workSeconds,
            isRemoteServer: isRemoteServer,
            settings: settings
        )
        guard pause > 0.01 else { return }
        let steps = max(1, Int((pause / 0.15).rounded(.up)))
        let stepNs = UInt64((pause / Double(steps)) * 1_000_000_000)
        for _ in 0..<steps {
            if Task.isCancelled || PowerManager.shared.isCancelled() { return }
            try? await Task.sleep(nanoseconds: stepNs)
        }
    }

    // MARK: - User-Space macOS Sensors (Zero sudo)

    /// Reads `kern.memorystatus_vm_pressure_level` (1 = normal, 2 = warning, 4 = critical).
    public static func readVMPressureLevel() -> Int {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        let rc = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard rc == 0, level > 0 else { return 1 }
        return Int(level)
    }

    /// Reads Hippo's own physical footprint (`ri_phys_footprint`) in MiB via `proc_pid_rusage`.
    public static func readProcessFootprintMB() -> Double {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
            }
        }
        guard rc == 0 else { return 0 }
        return Double(info.ri_phys_footprint) / (1024.0 * 1024.0)
    }

    /// Reads `AppleSmartBattery` → `PowerTelemetryData` (`SystemLoad` & `BatteryPower`, mW → W).
    /// Returns `(nil, nil)` cleanly on Desktop Macs without a battery service.
    public static func readBatteryPowerTelemetry() -> (systemLoadWatts: Double?, batteryPowerWatts: Double?) {
        if ProcessInfo.processInfo.environment["HIPPO_FAKE_DESKTOP"] == "1" {
            return (nil, nil)
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (nil, nil) }
        defer { IOObjectRelease(service) }

        var sysW: Double?
        var batW: Double?

        if let rawTelemetry = IORegistryEntryCreateCFProperty(
            service, "PowerTelemetryData" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? [String: Any] {
            if let loadMW = numericDouble(rawTelemetry["SystemLoad"]), loadMW > 0 {
                sysW = loadMW / 1000.0
            }
            if let batMW = numericDouble(rawTelemetry["BatteryPower"]) {
                // Negative BatteryPower denotes discharging on Apple Silicon; normalize discharge to positive W.
                if batMW < 0 {
                    batW = abs(batMW) / 1000.0
                } else if batMW > 0, let sys = sysW, batMW / 1000.0 <= sys * 1.5 {
                    batW = batMW / 1000.0
                }
            }
        }

        // Fallback battery discharge computation from InstantAmperage (mA) × Voltage (mV).
        if batW == nil {
            let amp = (IORegistryEntryCreateCFProperty(service, "InstantAmperage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber)?.doubleValue
            let volt = (IORegistryEntryCreateCFProperty(service, "Voltage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber)?.doubleValue
            if let amp, let volt, amp < 0, volt > 0 {
                batW = abs(amp) * volt / 1_000_000.0
            }
        }
        return (sysW, batW)
    }

    /// Sum (mW) and number of the per-second system load values; macOS publishes both once a minute.
    static func readAccumulatedLoad() -> (sum: Double, count: Double)? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let telemetry = IORegistryEntryCreateCFProperty(service, "PowerTelemetryData" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any],
            let sum = numericDouble(telemetry["AccumulatedSystemLoad"]), let count = numericDouble(telemetry["SystemLoadAccumulatorCount"]) else { return nil }
        return (sum, count)
    }

    private static func numericDouble(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let i = any as? Int { return Double(i) }
        if let u = any as? UInt64 { return Double(u) }
        if let d = any as? Double { return d }
        return nil
    }
}
