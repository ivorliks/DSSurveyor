import Foundation

/// 標準 NMEA-0183 語句解析(GGA/RMC/GSA/GSV/VTG/ZDA/GST),無狀態純函式。
/// 輸入:一行語句,可帶或不帶開頭 `$`,不含 `*校驗和`。與原版一致,不驗證校驗和。
/// 多句 GSV 的合併交給 `SatelliteTracker`。
public enum NmeaParser {

    /// 依語句類型分派;未支援或欄位不足回傳 nil。
    public static func parse(_ line: String) -> NmeaSentence? {
        if line.contains("GGA") { return parseGga(line).map(NmeaSentence.gga) }
        if line.contains("RMC") { return parseRmc(line).map(NmeaSentence.rmc) }
        if line.contains("GSA") { return parseGsa(line).map(NmeaSentence.gsa) }
        if line.contains("GSV") { return parseGsv(line).map(NmeaSentence.gsv) }
        if line.contains("VTG") { return parseVtg(line).map(NmeaSentence.vtg) }
        if line.contains("ZDA") { return parseZda(line).map(NmeaSentence.zda) }
        if line.contains("GST") { return parseGst(line).map(NmeaSentence.gst) }
        return nil
    }

    public static func parseGga(_ line: String) -> Gga? {
        let f = fields(line)
        guard let i = f.firstIndex(where: { $0.contains("GGA") }), i + 8 < f.count else { return nil }
        let lat = degree(f[i + 2], f[i + 3], isLat: true)
        let lon = degree(f[i + 4], f[i + 5], isLat: false)
        if lat == 0 || lon == 0 { return nil }
        return Gga(
            utcTimeMillis: time("", f[i + 1]),
            lat: lat,
            lon: lon,
            fixQuality: int(f[i + 6]),
            satelliteCount: int(f[i + 7]),
            hdop: double(f[i + 8]),
            altitudeM: f.at(i + 9).map(double) ?? 0,
            geoidalSeparationM: f.at(i + 11).map(double) ?? 0,
            differentialAgeSec: f.at(i + 13).map(float) ?? 0,
            raw: line
        )
    }

    public static func parseRmc(_ line: String) -> Rmc? {
        let f = fields(line)
        guard let i = f.firstIndex(where: { $0.contains("RMC") }), i + 9 < f.count else { return nil }
        let lat = degree(f[i + 3], f[i + 4], isLat: true)
        let lon = degree(f[i + 5], f[i + 6], isLat: false)
        if lat == 0 || lon == 0 { return nil }
        var magnetic = f.at(i + 10).map(double) ?? 0
        if f.at(i + 11) != "E" { magnetic *= -1 }
        return Rmc(
            utcTimeMillis: time(f[i + 9], f[i + 1]),
            status: f.at(i + 2)?.first ?? "V",
            lat: lat,
            lon: lon,
            speedKmh: double(f[i + 7]) * 1.853184,
            headingDeg: double(f[i + 8]),
            magneticVariationDeg: magnetic,
            raw: line
        )
    }

    /// 多星系接收器常用 "GN" talker,判斷不出星系時改看 NMEA 4.10 的 System ID 欄位
    /// (1=GPS,2=GLONASS,3=Galileo,4=BeiDou,5=QZSS);兩者皆無才維持 unknown。
    public static func parseGsa(_ line: String) -> Gsa? {
        let f = fields(line)
        guard let i = f.firstIndex(where: { $0.contains("GSA") }), i + 16 < f.count else { return nil }

        let svIds = (0..<12).map { j in int(f.at(i + 3 + j) ?? "") }
        let pdop = clampDop(double(f[i + 15]))
        let hdop = clampDop(double(f[i + 16]))
        let vdop = clampDop(double(substringBefore(f.at(i + 17) ?? "", "*")))
        if pdop < 0.5 { return nil }

        let talkerConstellation = Constellation.fromTalker(talkerOf(f[i], sentenceType: "GSA"))
        let constellation: Constellation
        if talkerConstellation != .unknown {
            constellation = talkerConstellation
        } else {
            let id = f.at(i + 18).map { substringBefore($0, "*").trimmingCharacters(in: .whitespaces) }
            constellation = systemIdConstellation(id) ?? talkerConstellation
        }

        return Gsa(
            constellation: constellation,
            isAutoMode: f[i + 1] == "A",
            fixType: int(f[i + 2]),
            satelliteIds: svIds,
            pdop: pdop, hdop: hdop, vdop: vdop,
            raw: line
        )
    }

