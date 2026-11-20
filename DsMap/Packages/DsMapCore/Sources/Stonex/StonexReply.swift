import Foundation

/// 接收機對指令的回覆(一行 `@GNSS,…*hh`)。
///
/// - GET:`@GNSS,GET,<KEY>,OK,<值>*hh`
/// - SET:回顯整條指令再接 OK,例如 `@GNSS,SET,DEVICE.SYS_MODE,ROVER,OK*B1`
/// - 錯誤:`@GNSS,SET,<KEY>,<參數>,ERROR,<碼>*hh`
///
/// `*hh` 是 NMEA 式 XOR,Cube-a 不驗證,這裡也不驗證(只去掉)。
public struct StonexReply: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case ok
        case error(code: String)
    }

    /// 去掉 `@GNSS,` 與 `*hh` 後,OK / ERROR 之前的部分,也就是被回覆的指令,例如 `SET,DEVICE.SYS_MODE,ROVER`。
    public var command: String
    public var status: Status
    /// OK 之後的值(GET 的回傳值;SET 通常為空)。
    public var value: String

    public init(command: String, status: Status, value: String) {
        self.command = command
        self.status = status
        self.value = value
    }

    /// GET 回覆的鍵(`GET,<KEY>` 的 KEY);不是 GET 時為 nil。
    public var getKey: String? {
        let parts = command.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "GET" else { return nil }
        return String(parts[1])
    }

    public static func parse(_ rawLine: String) -> StonexReply? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("@GNSS,") else { return nil }
        line.removeFirst("@GNSS,".count)
        if let star = line.lastIndex(of: "*"), line.distance(from: star, to: line.endIndex) <= 3 {
            line = String(line[..<star])
        }
        let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        // 指令本身(例如多值參數)不會含 OK / ERROR 欄位,取第一個符合的位置
        if let i = fields.firstIndex(where: { $0 == "OK" || $0 == "ERROR" }), i > 0 {
            let command = fields[..<i].joined(separator: ",")
            let rest = fields[(i + 1)...].joined(separator: ",")
            let status: Status = fields[i] == "OK" ? .ok : .error(code: rest)
            return StonexReply(command: command, status: status, value: fields[i] == "OK" ? rest : "")
        }
        return nil
    }
}
