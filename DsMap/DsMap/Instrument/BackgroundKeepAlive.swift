import CoreLocation
import Foundation

/// 連接外接接收機時,讓 App 在背景繼續執行(接電話、切到其他 App 時 Wi-Fi 接收機與 NTRIP 不中斷)。
///
/// iOS 只讓特定類型的 App 在背景持續執行;做法是開著「背景定位」(Info.plist `UIBackgroundModes` 含 `location`)。
/// 用最低精度(基地台/Wi-Fi 定位,幾乎不耗電),收到的位置一律丟掉,定位資料仍以接收機為準。
/// 執行中狀態列會顯示藍色定位指示,讓使用者知道 App 在背景運作。
///
/// 只能在主執行緒使用(CLLocationManager 的回呼送到建立它的執行緒)。需要「使用 App 期間」定位權限,
/// 使用者拒絕時不做任何事,行為同以前(回到 App 後自動重連)。
final class BackgroundKeepAlive: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    /// 呼叫端要求保持背景執行中。
    private(set) var isRequested = false
    /// 背景定位實際已啟動。
    private(set) var isRunning = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .other
    }

    /// Info.plist 沒有宣告背景定位時,設定 `allowsBackgroundLocationUpdates` 會讓 App 閃退,所以先檢查。
    static var isDeclared: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("location") ?? false
    }

    func start() {
        guard !isRequested else { return }
        isRequested = true
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization() // 允許後由 locationManagerDidChangeAuthorization 啟動
        case .authorizedWhenInUse, .authorizedAlways: begin()
        default: dlog("BG", "沒有定位權限,無法在背景繼續接收")
        }
    }

    func stop() {
        isRequested = false
        guard isRunning else { return }
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        isRunning = false
        dlog("BG", "停止背景執行")
    }

    private func begin() {
        guard isRequested, !isRunning, Self.isDeclared else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        isRunning = true
        dlog("BG", "啟動背景執行(背景定位)")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: begin()
        case .denied, .restricted:
            if isRunning { manager.stopUpdatingLocation(); manager.allowsBackgroundLocationUpdates = false; isRunning = false }
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        dlog("BG", "背景定位錯誤 \(error.localizedDescription)")
    }
}
