import CoordSys
import Foundation
import MapModel

public enum GisIOError: Error, Equatable {
    /// Shapefile 一個檔案只能存一種幾何型別。
    case mixedGeometryTypes([String])
}

/// ESRI Shapefile(.shp/.shx/.dbf/.prj)讀寫。
/// 僅支援 Point/PolyLine/Polygon(含 Z/M 變種,附加資料依 contentLength 略過);MultiPoint/MultiPatch 跳過。
/// 座標系統見 `ShapefileCrs`;匯出固定輸出 WGS84 經緯度。
public enum ShapefileIo {
    private static let shapeTypeNull = 0
    private static let pointTypes: Set<Int> = [1, 11, 21]
    private static let polylineTypes: Set<Int> = [3, 13, 23]
    private static let polygonTypes: Set<Int> = [5, 15, 25]
    private static let shapeTypePoint = 1

    private static let wgs84Wkt =
        "GEOGCS[\"GCS_WGS_1984\",DATUM[\"D_WGS_1984\",SPHEROID[\"WGS_1984\",6378137.0,298.257223563]]," +
        "PRIMEM[\"Greenwich\",0.0],UNIT[\"Degree\",0.0174532925199433]]"

    /// 讀取 .shp(+同名 .dbf、.prj)為 `Layer`。
    /// - crs: 強制指定座標系統;nil 時依序嘗試 .prj、座標數值量級判斷,仍無法判斷則回傳 nil(不亂猜)。
    /// - dbfCharset: 屬性表編碼;nil(預設)自動偵測(.cpg → UTF-8 合法性 → Big5)。
    public static func read(
        _ shpURL: URL, crs: ShapefileCrs? = nil, dbfCharset: String.Encoding? = nil, layerName: String? = nil
    ) -> Layer? {
        guard let data = try? Data(contentsOf: shpURL) else { return nil }
        let bytes = Array(data)
        guard let header = try? readHeaderBounds(bytes) else { return nil }
        guard let resolved = crs ?? prjCrs(shpURL) ?? ShapefileCrs.fromCoordinateMagnitude(header.minLon, header.minLat) else {
            return nil
        }
        let dir = shpURL.deletingLastPathComponent()
        let base = shpURL.deletingPathExtension().lastPathComponent
        let dbf = DbfIo.read(dir.appendingPathComponent(base + ".dbf"), charset: dbfCharset)
        return try? parse(bytes, resolved, dbf, layerName ?? base)
    }

    private static func prjCrs(_ shpURL: URL) -> ShapefileCrs? {
        let prj = shpURL.deletingPathExtension().appendingPathExtension("prj")
        guard let text = try? String(contentsOf: prj, encoding: .utf8) else { return nil }
        return ShapefileCrs.fromPrjWkt(text)
    }

    /// 檔頭(offset 36 起)的 Xmin,Ymin,Xmax,Ymax,供座標量級判斷用。
    private static func readHeaderBounds(_ bytes: [UInt8]) throws -> LatLonBounds {
        var c = ByteCursor(bytes)
        c.skip(36)
        let minX = try c.readDoubleLE(), minY = try c.readDoubleLE()
        let maxX = try c.readDoubleLE(), maxY = try c.readDoubleLE()
        return LatLonBounds(minLon: minX, minLat: minY, maxLon: maxX, maxLat: maxY)
    }

