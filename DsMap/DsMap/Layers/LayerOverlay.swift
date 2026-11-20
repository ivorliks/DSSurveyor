import MapKit

/// 一個圖層對應一個 MapKit 疊圖:所有圖徵由同一個 renderer 繪製,只畫視窗內的圖徵並依縮放抽稀節點,
/// 而不是一個圖徵一個 `MKPolygon`(數萬筆地籍多邊形會讓平移縮放嚴重卡頓)。
final class LayerOverlay: NSObject, MKOverlay {
    let layerID: UUID
    let prepared: PreparedLayer
    /// 圖層預設顏色(0xAARRGGBB);圖徵自己有指定顏色時以圖徵為準。
    let colorARGB: UInt32
    let lineWidth: CGFloat

    init(layerID: UUID, prepared: PreparedLayer, colorARGB: UInt32, lineWidth: CGFloat) {
        self.layerID = layerID
        self.prepared = prepared
        self.colorARGB = colorARGB
        self.lineWidth = lineWidth
    }

    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }

    var boundingMapRect: MKMapRect { prepared.boundingRect.isNull ? .world : prepared.boundingRect }
}

final class LayerOverlayRenderer: MKOverlayRenderer {
    private let layerOverlay: LayerOverlay

    /// 縮放層級 ≥ 17(zoomScale = 2^(z-20))才畫地號/點名標籤。
    private static let labelMinZoomScale: MKZoomScale = 0.125
    private static let maxLabelsPerTile = 400

    init(overlay: LayerOverlay) {
        layerOverlay = overlay
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        let prepared = layerOverlay.prepared
        let px = 1 / Double(zoomScale) // 一個螢幕像素等於多少 map points
        let visible = mapRect.insetBy(dx: -8 * px, dy: -8 * px)
        let layerColor = layerOverlay.colorARGB
        let width = layerOverlay.lineWidth

        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setLineWidth(width * CGFloat(px))

        // 面
        for pg in prepared.polygons where pg.rect.intersects(visible) {
            if pg.rect.size.width < px * 0.5 && pg.rect.size.height < px * 0.5 { continue } // 小於半個像素,不畫
            let path = CGMutablePath()
            for ring in pg.rings { addRing(ring, to: path, minStep: px * 0.6) }
            if pg.filled {
                ctx.setFillColor(color(pg.color, fallback: layerColor).withAlphaComponent(0.25).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            }
            ctx.setStrokeColor(color(pg.outerColor, fallback: layerColor).cgColor)
            ctx.addPath(path)
            ctx.strokePath()
        }

        // 線
        for ln in prepared.lines where ln.rect.intersects(visible) {
            let path = CGMutablePath()
            for part in ln.parts { addPolyline(part, to: path, minStep: px * 0.6) }
            ctx.setStrokeColor(color(ln.color, fallback: layerColor).cgColor)
            ctx.addPath(path)
            ctx.strokePath()
        }

        // 點
        let radius = 4.5 * CGFloat(px)
        for d in prepared.dots where visible.contains(d.point) {
            let p = point(for: d.point)
            ctx.setFillColor(color(d.color, fallback: layerColor).cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1 * CGFloat(px))
            ctx.strokeEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        }

        // 標籤(放大到一定程度才畫)
        guard zoomScale >= Self.labelMinZoomScale else { return }
        let font = UIFont.systemFont(ofSize: 12 * CGFloat(px), weight: .semibold)
        var drawn = 0
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        func label(_ text: String?, at mp: MKMapPoint, colorARGB c: UInt32) {
            guard drawn < Self.maxLabelsPerTile, let text, !text.isEmpty, visible.contains(mp) else { return }
            drawn += 1
            let origin = point(for: mp)
            // 兩段式:先畫較粗的白色外框,再在上面畫深色字。(填色與外框同一筆畫時,外框會吃掉一半字體筆畫而顯得淡)
            (text as NSString).draw(at: origin, withAttributes: [
                .font: font, .foregroundColor: UIColor.white, .strokeColor: UIColor.white, .strokeWidth: 8,
            ])
            (text as NSString).draw(at: origin, withAttributes: [
                .font: font, .foregroundColor: Self.darkened(color(c, fallback: layerColor)),
            ])
        }

        for pg in prepared.polygons where pg.rect.intersects(visible) { label(pg.label, at: pg.labelPoint, colorARGB: pg.outerColor) }
        for ln in prepared.lines where ln.rect.intersects(visible) { label(ln.label, at: ln.labelPoint, colorARGB: ln.color) }
        for d in prepared.dots { label(d.label, at: d.point, colorARGB: d.color) }
        for t in prepared.texts { label(t.text, at: t.point, colorARGB: t.color) }
    }

    /// 標籤用圖層顏色的深色版本(亮色如黃、淺綠在淺色底圖上看不清楚)。
    private static func darkened(_ c: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return UIColor(hue: h, saturation: min(1, s * 1.15), brightness: b * 0.5, alpha: 1)
    }

    /// 圖徵自己沒指定顏色(0)時用圖層顏色。
    private func color(_ argb: UInt32, fallback: UInt32) -> UIColor {
        UIColor(argb: argb == 0 ? fallback : argb)
    }

    /// 節點抽稀:與上一個保留節點距離不到 `minStep` 的中間節點略過(但一定保留最後一點),大幅降低低倍率時的繪製量。
    private func addRing(_ pts: [MKMapPoint], to path: CGMutablePath, minStep: Double) {
        addPolyline(pts, to: path, minStep: minStep)
        path.closeSubpath()
    }

    private func addPolyline(_ pts: [MKMapPoint], to path: CGMutablePath, minStep: Double) {
        guard let first = pts.first else { return }
        path.move(to: point(for: first))
        var last = first
        let minSq = minStep * minStep
        for i in 1..<pts.count {
            let p = pts[i]
            let dx = p.x - last.x, dy = p.y - last.y
            if dx * dx + dy * dy >= minSq || i == pts.count - 1 {
                path.addLine(to: point(for: p))
                last = p
            }
        }
    }
}
