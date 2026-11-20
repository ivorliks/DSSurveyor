import Foundation

/// 一個完整的 RTCM3 frame:`frameBytes` 含 3-byte 前導(preamble+length)、訊息內容、3-byte CRC24Q,
/// 長度固定為 `dataLengthBytes + 6`。保留完整 frame 是因為解碼器的位元偏移以 frame 起點為基準。
public struct RtcmFrame: Equatable, Sendable {
    public var type: Int
    public var frameBytes: [UInt8]
    public var dataLengthBytes: Int

    public init(type: Int, frameBytes: [UInt8], dataLengthBytes: Int) {
        self.type = type
        self.frameBytes = frameBytes
        self.dataLengthBytes = dataLengthBytes
    }

    /// 訊息內容(不含 header/CRC)在 `frameBytes` 裡的起始位元位置。
    var dataStartBit: Int { 24 }
}

/// 把 NTRIP 收到的連續位元組流切成一個個完整、CRC24Q 驗證通過的 RTCM3 frame。
/// 支援跨批次餵資料:frame 卡在批次交界時先暫存,等下一批到齊才吐出。
public final class Rtcm3FrameReader {
    private static let preamble: UInt8 = 0xD3
    private var buffer: [UInt8] = []

    public init() {}

    public func feed(_ data: Data) -> [RtcmFrame] { feed(Array(data)) }

    /// 餵入新收到的位元組,回傳這次新湊齊的合法 frame。
    ///
    /// 位元組不足以判斷長度是否合法時,無法分辨是「被批次邊界切斷的真 frame」還是「內容中恰好
    /// 長得像 preamble 的偽陽性」:兩者都先繼續往後掃,只記住第一個判斷不了的候選位置;
    /// 掃到結尾仍無其他合法 frame 能解釋剩餘位元組,才把候選位置保留給下次呼叫;
    /// 掃描中一旦驗證出任何合法 frame,先前候選位置即視為雜訊捨棄。
    public func feed(_ bytes: [UInt8]) -> [RtcmFrame] {
        buffer.append(contentsOf: bytes)
        var frames: [RtcmFrame] = []
        var pos = 0
        var pendingCandidate: Int?

        while pos < buffer.count {
            if buffer[pos] != Self.preamble { pos += 1; continue }
            if pos + 3 > buffer.count {
                if pendingCandidate == nil { pendingCandidate = pos }
                pos += 1
                continue
            }

            let length = Int(BitReader.getbitu(buffer, pos * 8 + 14, 10))
            let frameSize = length + 6
            if pos + frameSize > buffer.count {
                if pendingCandidate == nil { pendingCandidate = pos }
                pos += 1
                continue
            }

            if Crc24Q.verify(buffer, payloadRange: pos..<(pos + 3 + length), crcOffset: pos + 3 + length) {
                let type = Int(BitReader.getbitu(buffer, pos * 8 + 24, 12))
                frames.append(RtcmFrame(type: type, frameBytes: Array(buffer[pos..<(pos + frameSize)]), dataLengthBytes: length))
                pos += frameSize
                pendingCandidate = nil
            } else {
                pos += 1
            }
        }

        let retainFrom = pendingCandidate ?? pos
        buffer = retainFrom < buffer.count ? Array(buffer[retainFrom...]) : []
        return frames
    }
}
