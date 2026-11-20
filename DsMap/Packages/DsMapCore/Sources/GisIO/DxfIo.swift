import CoordSys
import Foundation
import MapModel

/// AutoCAD DXF(ASCII)讀取,每個 DXF 圖層轉成一個圖層。
///
/// - 支援 POINT、LINE、LWPOLYLINE / POLYLINE(含弧度凸度)、CIRCLE、ARC、ELLIPSE、SPLINE、TEXT、MTEXT、INSERT(圖塊展開,
///   含巢狀、陣列與屬性 ATTRIB)、SOLID / 3DFACE。HATCH、DIMENSION、影像、網格與圖紙空間的圖元略過。
/// - 封閉的聚合線與圓轉成面(只畫邊線),其餘轉成線;帶屬性的圖塊另在插入點產生一個點(點名取第一個屬性值),方便放樣。
/// - 顏色:圖元自己的顏色(ACI 或真彩色)存進圖徵樣式;BYLAYER 的圖元沿用圖層顏色。
/// - 關閉或凍結的圖層不匯入(同 AutoCAD 開檔時的顯示;大圖常有大量隱藏圖元),名稱記在 `GisLoadResult.skippedHiddenLayers`。
/// - 文字編碼:R2007(AC1021)以後為 UTF-8,之前依 $DWGCODEPAGE(臺灣常見 ANSI_950 = Big5)。
/// - DXF 沒有座標系統資訊:座標在 TM2 範圍(公尺)時需使用者指定 TWD97 或 TWD67,經緯度範圍則視為 WGS84;
///   都不是(未套座標的局部座標圖)時拋 `.outOfRange`。少數落在範圍外的零散圖元(常見於原點)會被捨棄。
/// - INSUNITS 換算後不在範圍、不換算卻在範圍時忽略 INSUNITS(常見誤標成公釐的 TWD97 圖)。
/// - 模型空間目前視圖從下方看(視線 -Z)時 CAD 畫面左右鏡射,X 取鏡射後的值,與 CAD 看到的座標一致。
public enum DxfIo {

    /// - system: 指定圖面座標所在的項目座標系統(例如非台灣本島的自訂 TM);指定時不再依座標範圍判斷。
    public static func read(_ url: URL, crs: ShapefileCrs? = nil, system: CoordinateSystem? = nil, layerName: String) throws -> [Layer] {
        try readResult(url, crs: crs, system: system, layerName: layerName).layers
    }

    static func readResult(_ url: URL, crs: ShapefileCrs?, system: CoordinateSystem?, layerName: String) throws -> GisLoadResult {
        let parsed = try CadParseCache.shared.parsed(url) {
            guard let data = try? Data(contentsOf: url) else { throw GisLoadError.unreadable }
            let bytes = [UInt8](data)
            // 二進位 DXF 交給 DWG 核心(同時支援 ASCII / Binary DXF 與 DWG)
            if bytes.starts(with: Array("AutoCAD Binary DXF".utf8)) { return try DwgIo.parse(url) }
            var parser = Parser(bytes: bytes)
            guard parser.parse() else { throw GisLoadError.unreadable }
            return CadParsed(output: parser.output, layerTable: parser.layerTable, order: parser.layerOrder)
        }
        return try parsed.result(crs: crs, system: system, baseName: layerName)
    }

    /// 圖面單位(INSUNITS)換算成公尺的倍率;未指定視為公尺。
    static func unitScale(insunits: Int) -> Double {
        switch insunits {
        case 1: 0.0254      // 英吋
        case 2: 0.3048      // 英尺
        case 4: 0.001       // 公釐
        case 5: 0.01        // 公分
        case 7: 1000        // 公里
        default: 1          // 未指定或公尺
        }
    }

    // MARK: - 群組碼讀取

    /// 逐對讀取「群組碼 / 值」兩行。純 ASCII 的值直接以 UTF-8 解碼(快),否則依檔案編碼。
    struct PairReader {
        let bytes: [UInt8]
        var encoding: String.Encoding
        private(set) var pos = 0
        private var peeked: (Int, String)?

        init(bytes: [UInt8], encoding: String.Encoding) {
            self.bytes = bytes
            self.encoding = encoding
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { pos = 3 }
        }

        private mutating func line() -> ArraySlice<UInt8>? {
            guard pos < bytes.count else { return nil }
            var end = pos
            while end < bytes.count && bytes[end] != 0x0A { end += 1 }
            var lineEnd = end
            if lineEnd > pos && bytes[lineEnd - 1] == 0x0D { lineEnd -= 1 }
            let s = bytes[pos..<lineEnd]
            pos = end + 1
            return s
        }

