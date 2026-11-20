import CoordSys
import Survey
import SwiftUI

/// 放樣導引「牛眼」圖:中心是目前位置,紅色十字是目標點的相對位置。
/// 預設北上固定;`headingDeg` 非 nil 時改成「前方朝上」(整張圖依行進方向旋轉)。
/// 距離 > 10 m 只畫指向目標的箭頭,其餘依距離換檔顯示環刻度(見 `BullseyeGeometry`)。
struct BullseyeView: View {
    let distanceM: Double?
    let eastOffsetM: Double
    let northOffsetM: Double
    let bearingDeg: Double
    let headingDeg: Double?

    private static let cyan = Color(red: 0x5A / 255, green: 0xC8 / 255, blue: 0xFA / 255)
    private static let green = Color(red: 0x34 / 255, green: 0xC7 / 255, blue: 0x59 / 255)
    private static let red = Color(red: 1, green: 0x3B / 255, blue: 0x30 / 255)

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 * 0.92

            // 圓盤
            let disc = Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            ctx.fill(disc, with: .color(Color(white: 0.2)))
            ctx.stroke(disc, with: .color(Self.cyan), lineWidth: 3)

            // 十字線
            var cross = Path()
            cross.move(to: CGPoint(x: c.x - radius, y: c.y)); cross.addLine(to: CGPoint(x: c.x + radius, y: c.y))
            cross.move(to: CGPoint(x: c.x, y: c.y - radius)); cross.addLine(to: CGPoint(x: c.x, y: c.y + radius))
            ctx.stroke(cross, with: .color(.gray), lineWidth: 1.5)

            // 方位標籤(依北上/前方朝上旋轉位置)
            for (label, bearing) in [("N", 0.0), ("E", 90.0), ("S", 180.0), ("W", 270.0)] {
                let rad = BullseyeGeometry.screenAngleDeg(trueBearingDeg: bearing, headingDeg: headingDeg) * .pi / 180
                let r = radius - 20
                let p = CGPoint(x: c.x + r * sin(rad), y: c.y - r * cos(rad))
                ctx.draw(Text(label).font(.system(size: 16, weight: .bold)).foregroundStyle(Self.green), at: p)
            }

            guard let distanceM else { return }

            guard let scale = BullseyeGeometry.scale(forDistanceM: distanceM) else {
                drawArrow(&ctx, center: c, radius: radius)
                return
            }

            // 環刻度
            for r in scale.ringsM {
                let rr = radius * r / scale.outerRangeM
                let ring = Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
                ctx.stroke(ring, with: .color(Self.cyan), style: StrokeStyle(lineWidth: 1.5, dash: [6, 6]))
                ctx.draw(Text(BullseyeGeometry.ringLabel(r)).font(.system(size: 12)).foregroundStyle(Self.green),
                         at: CGPoint(x: c.x + rr * 0.72, y: c.y - rr * 0.72))
            }

            // 目標十字
            let t = BullseyeGeometry.targetPosition(eastM: eastOffsetM, northM: northOffsetM, scale: scale, headingDeg: headingDeg)
            let tp = CGPoint(x: c.x + t.x * radius, y: c.y + t.y * radius)
            let arm = radius / 5
            var mark = Path()
            mark.addEllipse(in: CGRect(x: tp.x - 6, y: tp.y - 6, width: 12, height: 12))
            mark.move(to: CGPoint(x: tp.x - arm, y: tp.y)); mark.addLine(to: CGPoint(x: tp.x - 10, y: tp.y))
            mark.move(to: CGPoint(x: tp.x + 10, y: tp.y)); mark.addLine(to: CGPoint(x: tp.x + arm, y: tp.y))
            mark.move(to: CGPoint(x: tp.x, y: tp.y - arm)); mark.addLine(to: CGPoint(x: tp.x, y: tp.y - 10))
            mark.move(to: CGPoint(x: tp.x, y: tp.y + 10)); mark.addLine(to: CGPoint(x: tp.x, y: tp.y + arm))
            ctx.stroke(mark, with: .color(Self.red), lineWidth: 4)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel(accessibilityText)
    }

    private func drawArrow(_ ctx: inout GraphicsContext, center c: CGPoint, radius: CGFloat) {
        let rad = BullseyeGeometry.screenAngleDeg(trueBearingDeg: bearingDeg, headingDeg: headingDeg) * .pi / 180
        let dir = CGVector(dx: sin(rad), dy: -cos(rad))
        let tip = CGPoint(x: c.x + dir.dx * radius * 0.8, y: c.y + dir.dy * radius * 0.8)
        let base = CGPoint(x: c.x + dir.dx * radius * 0.2, y: c.y + dir.dy * radius * 0.2)
        var shaft = Path()
        shaft.move(to: base); shaft.addLine(to: tip)
        ctx.stroke(shaft, with: .color(Self.red), style: StrokeStyle(lineWidth: 8, lineCap: .round))

        let perp = CGVector(dx: -dir.dy, dy: dir.dx)
        let headLen = radius * 0.18, headWid = radius * 0.10
        let hb = CGPoint(x: tip.x - dir.dx * headLen, y: tip.y - dir.dy * headLen)
        var head = Path()
        head.move(to: tip)
        head.addLine(to: CGPoint(x: hb.x + perp.dx * headWid, y: hb.y + perp.dy * headWid))
        head.addLine(to: CGPoint(x: hb.x - perp.dx * headWid, y: hb.y - perp.dy * headWid))
        head.closeSubpath()
        ctx.fill(head, with: .color(Self.red))
    }

    private var accessibilityText: String {
        guard let d = distanceM else { return String(localized: "等待定位") }
        return String(format: String(localized: "目標距離 %.2f 公尺,方位 %.0f 度"), d, bearingDeg)
    }
}
