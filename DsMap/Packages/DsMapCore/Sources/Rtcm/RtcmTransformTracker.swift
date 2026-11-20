import CoordSys
import Foundation

/// 目前收到的 RTCM 1021(七參數)+ 選用的 1023(4x4 殘差網格),兩者為獨立、累加更新的欄位
/// (比照原 dtMap `RtcmObj.Transfer`)。
public struct RtcmTransformState: Equatable, Sendable {
    public var helmert: HelmertParams
    public var grid: ResidualGrid?
    /// 1025 廣播的投影;沒收到時為 nil(座標系統尚不完整)。
    public var projection: RtcmProjection?
}

/// 餵入 NTRIP 收到的原始 RTCM 位元組,解出 1021/1023 並保存最新參數。
/// 只存「解出來的參數」而不是預先算好的差值——差值與被修正的座標有關(尤其 1023 網格內插),
/// 所以每次要修正哪個座標就用該座標即時計算。可由任意執行緒呼叫。
public final class RtcmTransformTracker {
    private let lock = NSLock()
    private let frameReader = Rtcm3FrameReader()
    private var _state: RtcmTransformState?
    private var _counts: [Int: Int] = [:]
    /// 1021 之前先到的 1025 先保留,收到 1021 時併入。
    private var _pendingProjection: RtcmProjection?

    public init() {}

    public var state: RtcmTransformState? {
        lock.lock(); defer { lock.unlock() }
        return _state
    }

    /// 已收到(CRC 驗證通過)的各種 RTCM 訊息型別與次數,例如 [1005: 3, 1077: 120]。
    public var messageCounts: [Int: Int] {
        lock.lock(); defer { lock.unlock() }
        return _counts
    }

    public func feed(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        for frame in frameReader.feed(data) {
            _counts[frame.type, default: 0] += 1
            switch frame.type {
            case 1021:
                _state = RtcmTransformState(helmert: Rtcm1021Decoder.decode(frame), grid: _state?.grid,
                                            projection: _state?.projection ?? _pendingProjection)
            case 1023:
                // 沒收過 1021 之前單獨的 1023 沒有基準七參數可用,先略過(caster 通常會重複廣播)。
                if _state != nil { _state?.grid = Rtcm1023Decoder.decode(frame) }
            case 1025:
                if let p = Rtcm1025Decoder.decode(frame) {
                    _pendingProjection = p
                    _state?.projection = p
                }
            default:
                break
            }
        }
    }

    /// 接收機轉送的座標轉換訊息(Stonex `@GERTCM1021/1023`)。
    /// 夾帶的可能是完整 RTCM3 訊框(D3 開頭),也可能只有訊息內容;只有內容時補上訊框與 CRC 再解。
    public func feedForwarded(_ payload: Data) {
        let bytes = [UInt8](payload)
        if bytes.first == 0xD3, bytes.count >= 6, ((Int(bytes[1]) & 0x03) << 8 | Int(bytes[2])) + 6 == bytes.count {
            feed(payload)
            return
        }
        guard !bytes.isEmpty, bytes.count <= 1023 else { return }
        var frame: [UInt8] = [0xD3, UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)] + bytes
        let crc = Crc24Q.compute(frame, 0..<frame.count)
        frame += [UInt8((crc >> 16) & 0xFF), UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF)]
        feed(Data(frame))
    }

    /// 對 `rawPosition` 算出目前的修正差值;沒收過 1021 就回傳 nil。
    public func correction(for rawPosition: LatLon) -> DatumDelta? {
        guard let s = state else { return nil }
        return DatumTransformCalculator.computeDelta(measured: rawPosition, helmert: s.helmert, grid: s.grid)
    }

    /// NTRIP 中斷後參數即失效。
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        _state = nil
        _counts = [:]
        _pendingProjection = nil
    }
}

extension RtcmTransformState {
    /// 廣播的參考系統名稱(1021 的目標座標系統;沒有名稱時用 "RTCM")。
    public var systemName: String { helmert.targetName.isEmpty ? "RTCM" : helmert.targetName }

    /// 廣播參考系統的投影部分:目標橢球(1021)+ TM 投影(1025)。基準轉換(1021 七參數、1023 網格)
    /// 不在這裡,由呼叫端先用 `RtcmTransformTracker.correction(for:)` 修正經緯度再投影。
    /// 沒收到 1025、或 1025 不是 TM 時回傳 nil。
    public var coordinateSystem: CoordinateSystem? {
        guard let p = projection, p.isTransverseMercator else { return nil }
        let ellipsoid = helmert.targetEllipsoid.map { Ellipsoid(name: systemName, a: $0.a, b: $0.b) } ?? .grs80
        return CoordinateSystem(name: "RTCM:\(systemName)", ellipsoid: ellipsoid, projection: .transverseMercator(
            TransverseMercator(centralMeridianDeg: p.longitudeOfOriginDeg, latitudeOfOriginDeg: p.latitudeOfOriginDeg,
                               scaleFactor: p.scaleFactor, falseEasting: p.falseEasting, falseNorthing: p.falseNorthing)))
    }
}

extension RtcmTransformState {
    /// 參數組的短代碼(8 碼十六進位)。廣播參數會隨使用者位置改變(VRS 依位置產生 1021/1023/1025),
    /// 同一個參考系統名稱底下可能是不同組參數;記錄點時一起存下,事後才分得出是哪一組。
    /// 用固定的 FNV-1a(Swift `Hasher` 每次執行的種子不同,不能存檔)。
    public var fingerprint: String {
        var values: [Double] = [Double(helmert.transformIndicator), Double(helmert.heightIndicator),
                                helmert.dXm, helmert.dYm, helmert.dZm, helmert.rXRad, helmert.rYRad, helmert.rZRad, helmert.scalePpm]
        if let p = projection {
            values += [Double(p.projectionType), p.latitudeOfOriginDeg, p.longitudeOfOriginDeg, p.scaleFactor, p.falseEasting, p.falseNorthing]
        }
        if let g = grid {
            values += [g.originLatDeg, g.originLonDeg, g.deltaNsDeg, g.deltaEwDeg, g.meanLatDeg, g.meanLonDeg, g.meanHeightM]
            values += g.residualPts.flatMap { [$0.dLatDeg, $0.dLonDeg, $0.dHeightM] }
        }
        var hash: UInt32 = 2_166_136_261
        func mix(_ bytes: some Sequence<UInt8>) { for b in bytes { hash = (hash ^ UInt32(b)) &* 16_777_619 } }
        mix(helmert.sourceName.utf8)
        mix(helmert.targetName.utf8)
        for v in values { withUnsafeBytes(of: v.bitPattern.littleEndian) { mix($0) } }
        return String(format: "%08X", hash)
    }

    /// `ll` 是否在 1023 殘差網格(4×4 點)涵蓋範圍內;沒有網格時視為涵蓋(只用七參數,不受位置限制)。
    /// 網格外的內插會變成外插,誤差無上限,要等 caster 依新位置送新網格。
    public func gridCovers(_ ll: LatLon) -> Bool {
        guard let g = grid, g.deltaEwDeg > 0, g.deltaNsDeg > 0 else { return true }
        let dx = (ll.lonDeg - g.originLonDeg) / g.deltaEwDeg
        let dy = (ll.latDeg - g.originLatDeg) / g.deltaNsDeg
        return abs(dx) <= 1.5 && abs(dy) <= 1.5
    }
}
