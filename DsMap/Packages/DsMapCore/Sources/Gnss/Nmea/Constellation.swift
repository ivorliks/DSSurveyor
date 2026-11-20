/// GNSS 星系,依 NMEA talker ID(語句開頭 2 碼)判斷。
public enum Constellation: Sendable, CaseIterable {
    case gps, glonass, galileo, beidou, qzss, sbas, navic, unknown

    /// 衛星編號前綴(RINEX 慣例):G GPS、R GLONASS、E Galileo、C 北斗、J QZSS、S SBAS、I NavIC。
    public var code: String {
        switch self {
        case .gps: return "G"
        case .glonass: return "R"
        case .galileo: return "E"
        case .beidou: return "C"
        case .qzss: return "J"
        case .sbas: return "S"
        case .navic: return "I"
        case .unknown: return "?"
        }
    }

    /// `talker` 是語句識別碼去掉句型後的前綴,例如 "GPGSV" 的 "GP"。
    public static func fromTalker(_ talker: String) -> Constellation {
        switch talker {
        case "GP": return .gps
        case "GL": return .glonass
        case "GA": return .galileo
        case "GB", "BD": return .beidou
        case "GQ", "QZ": return .qzss
        case "GS": return .sbas
        case "GI": return .navic
        default: return .unknown
        }
    }
}