    /// GSV:欄位 4 個一組(PRN/仰角/方位角/SNR),最後一組不足時逐組檢查長度即可。
    public static func parseGsv(_ line: String) -> Gsv? {
        let f = fields(line)
        guard let i = f.firstIndex(where: { $0.contains("GSV") }), i + 3 < f.count else { return nil }
        let constellation = Constellation.fromTalker(talkerOf(f[i], sentenceType: "GSV"))
        var satellites: [SatelliteSignal] = []
        var k = i + 4
        while k + 3 < f.count {
            if let prn = Int(f[k]), prn > 0 {
                let elevation = Int(f[k + 1]) ?? 0
                let azimuth = Int(f[k + 2]) ?? 0
                let snr = Int(substringBefore(f[k + 3], "*").trimmingCharacters(in: .whitespaces))
                satellites.append(SatelliteSignal(constellation: constellation, prn: prn,
                                                  elevationDeg: elevation, azimuthDeg: azimuth, snrDb: snr))
            }
            k += 4
        }
        return Gsv(
            constellation: constellation,
            totalMessages: int(f[i + 1]),
            messageNumber: int(f[i + 2]),
            satellitesInView: int(f[i + 3]),
            satellites: satellites,
            raw: line
        )
    }

    public static func parseVtg(_ line: String) -> Vtg? {
        let f = fields(line)
        guard let i = f.firstIndex(where: { $0.contains("VTG") }), i + 7 < f.count else { return nil }
        let speedKnots = double(f[i + 5])
        let speedKmh = double(f[i + 7])
        if speedKnots == 0 && speedKmh == 0 { return nil }
        return Vtg(
            headingTrueDeg: double(f[i + 1]),
            headingMagneticDeg: double(f[i + 3]),
            speedKnots: speedKnots, speedKmh: speedKmh,
            raw: line
        )
    }

    /// 與原版一致:ZDA 各欄位以固定索引讀取。
    public static func parseZda(_ line: String) -> Zda? {
        let f = fields(line)
        guard f.count >= 7, f.contains(where: { $0.contains("ZDA") }) else { return nil }
        return Zda(
            utcTimeMillis: time(f[4] + f[3] + f[2], f[1]),
            localZoneOffsetHour: int(f[5]),
            localZoneOffsetMinute: int(f[6]),
            raw: line
        )
    }

    public static func parseGst(_ line: String) -> Gst? {
        let f = fields(line)
        guard let i = f.firstIndex(where: { $0.contains("GST") }), i + 8 < f.count else { return nil }
        return Gst(
            utcTimeMillis: time("", f[i + 1]),
            rms: double(f[i + 2]),
            errorSemiMajorM: double(f[i + 3]),
            errorSemiMinorM: double(f[i + 4]),
            errorOrientationDeg: double(f[i + 5]),
            errorLatM: double(f[i + 6]),
            errorLonM: double(f[i + 7]),
            errorHeightM: double(f[i + 8]),
            raw: line
        )
    }

    // MARK: - helpers

    /// 與 Kotlin `split(",")` 一致:保留空欄位與尾端空欄位。
    private static func fields(_ line: String) -> [String] {
        line.components(separatedBy: ",")
    }

    /// `field` 是含句型的完整識別碼(可能帶開頭 `$`),去掉 `$` 與句型後綴得到 talker。
    private static func talkerOf(_ field: String, sentenceType: String) -> String {
        var s = Substring(field)
        if s.hasPrefix("$") { s = s.dropFirst() }
        return substringBefore(String(s), sentenceType)
    }

    private static func substringBefore(_ s: String, _ delimiter: String) -> String {
        guard let r = s.range(of: delimiter) else { return s }
        return String(s[s.startIndex..<r.lowerBound])
    }

    private static func systemIdConstellation(_ id: String?) -> Constellation? {
        switch id {
        case "1": return .gps
        case "2": return .glonass
        case "3": return .galileo
        case "4": return .beidou
        case "5": return .qzss
        default: return nil
        }
    }

