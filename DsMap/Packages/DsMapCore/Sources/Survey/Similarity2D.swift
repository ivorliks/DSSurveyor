import CoordSys
import Foundation

/// 2D 相似轉換(縮放+旋轉+平移)最小平方封閉解(複數最小平方,Umeyama 2D)。
enum Similarity2D {
    struct Result {
        let scale: Double
        let rotationDeg: Double
        let translateX: Double
        let translateY: Double

        private var a: Double { scale * cos(rotationDeg * .pi / 180) }
        private var b: Double { scale * sin(rotationDeg * .pi / 180) }

        func apply(_ source: ProjectedPoint) -> ProjectedPoint {
            ProjectedPoint(x: a * source.x - b * source.y + translateX,
                           y: b * source.x + a * source.y + translateY,
                           z: source.z)
        }
    }

    /// 至少 2 組點對;nil 代表點數不足或來源點位重合。
    static func solve(sources: [ProjectedPoint], targets: [ProjectedPoint]) -> Result? {
        precondition(sources.count == targets.count, "sources/targets 數量必須一致")
        if sources.count < 2 { return nil }

        let n = Double(sources.count)
        let xc = sources.reduce(0) { $0 + $1.x } / n
        let yc = sources.reduce(0) { $0 + $1.y } / n
        let xC = targets.reduce(0) { $0 + $1.x } / n
        let yC = targets.reduce(0) { $0 + $1.y } / n

        var sumDenom = 0.0, sumA = 0.0, sumB = 0.0
        for i in sources.indices {
            let x = sources[i].x - xc
            let y = sources[i].y - yc
            let x2 = targets[i].x - xC
            let y2 = targets[i].y - yC
            sumDenom += x * x + y * y
            sumA += x * x2 + y * y2
            sumB += x * y2 - y * x2
        }
        if sumDenom == 0 { return nil }

        let a = sumA / sumDenom
        let b = sumB / sumDenom
        return Result(
            scale: hypot(a, b),
            rotationDeg: atan2(b, a) * 180 / .pi,
            translateX: xC - (a * xc - b * yc),
            translateY: yC - (b * xc + a * yc)
        )
    }
}