    private static func parse(_ bytes: [UInt8], _ crs: ShapefileCrs, _ dbf: DbfTable?, _ layerName: String) throws -> Layer {
        var c = ByteCursor(bytes)
        c.skip(32)
        _ = try c.readInt32LE() // 檔頭 shape type,以各筆自帶型別為準
        c.skip(64)

        var points: [PointFeature] = []
        var lines: [LineFeature] = []
        var polygons: [PolygonFeature] = []

        var recordIndex = 0
        while c.remaining >= 12 {
            c.skip(4)
            let contentBytes = try c.readInt32BE() * 2
            let recordStart = c.pos
            let shapeType = try c.readInt32LE()
            let record = dbf.flatMap { $0.records.indices.contains(recordIndex) ? $0.records[recordIndex] : nil }

            if shapeType == shapeTypeNull {
                // 空物件
            } else if pointTypes.contains(shapeType) {
                let x = try c.readDoubleLE(), y = try c.readDoubleLE()
                points.append(PointFeature(locate: crs.toWgs84(x, y), key: record?.first, fields: record ?? []))
            } else if polylineTypes.contains(shapeType) {
                let parts = try readParts(&c, crs)
                lines.append(LineFeature(parts: parts, key: record?.first, fields: record ?? []))
            } else if polygonTypes.contains(shapeType) {
                let rings = try readParts(&c, crs)
                polygons.append(PolygonFeature(rings: rings, key: record?.first, fields: record ?? []))
            }
            // else: MultiPoint/MultiPatch 等不支援型別,僅依 contentLength 跳過。

            let skipRemaining = contentBytes - (c.pos - recordStart)
            if skipRemaining > 0 { c.skip(skipRemaining) }
            recordIndex += 1
        }
        return Layer(name: layerName, points: points, lines: lines, polygons: polygons)
    }

    /// PolyLine/Polygon 共用結構:bbox + numParts + numPoints + parts + points。
    private static func readParts(_ c: inout ByteCursor, _ crs: ShapefileCrs) throws -> [[LatLon]] {
        c.skip(32)
        let numParts = try c.readInt32LE()
        let numPoints = try c.readInt32LE()
        guard numParts >= 0, numPoints >= 0, numParts <= c.remaining / 4, numPoints <= c.remaining / 16 else { throw ByteError() }
        var starts: [Int] = []
        for _ in 0..<numParts { starts.append(try c.readInt32LE()) }
        var parts: [[LatLon]] = []
        for i in 0..<numParts {
            let from = starts[i]
            let to = i == numParts - 1 ? numPoints : starts[i + 1]
            var part: [LatLon] = []
            if from < to {
                for _ in from..<to {
                    let x = try c.readDoubleLE(), y = try c.readDoubleLE()
                    part.append(crs.toWgs84(x, y))
                }
            }
            parts.append(part)
        }
        return parts
    }

    // MARK: - 寫出

    /// 將 `Layer` 匯出為 .shp+.shx+.dbf+.prj(固定 WGS84)。`outputBase` 為不含副檔名的路徑。
    /// 一個 Layer 只能含一種幾何型別,混合時拋 `GisIOError.mixedGeometryTypes`。
    public static func write(_ layer: Layer, outputBase: URL, dbfCharset: String.Encoding = .utf8) throws {
        var kinds: [String] = []
        if !layer.points.isEmpty { kinds.append("point") }
        if !layer.lines.isEmpty { kinds.append("line") }
        if !layer.polygons.isEmpty { kinds.append("polygon") }
        guard kinds.count <= 1 else { throw GisIOError.mixedGeometryTypes(kinds) }

        let maxFieldCount: Int
        if !layer.points.isEmpty { maxFieldCount = layer.points.map { $0.fields.count }.max() ?? 0 }
        else if !layer.lines.isEmpty { maxFieldCount = layer.lines.map { $0.fields.count }.max() ?? 0 }
        else if !layer.polygons.isEmpty { maxFieldCount = layer.polygons.map { $0.fields.count }.max() ?? 0 }
        else { maxFieldCount = 0 }
        let fields = (0..<maxFieldCount).map { DbfField(name: "FIELD_\($0)", type: "C", length: 254) }

        let shp: [UInt8], shx: [UInt8], records: [[String]]
        if !layer.points.isEmpty {
            (shp, shx, records) = buildPointShp(layer.points)
        } else if !layer.lines.isEmpty {
            (shp, shx, records) = buildPartsShp(3, layer.lines.map { ($0.parts, $0.fields) })
        } else if !layer.polygons.isEmpty {
            (shp, shx, records) = buildPartsShp(5, layer.polygons.map { ($0.rings, $0.fields) })
        } else {
            (shp, shx, records) = buildPointShp([])
        }

        let dir = outputBase.deletingLastPathComponent()
        let base = outputBase.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(shp).write(to: dir.appendingPathComponent(base + ".shp"))
        try Data(shx).write(to: dir.appendingPathComponent(base + ".shx"))
        try DbfIo.write(dir.appendingPathComponent(base + ".dbf"), DbfTable(fields: fields, records: records), charset: dbfCharset)
        try wgs84Wkt.write(to: dir.appendingPathComponent(base + ".prj"), atomically: true, encoding: .utf8)
    }

