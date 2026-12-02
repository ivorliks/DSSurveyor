import CoordSys
import Foundation
import Survey

/// 測量點清單 CSV 讀寫。欄位順序對照真實 dtMap/xMap 資料實測確認:
/// `Time,Name,X,Y,Z,lyrCode,InstruH,Flag,Undone,Type,Memo,Photo`,其後附加本專案自己的選填欄位 `CorrX,CorrY,CorrZ`
/// (RTCM 殘差修正後座標,只有記錄當下收到 1021/1023 的點才有值;附加於既有欄位之後,不影響與原 dtMap 檔案的相容)。
///
/// X/Y 有時是 WGS84 經緯度、有時是 TWD97/TWD67 投影公尺,讀取時以座標量級自動辨識(可指定 crs 覆寫)。
/// `lyrCode` 空的存成 "Default"、讀回還原成空字串。`Undone=true` 的列視為已刪除,讀取時略過。
/// 另支援「無表頭純數字」簡易點位清單(放樣點匯入):`lat,lon,z`、`id,lat,lon,z`、`lon,lat,z`、`id,code,lat,lon,z`,
/// 經緯度順序以座標量級判斷(緯度不可能超過 90 度),座標欄位前多出的欄位一律當點名。
public enum CsvIo {
    /// Z 是地面高程(已扣 InstruH 與 AntPCO)。AntPCO 欄是 DSSurveyor 加的:有這欄的檔案 Z 是地面高,
    /// 沒有的(舊版、其他軟體)Z 視為天線高程。Tilt 欄是傾斜補償的傾角(度),垂直量測留空。
    /// CoordSys 欄是該列 X/Y/Z 的座標系統名稱(記錄當下存的系統,含廣播參數代碼與控制點校正);
    /// 同一份檔案的點可能來自不同系統,讀取時不使用(仍依座標量級或指定的 crs 判斷)。
    private static let header = "Time,Name,X,Y,Z,lyrCode,InstruH,Flag,Undone,Type,Memo,Photo,CorrX,CorrY,CorrZ,AntPCO,Tilt,CoordSys"
    private static let columns = header.components(separatedBy: ",")

