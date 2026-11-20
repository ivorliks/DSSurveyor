#if DEBUG
import Combine
import Foundation
import Gnss

/// 除錯用模擬接收機:每秒送出一組固定的 RTK 固定解 NMEA(GGA/GST/GSA/GSV),
/// 讓模擬器不接儀器也能檢查狀態列、GNSS 狀態頁。以 `DSMAP_DEBUG_DEMO=1` 啟動。
final class DemoReceiverLink: ReceiverLink {
    private let stateSubject = CurrentValueSubject<LinkState, Never>(.disconnected)
    private let incomingSubject = PassthroughSubject<Data, Never>()
    private var timer: Timer?
    private var tick = 0

    var state: LinkState { stateSubject.value }
    var statePublisher: AnyPublisher<LinkState, Never> { stateSubject.eraseToAnyPublisher() }
    var incoming: AnyPublisher<Data, Never> { incomingSubject.eraseToAnyPublisher() }

    /// (talker, [(prn, 仰角, 方位, SNR, 使用中)])
    private static let sky: [(String, [(Int, Int, Int, Int?, Bool)])] = [
        ("GP", [(2, 62, 40, 47, true), (5, 35, 300, 42, true), (12, 18, 210, 33, true), (13, 74, 150, 49, true),
                (15, 22, 95, 38, true), (18, 48, 250, 45, true), (24, 9, 330, 24, false), (29, 41, 15, 44, true)]),
        ("GL", [(65, 30, 120, 40, true), (66, 55, 200, 45, true), (72, 12, 60, 29, false), (81, 66, 300, 46, true),
                (82, 20, 340, 35, true)]),
        ("GA", [(3, 50, 80, 46, true), (8, 27, 160, 41, true), (13, 65, 260, 48, true), (26, 15, 20, 31, true),
                (31, 8, 230, nil, false)]),
        ("GB", [(6, 45, 190, 44, true), (9, 58, 140, 46, true), (16, 33, 230, 42, true), (19, 70, 30, 49, true),
                (21, 25, 300, 39, true), (22, 14, 110, 34, true), (35, 52, 350, 47, true), (40, 6, 70, 22, false)]),
    ]

    func connect() async {
        stateSubject.send(.connecting)
        await MainActor.run {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.emit() }
        }
        stateSubject.send(.receiving)
    }

    func write(_ data: Data) {}

    func disconnect() {
        timer?.invalidate()
        timer = nil
        stateSubject.send(.disconnected)
    }

    private func emit() {
        tick += 1
        let s = tick % 86_400
        let t = String(format: "%02d%02d%02d.00", s / 3600, (s / 60) % 60, s % 60)
        var lines = [
            "$GNGGA,\(t),2502.8680,N,12131.0200,E,4,26,0.6,12.345,M,17.200,M,1.0,0001",
            "$GNGST,\(t),0.010,0.012,0.008,45.0,0.004,0.005,0.011",
        ]
        for (talker, sats) in Self.sky {
            let used = sats.filter(\.4).map { String(format: "%02d", $0.0) }
            let ids = (used + Array(repeating: "", count: max(0, 12 - used.count))).joined(separator: ",")
            lines.append("$\(talker)GSA,A,3,\(ids),0.9,0.6,0.7")
            let pages = (sats.count + 3) / 4
            for p in 0..<pages {
                let chunk = sats[(p * 4)..<min(sats.count, p * 4 + 4)]
                let body = chunk.map { "\(String(format: "%02d", $0.0)),\($0.1),\($0.2),\($0.3.map(String.init) ?? "")" }.joined(separator: ",")
                lines.append("$\(talker)GSV,\(pages),\(p + 1),\(sats.count),\(body)")
            }
        }
        // 真正的校驗和:NMEA 解析會丟棄校驗和不符的語句
        let text = lines.map { line in
            let body = line.hasPrefix("$") ? line.dropFirst() : Substring(line)
            return line + "*" + String(format: "%02X", body.utf8.reduce(UInt8(0), ^)) + "\r\n"
        }.joined()
        incomingSubject.send(Data(text.utf8))
    }
}
#endif
