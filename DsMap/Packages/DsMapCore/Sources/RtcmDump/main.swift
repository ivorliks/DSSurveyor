import CoordSys
import Foundation
import Rtcm

// 解析 tools/ntrip_capture.py 錄下的 .rtcm:列出每組不同的 1021/1023/1025 參數、
// DSSurveyor 實際會用的廣播座標系統,並以這組參數換算 Cube 樣本點,對照 Cube-a 存的 N/E 與正式 TWD97。
// 用法:swift run RtcmDump <檔案或資料夾>...

/// Cube 樣本 20260430_97 的 1 號點(GPS 點、未校正):量測經緯度與 Cube-a 存的 N/E。
let cubePoint = (lat: 24.493602878666668, lon: 120.79019273466666, h: 187.9074, n: 2709950.040853, e: 228734.135376)

func f(_ v: Double, _ d: Int) -> String { String(format: "%.\(d)f", v) }

func dump(_ url: URL) throws {
    let data = try Data(contentsOf: url)
    let reader = Rtcm3FrameReader()
    let tracker = RtcmTransformTracker()
    var counts: [Int: Int] = [:]
    var seen1021: [String] = [], seen1023: [String] = [], seen1025: [String] = []
    for frame in reader.feed(data) {
        counts[frame.type, default: 0] += 1
        switch frame.type {
        case 1021:
            let h = Rtcm1021Decoder.decode(frame)
            let ell = [h.sourceEllipsoid, h.targetEllipsoid].map { $0.map { "a=\(f($0.a, 3)) b=\(f($0.b, 3))" } ?? "—" }
            let line = "  1021 \(h.sourceName) → \(h.targetName)  方法=\(h.transformIndicator) 高程=\(h.heightIndicator)\n"
                + "       ΔX/ΔY/ΔZ=\(f(h.dXm, 3))/\(f(h.dYm, 3))/\(f(h.dZm, 3)) m  "
                + "R=\(f(h.rXRad * 648000 / .pi, 5))/\(f(h.rYRad * 648000 / .pi, 5))/\(f(h.rZRad * 648000 / .pi, 5))″  "
                + "S=\(f(h.scalePpm, 5)) ppm\n       來源橢球 \(ell[0])  目標橢球 \(ell[1])"
            if !seen1021.contains(line) { seen1021.append(line) }
        case 1023:
            let g = Rtcm1023Decoder.decode(frame)
            let line = "  1023 中心 \(f(g.originLatDeg, 6)), \(f(g.originLonDeg, 6))  間距 \(f(g.deltaNsDeg, 6))°×\(f(g.deltaEwDeg, 6))°  "
                + "平均 dLat=\(f(g.meanLatDeg * 3600, 4))″ dLon=\(f(g.meanLonDeg * 3600, 4))″ dH=\(f(g.meanHeightM, 3)) m  點數 \(g.residualPts.count)"
            if !seen1023.contains(line) { seen1023.append(line) }
        case 1025:
            let line: String
            if let p = Rtcm1025Decoder.decode(frame) {
                line = "  1025 類型 \(p.projectionType)  原點 \(f(p.latitudeOfOriginDeg, 9)), \(f(p.longitudeOfOriginDeg, 9))  "
                    + "k0=\(f(p.scaleFactor, 10))  FE=\(f(p.falseEasting, 3))  FN=\(f(p.falseNorthing, 3))"
            } else {
                line = "  1025 無法解碼(長度 \(frame.dataLengthBytes) bytes)"
            }
            if !seen1025.contains(line) { seen1025.append(line) }
        default:
            break
        }
    }
    tracker.feed(data)

    print("== \(url.lastPathComponent)(\(data.count) B)")
    print("  訊息型別:" + counts.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " "))
    for l in seen1021 + seen1023 + seen1025 { print(l) }
    if seen1021.count + seen1023.count + seen1025.count > 3 { print("  ⚠ 同一個檔案裡有多組不同參數") }
    for other in counts.keys.sorted() where (1022...1027).contains(other) && ![1023, 1025].contains(other) {
        print("  ⚠ 收到 \(other),DSSurveyor 尚未解碼")
    }

    guard let state = tracker.state else { print("  沒有 1021,不會套用廣播座標"); return }
    print("  參數代碼 \(state.fingerprint)")
    let ll = LatLon(lonDeg: cubePoint.lon, latDeg: cubePoint.lat, altM: cubePoint.h)
    guard let d = tracker.correction(for: ll) else { return }
    let corrected = LatLon(lonDeg: ll.lonDeg + d.deltaLonDeg, latDeg: ll.latDeg + d.deltaLatDeg, altM: ll.altM + d.deltaHeightM)
    print("  Cube 1 號點的廣播修正:dLat=\(f(d.deltaLatDeg * 3600, 5))″ dLon=\(f(d.deltaLonDeg * 3600, 5))″ dH=\(f(d.deltaHeightM, 3)) m"
          + (state.gridCovers(ll) ? "" : "(點在 1023 網格外)"))
    let official = CoordinateSystem.twd97.grid(from: corrected)!
    print("  正式 TWD97 TM2(k0 0.9999):N=\(f(official.n, 3)) E=\(f(official.e, 3))  對 Cube 差 dN=\(f(cubePoint.n - official.n, 3)) dE=\(f(cubePoint.e - official.e, 3))")
    if let cs = state.coordinateSystem, let g = cs.grid(from: corrected) {
        print("  廣播系統 \(cs.name):N=\(f(g.n, 3)) E=\(f(g.e, 3))  對 Cube 差 dN=\(f(cubePoint.n - g.n, 3)) dE=\(f(cubePoint.e - g.e, 3))")
    } else {
        print("  沒有可用的 1025(TM),DSSurveyor 會用使用者設定的投影")
    }
}

let args = CommandLine.arguments.dropFirst()
guard !args.isEmpty else {
    print("用法:swift run RtcmDump <.rtcm 檔或資料夾>...")
    exit(1)
}
for arg in args {
    let url = URL(fileURLWithPath: arg)
    var isDir: ObjCBool = false
    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
    let files = isDir.boolValue
        ? (try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)).filter { $0.pathExtension == "rtcm" }.sorted { $0.path < $1.path }
        : [url]
    for file in files {
        do { try dump(file) } catch { print("== \(file.lastPathComponent):\(error.localizedDescription)") }
    }
}
