import Foundation

/// Locale-aware formatting helpers for latencies and counts across Hippo.
/// Keeps sub-second durations compact ("840 ms") and switches to seconds at ≥ 1,000 ms
/// ("2,1 s" in German / "2.1 s" in English) so "2115 ms" never reads like "2.115 ms".
public enum HippoFormat {
    /// "S. 12" / "p. 12".
    public static func page(_ number: Int) -> String {
        String(format: Bundle.main.localizedString(forKey: "S. %ld", value: "S. %ld", table: nil), number)
    }

    public static func duration(ms: Double) -> String {
        guard ms.isFinite, ms >= 0 else { return "0 ms" }
        if ms < 1000 {
            return "\(Int(ms.rounded())) ms"
        }
        let seconds = ms / 1000.0
        return "\(seconds.formatted(.number.precision(.fractionLength(1)))) s"
    }

    public static func duration(ms: Int) -> String {
        duration(ms: Double(ms))
    }
}
