import Foundation

public enum TokenFormat {
    /// 950 → "950", 12_400 → "12.4K", 1_204_551 → "1.2M".
    public static func compact(_ value: Int) -> String {
        let v = Double(value)
        switch abs(v) {
        case 1_000_000_000...: return trimmed(v / 1_000_000_000) + "B"
        case 1_000_000...: return trimmed(v / 1_000_000) + "M"
        case 10_000...: return trimmed(v / 1_000) + "K"
        default: return value.formatted(.number)
        }
    }

    private static func trimmed(_ v: Double) -> String {
        v >= 100 ? String(Int(v.rounded())) : v.formatted(.number.precision(.fractionLength(0...1)))
    }

    /// 8_040 seconds → "2h 14m", 3 days → "3d 4h", under a minute → "<1m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "<1m" }
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(String(format: "%02d", minutes))m" }
        return "\(minutes)m"
    }
}