    private static func timeFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }

    /// - crs: 寫出的 X/Y 座標系統;預設 WGS84,選 TWD97/TWD67 時寫出投影公尺座標。
    public static func write(_ points: [SurveyPoint], to url: URL, crs: ShapefileCrs = .wgs84) throws {
        try write(points, to: url, precisionDigits: crs == .wgs84 ? 8 : 3, pointProjector: { crs.fromWgs84($0.groundPosition) },
                  projector: crs.fromWgs84, systemName: { _ in crs.rawValue })
    }

    /// - projector: 把 WGS84 換算成要寫出的 X/Y;可傳入動態轉換(例如控制點校正後的局部座標)。
    /// - precisionDigits: 小數位數;經緯度用 8 位(約 1mm),投影公尺座標用 3 位。
    public static func write(_ points: [SurveyPoint], to url: URL, precisionDigits: Int, projector: (LatLon) -> ProjectedPoint,
                             systemName: (SurveyPoint) -> String = { _ in "" }) throws {
        try write(points, to: url, precisionDigits: precisionDigits, pointProjector: { projector($0.groundPosition) }, projector: projector,
                  systemName: systemName)
    }

    /// - pointProjector: 決定點本身的 X/Y/Z(例如優先用記錄當下存的平面座標);`projector` 只用於 RTCM 修正後座標。
    /// - systemName: 該列 X/Y/Z 的座標系統名稱(寫進 CoordSys 欄)。
    public static func write(_ points: [SurveyPoint], to url: URL, precisionDigits: Int,
                             pointProjector: (SurveyPoint) -> ProjectedPoint, projector: (LatLon) -> ProjectedPoint,
                             systemName: (SurveyPoint) -> String = { _ in "" }) throws {
        let fmt = timeFormatter()
        var out = header + "\r\n"
        for p in points {
            let projected = pointProjector(p)
            let corrected = p.correctedPosition().map(projector)
            let row: [String] = [
                fmt.string(from: Date(timeIntervalSince1970: Double(p.timestampMillis) / 1000)),
                p.name,
                formatNumber(projected.x, precisionDigits),
                formatNumber(projected.y, precisionDigits),
                formatNumber(projected.z, precisionDigits),
                p.code.trimmed.isEmpty ? "Default" : p.code,
                "\(p.antennaHeightM)",
                "\(p.fixQuality)",
                "false",
                "GPS",
                p.memo ?? "",
                p.photoPath ?? "",
                corrected.map { formatNumber($0.x, precisionDigits) } ?? "",
                corrected.map { formatNumber($0.y, precisionDigits) } ?? "",
                corrected.map { formatNumber($0.z, precisionDigits) } ?? "",
                p.phaseCenterOffsetM.map { String(format: "%.4f", $0) } ?? "0",
                p.tiltDeg.map { String(format: "%.1f", $0) } ?? "",
                systemName(p),
            ]
            out += row.map(escapeCsvField).joined(separator: ",") + "\r\n"
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: url, atomically: true, encoding: .utf8)
    }

    /// - crs: 強制指定 X/Y 座標系統;nil 時依座標量級自動判斷。
    public static func read(_ url: URL, crs: ShapefileCrs? = nil) -> [SurveyPoint]? {
        guard let all = try? readLines(url, encoding: .utf8) else { return nil }
        let lines = all.filter { !$0.trimmed.isEmpty }
        guard let first = lines.first else { return nil }

        var headerIndex: [String: Int] = [:]
        for (i, name) in splitCsvLine(first).enumerated() { headerIndex[name.trimmed] = i }
        guard headerIndex["X"] != nil, headerIndex["Y"] != nil else { return readHeaderlessNumeric(lines, crs) }

        let fmt = timeFormatter()
        var points: [SurveyPoint] = []
        for raw in lines.dropFirst() {
            let cols = splitCsvLine(raw)
            func col(_ name: String) -> String? {
                guard let i = headerIndex[name], cols.indices.contains(i) else { return nil }
                return cols[i]
            }

            if col("Undone")?.trimmed.lowercased() == "true" { continue }
            guard let x = col("X").flatMap({ Double($0.trimmed) }), let y = col("Y").flatMap({ Double($0.trimmed) }) else { continue }
            let z = col("Z").flatMap { Double($0.trimmed) } ?? 0
            guard let resolved = crs ?? ShapefileCrs.fromCoordinateMagnitude(x, y) else { continue }

            let name = col("Name")?.trimmed ?? ""
            let timestamp = col("Time").flatMap { fmt.date(from: $0.trimmed) }.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
            let fixQuality = col("Flag").flatMap { Int($0.trimmed) } ?? 0
            let antennaHeight = col("InstruH").flatMap { Float($0.trimmed) } ?? 0
            // 新格式(有 AntPCO 欄)的 Z 是地面高,還原成天線相位中心高存回 position
            let pco = col("AntPCO").flatMap { Float($0.trimmed) }
            let groundZ = headerIndex["AntPCO"] != nil
            let apcZ = groundZ ? z + Double(antennaHeight) + Double(pco ?? 0) : z
            let memo = col("Memo")?.trimmed.nilIfEmpty
            let code = col("lyrCode")?.trimmed.nilIfEmpty.flatMap { $0 == "Default" ? nil : $0 } ?? ""
            let photoPath = col("Photo")?.trimmed.nilIfEmpty

            let wgs84 = resolved.toWgs84(x, y)
            var correction: RtcmCorrection?
            if let cx = col("CorrX").flatMap({ Double($0.trimmed) }),
               let cy = col("CorrY").flatMap({ Double($0.trimmed) }),
               let cz = col("CorrZ").flatMap({ Double($0.trimmed) }) {
                let cw = resolved.toWgs84(cx, cy)
                // 新格式 CorrZ 與 Z 同為地面高;舊格式同為天線高。兩者的差就是修正量
                correction = RtcmCorrection(deltaLonDeg: cw.lonDeg - wgs84.lonDeg, deltaLatDeg: cw.latDeg - wgs84.latDeg, deltaHeightM: cz - z)
            }

            points.append(SurveyPoint(
                name: name,
                position: LatLon(lonDeg: wgs84.lonDeg, latDeg: wgs84.latDeg, altM: apcZ),
                timestampMillis: timestamp,
                antennaHeightM: antennaHeight,
                fixQuality: fixQuality,
                code: code,
                memo: memo,
                photoPath: photoPath,
                rtcmCorrection: correction,
                phaseCenterOffsetM: pco,
                tiltDeg: col("Tilt").flatMap { Float($0.trimmed) }
            ))
        }
        return points
    }

    /// 無表頭純數字點位清單:每列最後 3 欄視為(座標1, 座標2, Z),之前的欄位合併當點名。
    private static func readHeaderlessNumeric(_ lines: [String], _ crsOverride: ShapefileCrs?) -> [SurveyPoint]? {
        var points: [SurveyPoint] = []
        var autoIndex = 0
        for raw in lines {
            let cols = splitCsvLine(raw).map { $0.trimmed }
            if cols.count < 3 { continue }
            guard let z = Double(cols[cols.count - 1]), let c2 = Double(cols[cols.count - 2]), let c1 = Double(cols[cols.count - 3]) else { continue }

            let lon: Double, lat: Double, resolved: ShapefileCrs
            if let o = crsOverride { (lon, lat, resolved) = (c1, c2, o) }
            else if let g = ShapefileCrs.fromCoordinateMagnitude(c1, c2) { (lon, lat, resolved) = (c1, c2, g) }
            else if let s = ShapefileCrs.fromCoordinateMagnitude(c2, c1) { (lon, lat, resolved) = (c2, c1, s) }
            else { continue }

            autoIndex += 1
            let nameFields = Array(cols.dropLast(3))
            let name = nameFields.isEmpty ? "Pt\(autoIndex)" : nameFields.joined(separator: "-")
            let wgs84 = resolved.toWgs84(lon, lat)
            points.append(SurveyPoint(name: name, position: LatLon(lonDeg: wgs84.lonDeg, latDeg: wgs84.latDeg, altM: z), timestampMillis: 0))
        }
        return points.isEmpty ? nil : points
    }

    private static func formatNumber(_ value: Double, _ digits: Int) -> String {
        String(format: "%.\(digits)f", value)
    }

    private static func escapeCsvField(_ value: String) -> String {
        if value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    /// 簡易 CSV 逐欄切割,支援雙引號包住的欄位(內含逗號/跳脫雙引號)。
    public static func splitCsvLine(_ line: String) -> [String] {
        let chars = Array(line)
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes && c == "\"" && i + 1 < chars.count && chars[i + 1] == "\"" {
                current.append("\"")
                i += 1
            } else if c == "\"" {
                inQuotes.toggle()
            } else if c == "," && !inQuotes {
                result.append(current)
                current = ""
            } else {
                current.append(c)
            }
            i += 1
        }
        result.append(current)
        return result
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
