import Foundation
import IOKit.ps

/// Concrete runtime parameters derived from the active energy tier (Saver / Balanced / Maximum).
/// Every tier produces real, measurable differences in parallelism, batching, context size, MLX cache cap, and idle unload.
public struct EffectiveEnergyProfile: Equatable, Sendable {
    public enum Tier: String, Equatable, Sendable {
        case saver
        case balanced
        case maximum

        public var displayName: String {
            switch self {
            case .saver: return "Energiesparen"
            case .balanced: return "Ausgewogen"
            case .maximum: return "Maximal"
            }
        }
    }

    public let tier: Tier
    /// Parallel PDF rendering / Vision OCR workers per window.
    public let renderWorkers: Int
    /// Dispatch QoS for CPU-heavy PDF/vision workers (`.background` schedules onto Apple Silicon E-cores).
    public let workerQoS: DispatchQoS.QoSClass
    /// Chunks embedded per batch when building/updating vector spaces.
    public let embedBatchChunks: Int
    /// llama.cpp context / batch tokens (measured on M5 Pro: 2048 w/ Flash Attention is the throughput/RAM sweet spot).
    public let llamaContextTokens: Int
    /// llama.cpp parallel sequences per batch.
    public let llamaMaxSequences: Int
    /// llama.cpp CPU threads for tokenization/batch orchestration.
    public let llamaThreads: Int
    /// Reranker batch tokens and parallel sequences.
    public let rerankerBatchTokens: Int
    public let rerankerMaxSequences: Int
    /// MLX buffer cache limit in bytes (prevents unbounded Metal pool growth).
    public let mlxCacheLimitBytes: Int
    /// MLX batch size for length-sorted document encoding.
    public let mlxBatchSize: Int
    /// Whether to overlap next document's PDF/Vision extraction with current document's GPU embedding.
    public let prefetchNextDocument: Bool
    /// Prefer Apple Neural Engine (Core ML) for indexing (0% GPU load) when installed.
    public let preferANEForIndexing: Bool
    /// Concurrent Core ML / ANE async predictions kept in flight during batching/reranking (1 Saver, 2 Balanced, 4 Max).
    public let coreMLConcurrency: Int
    /// Parallel audio transcription workers when importing multiple lecture recordings (1 Saver/Balanced, 2–3 Max).
    public let maxConcurrentASRWorkers: Int
    /// Maximum tokens per single text chunk before truncation (default 512 covers 100% of library chunks).
    public let maxChunkTokens: Int
    /// Allow simultaneous GPU (llama.cpp) + ANE (Core ML) dual-engine bulk indexing in Maximum mode.
    public let enableDualGPUAndANE: Bool
    /// Separate idle unload timeouts (seconds) for vision/mmproj, reranker, transcription, and text embedder.
    public let visionIdleTimeoutSeconds: TimeInterval
    public let rerankerIdleTimeoutSeconds: TimeInterval
    public let audioIdleTimeoutSeconds: TimeInterval

