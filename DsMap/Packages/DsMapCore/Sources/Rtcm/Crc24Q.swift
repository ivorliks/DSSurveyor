/// RTCM3 尾端的 24-bit CRC(多項式 0x1864CFB,初始值 0)。原版切 frame 時未驗證 CRC,這裡加上校驗,
/// 避免把截斷或損毀的 frame 誤解成錯誤的座標修正參數。
enum Crc24Q {
    private static let poly: Int = 0x1864CFB

    /// 對 `data[range]` 逐位元組計算 CRC24Q。
    static func compute(_ data: [UInt8], _ range: Range<Int>) -> Int {
        var crc = 0
        for i in range {
            crc ^= Int(data[i]) << 16
            for _ in 0..<8 {
                crc <<= 1
                if crc & 0x1000000 != 0 { crc ^= poly }
            }
        }
        return crc & 0xFFFFFF
    }

    /// 檢查 `payloadRange`(header+payload)後 `crcOffset` 起的 3 個位元組是否為正確 CRC24Q。
    static func verify(_ data: [UInt8], payloadRange: Range<Int>, crcOffset: Int) -> Bool {
        if crcOffset + 3 > data.count { return false }
        let expected = compute(data, payloadRange)
        let actual = (Int(data[crcOffset]) << 16) | (Int(data[crcOffset + 1]) << 8) | Int(data[crcOffset + 2])
        return expected == actual
    }
}