        mutating func next() -> (Int, String)? {
            if let p = peeked { peeked = nil; return p }
            while true {
                guard let codeLine = line() else { return nil }
                // 群組碼直接由位元組解析(大檔有數百萬行,避免逐行建立字串)。
                var code = 0, digits = 0, negative = false
                for byte in codeLine {
                    switch byte {
                    case 0x30...0x39: code = code * 10 + Int(byte - 0x30); digits += 1
                    case 0x2D where digits == 0: negative = true
                    case 0x20, 0x09: continue
                    default: return nil
                    }
                }
                if digits == 0 { continue }
                guard let valueLine = line() else { return nil }
                var lo = valueLine.startIndex, hi = valueLine.endIndex
                while lo < hi, valueLine[lo] == 0x20 { lo += 1 }
                while hi > lo, valueLine[hi - 1] == 0x20 { hi -= 1 }
                let trimmed = valueLine[lo..<hi]
                let value = trimmed.allSatisfy { $0 < 0x80 }
                    ? String(decoding: trimmed, as: UTF8.self)
                    : TextCodec.decode(trimmed, encoding)
                return (negative ? -code : code, value)
            }
        }

        mutating func pushBack(_ pair: (Int, String)) { peeked = pair }
    }

    /// 以群組碼 0 開頭的一筆記錄(圖元、表格項目、區段標記)。
    struct Record {
        let type: String
        var pairs: [(Int, String)] = []

        func string(_ code: Int) -> String? { pairs.first { $0.0 == code }?.1 }
        func double(_ code: Int) -> Double? { string(code).flatMap { Double($0) } }
        func int(_ code: Int) -> Int? { string(code).flatMap { Int($0) } }
        func doubles(_ code: Int) -> [Double] { pairs.compactMap { $0.0 == code ? Double($0.1) : nil } }
        func point(_ xCode: Int = 10) -> XYZ? {
            guard let x = double(xCode), let y = double(xCode + 10) else { return nil }
            return XYZ(x: x, y: y, z: double(xCode + 20) ?? 0)
        }
        var layer: String { string(8) ?? "0" }
        /// 0 = BYBLOCK、256 = BYLAYER(預設)。
        var aci: Int { int(62) ?? 256 }
        var trueColor: UInt32? { int(420).map { 0xFF00_0000 | (UInt32(truncatingIfNeeded: $0) & 0xFFFFFF) } }
        /// 擠出方向為 (0,0,-1) 的物件座標系統(OCS):X 軸反向。其他任意擠出方向很少見,不處理。
        var mirroredOCS: Bool { (double(230) ?? 1) < 0 }
        var inPaperSpace: Bool { int(67) == 1 }
    }

    struct XYZ { var x, y, z: Double }

    // MARK: - 解析

    struct LayerInfo {
        var color: UInt32
        var visible: Bool
        /// 凍結(否則不顯示時為關閉):插入在凍結圖層上的圖塊整個不顯示,關閉時圖塊內其他圖層的圖元照常顯示
        var frozen = false
    }

    struct Block { var base: XYZ; var records: [Record] }

    struct Parser {
        var reader: PairReader
        var layerTable: [String: LayerInfo] = [:]
        var layerOrder: [String] = []
        private var viewSeen = false
        var blocks: [String: Block] = [:]
        var output = Output()

        init(bytes: [UInt8]) {
            reader = PairReader(bytes: bytes, encoding: Self.detectEncoding(bytes))
        }

        /// 先以 Latin-1 掃描 HEADER 區段找版本與字碼頁(這兩個值都是 ASCII)。
        static func detectEncoding(_ bytes: [UInt8]) -> String.Encoding {
            var r = PairReader(bytes: bytes, encoding: .isoLatin1)
            var version: String?, codepage: String?, current = ""
            while let (code, value) = r.next() {
                if code == 0 && value == "ENDSEC" { break }
                if code == 9 { current = value }
                else if current == "$ACADVER", code == 1 { version = value }
                else if current == "$DWGCODEPAGE", code == 3 { codepage = value.uppercased() }
            }
            if let v = version, v.count == 6, let n = Int(v.dropFirst(2)), n >= 1021 { return .utf8 }
            switch codepage {
            case "ANSI_936": return encoding(.GB_18030_2000)
            case "ANSI_932": return .shiftJIS
            case "ANSI_949": return encoding(.EUC_KR)
            case "ANSI_1252": return .windowsCP1252
            case nil:
                // 沒寫字碼頁:其他軟體匯出的 DXF 常直接用 UTF-8;不是合法 UTF-8 才當 Big5(臺灣圖檔最常見)。
                return String(bytes: bytes, encoding: .utf8) != nil ? .utf8 : .big5
            default: return .big5  // ANSI_950
            }
        }

        private static func encoding(_ e: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
        }

        mutating func nextRecord() -> Record? {
            guard let (code, value) = reader.next() else { return nil }
            guard code == 0 else { return Record(type: "", pairs: [(code, value)]) }
            var rec = Record(type: value)
            while let pair = reader.next() {
                if pair.0 == 0 { reader.pushBack(pair); break }
                rec.pairs.append(pair)
            }
            return rec
        }