    public static func forTier(
        _ tier: Tier,
        cores: Int = ProcessInfo.processInfo.activeProcessorCount,
        settings: HippoSettings? = nil
    ) -> EffectiveEnergyProfile {
        var base: EffectiveEnergyProfile
        switch tier {
        case .saver:
            base = EffectiveEnergyProfile(
                tier: .saver,
                renderWorkers: 1,
                workerQoS: .background,
                embedBatchChunks: 12,
                llamaContextTokens: 512,
                llamaMaxSequences: 8,
                llamaThreads: min(2, max(1, cores)),
                rerankerBatchTokens: 2048,
                rerankerMaxSequences: 4,
                mlxCacheLimitBytes: 64 * 1024 * 1024,
                mlxBatchSize: 4,
                prefetchNextDocument: false,
                preferANEForIndexing: true,
                coreMLConcurrency: 1,
                maxConcurrentASRWorkers: 1,
                maxChunkTokens: 512,
                enableDualGPUAndANE: false,
                visionIdleTimeoutSeconds: 30,
                rerankerIdleTimeoutSeconds: 60,
                audioIdleTimeoutSeconds: 45
            )
        case .balanced:
            let half = max(2, min(4, cores / 2))
            base = EffectiveEnergyProfile(
                tier: .balanced,
                renderWorkers: half,
                workerQoS: .default,
                embedBatchChunks: 32,
                llamaContextTokens: 1024,
                llamaMaxSequences: 16,
                llamaThreads: max(4, min(6, cores / 2)),
                rerankerBatchTokens: 4096,
                rerankerMaxSequences: 8,
                mlxCacheLimitBytes: 192 * 1024 * 1024,
                mlxBatchSize: 8,
                prefetchNextDocument: false,
                preferANEForIndexing: false,
                coreMLConcurrency: 2,
                maxConcurrentASRWorkers: 1,
                maxChunkTokens: 512,
                enableDualGPUAndANE: false,
                visionIdleTimeoutSeconds: 60,
                rerankerIdleTimeoutSeconds: 180,
                audioIdleTimeoutSeconds: 90
            )
        case .maximum:
            base = EffectiveEnergyProfile(
                tier: .maximum,
                renderWorkers: min(14, max(4, cores)),
                workerQoS: .userInitiated,
                embedBatchChunks: 96,
                llamaContextTokens: 2048,
                llamaMaxSequences: 32,
                llamaThreads: max(6, min(12, cores)),
                rerankerBatchTokens: 8192,
                rerankerMaxSequences: 16,
                mlxCacheLimitBytes: 512 * 1024 * 1024,
                mlxBatchSize: 16,
                prefetchNextDocument: true,
                preferANEForIndexing: false,
                coreMLConcurrency: 4,
                maxConcurrentASRWorkers: min(3, max(2, cores / 4)),
                maxChunkTokens: 512,
                enableDualGPUAndANE: settings?.allowDualGPUAndANEInMaxMode ?? true,
                visionIdleTimeoutSeconds: 180,
                rerankerIdleTimeoutSeconds: 600,
                audioIdleTimeoutSeconds: 180
            )
        }
        guard let s = settings else { return base }
        let workers = s.advancedRenderWorkers > 0 ? max(1, min(cores, s.advancedRenderWorkers)) : base.renderWorkers
        let batch = s.advancedEmbedBatchChunks > 0 ? max(4, min(256, s.advancedEmbedBatchChunks)) : base.embedBatchChunks
        let ctx = s.advancedLlamaContextTokens > 0 ? max(512, min(8192, s.advancedLlamaContextTokens)) : base.llamaContextTokens
        let mlxBytes = s.advancedMLXCacheLimitMB > 0 ? max(32, min(4096, s.advancedMLXCacheLimitMB)) * 1024 * 1024 : base.mlxCacheLimitBytes
        let chunkLimit = s.advancedMaxChunkTokens > 0 ? max(256, min(ctx, s.advancedMaxChunkTokens)) : base.maxChunkTokens
        let seqs = max(base.llamaMaxSequences, min(64, ctx / 128))
        return EffectiveEnergyProfile(
            tier: base.tier,
            renderWorkers: workers,
            workerQoS: base.workerQoS,
            embedBatchChunks: batch,
            llamaContextTokens: ctx,
            llamaMaxSequences: seqs,
            llamaThreads: base.llamaThreads,
            rerankerBatchTokens: base.rerankerBatchTokens,
            rerankerMaxSequences: base.rerankerMaxSequences,
            mlxCacheLimitBytes: mlxBytes,
            mlxBatchSize: base.mlxBatchSize,
            prefetchNextDocument: base.prefetchNextDocument,
            preferANEForIndexing: base.preferANEForIndexing,
            coreMLConcurrency: base.coreMLConcurrency,
            maxConcurrentASRWorkers: base.maxConcurrentASRWorkers,
            maxChunkTokens: chunkLimit,
            enableDualGPUAndANE: tier == .maximum ? s.allowDualGPUAndANEInMaxMode : false,
            visionIdleTimeoutSeconds: base.visionIdleTimeoutSeconds,
            rerankerIdleTimeoutSeconds: base.rerankerIdleTimeoutSeconds,
            audioIdleTimeoutSeconds: base.audioIdleTimeoutSeconds
        )
    }
}

public extension Notification.Name {
    /// Posted on the main queue whenever power source (AC/battery) or macOS Low Power Mode changes.
    static let hippoPowerStateChanged = Notification.Name("HippoPowerStateChanged")
}

public final class PowerManager: @unchecked Sendable {
    public static let shared = PowerManager()

    private let lock = NSLock()
    private var manualPause: Bool = false
    private var cancelGeneration: UInt64 = 0
    private var cancelledPaths: Set<String> = []
    private var cachedOnBattery: Bool = false
    private var cachedLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var observerInstalled = false
    private var runLoopSource: CFRunLoopSource?

    private init() {
        refreshPowerSnapshot()
    }

