import Darwin
import Foundation

/// User-selectable Apple Silicon unified memory tier for scaling workers,
/// batch sizes, llama.cpp context, MLX buffer cache, and local LLM concurrency.
/// Macs with more than 64 GB of unified memory map cleanly to `.gb64`.
public enum HardwareMemoryTierSetting: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case gb16 = "gb16"
    case gb24 = "gb24"
    case gb48 = "gb48"
    case gb64 = "gb64"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .gb16: return "16 GB"
        case .gb24: return "24 GB"
        case .gb48: return "48 GB"
        case .gb64: return "64 GB+"
        }
    }
}

/// Concrete unified memory class resolved from hardware detection or manual override.
public enum HardwareMemoryClass: Int, Comparable, CaseIterable, Sendable {
    case gb16 = 16
    case gb24 = 24
    case gb48 = 48
    case gb64 = 64

    public static func < (lhs: HardwareMemoryClass, rhs: HardwareMemoryClass) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public static func from(physicalMemoryGB: Int) -> HardwareMemoryClass {
        switch physicalMemoryGB {
        case ..<19: return .gb16
        case 19...36: return .gb24
        case 37...56: return .gb48
        default: return .gb64
        }
    }

    public var label: String {
        self == .gb64 ? "64 GB+" : "\(rawValue) GB"
    }
}

/// Generation-agnostic Apple Silicon chip tier (M1 through M6+ and beyond).
/// Distinguishes GPU core counts and memory bandwidth even when two Macs share RAM size.
public enum AppleSiliconTier: String, Equatable, Sendable {
    case base
    case pro
    case max
    case ultra

    public static func from(chipName: String) -> AppleSiliconTier {
        let lower = chipName.lowercased()
        if lower.contains("ultra") { return .ultra }
        if lower.contains("max") { return .max }
        if lower.contains("pro") { return .pro }
        return .base
    }
}

/// One CPU performance level reported dynamically by `sysctl hw.perflevel{N}.name`
/// and `hw.perflevel{N}.physicalcpu` (for example "Performance" + "Efficiency" on M1–M4,
/// "Super" + "Performance" on M5 Pro/Max, "Super" + "Efficiency" on M5 Base, or 3+ tiers).
public struct CoreTier: Equatable, Sendable {
    public let name: String
    public let count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

/// Optional sustained-load duty-cycle limit for Desktop Macs without battery power telemetry.
/// Adds deterministic inter-batch pauses during indexing so sustained heat and fan noise stay low.
public enum DesktopLoadBudget: String, Codable, CaseIterable, Identifiable, Sendable {
    case full = "full"
    case quiet = "quiet"
    case ultraQuiet = "ultraQuiet"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .full: return "Voll (Standard)"
        case .quiet: return "Leise (65 %)"
        case .ultraQuiet: return "Sehr leise (40 %)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .full: return "Voll"
        case .quiet: return "65 %"
        case .ultraQuiet: return "40 %"
        }
    }

    public var dutyCyclePercent: Int {
        switch self {
        case .full: return 100
        case .quiet: return 65
        case .ultraQuiet: return 40
        }
    }

    /// Pause duration after a work unit of `workSeconds` to hold the target duty cycle.
    public func pauseSeconds(afterWork workSeconds: Double) -> Double {
        let duty = dutyCyclePercent
        guard duty < 100, duty > 0 else { return 0 }
        let work = max(0.02, workSeconds)
        return min(4.0, max(0.05, work * Double(100 - duty) / Double(duty)))
    }
}

/// Detected Apple Silicon hardware snapshot used to derive safe defaults and upper bounds
/// across MacBooks and Desktop Macs (iMac, Mac mini, Mac Studio, Mac Pro) from M1 to M6+.
public struct HippoHardwareProfile: Equatable, Sendable {
    public let chipName: String
    public let physicalMemoryGB: Int
    public let coreTiers: [CoreTier]
    public let totalCores: Int
    public let isDesktop: Bool

    public init(
        chipName: String,
        physicalMemoryGB: Int,
        coreTiers: [CoreTier],
        totalCores: Int,
        isDesktop: Bool
    ) {
        self.chipName = chipName
        self.physicalMemoryGB = max(8, physicalMemoryGB)
        self.coreTiers = coreTiers
        self.totalCores = max(1, totalCores)
        self.isDesktop = isDesktop
    }