    private static func clampDop(_ value: Double) -> Double {
        (value > 100 || value < 0.5) ? 0 : value
    }

    private static func int(_ v: String) -> Int {
        (v.isEmpty || v == "-") ? 0 : (Int(v) ?? 0)
    }

    private static func float(_ v: String) -> Float {
        (v.isEmpty || v == "-") ? 0 : (Float(v) ?? 0)
    }

    private static func double(_ v: String) -> Double {
        Double(v) ?? 0
    }

    /// NMEA ddmm.mmmm(緯度)/dddmm.mmmm(經度)轉十進位度;格式不符回傳 0。
    private static func degree(_ deg: String, _ dir: String, isLat: Bool) -> Double {
        let chars = Array(deg)
        guard let dotIdx = chars.firstIndex(of: ".") else { return 0 }
        let len: Int
        if isLat {
            if dotIdx != 4 { return 0 }
            len = 2
        } else {
            if dotIdx != 5 { return 0 }
            len = 3
        }
        let sign: Double = (dir == "S" || dir == "W") ? -1 : 1
        guard let d = Double(String(chars[0..<len])), let m = Double(String(chars[len...])) else { return 0 }
        return sign * (d + m / 60.0)
    }

    /// - dateField: 空字串(僅時間,套用今天 UTC 日期)、6 碼 ddmmyy、或 8 碼 yyyyMMdd。
    /// - timeField: hhmmss(.sss)。
    private static func time(_ dateField: String, _ timeField: String) -> Int64 {
        switch dateField.count {
        case 0:
            return parseUtcTime(timeField)
        case 6:
            let c = Array(dateField)
            let ddmmyy = (dd: String(c[0..<2]), mm: String(c[2..<4]), yy: String(c[4..<6]))
            return parseUtcTime("20" + ddmmyy.yy + ddmmyy.mm + ddmmyy.dd + timeField)
        case 8:
            return parseUtcTime(dateField + timeField)
        default:
            return 0
        }
    }

    private static let utc: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    /// 解析 hhmmss[.f] 或 yyyyMMddhhmmss[.f]。小數秒換算成毫秒
    /// (原版把小數字串直接當毫秒整數,例如 ".5" 變 5ms,此處改為正確的 500ms;整數秒結果一致)。
    private static func parseUtcTime(_ value: String) -> Int64 {
        var v = value
        var ms = 0
        if let dot = v.firstIndex(of: ".") {
            let dotPos = v.distance(from: v.startIndex, to: dot)
            if dotPos == 6 || dotPos == 14 {
                let frac = String(v[v.index(after: dot)...])
                if let f = Double("0." + frac) { ms = Int((f * 1000).rounded()) }
                v = String(v[v.startIndex..<dot])
            }
        }
        let digits = Array(v)
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return 0 }
        func num(_ a: Int, _ b: Int) -> Int { Int(String(digits[a..<b]))! }

        var comps = DateComponents()
        switch digits.count {
        case 6:
            let today = utc.dateComponents([.year, .month, .day], from: Date())
            comps.year = today.year
            comps.month = today.month
            comps.day = today.day
            comps.hour = num(0, 2)
            comps.minute = num(2, 4)
            comps.second = num(4, 6)
        case 14:
            comps.year = num(0, 4)
            comps.month = num(4, 6)
            comps.day = num(6, 8)
            comps.hour = num(8, 10)
            comps.minute = num(10, 12)
            comps.second = num(12, 14)
        default:
            return 0
        }
        guard let date = utc.date(from: comps) else { return 0 }
        var t = Int64((date.timeIntervalSince1970 * 1000).rounded()) + Int64(ms)
        if digits.count == 6 {
            // 只有時分秒時用手機的 UTC 日期補;UTC 午夜(台灣早上 8 點)前後兩邊日期不同,
            // 取離手機時間最近的那一天,不會差 24 小時。
            let day: Int64 = 86_400_000, half = day / 2
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if t - now > half { t -= day } else if now - t > half { t += day }
        }
        return t
    }
}

extension Array {
    /// 越界回傳 nil,對應 Kotlin `getOrNull`。
    func at(_ index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
