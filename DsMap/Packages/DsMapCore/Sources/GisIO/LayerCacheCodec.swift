import CoordSys
import Foundation
import MapModel

/// 匯入結果([Layer])的精簡二進位格式,供重開 App 時直接載入,不必重新解析原檔(大型 DWG 要好幾秒,
/// 解析時記憶體峰值也高)。
///
/// - 點與文字的座標存完整 Double(放樣、COGO 挑點用,不得失真);線與面的頂點存相對圖層原點的 Int32,
///   單位 1e-9 度(約 0.1 mm,捨入誤差 ≤ 0.06 mm),每點 8 位元組;超出 Int32 範圍(圖層跨越約 2 度以上)時
///   該圖層改存 Double。高程全為 0 時不存。
/// - 檔頭有 `fingerprint`(呼叫端組成:原檔大小與修改時間、座標系統、`GisLayerLoader.rulesVersion` 等),
///   不符時 `decode` 回傳 nil,由呼叫端重新讀原檔。
/// - 所有數值為小端序。檔案損毀(長度不足、數量不合理)時回傳 nil,不會當掉。
public enum LayerCacheCodec {
    static let magic: [UInt8] = Array("DSLC".utf8)
    /// 格式版本:欄位或編碼方式改變時遞增
    static let formatVersion: UInt32 = 1
    static let quantum = 1e-9

    public static func encode(_ layers: [Layer], fingerprint: String) -> Data {
        var w = Writer()
        w.bytes(magic)
        w.u32(formatVersion)
        w.string(fingerprint)
        w.u32(UInt32(layers.count))
        for l in layers { w.layer(l) }
        return Data(w.buf)
    }

    /// 檔頭的 fingerprint 與 `fingerprint` 相同時解碼;不同、格式版本不同或資料損毀時回傳 nil。
    public static func decode(_ data: Data, fingerprint: String) -> [Layer]? {
        var r = Reader(bytes: [UInt8](data))
        guard r.bytes(4) == magic, r.u32() == formatVersion, r.string() == fingerprint,
              let n = r.count(), !r.failed else { return nil }
        var layers: [Layer] = []
        layers.reserveCapacity(n)
        for _ in 0..<n {
            guard let l = r.layer(), !r.failed else { return nil }
            layers.append(l)
        }
        return r.failed || r.i != r.b.count ? nil : layers
    }

    // MARK: - 寫入

    private struct Writer {
        var buf: [UInt8] = []

