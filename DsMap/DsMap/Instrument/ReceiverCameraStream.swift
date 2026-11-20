import Foundation
import Network
import Observation
import UIKit

/// 接收機鏡頭(Stonex S599 等)port 6000 的 JPEG 影像串流。
///
/// 封包(little-endian):magic `CC 33 DD 44`、timestampSec、timestampNanoSec(實測皆為 FFFFFFFF,無效)、
/// JPEG 長度 N、frameIndex、N bytes JPEG、CRC32(僅算 JPEG;反射多項式 0xEDB88320,init 0、不做 final xor)。
/// 解析失敗或 CRC 不符時往後找下一個 magic 重新同步。
struct ReceiverCameraFrameParser {
    struct Frame: Equatable {
        let index: UInt32
        let jpeg: Data
    }

    static let magic: [UInt8] = [0xCC, 0x33, 0xDD, 0x44]
    static let headerSize = 20
    /// 單幀 JPEG 長度上限(實測約 32 KB);超過視為錯位。
    static let maxJpegBytes = 2 * 1024 * 1024

    private var buffer = [UInt8]()
    private(set) var crcFailures = 0

    mutating func append(_ data: Data) -> [Frame] {
        buffer.append(contentsOf: data)
        var frames = [Frame]()
        var pos = 0
        while true {
            guard let p = findMagic(from: pos) else {
                pos = max(pos, buffer.count - (Self.magic.count - 1))
                break
            }
            pos = p
            guard buffer.count >= p + Self.headerSize else { break }
            let n = Int(readU32(p + 12))
            guard n > 0, n <= Self.maxJpegBytes else { pos = p + 1; continue }
            guard buffer.count >= p + Self.headerSize + n + 4 else { break }
            let start = p + Self.headerSize
            let jpeg = buffer[start..<start + n]
            if Self.crc32(jpeg) == readU32(start + n) {
                frames.append(Frame(index: readU32(p + 16), jpeg: Data(jpeg)))
                pos = start + n + 4
            } else {
                crcFailures += 1
                pos = p + 1
            }
        }
        buffer.removeFirst(min(pos, buffer.count))
        return frames
    }

    private func findMagic(from start: Int) -> Int? {
        let m = Self.magic
        var i = start
        while i + m.count <= buffer.count {
            if buffer[i] == m[0], buffer[i + 1] == m[1], buffer[i + 2] == m[2], buffer[i + 3] == m[3] { return i }
            i += 1
        }
        return nil
    }

    private func readU32(_ at: Int) -> UInt32 {
        UInt32(buffer[at]) | UInt32(buffer[at + 1]) << 8 | UInt32(buffer[at + 2]) << 16 | UInt32(buffer[at + 3]) << 24
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    /// 非標準 CRC32:與 zlib 同多項式,但 init = 0、不做 final xor。
    static func crc32<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
        var crc: UInt32 = 0
        for b in bytes { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc
    }
}

/// 連線接收機鏡頭串流並解出影像。接收機單向推送,連上即開始收,不需送指令。
///
/// - 6000 埠同時只服務一個客戶端:新連線會踢掉舊的(Cube-a 也在看時會被搶走,反之亦然)。
/// - 非使用者主動中斷時自動重連;影像依 S599 鏡頭方向順時針轉 90°。
/// - 封包時間戳無效,`lastFrameAt` 為手機收到的時間。
@Observable
final class ReceiverCameraStream {
    enum State: Equatable { case idle, connecting, streaming, waiting(String) }

    static let defaultPort: UInt16 = 6000
    private static let tag = "CAM"

    private(set) var state: State = .idle
    private(set) var image: UIImage?
    private(set) var frameIndex: UInt32?
    private(set) var lastFrameAt: Date?
    private(set) var fps: Double = 0

    @ObservationIgnored private let host: String
    @ObservationIgnored private let port: UInt16
    @ObservationIgnored private let queue = DispatchQueue(label: "dsmap.camera.stream")
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var parser = ReceiverCameraFrameParser()
    @ObservationIgnored private var wantConnected = false
    @ObservationIgnored private var reconnectAttempt = 0
    @ObservationIgnored private var reconnectWork: DispatchWorkItem?
    /// 解碼中時丟棄新幀,避免積壓延遲。
    @ObservationIgnored private var decoding = false
    @ObservationIgnored private var frameTimes = [Date]()

    init(host: String, port: UInt16 = ReceiverCameraStream.defaultPort) {
        self.host = host
        self.port = port
    }

    deinit { connection?.cancel() }

    func start() {
        queue.async { [self] in
            wantConnected = true
            reconnectAttempt = 0
            beginConnect()
        }
    }

    func stop() {
        queue.async { [self] in
            wantConnected = false
            reconnectWork?.cancel(); reconnectWork = nil
            teardown()
            publish(.idle)
        }
    }

    // MARK: - 連線

    private func beginConnect() {
        guard wantConnected, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        teardown()
        publish(.connecting)
        dlog(Self.tag, "連線 \(host):\(port)")

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        // 接收機熱點沒有網際網路,限定走 Wi-Fi。
        params.requiredInterfaceType = .wifi

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        connection = conn
        conn.stateUpdateHandler = { [weak self, weak conn] newState in
            guard let self, let conn, conn === self.connection else { return }
            switch newState {
            case .ready:
                dlog(Self.tag, "已連線")
                self.receive(on: conn)
            case .waiting(let error):
                self.handleLost("等待中: \(error)")
            case .failed(let error):
                self.handleLost("失敗: \(error)")
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func receive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn, conn === self.connection else { return }
            if let data, !data.isEmpty, let last = self.parser.append(data).last {
                self.reconnectAttempt = 0
                self.handle(last)
            }
            if let error {
                self.handleLost("接收錯誤: \(error)")
            } else if isComplete {
                self.handleLost("對方關閉連線")
            } else {
                self.receive(on: conn)
            }
        }
    }

    private func handle(_ frame: ReceiverCameraFrameParser.Frame) {
        let now = Date()
        frameTimes.append(now)
        frameTimes.removeAll { now.timeIntervalSince($0) > 2 }
        let fps = Double(frameTimes.count) / 2
        guard !decoding else { return }
        decoding = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 先解碼成 bitmap,主執行緒繪製時不必再解 JPEG。
            let decoded = UIImage(data: frame.jpeg)?.preparingForDisplay()
            let rotated = decoded?.cgImage.map { UIImage(cgImage: $0, scale: 1, orientation: .right) }
            DispatchQueue.main.async {
                guard let self else { return }
                if let rotated {
                    self.image = rotated
                    self.frameIndex = frame.index
                    self.lastFrameAt = now
                    self.fps = fps
                    if self.state != .streaming { self.state = .streaming }
                }
                self.queue.async { self.decoding = false }
            }
        }
    }

    private func teardown() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        parser = ReceiverCameraFrameParser()
        frameTimes.removeAll()
    }

    private func handleLost(_ reason: String) {
        dlog(Self.tag, reason)
        teardown()
        guard wantConnected else { publish(.idle); return }
        reconnectWork?.cancel()
        let delay = min(1.0 * pow(2.0, Double(reconnectAttempt)), 10)
        reconnectAttempt += 1
        publish(.waiting(reason))
        let work = DispatchWorkItem { [weak self] in self?.beginConnect() }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func publish(_ s: State) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state != s else { return }
            self.state = s
            if s != .streaming { self.fps = 0 }
        }
    }
}
