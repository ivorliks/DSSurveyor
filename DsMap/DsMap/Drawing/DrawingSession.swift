import CoordSys
import Foundation
import MapModel
import Observation
import Survey

/// 量測/繪圖格式化。面積除了 m²、公頃、km²,另附台灣土地實務常用的坪與甲。
enum MeasureFormat {
    /// 1 坪 = 400/121 m²;1 甲 = 9699.17 m²。
    static let squareMetersPerPing = 400.0 / 121.0
    static let squareMetersPerJia = 9699.17

    static func distance(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.3f km", meters / 1000) : String(format: "%.2f m", meters)
    }

    /// 分級顯示:小面積用 m²,中等用公頃,很大用 km²(比照原 dtMap `Tools.getAreaString`)。
    static func area(_ sqm: Double) -> String {
        switch sqm {
        case ..<10_000: return String(format: "%.2f m²", sqm)
        case ..<1_000_000: return String(format: String(localized: "%.3f 公頃"), sqm / 10_000)
        default: return String(format: "%.3f km²", sqm / 1_000_000)
        }
    }

    /// 坪、甲換算,例如「373.4 坪 · 0.1273 甲」。
    static func areaTaiwanUnits(_ sqm: Double) -> String {
        String(format: String(localized: "%.1f 坪 · %.4f 甲"), sqm / squareMetersPerPing, sqm / squareMetersPerJia)
    }
}

/// 量距/量面積/手繪點線面共用的頂點收集。點地圖(或加入目前定位)累積頂點,完成時依模式處理。
@MainActor
@Observable
final class DrawingSession {
    enum Mode: String {
        case ruler, area, drawPoint, drawLine, drawPolygon

        var label: String {
            switch self {
            case .ruler: return String(localized: "量距")
            case .area: return String(localized: "量面積")
            case .drawPoint: return String(localized: "手繪點")
            case .drawLine: return String(localized: "手繪線")
            case .drawPolygon: return String(localized: "手繪面")
            }
        }

        var minVertices: Int {
            switch self {
            case .ruler, .drawLine: return 2
            case .area, .drawPolygon: return 3
            case .drawPoint: return 1
            }
        }

        /// 預覽時是否把頂點圍成封閉面。
        var isClosedShape: Bool { self == .area || self == .drawPolygon }
        var isMeasurement: Bool { self == .ruler || self == .area }
        /// 手繪點只取第一個點:再點一次就取代。
        var isSinglePoint: Bool { self == .drawPoint }
    }

    private(set) var mode: Mode?
    private(set) var vertices: [LatLon] = []

    var isActive: Bool { mode != nil }

    func start(_ mode: Mode) {
        self.mode = mode
        vertices = []
    }

    func add(_ p: LatLon) {
        guard let mode else { return }
        if mode.isSinglePoint { vertices = [p] } else { vertices.append(p) }
    }

    func undo() {
        if !vertices.isEmpty { vertices.removeLast() }
    }

    func cancel() {
        mode = nil
        vertices = []
    }

    var canFinish: Bool { (mode.map { vertices.count >= $0.minVertices }) ?? false }

    /// 工具列上的即時狀態文字。
    var statusText: String {
        guard let mode else { return "" }
        switch mode {
        case .ruler:
            return vertices.isEmpty ? String(localized: "量距:點地圖加入頂點") : String(localized: "累計 \(MeasureFormat.distance(MeasureCalculator.lineDistanceM(vertices)))(\(vertices.count) 點)")
        case .area:
            guard vertices.count >= 3 else { return String(localized: "量面積:已點 \(vertices.count) 點(至少 3 點)") }
            let a = MeasureCalculator.polygonAreaM2(vertices)
            return String(localized: "面積約 \(MeasureFormat.area(a))(\(vertices.count) 點)")
        case .drawPoint:
            return vertices.isEmpty ? String(localized: "手繪點:點地圖放置") : String(localized: "已放置,可再點一次重放,按「完成」命名")
        case .drawLine, .drawPolygon:
            return String(localized: "\(mode.label):已加 \(vertices.count) 個頂點(至少 \(mode.minVertices) 個)")
        }
    }

    /// 量測結果(量距/量面積完成時顯示)。
    func measurementResult() -> String? {
        switch mode {
        case .ruler:
            return String(localized: "總距離:\(MeasureFormat.distance(MeasureCalculator.lineDistanceM(vertices)))")
        case .area:
            let a = MeasureCalculator.polygonAreaM2(vertices)
            return String(localized: "面積:\(MeasureFormat.area(a))\n\(String(format: "%.2f m²", a))\n\(MeasureFormat.areaTaiwanUnits(a))")
        default:
            return nil
        }
    }
}

/// 手繪完成、待存入手繪圖層的圖徵。
struct DrawnFeature {
    enum Kind { case point, line, polygon }
    var kind: Kind
    var name: String
    var memo: String
    var vertices: [LatLon]
}
