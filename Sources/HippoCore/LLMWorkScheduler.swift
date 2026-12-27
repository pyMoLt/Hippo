import Foundation

/// How Hippo schedules parallel LLM requests (Continuous Batching) for Create & background indexing tasks.
/// Interactive search answers (`Find`) always remain single-stream for minimum Time-to-First-Token (TTFT).
public enum LLMBatchingMode: String, Codable, CaseIterable, Sendable {
    /// Follows active energy tier: Saver = 1, Balanced = 2 (remote 4), Maximum = profile limit.
    case automatic = "automatic"
    /// Always uses the endpoint profile's `maxParallelRequests` (still guarded by VM PressureGate & local Watt-Cap).
    case enabled = "enabled"
    /// Forces strict single-stream execution even in Create & indexing pipelines.
    case disabled = "disabled"

    public var displayName: String {
        switch self {
        case .automatic: return "Automatisch (Energiemodus)"
        case .enabled: return "Immer aktiv"
        case .disabled: return "Aus (Einzel-Stream)"
        }
    }
}

/// Prefix-cache-friendly prompt layout.
/// Keeping `stableSystemPrefix` byte-identical across all parallel items of a Create/enrichment job lets
/// oMLX / LM Studio reuse their SSD KV-cache and skip re-prefilling the system & glossary prefix.
public struct CachedPromptParts: Equatable, Sendable {
    public var stableSystemPrefix: String
    public var variableUserPrompt: String

    public init(stableSystemPrefix: String, variableUserPrompt: String) {
        self.stableSystemPrefix = stableSystemPrefix
        self.variableUserPrompt = variableUserPrompt
    }
}

/// Live runtime status of `LLMWorkScheduler` for Create dashboards & status indicators.
public struct LLMSchedulerSnapshot: Equatable, Sendable {
    public var activeSlots: Int
    public var maxSlots: Int
    public var pressureThrottled: Bool
    public var wattThrottled: Bool

    public init(activeSlots: Int = 0, maxSlots: Int = 1, pressureThrottled: Bool = false, wattThrottled: Bool = false) {
        self.activeSlots = activeSlots
        self.maxSlots = maxSlots
        self.pressureThrottled = pressureThrottled
        self.wattThrottled = wattThrottled
    }
}

/// Detects and trims local-LLM generation loops (repeating tails are cut back to their first occurrence).
/// Legitimate Markdown tables or lists vary per row, whereas degenerate loops repeat identical blocks >= 4× over >= 1,200 chars.
public enum LLMRepetitionGuard {
    public static let minRepeats = 4
    public static let minSpan = 1200
    public static let minBlock = 30
    public static let maxBlock = 2000

    /// Returns the repeating block length (in UTF-16/Character scalars) if `text` ends in a generation loop, else 0.
    public static func repeatingTailLength(in text: String) -> Int {
        let chars = Array(text)
        guard chars.count >= minSpan else { return 0 }

        let maxWindow = max(minSpan, minRepeats * maxBlock) * 2
        let sliceStart = max(0, chars.count - maxWindow)
        let window = Array(chars[sliceStart...])
        let end = window.count
        guard end >= minBlock * 2 else { return 0 }

        let probe = Array(window[(end - minBlock)..<end])

        // Search backwards for occurrences of `probe` ending strictly before `end`.
        var pos = end - minBlock - 1
        while pos >= 0 {
            if window[pos] == probe[0] {
                var matched = true
                for k in 1..<minBlock {
                    if window[pos + k] != probe[k] {
                        matched = false
                        break
                    }
                }
                if matched {
                    let period = end - (pos + minBlock)
                    if period > maxBlock {
                        return 0
                    }
                    if period >= minBlock {
                        let repeats = max(minRepeats, (minSpan + period - 1) / period)
                        if period * repeats <= end {
                            let blockStart = end - period
                            var allEqual = true
                            for r in 1..<repeats {
                                let cmpStart = end - (r + 1) * period
                                for j in 0..<period {
                                    if window[cmpStart + j] != window[blockStart + j] {
                                        allEqual = false
                                        break
                                    }
                                }
                                if !allEqual { break }
                            }
                            if allEqual {
                                return period
                            }
                        }
                    }
                }
            }
            pos -= 1
        }
        return 0
    }