    /// Installs event-driven IOKit power source & Low Power Mode observers on the main run loop (zero polling).
    /// Safe to call multiple times; runs once per process.
    @MainActor
    public func startMonitoring() {
        let shouldInstall = lock.withLock { () -> Bool in
            if observerInstalled { return false }
            observerInstalled = true
            return true
        }
        guard shouldInstall else { return }
        refreshPowerSnapshot()

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let mgr = Unmanaged<PowerManager>.fromOpaque(ctx).takeUnretainedValue()
            mgr.handlePowerEvent()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            lock.withLock { runLoopSource = source }
        }

        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handlePowerEvent()
        }
    }

    private func handlePowerEvent() {
        let changed = refreshPowerSnapshot()
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .hippoPowerStateChanged, object: nil)
            }
        }
    }

    @discardableResult
    public func refreshPowerSnapshot() -> Bool {
        let battery = Self.queryBatteryHardware()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return lock.withLock {
            let changed = (cachedOnBattery != battery) || (cachedLowPowerMode != lowPower)
            cachedOnBattery = battery
            cachedLowPowerMode = lowPower
            return changed
        }
    }

    // MARK: - Manual Pause & Cancellation Control (works across GCD worker threads and Swift Tasks)

    public var isManuallyPaused: Bool {
        lock.withLock { manualPause }
    }

    public func setManuallyPaused(_ paused: Bool) {
        lock.withLock { manualPause = paused }
    }

    public var currentCancelGeneration: UInt64 {
        lock.withLock { cancelGeneration }
    }

    public func requestCancelAllIndexing() {
        lock.withLock {
            cancelGeneration &+= 1
            manualPause = false
            cancelledPaths.removeAll()
        }
    }

    public func requestCancelDocument(path: String) {
        let std = (path as NSString).standardizingPath
        lock.withLock { _ = cancelledPaths.insert(std) }
    }

    public func clearCancelledDocument(path: String) {
        let std = (path as NSString).standardizingPath
        lock.withLock { _ = cancelledPaths.remove(std) }
    }

    public func isCancelled(generation: UInt64? = nil, path: String? = nil) -> Bool {
        if Task.isCancelled { return true }
        let std = path.map { ($0 as NSString).standardizingPath }
        return lock.withLock {
            if let generation, cancelGeneration != generation { return true }
            if let std, cancelledPaths.contains(std) { return true }
            return false
        }
    }

    private static func queryBatteryHardware() -> Bool {
        if ProcessInfo.processInfo.environment["HIPPO_FAKE_BATTERY"] == "1" {
            return true
        }
        if let debugDir = ProcessInfo.processInfo.environment["HIPPO_DEBUG_DIR"], !debugDir.isEmpty,
           FileManager.default.fileExists(atPath: (debugDir as NSString).appendingPathComponent("fake-battery")) {
            return true
        }
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for source in sources {
            if let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
               let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                if state == (kIOPSBatteryPowerValue as String) {
                    return true
                }
            }
        }
        return false
    }

    /// Prüft, ob der Mac aktuell rein auf internem Akku läuft (ereignisbasiert gecacht, in Tests live).
    public func isOnBattery() -> Bool {
        if ProcessInfo.processInfo.environment["HIPPO_FAKE_BATTERY"] == "1" {
            return true
        }
        if let debugDir = ProcessInfo.processInfo.environment["HIPPO_DEBUG_DIR"], !debugDir.isEmpty,
           FileManager.default.fileExists(atPath: (debugDir as NSString).appendingPathComponent("fake-battery")) {
            return true
        }
        let installed = lock.withLock { observerInstalled }
        if installed {
            return lock.withLock { cachedOnBattery }
        }
        return Self.queryBatteryHardware()
    }

    /// Prüft, ob der macOS Stromsparmodus (Low Power Mode) aktiv ist.
    public func isLowPowerMode() -> Bool {
        let installed = lock.withLock { observerInstalled }
        if installed {
            return lock.withLock { cachedLowPowerMode }
        }
        return ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// Liefert das aktuell wirksame Indizierungs-Tempo (am Netzteil: `throttlingMode`, auf Akku: `batteryThrottlingMode`).
    /// macOS Low Power Mode erzwingt `.ecoSilent`.
    public func activeThrottlingMode(settings: HippoSettings = HippoSettingsManager.shared.settings) -> IndexingThrottleMode {
        if isLowPowerMode() { return .ecoSilent }
        return isOnBattery() ? settings.batteryThrottlingMode : settings.throttlingMode
    }

    /// Resolves the concrete runtime profile (workers, batch size, llama context, MLX cache cap, idle unload).
    public func effectiveProfile(settings: HippoSettings = HippoSettingsManager.shared.settings) -> EffectiveEnergyProfile {
        let throttle = activeThrottlingMode(settings: settings)
        let tier: EffectiveEnergyProfile.Tier
        switch throttle {
        case .ecoSilent: tier = .saver
        case .balanced: tier = .balanced
        case .turbo: tier = .maximum
        }
        return EffectiveEnergyProfile.forTier(tier, settings: settings)
    }

    /// Gibt Auskunft, ob eine rechenintensive Indizierung basierend auf den Benutzereinstellungen gestartet werden darf.
    public func canRunIndexing(settings: HippoSettings = HippoSettingsManager.shared.settings) -> (canRun: Bool, reason: String?) {
        if isManuallyPaused {
            return (false, "Pausiert: Manuell pausiert.")
        }
        if settings.pauseOnLowPowerMode && isLowPowerMode() {
            return (false, "Pausiert: macOS Stromsparmodus (Low Power Mode) ist aktiv.")
        }
        if settings.indexOnlyOnACPower && isOnBattery() {
            return (false, "Pausiert: Mac läuft auf Akku (Einstellung: 'Auf Akku pausieren').")
        }
        return (true, nil)
    }

    /// Blocks while indexing is not allowed (manual pause / battery / Low Power Mode, according to the *current* settings)
    /// and returns as soon as it is allowed again. Throws `CancellationError` within ~120 ms when cancelled.
    public func waitUntilIndexingAllowed(
        generation: UInt64? = nil,
        path: String? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws {
        var lastReportedReason: String?
        while true {
            if isCancelled(generation: generation, path: path) { throw CancellationError() }
            let (ok, reason) = canRunIndexing(settings: HippoSettingsManager.shared.settings)
            if ok { break }
            let msg = reason ?? "Pausiert"
            if lastReportedReason != msg {
                progress?(msg)
                lastReportedReason = msg
            }
            Thread.sleep(forTimeInterval: 0.12)
        }
        if lastReportedReason != nil { progress?("Fortgesetzt") }
    }

    /// Async variant for actor code: waits without blocking the actor (searches keep working during a pause).
    public func waitUntilIndexingAllowedAsync(
        generation: UInt64? = nil,
        path: String? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws {
        var lastReportedReason: String?
        while true {
            if isCancelled(generation: generation, path: path) { throw CancellationError() }
            let (ok, reason) = canRunIndexing(settings: HippoSettingsManager.shared.settings)
            if ok { break }
            let msg = reason ?? "Pausiert"
            if lastReportedReason != msg {
                progress?(msg)
                lastReportedReason = msg
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        if lastReportedReason != nil { progress?("Fortgesetzt") }
    }

    /// Pause between pages from the *current* effective throttling setting (AC vs. battery; changes apply immediately).
    public func throttlePause(generation: UInt64? = nil, path: String? = nil) {
        let ns = activeThrottlingMode().delayNanoseconds
        guard ns > 0 else { return }
        let totalUs = min(ns / 1000, UInt64(UInt32.max))
        let sliceUs: UInt64 = 30_000
        var waited: UInt64 = 0
        while waited < totalUs {
            if isCancelled(generation: generation, path: path) { return }
            let step = min(sliceUs, totalUs - waited)
            usleep(useconds_t(step))
            waited += step
        }
    }

    /// Pause after an embedding step that took `seconds`: combines the active mode's duty factor with
    /// the closed-loop `PowerBudgetController` Watt-Cap & thermal safety pause.
    public func applyDutyCycle(afterWork seconds: Double) async {
        let mode = activeThrottlingMode()
        let modePause: Double = mode == .turbo
            ? 0
            : min(3.0, max(Double(mode.delayNanoseconds) / 1e9, seconds * mode.dutyFactor))
        let wattPause = PowerBudgetController.shared.recommendedPause(
            afterWorkSeconds: seconds,
            isRemoteServer: false
        )
        let pause = max(modePause, wattPause)
        guard pause > 0.01 else { return }
        let steps = max(1, Int((pause / 0.15).rounded(.up)))
        let stepNs = UInt64((pause / Double(steps)) * 1_000_000_000)
        for _ in 0..<steps {
            if Task.isCancelled || isCancelled() { return }
            try? await Task.sleep(nanoseconds: stepNs)
        }
    }

    /// Wartet entsprechend des gewählten Throttling-Modus, um die CPU/GPU-Temperatur und den Akkuverbrauch zu schonen.
    public func applyThrottlingDelay(mode: IndexingThrottleMode) async {
        let ns = mode.delayNanoseconds
        if ns > 0 {
            try? await Task.sleep(nanoseconds: ns)
        }
    }
}
