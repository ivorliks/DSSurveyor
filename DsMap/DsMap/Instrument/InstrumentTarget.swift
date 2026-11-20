import Foundation

/// 可選擇的儀器來源:手機內建定位、BLE 或 Wi-Fi(TCP)連接的 GNSS 接收機。
/// (Android 版的 Classic 藍牙 SPP 與 USB 序列埠在 iOS 不可用;只有 SPP 的接收機改走 Wi-Fi。)
enum InstrumentTarget: Equatable {
    case builtIn
    case ble(id: UUID, name: String)
    case tcp(host: String, port: UInt16)
    #if DEBUG
    case demo
    #endif

    var label: String {
        switch self {
        case .builtIn: return String(localized: "內建定位")
        case .ble(_, let name): return name
        case .tcp(let host, let port): return "Wi-Fi \(host):\(port)"
        #if DEBUG
        case .demo: return "Demo RTK"
        #endif
        }
    }
}
