import Foundation

/// 依定位資訊組出 NMEA GGA 語句(NTRIP VRS 需定期回報概略位置)。
public enum NmeaFormatter {

    /// 依定位資訊組出 NMEA RMC(對地速度以節為單位)。內建定位來源用它合成 RMC 餵給同一條解析管線。
    public static func buildRmc(_ fix: GnssFix) -> String {
        let (latStr, latHemi) = toNmeaLat(fix.position.latDeg)
        let (lonStr, lonHemi) = toNmeaLon(fix.position.lonDeg)
        let date = fix.timestampMillis > 0 ? Date(timeIntervalSince1970: Double(fix.timestampMillis) / 1000) : Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.dateComponents([.day, .month, .year], from: date)
        let body = String(
            format: "GPRMC,%@,A,%@,%@,%@,%@,%.1f,%.1f,%02d%02d%02d,0.0,E",
            utcTimeString(fix.timestampMillis), latStr, latHemi, lonStr, lonHemi,
            fix.speedKmh / 1.853184, fix.headingDeg,
            d.day ?? 1, d.month ?? 1, (d.year ?? 2000) % 100
        )
        return "$" + body + "*" + String(format: "%02X", checksum(body))
    }

    private static func checksum(_ body: String) -> Int {
        body.unicodeScalars.reduce(0) { $0 ^ Int($1.value) }
    }

    public static func buildGga(_ fix: GnssFix) -> String {
        let (latStr, latHemi) = toNmeaLat(fix.position.latDeg)
        let (lonStr, lonHemi) = toNmeaLon(fix.position.lonDeg)
        let time = utcTimeString(fix.timestampMillis)
        let body = String(
            format: "GPGGA,%@,%@,%@,%@,%@,%d,%02d,%.1f,%.1f,M,0.0,M,,",
            time, latStr, latHemi, lonStr, lonHemi,
            fix.fixQuality, fix.satelliteCount, fix.hdop, fix.position.altM
        )
        return "$" + body + "*" + String(format: "%02X", checksum(body))
    }

    private static func utcTimeString(_ epochMillis: Int64) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = epochMillis > 0 ? Date(timeIntervalSince1970: Double(epochMillis) / 1000) : Date()
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d%02d%02d.00", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    private static func toNmeaLat(_ lat: Double) -> (String, String) {
        let hemi = lat >= 0 ? "N" : "S"
        let a = abs(lat)
        let deg = Int(a)
        return (String(format: "%02d%07.4f", deg, (a - Double(deg)) * 60), hemi)
    }

    private static func toNmeaLon(_ lon: Double) -> (String, String) {
        let hemi = lon >= 0 ? "E" : "W"
        let a = abs(lon)
        let deg = Int(a)
        return (String(format: "%03d%07.4f", deg, (a - Double(deg)) * 60), hemi)
    }
}
