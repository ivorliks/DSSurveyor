import CoreLocation
import MapKit
import Observation
import CoordSys
import MapModel
import Survey

/// 地圖狀態與定位權限。畫面(SwiftUI)持有,`MapViewRepresentable` 讀寫。
@Observable
final class MapController: NSObject, CLLocationManagerDelegate {
    var baseSource: BaseSource = .nlsc(.emap)
    /// 目前畫面中心(WGS84)。
    var center = LatLon(lonDeg: 121.5, latDeg: 24.0)
    var zoomLevel: Double = 8
    var locationAuthorized = false
    /// 一次性指令:讓地圖移到目前位置。
    var pendingRecenter = false
    /// GNSS 儀器目前的定位(顯示為獨立的標記);有連接儀器時隱藏手機自己的藍點。
    var gnssPosition: LatLon?
    var gnssQuality: Int?
    /// 地圖跟隨 GNSS 定位。
    var followGnss = true
    /// 一次性指令:讓地圖移到 GNSS 定位。
    var pendingGnssRecenter = false
    /// 已記錄的測量點與代碼清單(決定配色);地圖上以標記顯示。
    var surveyPoints: [SurveyPoint] = []
    var surveyCodes: [String] = []
    /// 圖層疊圖(依疊圖順序,已濾掉不可見者)。
    var layerOverlays: [LayerOverlaySpec] = []
    /// 一次性指令:縮放到指定範圍(匯入完成、清單「縮放到圖層」)。
    var pendingBounds: LatLonBounds?
    /// 一次性指令:移到指定中心與縮放層級(切換離線地圖時)。
    var pendingCenterZoom: (lon: Double, lat: Double, zoom: Int)?
    /// 上次結束時的畫面(中心與縮放層級),啟動時還原。
    var initialView: (lat: Double, lon: Double, zoom: Double)?
    /// 地圖停止移動後回報(供存檔上次畫面)。
    @ObservationIgnored var onViewSettled: ((LatLon, Double) -> Void)?
    /// 量測/繪圖:頂點、是否圍成封閉面預覽、是否接受地圖點擊。
    var drawingVertices: [LatLon] = []
    var drawingClosed = false
    var drawingActive = false
    @ObservationIgnored var onMapTap: ((LatLon) -> Void)?
    /// 座標定位留下的地標。
    var locateMarker: LatLon?
    /// 一次性指令:只把中心移到此座標,維持目前縮放。
    var pendingCenterKeepZoom: LatLon?
    /// 放樣:目前目標頂點、線/面的完整路線(單點為空),以及地圖標記上「放樣」按鈕的回呼。
    var stakeoutTarget: LatLon?
    var stakeoutRoute: [LatLon] = []
    var stakeoutClosed = false
    @ObservationIgnored var onStakeoutPoint: ((UUID) -> Void)?
    /// 一次性指令:讓地圖移到指定座標(例如從測量清單「在地圖上顯示」)。
    var pendingCenter: LatLon?

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        updateAuthorization(manager.authorizationStatus)
    }

    func requestLocation() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            pendingRecenter = true
        default:
            break
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateAuthorization(manager.authorizationStatus)
        if locationAuthorized { pendingRecenter = true }
    }

    private func updateAuthorization(_ status: CLAuthorizationStatus) {
        locationAuthorized = (status == .authorizedWhenInUse || status == .authorizedAlways)
    }
}

/// 交給地圖顯示的一個圖層疊圖。
struct LayerOverlaySpec: Equatable {
    let id: UUID
    let prepared: PreparedLayer
    let colorARGB: UInt32
    let lineWidth: CGFloat

    static func == (a: LayerOverlaySpec, b: LayerOverlaySpec) -> Bool {
        a.id == b.id && a.colorARGB == b.colorARGB && a.lineWidth == b.lineWidth
    }
}