    private static func buildPointShp(_ points: [PointFeature]) -> ([UInt8], [UInt8], [[String]]) {
        let bodies = points.map { p -> [UInt8] in
            let w = ByteWriter()
            w.writeInt32LE(1).writeDoubleLE(p.locate.lonDeg).writeDoubleLE(p.locate.latDeg)
            return w.bytes
        }
        let bbox = boundsOf(points.map { $0.locate })
        return (assembleShp(shapeTypePoint, bbox, bodies), assembleShx(bodies), points.map { $0.fields })
    }

    /// shapeType 3=PolyLine, 5=Polygon;結構相同,僅檔頭型別不同。
    private static func buildPartsShp(_ shapeType: Int, _ items: [([[LatLon]], [String])]) -> ([UInt8], [UInt8], [[String]]) {
        let bodies = items.map { parts, _ -> [UInt8] in
            let all = parts.flatMap { $0 }
            let b = boundsOf(all)
            let w = ByteWriter()
            w.writeInt32LE(shapeType)
                .writeDoubleLE(b.minLon).writeDoubleLE(b.minLat).writeDoubleLE(b.maxLon).writeDoubleLE(b.maxLat)
                .writeInt32LE(parts.count)
                .writeInt32LE(all.count)
            var offset = 0
            for part in parts { w.writeInt32LE(offset); offset += part.count }
            for part in parts { for pt in part { w.writeDoubleLE(pt.lonDeg).writeDoubleLE(pt.latDeg) } }
            return w.bytes
        }
        let bbox = boundsOf(items.flatMap { $0.0.flatMap { $0 } })
        return (assembleShp(shapeType, bbox, bodies), assembleShx(bodies), items.map { $0.1 })
    }

    private static func assembleShp(_ shapeType: Int, _ bbox: LatLonBounds, _ bodies: [[UInt8]]) -> [UInt8] {
        let w = ByteWriter()
        // 每筆:8 bytes(4 words) record header + content
        let fileLengthWords = 50 + bodies.reduce(0) { $0 + $1.count / 2 + 4 }
        w.writeInt32BE(9994)
        for _ in 0..<5 { w.writeInt32BE(0) }
        w.writeInt32BE(fileLengthWords)
        w.writeInt32LE(1000)
        w.writeInt32LE(shapeType)
        w.writeDoubleLE(bbox.minLon).writeDoubleLE(bbox.minLat).writeDoubleLE(bbox.maxLon).writeDoubleLE(bbox.maxLat)
        for _ in 0..<4 { w.writeDoubleLE(0) } // Z/M range
        for (i, body) in bodies.enumerated() {
            w.writeInt32BE(i + 1)
            w.writeInt32BE(body.count / 2)
            w.writeBytes(body)
        }
        return w.bytes
    }

    private static func assembleShx(_ bodies: [[UInt8]]) -> [UInt8] {
        let w = ByteWriter()
        w.writeInt32BE(9994)
        for _ in 0..<5 { w.writeInt32BE(0) }
        w.writeInt32BE(50 + bodies.count * 4)
        w.writeInt32LE(1000)
        w.writeInt32LE(0)
        for _ in 0..<8 { w.writeDoubleLE(0) }
        var offsetWords = 50
        for body in bodies {
            let contentWords = body.count / 2
            w.writeInt32BE(offsetWords)
            w.writeInt32BE(contentWords)
            offsetWords += 4 + contentWords
        }
        return w.bytes
    }

    private static func boundsOf(_ points: [LatLon]) -> LatLonBounds {
        guard let first = points.first else { return LatLonBounds(minLon: 0, minLat: 0, maxLon: 0, maxLat: 0) }
        var b = LatLonBounds(minLon: first.lonDeg, minLat: first.latDeg, maxLon: first.lonDeg, maxLat: first.latDeg)
        for p in points {
            b.minLon = min(b.minLon, p.lonDeg); b.maxLon = max(b.maxLon, p.lonDeg)
            b.minLat = min(b.minLat, p.latDeg); b.maxLat = max(b.maxLat, p.latDeg)
        }
        return b
    }
}
