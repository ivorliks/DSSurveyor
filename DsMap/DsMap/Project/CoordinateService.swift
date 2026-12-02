import CoordSys
import Foundation
import Observation
import Rtcm
import Survey

/// 項目的座標系統設定(存在 project.json):使用者設定,或接受 RTCM 廣播的參考系統。
struct ProjectCoordinateSettings: Codable, Equatable {
    enum Source: String, Codable, CaseIterable { case manual, broadcast }

    var source: Source = .manual
    /// 使用者設定的系統;廣播模式下沒收到廣播時也用它(後備)。
    var manual: CoordinateSystem = .twd97

    /// 舊版項目只存 WGS84 / TWD97 / TWD67 三選一。
    init(legacy crs: String?) {
        switch crs {
        case "WGS84": manual = .wgs84Geographic
        case "TWD67": manual = .twd67TM2(centralMeridian: 121)
        default: manual = .twd97
        }
    }

    init(source: Source = .manual, manual: CoordinateSystem = .twd97) {
        self.source = source
        self.manual = manual
    }
}

/// 目前作用中的座標系統。所有畫面、記錄、匯出的平面座標都經由這裡換算,確保基準一致。
///
/// 廣播模式的規則(2026-10-18 與使用者確認):
/// 1. 還沒收到廣播:先用使用者設定的系統,畫面明顯提示;收到後才切換並通知。
/// 2. 廣播參數變動:已存的點不重算(點本身存了記錄當下的平面座標),之後的新點用新參數。
/// 3. 控制點校正可以疊在廣播系統之上(先廣播系統、再校正)。
///
/// 廣播參數會隨使用者所在位置改變(VRS 依位置產生參數,1023 網格只涵蓋附近一小塊),所以:
/// - 每個點記下當時參數組的代碼(`RtcmTransformState.fingerprint`),同名系統不同參數也分得出來;
/// - 位置超出 1023 網格時,修正量是外插的,記錄時提示,等 caster 依新位置送新網格;
/// - 控制點校正存的是量測經緯度,每次用目前參數重新求解,參數換了也一致。
@MainActor
@Observable
final class CoordinateService {
    enum Mode: Equatable {
        case manual
        /// 1021 + 1025(TM):完整的廣播參考系統。
        case broadcast
        /// 只有 1021(/1023),沒有 1025:套廣播的基準修正,投影用使用者設定的。
        case broadcastDatumOnly
        /// 選了廣播但還沒收到:暫用使用者設定的系統。
        case waitingForBroadcast
    }

    private let projects: ProjectStore
    private let session: GnssSession

    init(projects: ProjectStore, session: GnssSession) {
        self.projects = projects
        self.session = session
    }

    var settings: ProjectCoordinateSettings { projects.current.coordinates }
    var broadcast: RtcmTransformState? { session.rtcmState }

    var mode: Mode {
        guard settings.source == .broadcast else { return .manual }
        guard let b = broadcast else { return .waitingForBroadcast }
        return b.coordinateSystem != nil ? .broadcast : .broadcastDatumOnly
    }

    /// 作用中的投影系統。
    var system: CoordinateSystem {
        if mode == .broadcast, let cs = broadcast?.coordinateSystem { return cs }
        return settings.manual
    }

    private var appliesBroadcastDatum: Bool { mode == .broadcast || mode == .broadcastDatumOnly }

    /// 作用中的廣播參數組代碼;沒套用廣播時為 nil。
    var broadcastFingerprint: String? { appliesBroadcastDatum ? broadcast?.fingerprint : nil }

    /// `ll` 是否在目前廣播參數的有效範圍(1023 網格)內;沒套用廣播時一律 true。
    func broadcastCovers(_ ll: LatLon) -> Bool {
        guard appliesBroadcastDatum, let b = broadcast else { return true }
        return b.gridCovers(ll)
    }

    /// 狀態列、清單標題用的名稱。
    var displayName: String {
        switch mode {
        case .manual: return settings.manual.name
        case .broadcast: return system.name
        case .broadcastDatumOnly: return String(localized: "RTCM 基準 + \(settings.manual.name)")
        case .waitingForBroadcast: return String(localized: "\(settings.manual.name)(等待廣播)")
        }
    }

    var isGeographic: Bool { system.isGeographic }

    /// WGS84 量測值 → 項目平面座標(廣播模式先套 1021/1023 修正);經緯度系統回傳 nil。
    func grid(_ ll: LatLon) -> GridPoint? {
        system.grid(from: appliesBroadcastDatum ? corrected(ll) : ll)
    }

    /// 項目平面座標 → WGS84(`grid` 的反運算;廣播修正量在目標點附近迭代求得)。
    func latLon(_ g: GridPoint) -> LatLon {
        let target = system.latLon(from: g)
        guard appliesBroadcastDatum else { return target }
        var ll = target
        for _ in 0..<3 {
            guard let d = session.correction(for: ll) else { break }
            ll = LatLon(lonDeg: target.lonDeg - d.deltaLonDeg, latDeg: target.latDeg - d.deltaLatDeg, altM: target.altM - d.deltaHeightM)
        }
        return ll
    }

    /// 控制點校正的基準平面座標;經緯度系統時退回 TWD97 TM2 121(校正一定要在平面上做)。
    func base(_ ll: LatLon) -> ProjectedPoint {
        grid(ll).map { ProjectedPoint(x: $0.e, y: $0.n, z: $0.h) } ?? Twd97.fromWgs84(ll)
    }

    /// 顯示用的最終平面座標:作用中的系統,再套控制點校正(啟用時)。
    func displayGrid(_ ll: LatLon, transform: LocalizationTransform?) -> GridPoint? {
        if let transform {
            let p = transform.applyGrid(base(ll))
            return GridPoint(n: p.y, e: p.x, h: p.z)
        }
        return grid(ll)
    }

    /// 記錄點時要存的平面座標與系統名稱(之後換系統也不重算)。
    func snapshot(_ ll: LatLon, transform: LocalizationTransform?) -> (grid: GridPoint, system: String)? {
        guard let g = displayGrid(ll, transform: transform) else { return nil }
        return (g, systemLabel(transform: transform))
    }

    /// 目前換算平面座標用的系統名稱,格式與 `snapshot` 存進測量點的相同(廣播模式附參數代碼,校正時附註)。
    func systemLabel(transform: LocalizationTransform?) -> String {
        var name = displayName
        if let fp = broadcastFingerprint { name += " [\(fp)]" }
        return transform == nil ? name : String(localized: "\(name) + 控制點校正")
    }

    /// 去掉廣播參數代碼(` [8 碼]`)的系統名稱。VRS 的參數隨位置變動,比較「是不是同一種系統」時不看代碼。
    static func baseSystemName(_ label: String) -> String {
        label.replacingOccurrences(of: #" \[[0-9A-F]{8}\]"#, with: "", options: .regularExpression)
    }

    private func corrected(_ ll: LatLon) -> LatLon {
        guard let d = session.correction(for: ll) else { return ll }
        return LatLon(lonDeg: ll.lonDeg + d.deltaLonDeg, latDeg: ll.latDeg + d.deltaLatDeg, altM: ll.altM + d.deltaHeightM)
    }
}
