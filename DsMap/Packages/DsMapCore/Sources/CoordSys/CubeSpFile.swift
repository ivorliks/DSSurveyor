import Foundation

/// Cube-a 座標系統檔(.SP,XML)的讀寫。
///
/// 為了和 Cube-a 互通,保留原檔的整棵 XML(含不認得的區塊),只改有對應的欄位,
/// 寫出時照 Cube-a 的格式:單引號 XML 宣告、每個元素一行、數值 15 位小數、NaN 寫成 "NaN"、LF 換行。
/// 欄位對應(與 PD 的 CoordinateSystemDetail 對照確認):
/// `CentralMeridian`、`ReferenceLatitude` 以弧度儲存;`Tx` 是北加常數、`Ty` 是東加常數;`TK` 是尺度比;
/// `CoordinateSystem_CorrectParameter` 的 `Dx/Dy/Dh` 是平面平移 北/東/高程。
public struct CubeSpFile: Equatable, Sendable {
    public enum SpError: LocalizedError, Equatable {
        case malformed
        /// 啟用了尚未支援的區塊(例如七參數、四參數、高程擬合、大地起伏)。
        case unsupported([String])
        /// 這個座標系統無法寫成 SP(例如經緯度系統、TWD67 的平面仿射)。
        case notExpressible

        public var errorDescription: String? {
            switch self {
            case .malformed: return "SP 檔格式不正確"
            case .unsupported(let blocks): return "SP 檔使用了尚未支援的參數:" + blocks.joined(separator: "、")
            case .notExpressible: return "這個座標系統無法存成 Cube-a 的 SP 檔"
            }
        }
    }

    /// XML 元素:有子元素的是區塊,沒有的是值。
    struct Node: Equatable, Sendable {
        var name: String
        var text: String
        var children: [Node]

        subscript(_ name: String) -> Node? { children.first { $0.name == name } }

        func value(_ path: [String]) -> String? {
            guard let first = path.first else { return text }
            return self[first]?.value(Array(path.dropFirst()))
        }

        mutating func set(_ path: [String], _ value: String) {
            guard let first = path.first else { text = value; return }
            if let i = children.firstIndex(where: { $0.name == first }) {
                children[i].set(Array(path.dropFirst()), value)
            } else {
                var child = Node(name: first, text: "", children: [])
                child.set(Array(path.dropFirst()), value)
                children.append(child)
            }
        }
    }

    var root: Node

    // MARK: - 讀寫

    public init(data: Data) throws {
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root, root.name == "HEAD" else { throw SpError.malformed }
        self.root = root
    }