        /// 讀完整份檔案;找不到任何區段回傳 false(不是 DXF)。
        mutating func parse() -> Bool {
            var section: String?
            var sawSection = false
            var currentBlock: (name: String, block: Block)?
            var entities = EntityAssembler()

            while let rec = nextRecord() {
                switch rec.type {
                case "SECTION":
                    section = rec.string(2)
                    sawSection = true
                    if section == "HEADER" { readHeader(rec) }
                    continue
                case "ENDSEC":
                    if section == "ENTITIES" { for g in entities.flush() { emit(g, .identity, nil, 0) } }
                    section = nil
                    continue
                case "EOF":
                    break
                default:
                    break
                }
                switch section {
                case "TABLES":
                    if rec.type == "LAYER", let name = rec.string(2) {
                        let aci = rec.int(62) ?? 7
                        let flags = rec.int(70) ?? 0
                        if layerTable[name] == nil { layerOrder.append(name) }
                        layerTable[name] = LayerInfo(color: rec.trueColor ?? Aci.color(abs(aci)),
                                                     visible: aci >= 0 && flags & 1 == 0, frozen: flags & 1 != 0)
                    } else if rec.type == "VPORT", !viewSeen, rec.string(2)?.uppercased() == "*ACTIVE" {
                        // 模型空間目前視圖:視線為 -Z(從下方看)時 CAD 畫面左右鏡射(同 DwgIo)
                        let d = (rec.double(16) ?? 0, rec.double(26) ?? 0, rec.double(36) ?? 0)
                        let n = (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()
                        if n > 0 { viewSeen = true; output.mirrorX = d.2 / n < -0.984_8 } // 與 -Z 夾角 10° 以內(同 DwgDocument.isViewedFromBelow)
                    }
                case "BLOCKS":
                    if rec.type == "BLOCK" {
                        currentBlock = (rec.string(2) ?? "",
                                        Block(base: rec.point() ?? XYZ(x: 0, y: 0, z: 0), records: []))
                    } else if rec.type == "ENDBLK" {
                        if let b = currentBlock { blocks[b.name] = b.block }
                        currentBlock = nil
                    } else {
                        currentBlock?.block.records.append(rec)
                    }
                case "ENTITIES":
                    if rec.inPaperSpace { continue }
                    for g in entities.add(rec) { emit(g, .identity, nil, 0) }
                default:
                    break
                }
            }
            for g in entities.flush() { emit(g, .identity, nil, 0) }  // 檔案被截斷、缺 ENDSEC
            return sawSection
        }

        private mutating func readHeader(_ rec: Record) {
            var current = ""
            for (code, value) in rec.pairs {
                if code == 9 { current = value }
                else if current == "$INSUNITS", code == 70 {
                    output.unitScale = DxfIo.unitScale(insunits: Int(value) ?? 0)
                }
            }
        }

        // MARK: 圖元轉換

        /// 圖塊內圖元的繼承:圖層 "0" 的圖元改用插入的圖層,BYBLOCK 顏色改用插入的顏色。
        struct Inherit { var layer: String; var color: UInt32? }

        private func effectiveLayer(_ rec: Record, _ inherit: Inherit?) -> String {
            if let inherit, rec.layer == "0" { return inherit.layer }
            return rec.layer
        }

        /// 圖元顏色;0 代表沿用圖層顏色。
        private func effectiveColor(_ rec: Record, _ inherit: Inherit?) -> UInt32 {
            if let tc = rec.trueColor { return tc }
            switch rec.aci {
            case 256: return 0
            case 0: return inherit?.color ?? 0
            case let n: return Aci.color(abs(n))
            }
        }

        mutating func emit(_ group: [Record], _ t: Affine, _ inherit: Inherit?, _ depth: Int) {
            guard let head = group.first else { return }
            let layer = effectiveLayer(head, inherit)
            let color = effectiveColor(head, inherit)
            // 關閉或凍結圖層不匯入(同 AutoCAD 顯示):凍結圖層上的插入整個略過;關閉時圖塊照常展開,
            // 沿用插入圖層的 0 層圖元與屬性、插入點不顯示
            var hiddenInsert = false
            if let info = layerTable[layer], !info.visible {
                guard head.type == "INSERT", !info.frozen else { return }
                hiddenInsert = true
            }
            // OCS 映射:擠出方向 (0,0,-1) 的 2D 圖元 X 軸反向。
            let ocs = head.mirroredOCS ? t.then(Affine.scale(-1, 1, -1)) : t
            if head.type == "INSERT" {
                insert(group, parent: t, ocs, depth, layer: layer, color: color, hidden: hiddenInsert)
            } else if let shape = Self.shape(group, t, ocs) {
                output.add(shape, layer: layer, color: color)
            }
        }

        /// 單一圖元(或 POLYLINE 組)轉成形狀;不支援的圖元回傳 nil。
        /// 寫成 static 純函式:在 mutating 方法裡用捕捉 self 的閉包會讓 Swift 複製整個 Parser,
        /// 之後每次附加圖元都觸發陣列寫入時複製(實測 18 MB 檔案慢 50 倍)。
        private static func shape(_ group: [Record], _ t: Affine, _ ocs: Affine) -> Shape? {
            let head = group[0]
            switch head.type {
            case "POINT":
                if let p = head.point() { return .point(t.apply(p), name: nil, fields: []) }
            case "LINE":
                if let a = head.point(), let b = head.point(11) { return .line([t.apply(a), t.apply(b)]) }
            case "LWPOLYLINE":
                let closed = (head.int(70) ?? 0) & 1 == 1
                let z = head.double(38) ?? 0
                var verts: [(XYZ, Double)] = []
                for (code, value) in head.pairs {
                    let v = Double(value) ?? 0
                    switch code {
                    case 10: verts.append((XYZ(x: v, y: 0, z: z), 0))
                    case 20: if !verts.isEmpty { verts[verts.count - 1].0.y = v }
                    case 42: if !verts.isEmpty { verts[verts.count - 1].1 = v }
                    default: break
                    }
                }
                return polyline(verts, closed: closed, ocs)
            case "POLYLINE":
                let flags = head.int(70) ?? 0
                guard flags & (16 | 64) == 0 else { return nil }  // 多邊形網格、多面網格
                let is3D = flags & 8 != 0
                let verts = group.dropFirst().filter { $0.type == "VERTEX" && ($0.int(70) ?? 0) & 16 == 0 }
                    .compactMap { v in v.point().map { ($0, v.double(42) ?? 0) } }
                return polyline(verts, closed: flags & 1 == 1, is3D ? t : ocs)
            case "CIRCLE":
                if let c = head.point(), let r = head.double(40), r > 0 {
                    return .polygon(Geometry.arc(c, r, 0, 2 * .pi).map(ocs.apply))
                }
            case "ARC":
                if let c = head.point(), let r = head.double(40), r > 0 {
                    let a0 = (head.double(50) ?? 0) * .pi / 180
                    var a1 = (head.double(51) ?? 360) * .pi / 180
                    while a1 <= a0 { a1 += 2 * .pi }
                    return .line(Geometry.arc(c, r, a0, a1).map(ocs.apply))
                }
            case "ELLIPSE":
                if let c = head.point(), let major = head.point(11), let ratio = head.double(40) {
                    let s = head.double(41) ?? 0
                    var e = head.double(42) ?? 2 * .pi
                    while e <= s { e += 2 * .pi }
                    let pts = Geometry.ellipse(c, major, ratio, s, e).map(t.apply)
                    return abs(e - s - 2 * .pi) < 1e-6 ? .polygon(pts) : .line(pts)
                }
            case "SPLINE":
                let pts = Geometry.spline(head).map(t.apply)
                if pts.count >= 2 { return (head.int(70) ?? 0) & 1 == 1 ? .polygon(pts) : .line(pts) }
            case "SOLID", "3DFACE", "TRACE":
                let corners = [head.point(10), head.point(11), head.point(13), head.point(12)].compactMap { $0 }
                if corners.count >= 3 { return .polygon((head.type == "3DFACE" ? t : ocs).applyAll(corners)) }
            case "TEXT", "ATTRIB":
                if head.type == "ATTRIB", (head.int(70) ?? 0) & 1 == 1 { return nil }  // 隱藏屬性
                let aligned = (head.int(72) ?? 0) != 0 || (head.int(73) ?? 0) != 0
                guard let p = (aligned ? head.point(11) : nil) ?? head.point(),
                      let raw = head.string(1) else { return nil }
                let text = TextCleaner.clean(raw)
                guard !text.isEmpty else { return nil }
                return .text(ocs.apply(p), text, ocs.angleDeg(head.double(50) ?? 0))
            case "MTEXT":
                guard let p = head.point() else { return nil }
                let raw = head.pairs.filter { $0.0 == 3 }.map(\.1).joined() + (head.string(1) ?? "")
                let text = TextCleaner.cleanMText(raw)
                guard !text.isEmpty else { return nil }
                let angle: Double
                if let dx = head.double(11), let dy = head.double(21) { angle = atan2(dy, dx) * 180 / .pi }
                else { angle = head.double(50) ?? 0 }
                return .text(t.apply(p), text, t.angleDeg(angle))
            default:
                break
            }
            return nil
        }

        private static func polyline(_ verts: [(XYZ, Double)], closed: Bool, _ t: Affine) -> Shape? {
            guard verts.count >= 2 else { return nil }
            var pts: [XYZ] = [verts[0].0]
            let n = closed ? verts.count : verts.count - 1
            for i in 0..<n {
                let (a, bulge) = verts[i]
                let b = verts[(i + 1) % verts.count].0
                if bulge != 0 { pts.append(contentsOf: Geometry.bulgeArc(a, b, bulge)) }
                pts.append(b)
            }
            let mapped = pts.map(t.apply)
            return closed ? .polygon(mapped) : .line(mapped)
        }

        /// - parent: 插入所在空間的轉換(屬性 ATTRIB 的座標在這個空間);t 另含插入本身的 OCS 映射。
        private mutating func insert(_ group: [Record], parent: Affine, _ t: Affine, _ depth: Int,
                                     layer: String, color: UInt32, hidden: Bool) {
            let head = group[0]
            guard depth < 8, let name = head.string(2) else { return }
            let ins = head.point() ?? XYZ(x: 0, y: 0, z: 0)
            let sx = head.double(41) ?? 1, sy = head.double(42) ?? 1, sz = head.double(43) ?? 1
            let rot = (head.double(50) ?? 0) * .pi / 180
            let cols = max(1, head.int(70) ?? 1), rows = max(1, head.int(71) ?? 1)
            let dc = head.double(44) ?? 0, dr = head.double(45) ?? 0
            let childInherit = Inherit(layer: layer, color: color == 0 ? nil : color)

            if let block = blocks[name] {
                var assembler = EntityAssembler()
                var groups: [[Record]] = []
                for rec in block.records { groups += assembler.add(rec) }
                groups += assembler.flush()
                for r in 0..<rows {
                    for c in 0..<cols {
                        let local = Affine.translate(ins.x, ins.y, ins.z)
                            .then(.rotate(rot))
                            .then(.translate(Double(c) * dc, Double(r) * dr, 0))
                            .then(.scale(sx, sy, sz))
                            .then(.translate(-block.base.x, -block.base.y, -block.base.z))
                        let total = t.then(local)
                        for g in groups { emit(g, total, childInherit, depth + 1) }
                    }
                }
            }

            // 屬性的座標與插入點同一個空間,不隨圖塊轉換。帶屬性的圖塊另在插入點產生一個點,點名取第一個屬性值。
            if hidden { return }
            let attribs = group.dropFirst().filter { $0.type == "ATTRIB" }
            for a in attribs { emit([a], parent, childInherit, depth + 1) }
            let values = attribs.compactMap { $0.string(1).map(TextCleaner.clean) }.filter { !$0.isEmpty }
            if !values.isEmpty {
                output.add(.point(t.apply(ins), name: values[0], fields: values), layer: layer, color: color)
            }
        }
    }

