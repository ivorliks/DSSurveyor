import CoordSys
import MapKit
import MapModel

extension UIColor {
    /// 0xAARRGGBB。
    convenience init(argb: UInt32) {
        self.init(red: CGFloat((argb >> 16) & 0xFF) / 255, green: CGFloat((argb >> 8) & 0xFF) / 255,
                  blue: CGFloat(argb & 0xFF) / 255, alpha: CGFloat((argb >> 24) & 0xFF) / 255)
    }

    var argb: UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return UInt32(a * 255 + 0.5) << 24 | UInt32(r * 255 + 0.5) << 16 | UInt32(g * 255 + 0.5) << 8 | UInt32(b * 255 + 0.5)
    }
}

/// 圖層預先轉成 MapKit 投影座標(`MKMapPoint`)並算好每個圖徵的外框,供 renderer 快速裁切。
/// 建立後不可變,可在背景執行緒建立、多執行緒同時讀取(MapKit 會用多執行緒畫圖磚)。
final class PreparedLayer: @unchecked Sendable {
    struct Polygon {
        let rect: MKMapRect
        let rings: [[MKMapPoint]]
        let color: UInt32
        let outerColor: UInt32
        let filled: Bool
        let label: String?
        let labelPoint: MKMapPoint
    }

    struct Line {
        let rect: MKMapRect
        let parts: [[MKMapPoint]]
        let color: UInt32
        let label: String?
        /// 標籤位置:第一個 part 的中間頂點。
        let labelPoint: MKMapPoint
    }

    struct Dot {
        let point: MKMapPoint
        let color: UInt32
        let label: String?
    }

    struct Text {
        let point: MKMapPoint
        let text: String
        let rotationDeg: Double
        let color: UInt32
    }

    let polygons: [Polygon]
    let lines: [Line]
    let dots: [Dot]
    let texts: [Text]
    /// 圖層所有圖徵的外框;空圖層為 `.null`。
    let boundingRect: MKMapRect

    init(_ layer: Layer) {
        func mp(_ ll: LatLon) -> MKMapPoint { MKMapPoint(CLLocationCoordinate2D(latitude: ll.latDeg, longitude: ll.lonDeg)) }
        func rect(of pts: [[MKMapPoint]]) -> MKMapRect {
            var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
            for part in pts { for p in part {
                minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
            } }
            return minX.isFinite ? MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) : .null
        }

        var total = MKMapRect.null

        polygons = layer.polygons.compactMap { pg in
            let rings = pg.rings.map { $0.map(mp) }.filter { $0.count >= 2 }
            guard !rings.isEmpty else { return nil }
            let r = rect(of: rings)
            total = total.union(r)
            let label = pg.labelPoint.map(mp) ?? MKMapPoint(x: r.midX, y: r.midY)
            return Polygon(rect: r, rings: rings, color: pg.style.color, outerColor: (pg.outerStyle ?? pg.style).color,
                           filled: pg.filled, label: pg.key, labelPoint: label)
        }

        lines = layer.lines.compactMap { ln in
            let parts = ln.parts.map { $0.map(mp) }.filter { $0.count >= 2 }
            guard !parts.isEmpty else { return nil }
            let r = rect(of: parts)
            total = total.union(r)
            return Line(rect: r, parts: parts, color: ln.style.color, label: ln.key, labelPoint: parts[0][parts[0].count / 2])
        }

        dots = layer.points.map { pt in
            let p = mp(pt.locate)
            total = total.union(MKMapRect(origin: p, size: MKMapSize(width: 0, height: 0)))
            return Dot(point: p, color: pt.style.color, label: pt.key)
        }

        texts = layer.texts.map { t in
            let p = mp(t.locate)
            total = total.union(MKMapRect(origin: p, size: MKMapSize(width: 0, height: 0)))
            return Text(point: p, text: t.text, rotationDeg: t.rotateDeg, color: t.style.color)
        }

        boundingRect = total
    }
}
