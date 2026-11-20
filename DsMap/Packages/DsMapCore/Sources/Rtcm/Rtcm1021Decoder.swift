import Foundation

/// 解 RTCM 1021(Helmert/Abridged Molodensky Transformation Parameters)。
/// 位元欄位順序/長度/單位換算係數照原版;來源/目標坐標系名稱只跳過不保留。
public enum Rtcm1021Decoder {
    public static func decode(_ frame: RtcmFrame) -> HelmertParams {
        let b = frame.frameBytes
        var i = frame.dataStartBit + 12 // 跳過 12-bit 訊息型別

        func name() -> String {
            let len = Int(BitReader.getbitu(b, i, 5)); i += 5
            guard i + len * 8 <= b.count * 8 else { return "" }
            var chars: [UInt8] = []
            for _ in 0..<len { chars.append(UInt8(BitReader.getbitu(b, i, 8))); i += 8 }
            return String(decoding: chars, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        let sourceName = name()
        let targetName = name()

        i += 8 + 10 + 5 // 系統識別碼等欄位
        let transformIndicator = Int(BitReader.getbitu(b, i, 4)); i += 4
        let heightIndicator = Int(BitReader.getbitu(b, i, 2)); i += 2
        i += 19 + 20 + 14 + 14 // 適用範圍欄位

        let piR = Double.pi / (180.0 * 3600.0)
        let dX = Double(BitReader.getbits(b, i, 23)) * 0.001; i += 23
        let dY = Double(BitReader.getbits(b, i, 23)) * 0.001; i += 23
        let dZ = Double(BitReader.getbits(b, i, 23)) * 0.001; i += 23
        let rX = Double(BitReader.getbits(b, i, 32)) * 0.00002 * piR; i += 32
        let rY = Double(BitReader.getbits(b, i, 32)) * 0.00002 * piR; i += 32
        let rZ = Double(BitReader.getbits(b, i, 32)) * 0.00002 * piR; i += 32
        let dS = Double(BitReader.getbits(b, i, 25)) * 0.00001; i += 25

        var p = HelmertParams(transformIndicator: transformIndicator, heightIndicator: heightIndicator,
                              dXm: dX, dYm: dY, dZm: dZ, rXRad: rX, rYRad: rY, rZRad: rZ, scalePpm: dS)
        p.sourceName = sourceName
        p.targetName = targetName
        // DF166–DF169:來源/目標橢球長短半軸,公釐解析度,各以 6370000 / 6350000 m 為基準。
        if i + 98 <= frame.dataStartBit + frame.dataLengthBytes * 8 {
            let asrc = 6_370_000 + Double(BitReader.getbitu(b, i, 24)) * 0.001; i += 24
            let bsrc = 6_350_000 + Double(BitReader.getbitu(b, i, 25)) * 0.001; i += 25
            let atgt = 6_370_000 + Double(BitReader.getbitu(b, i, 24)) * 0.001; i += 24
            let btgt = 6_350_000 + Double(BitReader.getbitu(b, i, 25)) * 0.001
            p.sourceEllipsoid = (asrc, bsrc)
            p.targetEllipsoid = (atgt, btgt)
        }
        return p
    }
}