    public var chipTier: AppleSiliconTier {
        AppleSiliconTier.from(chipName: chipName)
    }

    public var detectedMemoryClass: HardwareMemoryClass {
        HardwareMemoryClass.from(physicalMemoryGB: physicalMemoryGB)
    }

    /// True only when the chip exposes an Efficiency core tier (false on Super + Performance chips).
    public var hasEfficiencyTier: Bool {
        coreTiers.contains { $0.name.localizedCaseInsensitiveContains("efficiency") }
    }

    /// Core count of the lowest-power perflevel (`perflevel{last}`), keeping Saver-mode
    /// threads inside the lowest-power tier without waking top-tier cores.
    public var lowestTierCoreCount: Int {
        coreTiers.last?.count ?? max(1, totalCores)
    }

    public func resolvedMemoryClass(for setting: HardwareMemoryTierSetting) -> HardwareMemoryClass {
        switch setting {
        case .auto: return detectedMemoryClass
        case .gb16: return .gb16
        case .gb24: return .gb24
        case .gb48: return .gb48
        case .gb64: return .gb64
        }
    }

    /// Human-readable hardware line using the exact kernel-reported perflevel names
    /// (e.g. "Apple M5 Pro · 48 GB · 5 Super + 10 Performance").
    public var summaryLabel: String {
        let nonEmpty = coreTiers.filter { $0.count > 0 && !$0.name.isEmpty }
        if !nonEmpty.isEmpty {
            let tierList = nonEmpty.map { "\($0.count) \($0.name)" }.joined(separator: " + ")
            return "\(chipName) · \(physicalMemoryGB) GB · \(tierList)"
        }
        return "\(chipName) · \(physicalMemoryGB) GB · \(totalCores) Cores"
    }

    /// Safe PDF/Vision parallel worker upper bound for Maximum mode.
    public func maxSafeRenderWorkers(memoryClass: HardwareMemoryClass) -> Int {
        let cap: Int
        switch memoryClass {
        case .gb16:
            cap = chipTier == .base ? 4 : 6
        case .gb24:
            cap = chipTier == .base ? 6 : 8
        case .gb48:
            cap = 14
        case .gb64:
            cap = (chipTier == .ultra && totalCores >= 20) ? 20 : 16
        }
        return max(1, min(totalCores, cap))
    }

    /// Safe parallel worker count for Balanced mode.
    public func balancedRenderWorkers(memoryClass: HardwareMemoryClass) -> Int {
        let half = max(2, min(4, totalCores / 2))
        return max(1, min(half, maxSafeRenderWorkers(memoryClass: memoryClass)))
    }

    /// Chunk batch size for embedding passes scaled by tier and unified memory class.
    public func recommendedEmbedBatchChunks(tier: EffectiveEnergyProfile.Tier, memoryClass: HardwareMemoryClass) -> Int {
        switch tier {
        case .saver:
            return 12
        case .balanced:
            return memoryClass == .gb16 ? 24 : 32
        case .maximum:
            switch memoryClass {
            case .gb16: return 48
            case .gb24: return 64
            case .gb48: return 96
            case .gb64: return 128
            }
        }
    }

    /// llama.cpp context / micro-batch token budget scaled by tier and unified memory class.
    public func recommendedLlamaContextTokens(tier: EffectiveEnergyProfile.Tier, memoryClass: HardwareMemoryClass) -> Int {
        switch tier {
        case .saver: return 512
        case .balanced: return 1024
        case .maximum: return memoryClass == .gb16 ? 1024 : 2048
        }
    }

    /// MLX buffer cache ceiling in MiB per energy tier and unified memory class.
    public func recommendedMLXCacheMB(tier: EffectiveEnergyProfile.Tier, memoryClass: HardwareMemoryClass) -> Int {
        switch tier {
        case .saver:
            return memoryClass <= .gb24 ? 64 : 96
        case .balanced:
            switch memoryClass {
            case .gb16: return 128
            case .gb24: return 192
            case .gb48: return 256
            case .gb64: return 320
            }
        case .maximum:
            switch memoryClass {
            case .gb16: return 256
            case .gb24: return 384
            case .gb48: return 512
            case .gb64: return 768
            }
        }
    }