    /// Trims a trailing repetition loop down to a single clean copy of the repeated block.
    public static func sanitize(_ text: String) -> (text: String, wasTruncated: Bool) {
        let period = repeatingTailLength(in: text)
        guard period > 0 else { return (text, false) }
        var chars = Array(text)
        let block = Array(chars[(chars.count - period)...])
        while chars.count >= 2 * period {
            let prevStart = chars.count - 2 * period
            var equal = true
            for i in 0..<period {
                if chars[prevStart + i] != block[i] {
                    equal = false
                    break
                }
            }
            if !equal { break }
            chars.removeLast(period)
        }
        return (String(chars), true)
    }
}

/// Spaces out requests to language models on this Mac so that their mean power stays at the watt cap.
///
/// A server cannot be slowed down from outside while it writes an answer. What the app decides is when the next request
/// starts: the pause after an answer follows from its length and the learned power. Requests run one after the other,
/// because two answers at a time would double the power.
public final class LLMPowerPacer: @unchecked Sendable {
    public static let shared = LLMPowerPacer()

    private let lock = NSLock()
    private var running: UUID?
    private var nextStart = Date.distantPast
    private let fullPower: @Sendable (Double) -> Double
    /// Work of the running request is reported up to here.
    private var reportedUntil = Date.distantPast
    private var lastFinish = Date.distantPast
    private var isObserving = false

    /// Nobody waits longer than this for an answer.
    static let longestPause = 90.0

    /// `fullPower`: watts above the quiet Mac while a model writes; it is told the seconds of work since the last call.
    public init(fullPower: @escaping @Sendable (Double) -> Double = { PowerBudgetController.shared.languageModelPower(afterWork: $0) }) {
        self.fullPower = fullPower
    }

    /// Permission for one request; `finish` starts the pause. Finishing twice does no harm.
    public struct Ticket: Sendable, Equatable {
        public static func == (a: Ticket, b: Ticket) -> Bool { a.id == b.id }
        let id: UUID, started: Date, capWatts: Int, pacer: LLMPowerPacer
        public func finish() { pacer.finish(self) }
    }

    static func pause(afterSeconds seconds: Double, watts: Double, capWatts: Int) -> Double {
        guard capWatts > 0, seconds > 0, watts > Double(capWatts) else { return 0 }
        return min(longestPause, seconds * (watts / Double(capWatts) - 1))
    }

    /// Waits until the next request may start; nil at once when there is no cap. `onWait` is told once that there is a wait.
    public func begin(capWatts: Int, onWait: (@Sendable () -> Void)? = nil) async throws -> Ticket? {
        guard capWatts > 0 else { return nil }
        let id = UUID()
        var announced = false
        while true {
            try Task.checkCancellation()
            let wait: Double? = lock.withLock {
                if running != nil { return 0.1 }
                let rest = nextStart.timeIntervalSinceNow
                if rest > 0 { return min(rest, 0.25) }
                running = id
                reportedUntil = Date()
                return nil
            }
            guard let wait else {
                observe()
                return Ticket(id: id, started: Date(), capWatts: capWatts, pacer: self)
            }
            if !announced { onWait?(); announced = true }
            try await Task.sleep(for: .seconds(wait))
        }
    }

    private func finish(_ ticket: Ticket) {
        guard lock.withLock({ running == ticket.id }) else { return }
        let watts = reportWork()
        let pause = Self.pause(afterSeconds: Date().timeIntervalSince(ticket.started), watts: watts, capWatts: ticket.capWatts)
        lock.withLock {
            guard running == ticket.id else { return }
            running = nil
            lastFinish = Date()
            nextStart = lastFinish.addingTimeInterval(pause)
        }
    }

    private func reportWork() -> Double {
        let seconds = lock.withLock { () -> Double in
            guard running != nil else { return 0 }
            let now = Date()
            defer { reportedUntil = now }
            return max(0, now.timeIntervalSince(reportedUntil))
        }
        return fullPower(seconds)
    }

