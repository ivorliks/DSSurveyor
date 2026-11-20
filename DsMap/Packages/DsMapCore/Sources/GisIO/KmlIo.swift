import CoordSys
import Foundation
import MapModel

/// KML 讀寫。只處理 Placemark 底下的 Point/LineString/Polygon 與 name,不含 Style。
/// KML 座標一律是 WGS84。讀取用 `XMLParser`(iOS 沒有 DOM `XMLDocument`),先建輕量節點樹再走原邏輯。
public enum KmlIo {

    public static func read(_ url: URL, layerName: String? = nil) -> Layer? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let root = XMLTreeBuilder.parse(data) else { return nil }

        var points: [PointFeature] = []
        var lines: [LineFeature] = []
        var polygons: [PolygonFeature] = []

        for placemark in root.descendants(named: "Placemark") {
            let name = placemark.child("name")?.textContent.trimmed
            let description = placemark.child("description")?.textContent.trimmed
            // fields[0] = 名稱、fields[1] = 備註(description);與匯入的 SHP/MIF「第一欄是 key」的慣例一致。
            var fields: [String] = name.map { [$0] } ?? []
            if let description, !description.isEmpty { fields = [name ?? "", description] }

            if let pointEl = placemark.child("Point"),
               let text = pointEl.child("coordinates")?.textContent,
               let ll = parseCoordinate(text) {
                points.append(PointFeature(locate: ll, key: name, fields: fields))
            }
            if let lineEl = placemark.child("LineString") {
                let pts = lineEl.child("coordinates").map { parseCoordinateList($0.textContent) } ?? []
                if pts.count >= 2 { lines.append(LineFeature(parts: [pts], key: name, fields: fields)) }
            }
            if let polyEl = placemark.child("Polygon") {
                var rings: [[LatLon]] = []
                if let text = polyEl.child("outerBoundaryIs")?.child("LinearRing")?.child("coordinates")?.textContent {
                    rings.append(parseCoordinateList(text))
                }
                for node in polyEl.children where node.name == "innerBoundaryIs" {
                    if let text = node.child("LinearRing")?.child("coordinates")?.textContent {
                        rings.append(parseCoordinateList(text))
                    }
                }
                if !rings.isEmpty { polygons.append(PolygonFeature(rings: rings, key: name, fields: fields)) }
            }
        }
        return Layer(name: layerName ?? url.deletingPathExtension().lastPathComponent,
                     points: points, lines: lines, polygons: polygons)
    }

    public static func write(_ layer: Layer, to url: URL) throws {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<kml xmlns=\"http://www.opengis.net/kml/2.2\">\n  <Document>\n"

        func placemark(name: String?, memo: String?, _ geometry: String) {
            xml += "    <Placemark>\n"
            if let name { xml += "      <name>\(escape(name))</name>\n" }
            if let memo, !memo.isEmpty { xml += "      <description>\(escape(memo))</description>\n" }
            xml += geometry
            xml += "    </Placemark>\n"
        }

        for p in layer.points {
            placemark(name: p.key, memo: memo(p.fields), "      <Point><coordinates>\(formatCoordinate(p.locate))</coordinates></Point>\n")
        }
        for l in layer.lines {
            placemark(name: l.key, memo: memo(l.fields), "      <LineString><coordinates>\(formatCoordinateList(l.parts.first ?? []))</coordinates></LineString>\n")
        }
        for pg in layer.polygons {
            var g = "      <Polygon>\n"
            for (i, ring) in pg.rings.enumerated() {
                let tag = i == 0 ? "outerBoundaryIs" : "innerBoundaryIs"
                g += "        <\(tag)><LinearRing><coordinates>\(formatCoordinateList(ring))</coordinates></LinearRing></\(tag)>\n"
            }
            g += "      </Polygon>\n"
            placemark(name: pg.key, memo: memo(pg.fields), g)
        }
        xml += "  </Document>\n</kml>\n"

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try xml.write(to: url, atomically: true, encoding: .utf8)
    }

    /// 備註取 fields[1](fields[0] 是名稱)。
    private static func memo(_ fields: [String]) -> String? { fields.count > 1 ? fields[1] : nil }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// 單點格式:lon,lat[,alt],可能有前後空白。
    private static func parseCoordinate(_ raw: String) -> LatLon? {
        let parts = raw.trimmed.components(separatedBy: ",")
        guard parts.count >= 2, let lon = Double(parts[0].trimmed), let lat = Double(parts[1].trimmed) else { return nil }
        let alt = parts.count > 2 ? (Double(parts[2].trimmed) ?? 0) : 0
        return LatLon(lonDeg: lon, latDeg: lat, altM: alt)
    }

    /// 多點格式:以空白(含換行)分隔多組 lon,lat[,alt]。
    private static func parseCoordinateList(_ raw: String) -> [LatLon] {
        raw.split(whereSeparator: { $0.isWhitespace }).compactMap { parseCoordinate(String($0)) }
    }

    private static func formatCoordinate(_ ll: LatLon) -> String { "\(ll.lonDeg),\(ll.latDeg),\(ll.altM)" }

    private static func formatCoordinateList(_ pts: [LatLon]) -> String { pts.map(formatCoordinate).joined(separator: " ") }
}

/// 輕量 XML 節點。
final class XMLNode {
    let name: String
    var children: [XMLNode] = []
    var ownText = ""

    init(name: String) { self.name = name }

    /// 對應 DOM `textContent`:自身與所有子孫文字。
    var textContent: String { ownText + children.map(\.textContent).joined() }

    func child(_ tag: String) -> XMLNode? { children.first { $0.name == tag } }

    func descendants(named tag: String) -> [XMLNode] {
        children.flatMap { ($0.name == tag ? [$0] : []) + $0.descendants(named: tag) }
    }
}

private final class XMLTreeBuilder: NSObject, XMLParserDelegate {
    private var root: XMLNode?
    private var stack: [XMLNode] = []

    static func parse(_ data: Data) -> XMLNode? {
        let builder = XMLTreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = builder
        return parser.parse() ? builder.root : nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let node = XMLNode(name: elementName)
        if let top = stack.last { top.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.ownText += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        stack.last?.ownText += String(decoding: CDATABlock, as: UTF8.self)
    }
}
