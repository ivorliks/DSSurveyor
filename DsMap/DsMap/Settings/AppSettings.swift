import Foundation
import Observation
import GisIO
import Ntrip

/// App 設定。一般設定存 UserDefaults;NTRIP 密碼存 Keychain。
/// 所有預設值皆為空或中性值——原始碼中不放任何真實主機、帳號或密碼。
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults

    var ntripHost: String { didSet { defaults.set(ntripHost, forKey: Key.host) } }
    var ntripPort: Int { didSet { defaults.set(ntripPort, forKey: Key.port) } }
    var ntripMountpoint: String { didSet { defaults.set(ntripMountpoint, forKey: Key.mountpoint) } }
    var ntripUsername: String { didSet { defaults.set(ntripUsername, forKey: Key.username) } }
    var ntripPassword: String { didSet { Keychain.set(ntripPassword, for: Key.password) } }
    /// 已儲存的 NTRIP 設定表(不含密碼,密碼依各列 id 存 Keychain)。
    var ntripProfiles: [NtripProfile] {
        didSet { defaults.set(try? JSONEncoder().encode(ntripProfiles), forKey: Key.ntripProfiles) }
    }
    /// 連上儀器後是否自動啟動 NTRIP。
    var ntripAutoStart: Bool { didSet { defaults.set(ntripAutoStart, forKey: Key.autoStart) } }

    /// 最近使用的 BLE 儀器,啟動時自動重連。
    var lastBleID: String? { didSet { defaults.set(lastBleID, forKey: Key.lastBleID) } }
    var lastBleName: String? { didSet { defaults.set(lastBleName, forKey: Key.lastBleName) } }
    /// Wi-Fi(TCP)儀器位址;預設為 Stonex S599 熱點的 NMEA 輸出。
    var tcpHost: String { didSet { defaults.set(tcpHost, forKey: Key.tcpHost) } }
    var tcpPort: Int { didSet { defaults.set(tcpPort, forKey: Key.tcpPort) } }
    /// 最近從 App 連過的接收機 Wi-Fi 熱點名稱(最新在前,最多 5 個);密碼存鑰匙圈(`wifiPassphrase`)。
    var wifiHotspots: [String] { didSet { defaults.set(wifiHotspots, forKey: Key.wifiHotspots) } }

    func wifiPassphrase(for ssid: String) -> String { Keychain.get("wifi:" + ssid) ?? "" }
    func rememberWifiHotspot(_ ssid: String, passphrase: String) {
        wifiHotspots = [ssid] + wifiHotspots.filter { $0 != ssid }.prefix(4)
        Keychain.set(passphrase, for: "wifi:" + ssid)
    }
    /// Stonex 接收機 Wi-Fi 指令密碼(空白 = 先向接收機讀出廠密碼),存 Keychain。
    var stonexTcpPassword: String { didSet { Keychain.set(stonexTcpPassword, for: Key.stonexTcpPassword) } }
    /// 最近使用的儀器連線方式("ble" / "tcp"),啟動時依此自動重連。
    var lastInstrumentKind: String? { didSet { defaults.set(lastInstrumentKind, forKey: Key.lastInstrumentKind) } }

    /// 地圖是否跟隨定位。
    var followPosition: Bool { didSet { defaults.set(followPosition, forKey: Key.follow) } }

    /// 底圖來源(`BaseSource.storageKey`):線上 NLSC 圖層或離線 MBTiles。
    var baseMapKey: String { didSet { defaults.set(baseMapKey, forKey: Key.baseMap) } }
    /// 上次結束時的地圖畫面(中心與縮放層級),啟動時還原。
    var lastMapView: (lat: Double, lon: Double, zoom: Double)? {
        get {
            guard let a = defaults.array(forKey: Key.lastMapView) as? [Double], a.count == 3 else { return nil }
            return (a[0], a[1], a[2])
        }
        set {
            if let v = newValue { defaults.set([v.lat, v.lon, v.zoom], forKey: Key.lastMapView) }
        }
    }

    /// 慣用座標系統:影響測量清單 N/E 顯示與匯出 CSV 的座標值。台灣測量實務常用 TWD97,故預設選它。
    /// 舊版的全域座標系統(WGS84 / TWD97 / TWD67);現在座標系統存在各項目,只在第一次升級時拿來轉換。
    let legacyCoordSystem: String?
    /// 目前項目的座標系統是否已從 `legacyCoordSystem` 轉換過。
    var coordinatesMigrated: Bool { didSet { defaults.set(coordinatesMigrated, forKey: Key.coordinatesMigrated) } }
    /// 是否啟用控制點校正:啟用後測量清單顯示與 CSV 匯出改用校正後的局部座標。
    var useLocalization: Bool { didSet { defaults.set(useLocalization, forKey: Key.useLocalization) } }
    /// 記錄點的預設儀器高(公尺),記錄時預填、可每次覆寫。
    var defaultInstrumentHeightM: Double { didSet { defaults.set(defaultInstrumentHeightM, forKey: Key.instrumentHeight) } }
    /// 單點/連續紀錄每次收斂要收集的定位筆數。
    var sampleCount: Int { didSet { defaults.set(sampleCount, forKey: Key.sampleCount) } }
    /// 單點/連續紀錄收斂的平均差門檻(公尺)。預設 3 公分(RTK Fixed 等級;原版寫死 1 公尺,對公分級測量太鬆)。
    var toleranceM: Double { didSet { defaults.set(toleranceM, forKey: Key.tolerance) } }
    /// 連續紀錄每個收集週期之間的間隔秒數。
    var continuousIntervalSec: Int { didSet { defaults.set(continuousIntervalSec, forKey: Key.continuousInterval) } }
    /// 單點多紀錄的占位時長(秒)。
    var multiDurationSec: Int { didSet { defaults.set(multiDurationSec, forKey: Key.multiDuration) } }
    /// 只接受 RTK 固定解(fixQuality 4):開啟後,浮動/單點/DGPS 的定位不進入平均或占位,等固定解才收。
    var requireRtkFixed: Bool { didSet { defaults.set(requireRtkFixed, forKey: Key.requireRtkFixed) } }
    /// App 執行中螢幕不自動鎖定(預設開)。
    var keepScreenAwake: Bool { didSet { defaults.set(keepScreenAwake, forKey: Key.keepScreenAwake) } }
    /// 連接外接接收機時在背景繼續執行(見 `BackgroundKeepAlive`)。
    var runInBackground: Bool { didSet { defaults.set(runInBackground, forKey: Key.runInBackground) } }
    /// 地圖頁顯示畫面中心十字與中心座標(預設開)。目前位置座標一律顯示在頂部狀態列。
    var showMapCenter: Bool { didSet { defaults.set(showMapCenter, forKey: Key.showMapCenter) } }
    /// AR 放樣:天線相對 iPhone 的位置(夾具固定,公尺),以手機直拿時的方向表示:
    /// 往手機頂端為「上」、往螢幕右側為「右」、往螢幕朝向(使用者)為「後」。
    var arAntennaUpM: Double { didSet { defaults.set(arAntennaUpM, forKey: Key.arAntennaUp) } }
    var arAntennaRightM: Double { didSet { defaults.set(arAntennaRightM, forKey: Key.arAntennaRight) } }
    var arAntennaBackM: Double { didSet { defaults.set(arAntennaBackM, forKey: Key.arAntennaBack) } }
    /// AR 放樣到點容差(公尺),RTK 距離小於此值時變綠並震動。
    var arToleranceM: Double { didSet { defaults.set(arToleranceM, forKey: Key.arTolerance) } }
    /// 記錄對話框記住上次選的模式。
    var lastRecordMode: RecordMode { didSet { defaults.set(lastRecordMode.rawValue, forKey: Key.lastRecordMode) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ntripHost = defaults.string(forKey: Key.host) ?? ""
        ntripPort = defaults.object(forKey: Key.port) as? Int ?? 2101
        ntripMountpoint = defaults.string(forKey: Key.mountpoint) ?? ""
        ntripUsername = defaults.string(forKey: Key.username) ?? ""
        ntripPassword = Keychain.get(Key.password) ?? ""
        ntripAutoStart = defaults.bool(forKey: Key.autoStart)
        ntripProfiles = defaults.data(forKey: Key.ntripProfiles).flatMap { try? JSONDecoder().decode([NtripProfile].self, from: $0) } ?? []
        lastBleID = defaults.string(forKey: Key.lastBleID)
        lastBleName = defaults.string(forKey: Key.lastBleName)
        tcpHost = defaults.string(forKey: Key.tcpHost) ?? "192.168.10.1"
        wifiHotspots = defaults.stringArray(forKey: Key.wifiHotspots) ?? []
        tcpPort = defaults.object(forKey: Key.tcpPort) as? Int ?? 9000
        stonexTcpPassword = Keychain.get(Key.stonexTcpPassword) ?? ""
        lastInstrumentKind = defaults.string(forKey: Key.lastInstrumentKind)
        followPosition = defaults.object(forKey: Key.follow) as? Bool ?? true
        useLocalization = defaults.bool(forKey: Key.useLocalization)
        baseMapKey = defaults.string(forKey: Key.baseMap) ?? "nlsc:EMAP"
        legacyCoordSystem = defaults.string(forKey: Key.coordSystem)
        coordinatesMigrated = defaults.bool(forKey: Key.coordinatesMigrated)
        defaultInstrumentHeightM = defaults.object(forKey: Key.instrumentHeight) as? Double ?? 0
        sampleCount = defaults.object(forKey: Key.sampleCount) as? Int ?? 3
        toleranceM = defaults.object(forKey: Key.tolerance) as? Double ?? 0.03
        continuousIntervalSec = defaults.object(forKey: Key.continuousInterval) as? Int ?? 5
        multiDurationSec = defaults.object(forKey: Key.multiDuration) as? Int ?? 10
        requireRtkFixed = defaults.bool(forKey: Key.requireRtkFixed)
        keepScreenAwake = defaults.object(forKey: Key.keepScreenAwake) as? Bool ?? true
        runInBackground = defaults.object(forKey: Key.runInBackground) as? Bool ?? true
        showMapCenter = defaults.object(forKey: Key.showMapCenter) as? Bool ?? false
        arAntennaUpM = defaults.object(forKey: Key.arAntennaUp) as? Double ?? 0
        arAntennaRightM = defaults.object(forKey: Key.arAntennaRight) as? Double ?? 0
        arAntennaBackM = defaults.object(forKey: Key.arAntennaBack) as? Double ?? 0
        arToleranceM = defaults.object(forKey: Key.arTolerance) as? Double ?? 0.02
        lastRecordMode = defaults.string(forKey: Key.lastRecordMode).flatMap(RecordMode.init(rawValue:)) ?? .single
    }

    /// 必填欄位皆有值才算設定完成。
    var isNtripConfigured: Bool {
        !ntripHost.trimmingCharacters(in: .whitespaces).isEmpty
            && !ntripMountpoint.trimmingCharacters(in: .whitespaces).isEmpty
            && (1...65535).contains(ntripPort)
    }

    /// 目前欄位與哪一列已儲存設定相同(含密碼);都不同回傳 nil。
    var activeNtripProfileID: UUID? {
        ntripProfiles.first {
            $0.host == ntripHost && $0.port == ntripPort && $0.mountpoint == ntripMountpoint
                && $0.username == ntripUsername && $0.password == ntripPassword
        }?.id
    }

    /// 把目前欄位存成一列;同名的列直接覆寫。
    func saveNtripProfile(named name: String) {
        var profile = NtripProfile(name: name, host: ntripHost, port: ntripPort, mountpoint: ntripMountpoint, username: ntripUsername)
        if let i = ntripProfiles.firstIndex(where: { $0.name == name }) {
            profile.id = ntripProfiles[i].id
            ntripProfiles[i] = profile
        } else {
            ntripProfiles.append(profile)
        }
        profile.password = ntripPassword
    }

    func applyNtripProfile(_ profile: NtripProfile) {
        ntripHost = profile.host
        ntripPort = profile.port
        ntripMountpoint = profile.mountpoint
        ntripUsername = profile.username
        ntripPassword = profile.password
    }

    func deleteNtripProfiles(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) {
            ntripProfiles[i].password = ""
            ntripProfiles.remove(at: i)
        }
    }

    func ntripConfig() -> NtripConfig {
        NtripConfig(host: ntripHost.trimmingCharacters(in: .whitespaces), port: ntripPort,
                    mountpoint: ntripMountpoint.trimmingCharacters(in: .whitespaces),
                    username: ntripUsername, password: ntripPassword)
    }

    private enum Key {
        static let host = "ntrip_host"
        static let port = "ntrip_port"
        static let mountpoint = "ntrip_mountpoint"
        static let username = "ntrip_username"
        static let password = "ntrip_password"
        static let autoStart = "ntrip_auto_start"
        static let ntripProfiles = "ntrip_profiles"
        static let lastBleID = "last_ble_id"
        static let lastBleName = "last_ble_name"
        static let tcpHost = "tcp_host"
        static let tcpPort = "tcp_port"
        static let wifiHotspots = "wifi_hotspots"
        static let stonexTcpPassword = "stonex_tcp_password"
        static let lastInstrumentKind = "last_instrument_kind"
        static let follow = "follow_position"
        static let useLocalization = "use_localization"
        static let baseMap = "base_map"
        static let lastMapView = "last_map_view"
        static let coordSystem = "coord_system"
        static let coordinatesMigrated = "coordinates_migrated"
        static let instrumentHeight = "instrument_height_m"
        static let sampleCount = "sample_count"
        static let tolerance = "tolerance_m"
        static let continuousInterval = "continuous_interval_sec"
        static let multiDuration = "multi_duration_sec"
        static let requireRtkFixed = "require_rtk_fixed"
        static let keepScreenAwake = "keep_screen_awake"
        static let runInBackground = "run_in_background"
        static let showMapCenter = "show_map_center"
        static let lastRecordMode = "last_record_mode"
        static let arAntennaUp = "ar_antenna_up_m"
        static let arAntennaRight = "ar_antenna_right_m"
        static let arAntennaBack = "ar_antenna_back_m"
        static let arTolerance = "ar_tolerance_m"
    }
}
