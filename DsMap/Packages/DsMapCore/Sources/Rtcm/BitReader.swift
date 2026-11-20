/// RTCM3 訊息內容是逐位元編碼(非位元組對齊),提供 MSB-first 的位元欄位擷取(RTCM SC-104 標準讀法)。
enum BitReader {
    /// 從 `bytes` 第 `bitPos` 個位元(0-based,由最高位元起算)起讀 `len` 位元,當無號整數回傳。
    static func getbitu(_ bytes: [UInt8], _ bitPos: Int, _ len: Int) -> Int64 {
        var value: Int64 = 0
        for i in 0..<len {
            let bit = bitPos + i
            let byteIndex = bit / 8
            let bitInByte = 7 - (bit % 8)
            let bitValue: Int64 = byteIndex < bytes.count ? Int64((bytes[byteIndex] >> UInt8(bitInByte)) & 1) : 0
            value = (value << 1) | bitValue
        }
        return value
    }

    /// 同 `getbitu`,但視為 `len` 位元的二補數有號整數。
    static func getbits(_ bytes: [UInt8], _ bitPos: Int, _ len: Int) -> Int64 {
        let raw = getbitu(bytes, bitPos, len)
        let signBit: Int64 = 1 << Int64(len - 1)
        return (raw & signBit) != 0 ? raw - (1 << Int64(len)) : raw
    }
}
