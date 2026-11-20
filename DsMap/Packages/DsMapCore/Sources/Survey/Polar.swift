import CoordSys
import Foundation

/// 極坐標正算:已知點 + 方位角(0=正北順時針)+ 距離 → 新點平面座標。
enum Polar {
    static func forward(from: ProjectedPoint, bearingDeg: Double, distanceM: Double) -> ProjectedPoint {
        let rad = bearingDeg * .pi / 180
        return ProjectedPoint(x: from.x + distanceM * sin(rad), y: from.y + distanceM * cos(rad), z: from.z)
    }
}
