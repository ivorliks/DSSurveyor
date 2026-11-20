import CoordSys
import Foundation
import Observation
import Survey

/// COGO 計算可用的已知點:來自測量清單或已匯入圖層的點圖徵。
struct KnownPoint: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let position: LatLon
    /// 來源說明(「測量點」或圖層名稱)。
    let source: String
}

/// COGO 各模式的輸入與結果。集中在一個物件,切換模式時輸入與結果都會保留
/// (自由設站累積多筆觀測後不會因誤切模式而消失)。
@MainActor
@Observable
final class CogoState {
    // 極坐標法
    var radStation: KnownPoint?
    var radBacksight: KnownPoint?
    var radAngle = ""
    var radDistance = ""
    var radResult: LatLon?

    // 交會法
    var isecP1: KnownPoint?
    var isecP2: KnownPoint?
    var isecByDistance = true
    var isecV1 = ""
    var isecV2 = ""
    var isecResults: [LatLon] = []

    // 直線截點法
    var lineP1: KnownPoint?
    var lineP2: KnownPoint?
    var lineByCount = true
    var lineValue = ""
    var lineResults: [LatLon] = []

    // 自由設站
    struct StationObservation: Identifiable {
        let id = UUID()
        let pointName: String
        let value: FreeStationObservation
    }
    var fsPending: KnownPoint?
    var fsHz = ""
    var fsVa = ""
    var fsDistance = ""
    var fsObservations: [StationObservation] = []
    var fsResult: FreeStationResult?

    // 存檔欄位(各模式共用,算出新結果時重設)
    var saveName = ""
    var saveCode = ""
    var error: String?

    // MARK: - 計算

    func calculateRadiation(nextName: String) {
        error = nil
        guard let s = radStation else { return fail(String(localized: "請先選站點")) }
        guard let b = radBacksight else { return fail(String(localized: "請先選後視點")) }
        guard let angle = AngleFormat.parse(radAngle) else { return fail(String(localized: "角度格式錯誤(度,或「度 分 秒」)")) }
        guard let dist = Double(radDistance.trimmingCharacters(in: .whitespaces)), dist >= 0 else { return fail(String(localized: "請輸入水平距")) }
        if s.position == b.position { return fail(String(localized: "站點與後視點位置相同,無法決定方向")) }
        radResult = CogoRadiationCalculator.calculate(station: s.position, backsight: b.position, observedAngleDeg: angle, distanceM: dist)
        saveName = nextName
    }

    func calculateIntersection(nextName: String) {
        error = nil
        guard let p1 = isecP1 else { return fail(String(localized: "請先選點1")) }
        guard let p2 = isecP2 else { return fail(String(localized: "請先選點2")) }
        let results: [LatLon]
        if isecByDistance {
            guard let d1 = Double(isecV1.trimmingCharacters(in: .whitespaces)) else { return fail(String(localized: "點1距離格式錯誤")) }
            guard let d2 = Double(isecV2.trimmingCharacters(in: .whitespaces)) else { return fail(String(localized: "點2距離格式錯誤")) }
            results = CogoIntersectionCalculator.byDistances(p1.position, p2.position, d1, d2)
        } else {
            guard let a1 = AngleFormat.parse(isecV1) else { return fail(String(localized: "點1角度格式錯誤")) }
            guard let a2 = AngleFormat.parse(isecV2) else { return fail(String(localized: "點2角度格式錯誤")) }
            results = CogoIntersectionCalculator.byAngles(p1.position, p2.position, a1, a2).map { [$0] } ?? []
        }
        guard !results.isEmpty else {
            isecResults = []
            return fail(String(localized: "算不出交會點(距離不合三角不等式,或角度範圍矛盾)"))
        }
        isecResults = results
        saveName = nextName
    }

    func calculateLine(nextName: String) {
        error = nil
        guard let p1 = lineP1 else { return fail(String(localized: "請先選點1")) }
        guard let p2 = lineP2 else { return fail(String(localized: "請先選點2")) }
        guard let value = Double(lineValue.trimmingCharacters(in: .whitespaces)) else { return fail(String(localized: "請輸入份數或間距")) }
        let results = lineByCount
            ? CogoLineSubdivisionCalculator.byCount(p1.position, p2.position, count: Int(value))
            : CogoLineSubdivisionCalculator.byInterval(p1.position, p2.position, intervalM: value)
        guard !results.isEmpty else {
            lineResults = []
            return fail(String(localized: "算不出中間點(份數需 ≥ 2,或間距需 > 0 且小於兩點間距離)"))
        }
        lineResults = results
        saveName = nextName
    }

    func addFreeStationObservation() {
        error = nil
        guard let point = fsPending else { return fail(String(localized: "請先選已知點")) }
        guard let hz = AngleFormat.parse(fsHz) else { return fail(String(localized: "水平角格式錯誤")) }
        let va = fsVa.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : AngleFormat.parse(fsVa)
        guard let va else { return fail(String(localized: "垂直角格式錯誤")) }
        guard let dist = Double(fsDistance.trimmingCharacters(in: .whitespaces)), dist > 0 else { return fail(String(localized: "請輸入斜距")) }
        fsObservations.append(StationObservation(pointName: point.name,
                                          value: FreeStationObservation(knownPoint: point.position, horizontalAngleDeg: hz,
                                                                        verticalAngleDeg: va, slopeDistanceM: dist)))
        fsPending = nil; fsHz = ""; fsVa = ""; fsDistance = ""
        fsResult = nil
    }

    func undoFreeStationObservation() {
        if !fsObservations.isEmpty { fsObservations.removeLast() }
        fsResult = nil
    }

    func calculateFreeStation(nextName: String) {
        error = nil
        guard fsObservations.count >= 2 else { return fail(String(localized: "至少需要 2 筆觀測")) }
        guard let r = CogoFreeStationCalculator.solve(fsObservations.map(\.value)) else {
            return fail(String(localized: "解算失敗(已知點位置重合?)"))
        }
        fsResult = r
        saveName = nextName
    }

    private func fail(_ message: String) { error = message }
}