    public func data() -> Data {
        var out = "<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>\n"
        func write(_ n: Node) {
            if n.children.isEmpty {
                out += "<\(n.name)>\(Self.escape(n.text))</\(n.name)>\n"
            } else {
                out += "<\(n.name)>\n"
                n.children.forEach(write)
                out += "</\(n.name)>\n"
            }
        }
        write(root)
        return Data(out.utf8)
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        var stack: [Node] = []
        var root: Node?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            stack.append(Node(name: name, text: "", children: []))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !stack.isEmpty else { return }
            stack[stack.count - 1].text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard var node = stack.popLast() else { return }
            // 區塊元素之間只有換行縮排,不是值
            if !node.children.isEmpty { node.text = "" }
            if stack.isEmpty { root = node } else { stack[stack.count - 1].children.append(node) }
        }
    }

    // MARK: - 與 CoordinateSystem 互轉

    private static let cs = "CoordinateSystem"

    private func number(_ path: String...) -> Double? {
        root.value([Self.cs] + path).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func used(_ block: String) -> Bool { number(block, "Use") == 1 }

    /// 轉成 DSSurveyor 的座標系統;啟用了尚未支援的區塊時拋 `.unsupported`。
    public func coordinateSystem() throws -> CoordinateSystem {
        var unsupported: [String] = []
        for (block, label) in [("CoordinateSystem_SevenParameter", "七參數"), ("CoordinateSystem_FourParameter", "四參數"),
                               ("CoordinateSystem_HeightFittingParameter", "高程擬合"), ("VerticalParameter", "垂直平差"),
                               ("GeoidPar", "大地起伏檔"), ("ITRF", "ITRF 轉換")] where used(block) {
            unsupported.append(label)
        }
        if root.value(["CoordinateSystemEx", "OnePtLocalization", "Use"]) == "1" { unsupported.append("單點定位") }
        let p = "CoordinateSystem_ProjectParameter"
        if number(p, "Type") != 221 { unsupported.append("非 TM 投影") }
        if let h = number(p, "ProjectionHeight"), h != 0 { unsupported.append("投影面高程") }
        guard unsupported.isEmpty else { throw SpError.unsupported(unsupported) }

        let e = "CoordinateSystem_EllipsoidParameter"
        guard let a = number(e, "Axis"), let invF = number(e, "ReciprocalofFlatRate"),
              let cm = number(p, "CentralMeridian"), let k0 = number(p, "TK") else { throw SpError.malformed }
        let tm = TransverseMercator(centralMeridianDeg: cm * 180 / .pi,
                                    latitudeOfOriginDeg: (number(p, "ReferenceLatitude") ?? 0) * 180 / .pi,
                                    scaleFactor: k0, falseEasting: number(p, "Ty") ?? 0, falseNorthing: number(p, "Tx") ?? 0)
        let c = "CoordinateSystem_CorrectParameter"
        let shift = used(c) ? GridShift(dN: number(c, "Dx") ?? 0, dE: number(c, "Dy") ?? 0, dH: number(c, "Dh") ?? 0) : nil
        return CoordinateSystem(name: root.value([Self.cs, "Name"]) ?? "SP",
                                ellipsoid: Ellipsoid(name: root.value([Self.cs, e, "Name"]) ?? "", a: a, invF: invF),
                                projection: .transverseMercator(tm), shift: shift)
    }

    /// 以 `template`(預設為空白樣板)為底,寫入座標系統的參數。
    public init(_ system: CoordinateSystem, template: CubeSpFile = .blank) throws {
        guard let tm = system.transverseMercator, system.planar == nil else { throw SpError.notExpressible }
        self = template
        // 數值沒變就保留原字串:Cube-a 的 15 位小數與 Swift 的格式化在最後一位可能不同(…280 對 …279)。
        func set(_ path: String..., to value: Double) {
            let full = [Self.cs] + path
            if let old = root.value(full).flatMap(Double.init), old == value { return }
            root.set(full, Self.format(value))
        }
        root.set([Self.cs, "Name"], system.name)
        let e = "CoordinateSystem_EllipsoidParameter", p = "CoordinateSystem_ProjectParameter", c = "CoordinateSystem_CorrectParameter"
        root.set([Self.cs, e, "Name"], system.ellipsoid.name)
        set(e, "Axis", to: system.ellipsoid.a)
        set(e, "ReciprocalofFlatRate", to: system.ellipsoid.invF)
        root.set([Self.cs, p, "Type"], "221")
        set(p, "CentralMeridian", to: tm.centralMeridianDeg * .pi / 180)
        set(p, "ReferenceLatitude", to: tm.latitudeOfOriginDeg * .pi / 180)
        set(p, "Tx", to: tm.falseNorthing)
        set(p, "Ty", to: tm.falseEasting)
        set(p, "TK", to: tm.scaleFactor)
        root.set([Self.cs, c, "Use"], system.shift == nil ? "0" : "1")
        set(c, "Dx", to: system.shift?.dN ?? 0)
        set(c, "Dy", to: system.shift?.dE ?? 0)
        set(c, "Dh", to: system.shift?.dH ?? 0)
    }

    static func format(_ v: Double) -> String { v.isNaN ? "NaN" : String(format: "%.15f", v) }

    /// 只有預設值的 SP(結構與 Cube-a 7.2 產生的相同),寫新檔時當樣板。
    public static let blank: CubeSpFile = {
        func leaf(_ n: String, _ v: String) -> Node { Node(name: n, text: v, children: []) }
        func block(_ n: String, _ c: [Node]) -> Node { Node(name: n, text: "", children: c) }
        let z = format(0), nan = "NaN"
        func zeros(_ names: [String]) -> [Node] { names.map { leaf($0, z) } }
        let cs = block("CoordinateSystem", [
            leaf("Ver", "1.0.1.1"), leaf("Name", ""),
            block("CoordinateSystem_EllipsoidParameter", [leaf("Name", "GRS80"), leaf("Axis", format(6_378_137)),
                                                          leaf("ReciprocalofFlatRate", format(298.257222101))]),
            block("CoordinateSystem_ProjectParameter", [leaf("Type", "221")] + zeros(["CentralMeridian", "Tx", "Ty"])
                  + [leaf("TK", format(1))] + zeros(["ProjectionHeight", "ReferenceLatitude", "Parallel1", "Parallel2", "Azimuth", "GridAngle"])
                  + [leaf("South", "0")]),
            block("CoordinateSystem_SevenParameter", [leaf("Use", "0"), leaf("Mode", "0")] + zeros(["DX", "DY", "DZ", "RX", "RY", "RZ", "K"])),
            block("CoordinateSystem_FourParameter", [leaf("Use", "0")] + zeros(["Cx", "Cy", "Ca", "Ck", "Orgx", "Orgy"])),
            block("CoordinateSystem_HeightFittingParameter", [leaf("Use", "0")] + zeros(["a0", "a1", "a2", "a3", "a4", "a5", "x0", "y0"])),
            block("CoordinateSystem_CorrectParameter", [leaf("Use", "0")] + zeros(["Dx", "Dy", "Dh"])),
            block("VerticalParameter", [leaf("Use", "0"), leaf("Mode", "1")] + zeros(["Orgx", "Orgy", "DH", "NorthSlope", "EastSlope"])),
            block("GeoidPar", [leaf("Use", "0"), leaf("Mode", "0"), leaf("GeoidFile", "")]),
            block("ITRF", [leaf("Use", "0"), leaf("Type", "0"), leaf("SrcEph", format(2000)), leaf("InputVelocity", "0")]
                  + zeros(["VelocityX", "VelocityY", "VelocityZ"])),
        ])
        let uuid = UUID().uuidString.lowercased()
        let onePt: [Node] = [leaf("Version", "1.0.0"), leaf("Use", "0"), leaf("AdjustHeightsToLocal", "0"),
                             leaf("MakeAvgOfScaleFactors", "0"), leaf("ZoneRadiusForScaleFactorAveragingDeg", format(1)), leaf("Computed", "0")]
            + ["gbl"].flatMap { g in
                [leaf("\(g)RefPointName", "")] + ["Lat", "Lon", "HEll", "E", "N", "Z"].map { leaf("\(g)RefPoint\($0)", nan) }
            }
            + zeros(["lclRefPointE", "lclRefPointN", "lclRefPointZ"])
            + [leaf("gblDirPointName", "")] + ["Lat", "Lon", "HEll", "E", "N", "Z"].map { leaf("gblDirPoint\($0)", nan) }
            + ["E", "N", "Z"].map { leaf("lclDirPoint\($0)", nan) }
            + [leaf("earthRadius", format(6_371_008.8)), leaf("gridScaleFactor", format(1)), leaf("heightScaleFactor", format(1)),
               leaf("combinedScaleFactor", format(1)), leaf("rotAngleCW", z)]
        let ex = block("CoordinateSystemEx", [leaf("UUID", uuid), leaf("Country", ""), leaf("OriginalRSUUID", uuid),
                                              leaf("ExtraDataUUID", UUID().uuidString.lowercased()), leaf("LocalizationType", "0"),
                                              block("OnePtLocalization", onePt)])
        let limit = block("LimitDate", [leaf("Limit_Year", "2012"), leaf("Limit_Month", "1"), leaf("Limit_Day", "1")])
        return CubeSpFile(root: block("HEAD", [limit, cs, ex]))
    }()

    private init(root: Node) { self.root = root }
}