    /// 把 POLYLINE + VERTEX… + SEQEND、INSERT + ATTRIB… + SEQEND 組成一組,其餘圖元各自一組。
    struct EntityAssembler {
        private var open: [Record]?

        mutating func add(_ rec: Record) -> [[Record]] {
            if var g = open {
                if rec.type == "VERTEX" || rec.type == "ATTRIB" { g.append(rec); open = g; return [] }
                open = nil
                if rec.type == "SEQEND" { return [g] }
                return [g] + add(rec)
            }
            if rec.type == "POLYLINE" || (rec.type == "INSERT" && rec.int(66) == 1) { open = [rec]; return [] }
            if rec.type == "SEQEND" || rec.type == "VERTEX" || rec.type == "ATTRIB" { return [] }
            return [[rec]]
        }

        mutating func flush() -> [[Record]] {
            defer { open = nil }
            return open.map { [$0] } ?? []
        }
    }

    // MARK: - 幾何

    /// 2D 仿射轉換加 Z 縮放平移:x' = a·x + b·y + tx、y' = c·x + d·y + ty、z' = sz·z + tz。
    struct Affine {
        var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0, sz = 1.0, tz = 0.0

        static let identity = Affine()
        static func translate(_ x: Double, _ y: Double, _ z: Double) -> Affine { Affine(tx: x, ty: y, tz: z) }
        static func scale(_ x: Double, _ y: Double, _ z: Double) -> Affine { Affine(a: x, d: y, sz: z) }
        static func rotate(_ r: Double) -> Affine { Affine(a: cos(r), b: -sin(r), c: sin(r), d: cos(r)) }

