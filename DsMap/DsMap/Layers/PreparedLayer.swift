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
        /// 長線已切成最多 `maxPiecePoints` 點的小段(相鄰段共用端點,畫出來一樣),每段有自己的外框:
        /// 一條跨很多圖磚的長線,每張圖磚只需處理落在附近的小段。
        let parts: [[MKMapPoint]]
        let partRects: [MKMapRect]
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
    /// 空間索引:renderer 每張圖磚只取跟圖磚相交的圖徵,不必掃整層(大 DWG 一層就有數萬個圖徵)。
    private let polygonIndex: GridIndex
    private let lineIndex: GridIndex
    private let dotIndex: GridIndex
    private let textIndex: GridIndex

    static let maxPiecePoints = 128

    /// 把長線切成最多 `maxPiecePoints` 點的小段,相鄰段共用一個端點。
    static func split(_ pts: [MKMapPoint]) -> [[MKMapPoint]] {
        guard pts.count > maxPiecePoints else { return [pts] }
        var out: [[MKMapPoint]] = []
        var start = 0
        while start < pts.count - 1 {
            let end = min(start + maxPiecePoints - 1, pts.count - 1)
            out.append(Array(pts[start...end]))
            start = end
        }
        return out
    }

    /// 外框與 `rect` 相交的圖徵索引(由小到大,維持原本的繪製順序)。
    func polygons(in rect: MKMapRect) -> [Int] { polygonIndex.query(rect) }
    func lines(in rect: MKMapRect) -> [Int] { lineIndex.query(rect) }
    func dots(in rect: MKMapRect) -> [Int] { dotIndex.query(rect) }
    func texts(in rect: MKMapRect) -> [Int] { textIndex.query(rect) }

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
            let pieces = parts.flatMap { Self.split($0) }
            return Line(rect: r, parts: pieces, partRects: pieces.map { rect(of: [$0]).insetBy(dx: -1e-3, dy: -1e-3) }, color: ln.style.color,
                        label: ln.key, labelPoint: parts[0][parts[0].count / 2])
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
        // 零面積的矩形和其他矩形的相交判斷不可靠,點給一個極小的面積
        func pointRect(_ p: MKMapPoint) -> MKMapRect { MKMapRect(x: p.x - 1e-3, y: p.y - 1e-3, width: 2e-3, height: 2e-3) }
        polygonIndex = GridIndex(rects: polygons.map(\.rect), bounds: total)
        lineIndex = GridIndex(rects: lines.map(\.rect), bounds: total)
        dotIndex = GridIndex(rects: dots.map { pointRect($0.point) }, bounds: total)
        textIndex = GridIndex(rects: texts.map { pointRect($0.point) }, bounds: total)
    }
}

/// 均勻網格空間索引(建立後不可變,可多執行緒查詢)。圖徵少時不建網格,查詢直接逐一比對外框。
/// 跨越太多格子的大圖徵放在 `large`,每次查詢都檢查,避免一個大面塞進上千個格子。
struct GridIndex: Sendable {
    private let rects: [MKMapRect]
    private let originX: Double, originY: Double, cellW: Double, cellH: Double
    private let cols: Int, rows: Int
    private let cells: [[Int32]]
    private let large: [Int32]

    private static let minCountForGrid = 512

    init(rects: [MKMapRect], bounds: MKMapRect) {
        self.rects = rects
        let n = rects.count
        guard n >= Self.minCountForGrid, !bounds.isNull else {
            originX = 0; originY = 0; cellW = 1; cellH = 1; cols = 0; rows = 0; cells = []; large = []
            return
        }
        // 平均每格約 8 個圖徵,最多 256×256 格
        let side = max(1, min(256, Int(Double(n / 8).squareRoot())))
        cols = side; rows = side
        originX = bounds.minX; originY = bounds.minY
        cellW = max(bounds.width / Double(side), 1e-9)
        cellH = max(bounds.height / Double(side), 1e-9)
        var cells = [[Int32]](repeating: [], count: side * side)
        var large: [Int32] = []
        let largeLimit = max(16, side * side / 16)
        for (i, r) in rects.enumerated() {
            let (c0, c1, r0, r1) = Self.range(r, originX, originY, cellW, cellH, side, side)
            if (c1 - c0 + 1) * (r1 - r0 + 1) > largeLimit { large.append(Int32(i)); continue }
            for row in r0...r1 { for col in c0...c1 { cells[row * side + col].append(Int32(i)) } }
        }
        self.cells = cells
        self.large = large
    }

    func query(_ r: MKMapRect) -> [Int] {
        guard cols > 0 else { return rects.indices.filter { rects[$0].intersects(r) } }
        let (c0, c1, r0, r1) = Self.range(r, originX, originY, cellW, cellH, cols, rows)
        var hit = Set<Int32>()
        for row in r0...r1 { for col in c0...c1 { for i in cells[row * cols + col] where rects[Int(i)].intersects(r) { hit.insert(i) } } }
        for i in large where rects[Int(i)].intersects(r) { hit.insert(i) }
        return hit.map(Int.init).sorted()
    }

    private static func range(_ r: MKMapRect, _ ox: Double, _ oy: Double, _ w: Double, _ h: Double,
                              _ cols: Int, _ rows: Int) -> (Int, Int, Int, Int) {
        func clamp(_ v: Double, _ hi: Int) -> Int { v.isFinite ? min(max(Int(v), 0), hi - 1) : 0 }
        return (clamp((r.minX - ox) / w, cols), clamp((r.maxX - ox) / w, cols),
                clamp((r.minY - oy) / h, rows), clamp((r.maxY - oy) / h, rows))
    }
}