    /// Simultaneous GPU (llama.cpp) + Neural Engine (Core ML) indexing requires enough unified memory
    /// to keep both model graphs resident without triggering memory compression or swapping.
    public func recommendedDualGPUAndANE(memoryClass: HardwareMemoryClass) -> Bool {
        switch memoryClass {
        case .gb16: return false
        case .gb24: return chipTier != .base
        case .gb48, .gb64: return true
        }
    }

    /// Overlaps PDF/Vision extraction of the next document with GPU embedding in Maximum mode
    /// when enough physical RAM is available.
    public func recommendedPrefetchNextDocument(memoryClass: HardwareMemoryClass, isAutoTier: Bool) -> Bool {
        if isAutoTier && physicalMemoryGB < 12 { return false }
        return true
    }

    /// Concurrent speech transcription workers during multi-file lecture imports.
    public func recommendedMaxASRWorkers(tier: EffectiveEnergyProfile.Tier, memoryClass: HardwareMemoryClass) -> Int {
        guard tier == .maximum else { return 1 }
        switch memoryClass {
        case .gb16: return 1
        case .gb24: return 2
        case .gb48: return min(3, max(2, totalCores / 4))
        case .gb64:
            if chipTier == .ultra && totalCores >= 20 { return 4 }
            return min(3, max(2, totalCores / 4))
        }
    }

    /// CPU threads for llama.cpp orchestration per tier, respecting the lowest perflevel in Saver mode.
    public func recommendedLlamaThreads(tier: EffectiveEnergyProfile.Tier) -> Int {
        switch tier {
        case .saver:
            return min(4, max(1, min(2, lowestTierCoreCount)))
        case .balanced:
            return max(2, min(6, max(4, totalCores / 2)))
        case .maximum:
            return max(4, min(12, totalCores))
        }
    }

    /// Safe upper bound for parallel local LLM requests (Create & background enrichment) by memory class.
    public func maxSafeLocalLLMConcurrency(memoryClass: HardwareMemoryClass) -> Int {
        switch memoryClass {
        case .gb16: return 2
        case .gb24: return chipTier == .base ? 2 : 3
        case .gb48: return 4
        case .gb64: return (chipTier == .ultra && totalCores >= 20) ? 6 : 4
        }
    }

    /// Recommended default top-level energy mode for this hardware.
    public func recommendedEnergyMode(memoryClass: HardwareMemoryClass) -> HippoEnergyMode {
        if isDesktop {
            return physicalMemoryGB < 12 ? .balanced : .maximum
        }
        return .auto
    }

    /// Worker picker choices tailored to this Mac's safe upper bound (0 = automatic).
    public func workerPickerOptions(memoryClass: HardwareMemoryClass) -> [Int] {
        let safeMax = max(4, maxSafeRenderWorkers(memoryClass: memoryClass))
        let candidates = [1, 2, 4, 6, 8, 12, 14, 16, 20]
        var filtered = candidates.filter { $0 <= safeMax && $0 <= totalCores }
        if !filtered.contains(safeMax) && safeMax <= totalCores {
            filtered.append(safeMax)
            filtered.sort()
        }
        return [0] + filtered
    }

    /// Snapshot of the host Mac computed once from dynamic `sysctl` queries.
    public static let current: HippoHardwareProfile = {
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let memBytes = ProcessInfo.processInfo.physicalMemory
        let memGB = max(8, Int((Double(memBytes) / 1_073_741_824.0).rounded()))
        let total = max(1, ProcessInfo.processInfo.activeProcessorCount)

        let levelCount = max(0, min(8, sysctlInt("hw.nperflevels") ?? 0))
        var tiers: [CoreTier] = []
        for idx in 0..<levelCount {
            guard let count = sysctlInt("hw.perflevel\(idx).physicalcpu"), count > 0 else { continue }
            let rawName = sysctlString("hw.perflevel\(idx).name")
            let name = (rawName?.isEmpty == false) ? rawName! : "Tier \(idx)"
            tiers.append(CoreTier(name: name, count: count))
        }

        let desktop = !PowerManager.hasInternalBattery()
        return HippoHardwareProfile(
            chipName: brand,
            physicalMemoryGB: memGB,
            coreTiers: tiers,
            totalCores: total,
            isDesktop: desktop
        )
    }()

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