        /// 先套用 `inner` 再套用 self。
        func then(_ inner: Affine) -> Affine {
            Affine(a: a * inner.a + b * inner.c, b: a * inner.b + b * inner.d,
                   c: c * inner.a + d * inner.c, d: c * inner.b + d * inner.d,
                   tx: a * inner.tx + b * inner.ty + tx, ty: c * inner.tx + d * inner.ty + ty,
                   sz: sz * inner.sz, tz: sz * inner.tz + tz)
        }

        func apply(_ p: XYZ) -> XYZ { XYZ(x: a * p.x + b * p.y + tx, y: c * p.x + d * p.y + ty, z: sz * p.z + tz) }
        func applyAll(_ ps: [XYZ]) -> [XYZ] { ps.map(apply) }

        /// CAD 角度(度,逆時針)經轉換後的角度。
        func angleDeg(_ deg: Double) -> Double {
            let r = deg * .pi / 180
            return atan2(c * cos(r) + d * sin(r), a * cos(r) + b * sin(r)) * 180 / .pi
        }
    }

    enum Geometry {
        /// 圓弧取樣(含起點與終點),每段約 5°。
        static func arc(_ c: XYZ, _ r: Double, _ a0: Double, _ a1: Double) -> [XYZ] {
            let n = max(4, Int((abs(a1 - a0) / (5 * .pi / 180)).rounded(.up)))
            return (0...n).map { i in
                let a = a0 + (a1 - a0) * Double(i) / Double(n)
                return XYZ(x: c.x + r * cos(a), y: c.y + r * sin(a), z: c.z)
            }
        }

        /// 聚合線凸度弧:回傳 a、b 之間的中間點(不含兩端)。凸度 = tan(圓心角/4),正值逆時針。
        static func bulgeArc(_ p: XYZ, _ q: XYZ, _ bulge: Double) -> [XYZ] {
            let dx = q.x - p.x, dy = q.y - p.y
            let chord = hypot(dx, dy)
            guard chord > 0 else { return [] }
            let k = (1 - bulge * bulge) / (4 * bulge)
            let cx = (p.x + q.x) / 2 - dy * k, cy = (p.y + q.y) / 2 + dx * k
            let r = hypot(p.x - cx, p.y - cy)
            let a0 = atan2(p.y - cy, p.x - cx)
            let sweep = 4 * atan(bulge)
            let pts = arc(XYZ(x: cx, y: cy, z: p.z), r, a0, a0 + sweep)
            return Array(pts.dropFirst().dropLast())
        }

