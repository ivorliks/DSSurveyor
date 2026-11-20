import Foundation

/// 接收機輸出行尾的 `*hh`(S880 實機擷取驗證):
/// - `@GNSS` 回覆與 `@GEINS`:CRC-8/ROHC(多項式 0x07 反射、初值 0xFF),範圍從 `@`(含)到 `*` 之前;
/// - 其他 `@GE…`(DOP/REF/SNR/VCV/RTCM)與 `$` NMEA:XOR,範圍從 `@`/`$` 之後到 `*` 之前。
/// 兩種任一對得上就算有效(各韌體可能不同);沒有 `*hh` 的行視為有效。
public enum StonexChecksum {
    public static func crc8(_ bytes: some Sequence<UInt8>) -> UInt8 {
        var c: UInt8 = 0xFF
        for b in bytes {
            c ^= b
            for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xE0 : c >> 1 }
        }
        return c
    }

    public static func xor(_ bytes: some Sequence<UInt8>) -> UInt8 { bytes.reduce(0, ^) }

    public static func isValid(_ line: String) -> Bool {
        let bytes = Array(line.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard let star = bytes.lastIndex(of: UInt8(ascii: "*")), bytes.count - star == 3,
              let expected = UInt8(String(decoding: bytes[(star + 1)...], as: UTF8.self), radix: 16) else { return true }
        let body = bytes[..<star]
        return crc8(body) == expected || xor(body.dropFirst()) == expected
    }
}

/// Stonex 錯誤碼 / 狀態碼(Cube-a jf6.g();ERROR 碼與 *.STATUS 值共用)。
public enum StonexCode {
    public static func describe(_ raw: String) -> String? {
        guard let code = Int(raw.trimmingCharacters(in: .whitespaces)) else { return nil }
        switch code {
        case 1: return "INCORRECT_COMMAND"
        case 2: return "INCORRECT_PATH"
        case 3: return "UNSUPPORT_COMMAND"
        case 4: return "UNSUPPORTED_IN_CURRENT_MODE"
        case 5: return "INCORRECT_PARAM"
        case 6: return "COMMAND_FAILED"
        case 7: return "PRE_COMMAND_PROCESSING"
        case 8: return "UNSUPPORTED_IN_THIS_MODEL"
        case 110: return "REGISTRATION_CODE_ERROR"
        case 111: return "REGISTRATION_CODE_EXPIRED"
        case 121: return "SATELLITES_NOT_ENOUGH"
        case 420: return "NTRIP_UNAUTHORIZED"
        case 421: return "MOUNTPOINT_UNACCEPTED"
        case 501: return "STATIC_NOT_RECORDING"
        case 502: return "STATIC_RECORDING"
        case 504: return "DYNAMIC_NOT_RECORDING"
        case 505: return "DYNAMIC_RECORDING"
        case 601: return "BASE_PENDING"
        case 602: return "BASE_TRANSMITTING"
        case 603: return "BASE_STOPPED"
        case 604: return "ROVER_SINGLE"
        case 605: return "ROVER_FIX"
        default: return nil
        }
    }
}