    /// Reports the work every second while requests run and until the next minute reading of the Mac. Reported only at the
    /// end of an answer, the work would be counted to the wrong minute, and the power learned from it would be far off.
    private func observe() {
        let starts = lock.withLock { () -> Bool in
            defer { isObserving = true }
            return !isObserving
        }
        guard starts else { return }
        Task.detached(priority: .utility) { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                _ = self.reportWork()
                let isDone = self.lock.withLock { () -> Bool in
                    guard self.running == nil, Date().timeIntervalSince(self.lastFinish) > 90 else { return false }
                    self.isObserving = false
                    return true
                }
                if isDone { return }
            }
        }
    }
}

/// Bounded, order-preserving parallel LLM work scheduler with macOS VM PressureGate. The watt cap is kept by `LLMPowerPacer`.
public actor LLMWorkScheduler {
    public static let shared = LLMWorkScheduler()

    private var activeSlots: Int = 0
    private var lastMaxSlots: Int = 1
    private var lastPressureThrottled: Bool = false
    private var lastWattThrottled: Bool = false

    public init() {}

    public func snapshot() -> LLMSchedulerSnapshot {
        LLMSchedulerSnapshot(
            activeSlots: activeSlots,
            maxSlots: lastMaxSlots,
            pressureThrottled: lastPressureThrottled,
            wattThrottled: lastWattThrottled
        )
    }

    /// Resolves how many concurrent LLM requests are allowed for Create / enrichment workloads
    /// based on settings, endpoint profile, active energy tier, hardware memory class, VM pressure, and local Watt cap.
    public static func resolvedConcurrency(
        settings: HippoSettings,
        profile: LLMServerProfile?,
        energyTier: EffectiveEnergyProfile.Tier,
        telemetry: SystemPowerTelemetry,
        baselineSystemWatts: Double? = nil,
        hardware: HippoHardwareProfile = .current
    ) -> Int {
        let isRemote = profile?.isRemote ?? false
        let profileCap = max(1, min(8, profile?.maxParallelRequests ?? (isRemote ? 6 : 4)))
        let memClass = settings.resolvedMemoryClass(for: hardware)
        let localSafeCap = hardware.maxSafeLocalLLMConcurrency(memoryClass: memClass)

        let desired: Int
        // With a watt cap the requests run one after the other anyway.
        if !isRemote, PowerBudgetController.llmWattCap(settings: settings, tier: energyTier) > 0 { return 1 }
        switch settings.llmBatchingMode {
        case .disabled:
            desired = 1
        case .enabled:
            desired = profileCap
        case .automatic:
            switch energyTier {
            case .saver:
                desired = isRemote ? min(2, profileCap) : 1
            case .balanced:
                desired = min(isRemote ? 4 : min(2, localSafeCap), profileCap)
            case .maximum:
                desired = isRemote ? profileCap : min(profileCap, localSafeCap)
            }
        }

        return PowerBudgetController.effectiveConcurrencyLimit(
            requested: desired,
            telemetry: telemetry,
            baselineSystemWatts: baselineSystemWatts,
            batteryCapWatts: 0,
            acCapWatts: 0,
            isRemoteServer: isRemote
        )
    }

    /// Convenience resolver for the currently configured provider of a given `AITask`.
    public static func resolvedConcurrency(
        for task: AITask,
        settings: HippoSettings = HippoSettingsManager.shared.settings
    ) -> (limit: Int, isRemote: Bool) {
        let providerID = settings.provider(for: task)
        if AnswerProviderID.isBuiltIn(providerID) {
            return (1, false)
        }
        let profile = settings.llmProfiles.first(where: { $0.id == providerID }) ?? settings.activeLLMProfile
        let tier = PowerManager.shared.effectiveProfile(settings: settings).tier
        let telemetry = PowerBudgetController.shared.currentTelemetry()
        let base = PowerBudgetController.shared.currentBaselineWatts
        let limit = resolvedConcurrency(
            settings: settings,
            profile: profile,
            energyTier: tier,
            telemetry: telemetry,
            baselineSystemWatts: base
        )
        return (limit, profile?.isRemote ?? false)
    }

    /// Executes `items` with bounded concurrency, stable output ordering, VM-pressure serialization (`PressureGate`),
    /// and adaptive local Watt-Cap pacing.
    public func runBounded<Item: Sendable, Output: Sendable>(
        items: [Item],
        maxConcurrency: Int,
        isRemote: Bool = false,
        settings: HippoSettings = HippoSettingsManager.shared.settings,
        telemetryProvider: (@Sendable () -> SystemPowerTelemetry)? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil,
        work: @escaping @Sendable (Item) async throws -> Output
    ) async throws -> [Output] {
        guard !items.isEmpty else { return [] }
        let cap = max(1, min(8, maxConcurrency))
        lastMaxSlots = cap

        if !isRemote {
            PowerBudgetController.shared.beginWorkloadSession()
        }

        let results = OrderedSlotBuffer<Output>(count: items.count)
        let counter = ProgressCounter(total: items.count, onProgress: onProgress)
        let readTelemetry: @Sendable () -> SystemPowerTelemetry = telemetryProvider ?? {
            PowerBudgetController.shared.currentTelemetry()
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                try await acquireSlot(limit: cap, readTelemetry: readTelemetry)

                group.addTask { [self] in
                    let startedAt = Date()
                    do {
                        try Task.checkCancellation()
                        let value = try await work(item)
                        results.set(value, at: index)
                        let elapsed = Date().timeIntervalSince(startedAt)
                        await self.releaseSlot(afterWorkSeconds: elapsed, isRemote: isRemote, settings: settings, readTelemetry: readTelemetry)
                        counter.increment()
                    } catch {
                        await self.releaseSlot(afterWorkSeconds: 0, isRemote: true, settings: settings, readTelemetry: readTelemetry)
                        throw error
                    }
                }
            }
            try await group.waitForAll()
        }

        return try results.extractAll()
    }

    private func acquireSlot(
        limit: Int,
        readTelemetry: @Sendable () -> SystemPowerTelemetry
    ) async throws {
        while true {
            try Task.checkCancellation()
            let telemetry = readTelemetry()
            let underPressure = telemetry.vmPressureLevel >= 2
            lastPressureThrottled = underPressure
            let effectiveCap = underPressure ? 1 : limit
            if activeSlots < effectiveCap {
                activeSlots += 1
                return
            }
            try await Task.sleep(nanoseconds: underPressure ? 250_000_000 : 25_000_000)
        }
    }

    private func releaseSlot(
        afterWorkSeconds workSeconds: Double,
        isRemote: Bool,
        settings: HippoSettings,
        readTelemetry: @Sendable () -> SystemPowerTelemetry
    ) async {
        // The slot is free only after the pause; otherwise the next request would start during it.
        defer { activeSlots = max(0, activeSlots - 1) }
        guard !isRemote, workSeconds > 0 else { return }
        let telemetry = readTelemetry()
        let pause = PowerBudgetController.recommendedPauseSeconds(
            afterWork: workSeconds,
            telemetry: telemetry,
            baselineSystemWatts: PowerBudgetController.shared.currentBaselineWatts,
            batteryCapWatts: 0,
            acCapWatts: 0,
            isRemoteServer: false
        )
        lastWattThrottled = pause > 0.05
        if pause > 0.01 {
            let steps = max(1, Int((pause / 0.15).rounded(.up)))
            let stepNs = UInt64((pause / Double(steps)) * 1_000_000_000)
            for _ in 0..<steps {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: stepNs)
            }
        }
    }
}

private final class OrderedSlotBuffer<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [T?]

    init(count: Int) {
        self.slots = Array(repeating: nil, count: count)
    }

    func set(_ value: T, at index: Int) {
        lock.withLock { slots[index] = value }
    }

    func extractAll() throws -> [T] {
        try lock.withLock {
            var out: [T] = []
            out.reserveCapacity(slots.count)
            for slot in slots {
                guard let v = slot else {
                    throw NSError(domain: "LLMWorkScheduler", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Paralleler KI-Auftrag unvollständig beendet.".localizedText()
                    ])
                }
                out.append(v)
            }
            return out
        }
    }
}

private final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0
    private let total: Int
    private let onProgress: (@Sendable (Int, Int) -> Void)?

    init(total: Int, onProgress: (@Sendable (Int, Int) -> Void)?) {
        self.total = total
        self.onProgress = onProgress
    }

    func increment() {
        let current = lock.withLock { () -> Int in
            done += 1
            return done
        }
        onProgress?(current, total)
    }
}