        static func ellipse(_ c: XYZ, _ major: XYZ, _ ratio: Double, _ s: Double, _ e: Double) -> [XYZ] {
            let n = max(8, Int((abs(e - s) / (5 * .pi / 180)).rounded(.up)))
            let minor = (x: -major.y * ratio, y: major.x * ratio)
            return (0...n).map { i in
                let t = s + (e - s) * Double(i) / Double(n)
                return XYZ(x: c.x + major.x * cos(t) + minor.x * sin(t), y: c.y + major.y * cos(t) + minor.y * sin(t), z: c.z)
            }
        }

        /// B-spline(可帶權重)以 de Boor 演算法取樣;控制點不足時退回擬合點。
        static func spline(_ rec: Record) -> [XYZ] {
            let degree = rec.int(71) ?? 3
            let knots = rec.doubles(40)
            let weights = rec.doubles(41)
            let cx = rec.doubles(10), cy = rec.doubles(20), czRaw = rec.doubles(30)
            let ctrl = zip(cx, cy).enumerated().map { i, p in XYZ(x: p.0, y: p.1, z: i < czRaw.count ? czRaw[i] : 0) }
            guard ctrl.count > degree, knots.count == ctrl.count + degree + 1 else {
                let fx = rec.doubles(11), fy = rec.doubles(21)
                return zip(fx, fy).map { XYZ(x: $0, y: $1, z: 0) }
            }
            let w = weights.count == ctrl.count ? weights : Array(repeating: 1, count: ctrl.count)
            let t0 = knots[degree], t1 = knots[ctrl.count]
            let samples = max(16, ctrl.count * 8)
            return (0...samples).map { i in
                let t = t0 + (t1 - t0) * Double(i) / Double(samples)
                var k = degree
                while k < ctrl.count - 1 && t >= knots[k + 1] { k += 1 }
                var dx = (0...degree).map { j -> (Double, Double, Double, Double) in
                    let p = ctrl[k - degree + j], wt = w[k - degree + j]
                    return (p.x * wt, p.y * wt, p.z * wt, wt)
                }
                for r in 1...degree {
                    for j in stride(from: degree, through: r, by: -1) {
                        let ki = k - degree + j
                        let denom = knots[ki + degree - r + 1] - knots[ki]
                        let alpha = denom == 0 ? 0 : (t - knots[ki]) / denom
                        let a = dx[j - 1], b = dx[j]
                        dx[j] = ((1 - alpha) * a.0 + alpha * b.0, (1 - alpha) * a.1 + alpha * b.1,
                                 (1 - alpha) * a.2 + alpha * b.2, (1 - alpha) * a.3 + alpha * b.3)
                    }
                }
                let p = dx[degree]
                return p.3 == 0 ? XYZ(x: p.0, y: p.1, z: p.2) : XYZ(x: p.0 / p.3, y: p.1 / p.3, z: p.2 / p.3)
            }
        }
    }

    // MARK: - 文字

    enum TextCleaner {
        /// TEXT:%%c/%%d/%%p 符號、%%u 等控制碼、\U+XXXX 與 \M+nXXXX 編碼字元。
        static func clean(_ s: String) -> String {
            var t = decodeEscapes(s)
            guard t.contains("%%") else { return t.trimmingCharacters(in: .whitespaces) }
            for (code, rep) in [("%%c", "Ø"), ("%%C", "Ø"), ("%%d", "°"), ("%%D", "°"), ("%%p", "±"), ("%%P", "±"), ("%%%", "%")] {
                t = t.replacingOccurrences(of: code, with: rep)
            }
            for code in ["%%u", "%%U", "%%o", "%%O", "%%k", "%%K"] { t = t.replacingOccurrences(of: code, with: "") }
            return t.trimmingCharacters(in: .whitespaces)
        }

        /// MTEXT:去掉格式碼({\fArial|b0;…}、\H2.5x;、\A1; 等),\P 換行改成空白。
        static func cleanMText(_ s: String) -> String {
            var out = ""
            var chars = Array(decodeEscapes(s))
            var i = 0
            while i < chars.count {
                let ch = chars[i]
                if ch == "{" || ch == "}" { i += 1; continue }
                if ch == "\\", i + 1 < chars.count {
                    let n = chars[i + 1]
                    switch n {
                    case "P", "X": out.append(" "); i += 2
                    case "~": out.append(" "); i += 2
                    case "\\", "{", "}": out.append(n); i += 2
                    case "L", "l", "O", "o", "K", "k": i += 2
                    case "S":  // 堆疊分數 \S1/2; → 1/2
                        i += 2
                        while i < chars.count && chars[i] != ";" {
                            out.append(chars[i] == "^" || chars[i] == "#" ? "/" : chars[i]); i += 1
                        }
                        i += 1
                    default:   // \f…; \H…; \W…; \Q…; \T…; \A…; \C…; \c…; \p…;
                        i += 2
                        while i < chars.count && chars[i] != ";" { i += 1 }
                        i += 1
                    }
                    continue
                }
                out.append(ch)
                i += 1
            }
            chars = Array(clean(out))
            return String(chars).split(whereSeparator: { $0 == " " }).joined(separator: " ")
        }

