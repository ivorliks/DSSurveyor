import Foundation

/// 把接收機的混合資料流分成「文字行」與 `@GERTCM` 夾帶的二進位 RTCM。
///
/// 同一條連線上同時有 NMEA(`$`)、指令回覆(`@GNSS`)、私有語句(`@GE…`)、Unicore 原生(`#BESTPOSA`),
/// 以及 `@GERTCM1021,<長度>,<原始位元組>`:接收機把 CORS 播發的座標轉換參數(1021/1023)原樣轉給 App。
/// 夾帶的位元組可能含換行,所以要先依長度取出,再切其餘文字行。
public final class StonexStreamDemux {
    public enum Event: Equatable, Sendable {
        /// 一行文字(不含行尾 CR/LF)。
        case line(String)
        /// `@GERTCM<型別>` 夾帶的位元組(原樣,未驗證)。
        case geRtcm(type: Int, payload: Data)
    }

    private static let geRtcmPrefix = Array("@GERTCM".utf8)
    /// 單行上限:超過仍沒換行就丟掉(二進位雜訊)。
    private static let maxLine = 4096

    private var buffer: [UInt8] = []

    public init() {}

    public func reset() { buffer.removeAll() }

    public func feed(_ data: Data) -> [Event] {
        buffer.append(contentsOf: data)
        var events: [Event] = []
        var start = 0
        var i = 0
        while i < buffer.count {
            if buffer[i] == UInt8(ascii: "@"), let r = geRtcm(at: i) {
                switch r {
                case .incomplete:
                    buffer.removeFirst(start)
                    return events
                case let .frame(type, payload, end):
                    events.append(.geRtcm(type: type, payload: payload))
                    i = end
                    start = end
                    continue
                }
            }
            if buffer[i] == 0x0A || buffer[i] == 0x0D {
                if i > start, let text = String(bytes: buffer[start..<i], encoding: .utf8) ?? String(bytes: buffer[start..<i], encoding: .ascii) {
                    events.append(.line(text))
                }
                start = i + 1
            } else if i - start >= Self.maxLine {
                start = i + 1
            }
            i += 1
        }
        buffer.removeFirst(start)
        return events
    }

    private enum GeRtcm {
        case incomplete
        case frame(type: Int, payload: Data, end: Int)
    }

    /// 從 `@` 位置解析 `@GERTCM<型別>,<十進位長度>,<位元組>`;不是這種語句回傳 nil。
    private func geRtcm(at at: Int) -> GeRtcm? {
        let p = Self.geRtcmPrefix
        let available = buffer.count - at
        // 前綴不完整:可能是 @GERTCM 的開頭,等更多資料
        if available < p.count { return buffer[at...].elementsEqual(p.prefix(available)) ? .incomplete : nil }
        guard buffer[at..<(at + p.count)].elementsEqual(p) else { return nil }
        var j = at + p.count
        func number() -> Int?? {  // nil = 資料不足;.some(nil) = 格式不對
            let s = j
            while j < buffer.count, (0x30...0x39).contains(buffer[j]) { j += 1 }
            if j >= buffer.count { return nil }
            guard j > s, j - s <= 6, buffer[j] == UInt8(ascii: ","), let v = Int(String(decoding: buffer[s..<j], as: UTF8.self)) else { return .some(nil) }
            j += 1
            return .some(v)
        }
        guard let typeOpt = number() else { return .incomplete }
        guard let type = typeOpt else { return nil }
        guard let lenOpt = number() else { return .incomplete }
        guard let len = lenOpt, len > 0, len <= 1100 else { return nil }
        guard j + len <= buffer.count else { return .incomplete }
        var end = j + len
        // 之後若緊接 *hh 或換行一併吞掉
        if end < buffer.count, buffer[end] == UInt8(ascii: "*") {
            guard end + 3 <= buffer.count else { return .incomplete }
            end += 3
        }
        while end < buffer.count, buffer[end] == 0x0D || buffer[end] == 0x0A { end += 1 }
        return .frame(type: type, payload: Data(buffer[j..<(j + len)]), end: end)
    }
}
