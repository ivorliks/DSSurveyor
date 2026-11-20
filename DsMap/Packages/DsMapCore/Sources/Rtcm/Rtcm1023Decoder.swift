import Foundation

/// 解 RTCM 1023(Residuals, Ellipsoidal Grid Representation)。位元欄位與單位換算照原版。
public enum Rtcm1023Decoder {
    public static func decode(_ frame: RtcmFrame) -> ResidualGrid {
        let b = frame.frameBytes
        var i = frame.dataStartBit + 20 // 跳過 12-bit 訊息型別 + 8-bit 參考站欄位

        let horizontalIndicator = Int(BitReader.getbitu(b, i, 1)); i += 1
        let verticalIndicator = Int(BitReader.getbitu(b, i, 1)); i += 1
        let originLat = Double(BitReader.getbits(b, i, 21)) * 0.5 / 3600; i += 21
        let originLon = Double(BitReader.getbits(b, i, 22)) * 0.5 / 3600; i += 22
        let deltaNs = Double(BitReader.getbitu(b, i, 12)) * 0.5 / 3600; i += 12
        let deltaEw = Double(BitReader.getbitu(b, i, 12)) * 0.5 / 3600; i += 12
        let meanLat = Double(BitReader.getbits(b, i, 8)) * 0.001 / 3600; i += 8
        let meanLon = Double(BitReader.getbits(b, i, 8)) * 0.001 / 3600; i += 8
        let meanHeight = Double(BitReader.getbits(b, i, 15)) * 0.01; i += 15

        var points: [ResidualGridPoint] = []
        for _ in 0..<16 {
            let dLat = Double(BitReader.getbits(b, i, 9)) * 0.00003 / 3600; i += 9
            let dLon = Double(BitReader.getbits(b, i, 9)) * 0.00003 / 3600; i += 9
            let dHeight = Double(BitReader.getbits(b, i, 9)) * 0.001; i += 9
            points.append(ResidualGridPoint(dLonDeg: dLon, dLatDeg: dLat, dHeightM: dHeight))
        }

        let interHor = Int(BitReader.getbitu(b, i, 2)); i += 2
        let interVer = Int(BitReader.getbitu(b, i, 2))

        return ResidualGrid(
            horizontalIndicator: horizontalIndicator, verticalIndicator: verticalIndicator,
            originLatDeg: originLat, originLonDeg: originLon, deltaNsDeg: deltaNs, deltaEwDeg: deltaEw,
            meanLatDeg: meanLat, meanLonDeg: meanLon, meanHeightM: meanHeight,
            residualPts: points, interpolationHorizontal: interHor, interpolationVertical: interVer
        )
    }
}