        private static func decodeEscapes(_ s: String) -> String {
            guard s.contains("\\U+") || s.contains("\\M+") else { return s }
            var out = ""
            let c = Array(s)
            var i = 0
            while i < c.count {
                if c[i] == "\\", i + 2 < c.count, c[i + 2] == "+" {
                    if c[i + 1] == "U", i + 7 <= c.count, let v = UInt32(String(c[(i + 3)..<(i + 7)]), radix: 16),
                       let scalar = Unicode.Scalar(v) {
                        out.unicodeScalars.append(scalar); i += 7; continue
                    }
                    if c[i + 1] == "M", i + 8 <= c.count, let v = UInt16(String(c[(i + 4)..<(i + 8)]), radix: 16) {
                        let enc: String.Encoding? = switch c[i + 3] {
                        case "1": .shiftJIS
                        case "2": .big5
                        default: nil
                        }
                        if let enc, let str = String(bytes: [UInt8(v >> 8), UInt8(v & 0xFF)], encoding: enc) {
                            out += str; i += 8; continue
                        }
                    }
                }
                out.append(c[i])
                i += 1
            }
            return out
        }
    }

    // MARK: - 輸出

    enum Shape {
        case point(XYZ, name: String?, fields: [String])
        case line([XYZ])
        case polygon([XYZ])
        case text(XYZ, String, Double)

        var vertices: [XYZ] {
            switch self {
            case .point(let p, _, _), .text(let p, _, _): [p]
            case .line(let ps), .polygon(let ps): ps
            }
        }
    }

    struct Output {
        /// 依 DXF 圖層分組,保留圖層第一次出現的順序。
        private(set) var order: [String] = []
        /// 與 `order` 同序;用陣列索引附加,避免字典取值再寫回時整個陣列被複製。
        private var buckets: [[(Shape, UInt32)]] = []
        private var index: [String: Int] = [:]
        var unitScale = 1.0
        /// 平面圖從下方看(視線 -Z)時 CAD 畫面左右鏡射:翻轉 X,與 CAD 看到的座標一致。
        var mirrorX = false

        mutating func add(_ shape: Shape, layer: String, color: UInt32) {
            let i: Int
            if let found = index[layer] { i = found } else {
                i = buckets.count
                index[layer] = i; order.append(layer); buckets.append([])
            }
            buckets[i].append((shape, color))
        }

        enum Range { case tm2, lonLat }

        static func classify(_ p: XYZ) -> Range? {
            if (100_000...450_000).contains(p.x) && (2_350_000...2_950_000).contains(p.y) { return .tm2 }
            if (116...124).contains(p.x) && (20...27).contains(p.y) { return .lonLat }
            return nil
        }

        /// 指定項目座標系統時:以所有頂點的中位數為中心,距離超過 50 km 的圖元視為零散雜點捨棄。
        private func projectLayers(_ system: CoordinateSystem, baseName: String, layerTable: [String: LayerInfo]) throws -> [Layer] {
            var xs: [Double] = [], ys: [Double] = []
            for list in buckets { for (s, _) in list { for v in s.vertices { let p = scaled(v); xs.append(p.x); ys.append(p.y) } } }
            guard !xs.isEmpty else { return [] }
            xs.sort(); ys.sort()
            let cx = xs[xs.count / 2], cy = ys[ys.count / 2]
            let layers = build(baseName: baseName, layerTable: layerTable,
                               keep: { s in s.vertices.allSatisfy { let p = scaled($0); return hypot(p.x - cx, p.y - cy) < 50_000 } },
                               convert: { p in system.latLon(from: GridPoint(n: p.y, e: p.x, h: p.z)) })
            let valid = layers.allSatisfy { l in l.points.allSatisfy { abs($0.locate.latDeg) <= 90 && $0.locate.latDeg.isFinite } }
            guard valid, !layers.isEmpty else { throw GisLoadError.outOfRange }
            return layers
        }

        /// 過半頂點落在 TM2(公尺)或經緯度範圍時回傳該範圍。
        private func majorityRange() -> Range? {
            var tm2 = 0, lonLat = 0, total = 0
            for list in buckets {
                for (s, _) in list {
                    for v in s.vertices {
                        total += 1
                        switch Self.classify(scaled(v)) {
                        case .tm2: tm2 += 1
                        case .lonLat: lonLat += 1
                        case nil: break
                        }
                    }
                }
            }
            if total > 0 && tm2 * 2 >= total { return .tm2 }
            if total > 0 && lonLat * 2 >= total { return .lonLat }
            return nil
        }

        /// INSUNITS 常被誤標(實務上看過標成公釐、座標卻是 TWD97 公尺):換算後不在 TM2/經緯度範圍、
        /// 不換算卻在範圍內時,忽略 INSUNITS。
        private func withPlausibleUnits() -> Output {
            guard unitScale != 1, majorityRange() == nil else { return self }
            var raw = self
            raw.unitScale = 1
            return raw.majorityRange() == nil ? self : raw
        }

