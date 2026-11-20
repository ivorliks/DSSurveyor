import Foundation

/// 各工作模式的指令組(依 Cube-a 7.2 反編譯,並用 S880 實機擷取驗證的順序)。
public enum StonexCommands {
    /// 連線握手:讀取型號、序號、可用資料鏈,再 GETALL 取得全部參數(約 400 行)。
    /// Wi-Fi(TCP)連線要先送密碼驗證,見 `verifyPassword`。
    public static let handshake: [StonexCommand] = [
        .get("DEVICE.AVAILABLE_DATALINK"),
        .get("DEVICE.INFO.MODEL"),
        .get("DEVICE.INFO.SERIAL"),
        .get("GPS.INFO.MODEL"),
        .getAll,
    ]

    /// Wi-Fi 連線的出廠密碼可以先讀出來。
    public static let readTcpPassword = StonexCommand.get("DEVICE.TCPLINK.PASSWORD")

    public static func verifyPassword(_ password: String) -> StonexCommand {
        .set("DEVICE.TCPLINK.VERIFYPASSWD", password)
    }

    /// 天線高(垂直高,公尺)。Cube-a 一律先把斜高等量法換算成垂直高,以量法 4 + 毫米送出。
    public static func antennaHeight(verticalM: Double) -> [StonexCommand] {
        [.set("DEVICE.ANT_MEASURE", "4"), .set("DEVICE.ANT_HEIGHT", String(Int((verticalM * 1000).rounded())))]
    }

    /// 開啟傾斜補償(Cube-a 7.2 感測器設定按 OK):IMU 輸出 5 Hz + 天線高。接收機沒有傾斜開關,
    /// IMU 在固定解下晃動桿子就會自己完成初始化。新式 IMU 另送的 SENSOR.POLE_LEN S880 回 ERROR,2,不送。
    public static func enableTilt(antennaVerticalM: Double) -> [StonexCommand] {
        [.set("SENSOR.FREQUENCY", "5")] + antennaHeight(verticalM: antennaVerticalM) + [.get("SENSOR.FREQUENCY"), .get("DEVICE.ANT_HEIGHT")]
    }

    /// 移動站、資料鏈為「手簿網絡」(App 自己連 NTRIP,RTCM 寫進同一條連線,GGA 由 App 上傳)。
    /// 對應 Cube-a 實測順序;不錄原始資料、不動衛星系統設定。
    /// 天線高只影響接收機的傾斜補償(@GEINS 地面點、l1Height);GGA 高程一律是天線相位中心的橢球高、不扣天線高
    /// (S880 實機 491 個歷元驗證),所以送了也不會和 App 自己扣的儀器高重複。`antennaVerticalM` 為 nil 時不送。
    public static func roverWithAppNtrip(antennaVerticalM: Double?, elevationMaskDeg: Int) -> [StonexCommand] {
        [
            .set("DEVICE.LOGLIST", "GGA:1000|GSA:1000|GSV:1000|ZDA:1000|GST:1000|GLL:0|RMC:0|VTG:5000|GEDOP:5000|GEREF:5000|GESNR:5000|GEVCV:1000"),
            .set("SENSOR.FREQUENCY", "5"),
        ]
        + (antennaVerticalM.map { antennaHeight(verticalM: $0) } ?? [])
        + [
            .set("DEVICE.SYS_MODE", "ROVER"),
            .set("DEVICE.RTK.RECORD_RAW", "NO"),
            .set("GPS.ELE_MASK", String(elevationMaskDeg)),
            .set("DEVICE.CUR_DATALINK", "BLUE"),
            .set("NETWORK.GSMBAND", "NO"),
            .getAll,
            .logAll,
        ]
    }
}

/// 天線相位中心偏移(相對 ANT_MEASURE 4 的量測基準,公尺)。只列實機驗證過的型號。
public enum StonexAntenna {
    /// S880:@GEINS l1Height 2.0514 = 桿高 2.000 + 0.0514(491 個歷元固定,2026-10-18)。
    public static let knownPhaseCenterOffsetM: [String: Double] = ["S880": 0.0514]

    /// `@GEINS` 最後一欄 l1Height:地面點到 L1 相位中心的垂直距離(接收機天線高 + 相位中心偏移)。
    public static func l1Height(fromGeins line: String) -> Double? {
        guard line.hasPrefix("@GEINS,") else { return nil }
        let body = line.split(separator: "*", maxSplits: 1).first ?? ""
        guard let last = body.split(separator: ",").last, let v = Double(last), v > 0, v < 10 else { return nil }
        return v
    }
}

/// 從 GET 回覆整理出的接收機資訊(鍵沿用 Stonex 原名)。
public struct StonexReceiverInfo: Equatable, Sendable {
    public var values: [String: String]

    public init(values: [String: String]) { self.values = values }

    public var model: String? { values["DEVICE.INFO.MODEL"] ?? values["GPS.INFO.MODEL"] }
    /// GNSS 板卡,例如 UM980。
    public var gnssBoard: String? { values["GPS.INFO.MODEL"] }
    public var serial: String? { values["DEVICE.INFO.SERIAL"] }
    public var sysMode: String? { values["DEVICE.SYS_MODE"] }
    public var dataLink: String? { values["DEVICE.CUR_DATALINK"] }
    public var elevationMask: String? { values["GPS.ELE_MASK"] }
    /// IMU 型號,例如 TILT-SURVEY3(新式,輸出 @GEINS)。
    public var sensorModel: String? { values["SENSOR.INFO.MODEL"]?.nilIfBlank }
    /// IMU 輸出頻率;"0" 代表傾斜關閉。
    public var sensorFrequency: String? { values["SENSOR.FREQUENCY"] }
    /// 天線高(公尺),接收機存毫米。
    public var antennaHeightM: Double? { values["DEVICE.ANT_HEIGHT"].flatMap { Double($0.split(separator: "|").last ?? "") }.map { $0 / 1000 } }
    /// 可用的資料鏈,例如 ["BLUE", "NETWORK", "UHF"]。
    public var availableDataLinks: [String] { list("DEVICE.AVAILABLE_DATALINK") }
    public var availableSysModes: [String] { list("DEVICE.AVAILABLE_SYS_MODE") }

    private func list(_ key: String) -> [String] {
        (values[key] ?? "").split(whereSeparator: { $0 == "|" || $0 == "," }).map { String($0) }
    }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespaces).isEmpty ? nil : self }
}
