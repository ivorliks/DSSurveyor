import Foundation

/// 解 RTCM 1025(Projection Parameters, projection types other than LCC2SP, OM)。
/// 欄位依 RTCM 10403 DF147、DF170–DF175。**尚未用實際 caster 的廣播驗證**,收到真實資料後要比對 Cube-a 的顯示。
public enum Rtcm1025Decoder {
    public static func decode(_ frame: RtcmFrame) -> RtcmProjection? {
        let b = frame.frameBytes
        var i = frame.dataStartBit + 12 + 8  // 訊息型別、系統識別碼
        guard i + 6 + 34 + 35 + 30 + 36 + 35 <= frame.dataStartBit + frame.dataLengthBytes * 8 else { return nil }
        let type = Int(BitReader.getbitu(b, i, 6)); i += 6
        let lat = Double(BitReader.getbits(b, i, 34)) * 0.000000011; i += 34
        let lon = Double(BitReader.getbits(b, i, 35)) * 0.000000011; i += 35
        // DF173:原點尺度比 = 993000 ppm + add_SNO × 0.00001 ppm
        let scale = (993_000 + Double(BitReader.getbitu(b, i, 30)) * 0.00001) * 1e-6; i += 30
        let fe = Double(BitReader.getbitu(b, i, 36)) * 0.001; i += 36
        let fn = Double(BitReader.getbits(b, i, 35)) * 0.001
        return RtcmProjection(projectionType: type, latitudeOfOriginDeg: lat, longitudeOfOriginDeg: lon,
                              scaleFactor: scale, falseEasting: fe, falseNorthing: fn)
    }
}