        func layers(crs: ShapefileCrs?, system: CoordinateSystem? = nil, baseName: String, layerTable: [String: LayerInfo]) throws -> [Layer] {
            let out = withPlausibleUnits()
            if let system { return try out.projectLayers(system, baseName: baseName, layerTable: layerTable) }
            return try out.rangeLayers(crs: crs, baseName: baseName, layerTable: layerTable)
        }

        private func rangeLayers(crs: ShapefileCrs?, baseName: String, layerTable: [String: LayerInfo]) throws -> [Layer] {
            guard buckets.contains(where: { !$0.isEmpty }) else { return [] }
            guard let range = majorityRange() else { throw GisLoadError.outOfRange }

            let system: ShapefileCrs
            switch range {
            case .lonLat: system = .wgs84
            case .tm2:
                guard let crs, crs != .wgs84 else { throw GisLoadError.crsUndetermined }
                system = crs
            }

            return build(baseName: baseName, layerTable: layerTable,
                         keep: { s in s.vertices.allSatisfy { Self.classify(scaled($0)) == range } },
                         convert: { p in
                             var out = system.toWgs84(p.x, p.y)
                             out.altM = p.z
                             return out
                         })
        }

        /// 依 DXF 圖層組成圖層;`keep` 決定要不要保留某個圖元,`convert` 把(已換算單位的)圖面座標轉成 WGS84。
        private func build(baseName: String, layerTable: [String: LayerInfo], keep: (Shape) -> Bool,
                           convert: (XYZ) -> LatLon) -> [Layer] {
            func ll(_ v: XYZ) -> LatLon { convert(scaled(v)) }
            let named = order.count > 1
            return order.enumerated().compactMap { i, name in
                let info = layerTable[name]
                var layer = Layer(name: named ? "\(baseName)(\(name))" : baseName, visible: info?.visible ?? true,
                                  defaultStyle: FeatureStyle(color: info?.color ?? 0, sizePx: 2))
                for (shape, color) in buckets[i] where keep(shape) {
                    let style = FeatureStyle(color: color, sizePx: color == 0 ? 0 : 2)
                    switch shape {
                    case .point(let p, let key, let fields):
                        layer.points.append(PointFeature(locate: ll(p), key: key, fields: fields, style: style))
                    case .line(let ps):
                        layer.lines.append(LineFeature(parts: [ps.map(ll)], style: style))
                    case .polygon(let ps):
                        var ring = ps.map(ll)
                        if let f = ring.first, ring.last != f { ring.append(f) }
                        layer.polygons.append(PolygonFeature(rings: [ring], style: style))
                    case .text(let p, let text, let angle):
                        layer.texts.append(TextFeature(locate: ll(p), text: text, rotateDeg: -(mirrorX ? 180 - angle : angle), style: style))
                    }
                }
                let empty = layer.points.isEmpty && layer.lines.isEmpty && layer.polygons.isEmpty && layer.texts.isEmpty
                return empty ? nil : layer
            }
        }

        private func scaled(_ v: XYZ) -> XYZ { XYZ(x: (mirrorX ? -v.x : v.x) * unitScale, y: v.y * unitScale, z: v.z * unitScale) }
    }

    // MARK: - AutoCAD 顏色索引(ACI)

    enum Aci {
        /// ACI 1–255 轉 ARGB。7(白/黑)與接近白色的灰階改用深灰,避免在淺色底圖上看不見。
        static func color(_ i: Int) -> UInt32 {
            let rgb: (Double, Double, Double)
            switch i {
            case 1: rgb = (255, 0, 0)
            case 2: rgb = (255, 255, 0)
            case 3: rgb = (0, 255, 0)
            case 4: rgb = (0, 255, 255)
            case 5: rgb = (0, 0, 255)
            case 6: rgb = (255, 0, 255)
            case 8: rgb = (128, 128, 128)
            case 9: rgb = (192, 192, 192)
            case 10...249:
                let hue = Double((i - 10) / 10) * 15
                let variant = (i - 10) % 10
                let value = [255.0, 204, 153, 127, 76][variant / 2]
                var (r, g, b) = hsv(hue)
                r *= value; g *= value; b *= value
                if variant % 2 == 1 { r += (value - r) / 2; g += (value - g) / 2; b += (value - b) / 2 }
                rgb = (r, g, b)
            case 250...254:
                let v = [51.0, 91, 132, 173, 214][i - 250]
                rgb = (v, v, v)
            default: rgb = (51, 51, 51)  // 7、255 與不合法值
            }
            // 太亮的顏色(淺灰、白)在淺色底圖上看不見,壓暗。
            if rgb.0 > 200 && rgb.1 > 200 && rgb.2 > 200 { return 0xFF33_3333 }
            return 0xFF00_0000 | UInt32(rgb.0) << 16 | UInt32(rgb.1) << 8 | UInt32(rgb.2)
        }

        private static func hsv(_ hue: Double) -> (Double, Double, Double) {
            let h = hue / 60
            let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
            switch Int(h) {
            case 0: return (1, x, 0)
            case 1: return (x, 1, 0)
            case 2: return (0, 1, x)
            case 3: return (0, x, 1)
            case 4: return (x, 0, 1)
            default: return (1, 0, x)
            }
        }
    }
}