        mutating func bytes(_ b: [UInt8]) { buf.append(contentsOf: b) }
        mutating func u8(_ v: UInt8) { buf.append(v) }
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { buf.append(contentsOf: $0) } }
        mutating func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { buf.append(contentsOf: $0) } }
        mutating func i64(_ v: Int64) { withUnsafeBytes(of: v.littleEndian) { buf.append(contentsOf: $0) } }
        mutating func f32(_ v: Float) { u32(v.bitPattern) }
        mutating func f64(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { buf.append(contentsOf: $0) } }
        mutating func string(_ s: String) {
            let b = Array(s.utf8)
            u32(UInt32(b.count))
            buf.append(contentsOf: b)
        }
        mutating func optString(_ s: String?) {
            if let s { u8(1); string(s) } else { u8(0) }
        }
        mutating func strings(_ a: [String]) {
            u32(UInt32(a.count))
            for s in a { string(s) }
        }
        mutating func style(_ s: FeatureStyle) { i64(Int64(s.style)); u32(s.color); f32(s.sizePx) }
        mutating func exact(_ p: LatLon) { f64(p.lonDeg); f64(p.latDeg); f64(p.altM) }

        /// 頂點序列:經緯度依模式存 Int32 量化值或 Double,高程全 0 時不存
        mutating func vertices(_ a: [LatLon], origin: LatLon, quantized: Bool) {
            u32(UInt32(a.count))
            if quantized {
                for p in a {
                    i32(Int32(((p.lonDeg - origin.lonDeg) / quantum).rounded()))
                    i32(Int32(((p.latDeg - origin.latDeg) / quantum).rounded()))
                }
            } else {
                for p in a { f64(p.lonDeg); f64(p.latDeg) }
            }
            let hasAlt = a.contains { $0.altM != 0 }
            u8(hasAlt ? 1 : 0)
            if hasAlt { for p in a { f64(p.altM) } }
        }

        mutating func layer(_ l: Layer) {
            string(l.name)
            u8(l.visible ? 1 : 0)
            f32(l.visibleScaleRange.lowerBound)
            f32(l.visibleScaleRange.upperBound)
            style(l.defaultStyle)
            style(l.labelStyle)

            u32(UInt32(l.points.count))
            for p in l.points { exact(p.locate); optString(p.key); strings(p.fields); style(p.style) }

            // 線與面共用一個原點;所有頂點都在 Int32 範圍內才量化
            var first: LatLon?
            var lo = (Double.infinity, Double.infinity), hi = (-Double.infinity, -Double.infinity)
            func scan(_ a: [LatLon]) {
                for p in a {
                    if first == nil { first = p }
                    lo = (min(lo.0, p.lonDeg), min(lo.1, p.latDeg))
                    hi = (max(hi.0, p.lonDeg), max(hi.1, p.latDeg))
                }
            }
            for f in l.lines { f.parts.forEach(scan) }
            for f in l.polygons { f.rings.forEach(scan) }
            let origin = first ?? LatLon(lonDeg: 0, latDeg: 0)
            let limit = Double(Int32.max - 1) * quantum
            let quantized = first == nil || [lo.0, lo.1, hi.0, hi.1].allSatisfy { $0.isFinite } &&
                max(hi.0 - origin.lonDeg, origin.lonDeg - lo.0, hi.1 - origin.latDeg, origin.latDeg - lo.1) < limit
            u8(quantized ? 1 : 0)
            f64(origin.lonDeg)
            f64(origin.latDeg)

            u32(UInt32(l.lines.count))
            for f in l.lines {
                u32(UInt32(f.parts.count))
                for p in f.parts { vertices(p, origin: origin, quantized: quantized) }
                optString(f.key); strings(f.fields); style(f.style)
            }
            u32(UInt32(l.polygons.count))
            for f in l.polygons {
                u32(UInt32(f.rings.count))
                for r in f.rings { vertices(r, origin: origin, quantized: quantized) }
                if let p = f.labelPoint { u8(1); exact(p) } else { u8(0) }
                optString(f.key); strings(f.fields); style(f.style)
                if let s = f.outerStyle { u8(1); style(s) } else { u8(0) }
                u8(f.filled ? 1 : 0)
            }
            u32(UInt32(l.texts.count))
            for t in l.texts { exact(t.locate); string(t.text); f64(t.rotateDeg); style(t.style) }
        }
    }

    // MARK: - 讀取

    private struct Reader {
        let b: [UInt8]
        var i = 0
        /// 讀超過結尾或資料不合理時設為 true,之後的讀取都回傳 0 / 空值
        var failed = false

        init(bytes: [UInt8]) { b = bytes }

        private mutating func take(_ n: Int) -> Int? {
            guard !failed, n >= 0, i + n <= b.count else { failed = true; return nil }
            defer { i += n }
            return i
        }
        mutating func bytes(_ n: Int) -> [UInt8] {
            guard let at = take(n) else { return [] }
            return Array(b[at..<(at + n)])
        }
        mutating func u8() -> UInt8 {
            guard let at = take(1) else { return 0 }
            return b[at]
        }
        mutating func u32() -> UInt32 {
            guard let at = take(4) else { return 0 }
            return UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
        }
        mutating func u64() -> UInt64 {
            guard let at = take(8) else { return 0 }
            var v: UInt64 = 0
            for k in 0..<8 { v |= UInt64(b[at + k]) << (8 * UInt64(k)) }
            return v
        }
        mutating func i32() -> Int32 { Int32(bitPattern: u32()) }
        mutating func f32() -> Float { Float(bitPattern: u32()) }
        mutating func f64() -> Double { Double(bitPattern: u64()) }
        mutating func bool() -> Bool { u8() != 0 }
        /// 數量:每個元素至少佔 1 位元組,超過剩餘長度表示損毀
        mutating func count() -> Int? {
            let n = Int(u32())
            guard !failed, n <= b.count - i else { failed = true; return nil }
            return n
        }
        mutating func string() -> String {
            guard let n = count(), let at = take(n) else { return "" }
            return String(decoding: b[at..<(at + n)], as: UTF8.self)
        }
        mutating func optString() -> String? { bool() ? string() : nil }
        mutating func strings() -> [String] {
            guard let n = count() else { return [] }
            return (0..<n).map { _ in string() }
        }
        mutating func style() -> FeatureStyle {
            let s = Int(truncatingIfNeeded: Int64(bitPattern: u64()))
            return FeatureStyle(style: s, color: u32(), sizePx: f32())
        }
        mutating func exact() -> LatLon { LatLon(lonDeg: f64(), latDeg: f64(), altM: f64()) }

        mutating func vertices(origin: LatLon, quantized: Bool) -> [LatLon] {
            guard let n = count() else { return [] }
            var a: [LatLon] = []
            a.reserveCapacity(n)
            if quantized {
                guard take(n * 8) != nil else { return [] }
                i -= n * 8
                for _ in 0..<n {
                    let x = Double(i32()), y = Double(i32())
                    a.append(LatLon(lonDeg: origin.lonDeg + x * quantum, latDeg: origin.latDeg + y * quantum))
                }
            } else {
                for _ in 0..<n { a.append(LatLon(lonDeg: f64(), latDeg: f64())) }
            }
            if bool() { for k in 0..<n { a[k].altM = f64() } }
            return failed ? [] : a
        }

        mutating func layer() -> Layer? {
            let name = string()
            let visible = bool()
            let lo = f32(), hi = f32()
            guard lo <= hi else { failed = true; return nil }
            var l = Layer(name: name, visible: visible, visibleScaleRange: lo...hi, defaultStyle: style(), labelStyle: style())

            guard let np = count() else { return nil }
            l.points.reserveCapacity(np)
            for _ in 0..<np {
                let p = exact()
                l.points.append(PointFeature(locate: p, key: optString(), fields: strings(), style: style()))
            }
            let quantized = bool()
            let origin = LatLon(lonDeg: f64(), latDeg: f64())

            guard let nl = count() else { return nil }
            l.lines.reserveCapacity(nl)
            for _ in 0..<nl {
                guard let k = count() else { return nil }
                let parts = (0..<k).map { _ in vertices(origin: origin, quantized: quantized) }
                l.lines.append(LineFeature(parts: parts, key: optString(), fields: strings(), style: style()))
            }
            guard let ng = count() else { return nil }
            l.polygons.reserveCapacity(ng)
            for _ in 0..<ng {
                guard let k = count() else { return nil }
                let rings = (0..<k).map { _ in vertices(origin: origin, quantized: quantized) }
                let label: LatLon? = bool() ? exact() : nil
                let key = optString(), fields = strings(), st = style()
                let outer: FeatureStyle? = bool() ? style() : nil
                l.polygons.append(PolygonFeature(rings: rings, labelPoint: label, key: key, fields: fields,
                                                 style: st, outerStyle: outer, filled: bool()))
            }
            guard let nt = count() else { return nil }
            l.texts.reserveCapacity(nt)
            for _ in 0..<nt {
                let p = exact()
                l.texts.append(TextFeature(locate: p, text: string(), rotateDeg: f64(), style: style()))
            }
            return failed ? nil : l
        }
    }
}
