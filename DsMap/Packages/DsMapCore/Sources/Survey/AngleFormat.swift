import Foundation

/// COGO 輸入框的彈性角度格式:純小數度「125.5」,或空白分隔的度分秒「125 30 20」(度可帶負號)。
public enum AngleFormat {
    public static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        switch parts.count {
        case 1:
            return Double(parts[0])
        case 2:
            guard let d = Double(parts[0]), let m = Double(parts[1]), m >= 0 else { return nil }
            let sign: Double = d < 0 ? -1 : 1
            return sign * (abs(d) + m / 60.0)
        case 3:
            guard let d = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]),
                  m >= 0, s >= 0 else { return nil }
            let sign: Double = d < 0 ? -1 : 1
            return sign * (abs(d) + m / 60.0 + s / 3600.0)
        default:
            return nil
        }
    }
}
