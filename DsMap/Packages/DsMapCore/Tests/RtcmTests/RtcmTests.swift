import XCTest
import CoordSys
@testable import Rtcm

/// 測試專用位元寫入器,`BitReader` 的逆操作。
final class BitWriter {
    var bytes: [UInt8]
    init(sizeBytes: Int) { bytes = [UInt8](repeating: 0, count: sizeBytes) }

    func putUnsigned(_ bitPos: Int, _ len: Int, _ value: Int64) {
        for i in 0..<len {
            let bit = bitPos + i
            let byteIndex = bit / 8
            let bitInByte = 7 - (bit % 8)
            if (value >> Int64(len - 1 - i)) & 1 == 1 { bytes[byteIndex] |= UInt8(1 << bitInByte) }
        }
    }

    func putSigned(_ bitPos: Int, _ len: Int, _ value: Int64) {
        putUnsigned(bitPos, len, value & ((1 << Int64(len)) - 1))
    }
}

final class BitReaderTests: XCTestCase {
    func testGetbituSpansByteBoundaries() {
        let bytes: [UInt8] = [0xF0, 0x0F]
        XCTAssertEqual(0, BitReader.getbitu(bytes, 4, 8))
        XCTAssertEqual(15, BitReader.getbitu(bytes, 0, 4))
        XCTAssertEqual(15, BitReader.getbitu(bytes, 12, 4))
    }

    func testGetbitsTwosComplement() {
        let w1 = BitWriter(sizeBytes: 4); w1.putSigned(0, 8, -1)
        XCTAssertEqual(-1, BitReader.getbits(w1.bytes, 0, 8))
        let w2 = BitWriter(sizeBytes: 4); w2.putSigned(0, 8, 127)
        XCTAssertEqual(127, BitReader.getbits(w2.bytes, 0, 8))
        let w3 = BitWriter(sizeBytes: 4); w3.putSigned(0, 8, -128)
        XCTAssertEqual(-128, BitReader.getbits(w3.bytes, 0, 8))
    }

    func testWriteThenReadRoundTrips() {
        let w = BitWriter(sizeBytes: 8)
        w.putUnsigned(3, 10, 777)
        w.putUnsigned(13, 23, 5_000_000)
        XCTAssertEqual(777, BitReader.getbitu(w.bytes, 3, 10))
        XCTAssertEqual(5_000_000, BitReader.getbitu(w.bytes, 13, 23))
    }
}

final class Crc24QTests: XCTestCase {
    private func framed() -> (payload: [UInt8], framed: [UInt8]) {
        let payload: [UInt8] = [0xD3, 0x00, 0x05, 1, 2, 3, 4, 5]
        let crc = Crc24Q.compute(payload, 0..<payload.count)
        return (payload, payload + [UInt8((crc >> 16) & 0xFF), UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF)])
    }

    func testCrcOfEmptyRangeIsZero() { XCTAssertEqual(0, Crc24Q.compute([], 0..<0)) }

    func testAppendedCrcVerifies() {
        let f = framed()
        XCTAssertTrue(Crc24Q.verify(f.framed, payloadRange: 0..<f.payload.count, crcOffset: f.payload.count))
    }

    func testCorruptedPayloadFailsVerify() {
        var f = framed()
        f.framed[4] = f.framed[4] &+ 1
        XCTAssertFalse(Crc24Q.verify(f.framed, payloadRange: 0..<f.payload.count, crcOffset: f.payload.count))
    }

    func testVerifyFailsWithoutTrailingCrc() {
        XCTAssertFalse(Crc24Q.verify([1, 2, 3], payloadRange: 0..<3, crcOffset: 3))
    }
}

final class Rtcm3FrameReaderTests: XCTestCase {
    private func buildFrame(type: Int, extraPayloadBytes: Int = 4) -> [UInt8] {
        let dataLength = 2 + extraPayloadBytes
        let w = BitWriter(sizeBytes: dataLength + 6)
        w.putUnsigned(0, 8, 0xD3)
        w.putUnsigned(14, 10, Int64(dataLength))
        w.putUnsigned(24, 12, Int64(type))
        for i in 0..<extraPayloadBytes { w.putUnsigned(36 + i * 8, 8, Int64(0x10 + i)) }
        let crc = Crc24Q.compute(w.bytes, 0..<(3 + dataLength))
        w.putUnsigned((3 + dataLength) * 8, 24, Int64(crc))
        return w.bytes
    }

    func testSingleCompleteFrame() {
        let frame = buildFrame(type: 1021)
        let r = Rtcm3FrameReader().feed(frame)
        XCTAssertEqual(1, r.count)
        XCTAssertEqual(1021, r[0].type)
        XCTAssertEqual(frame.count, r[0].frameBytes.count)
    }

    func testFrameSplitAcrossFeeds() {
        let frame = buildFrame(type: 1023, extraPayloadBytes: 10)
        let reader = Rtcm3FrameReader()
        let split = frame.count / 2
        XCTAssertTrue(reader.feed(Array(frame[0..<split])).isEmpty)
        let r = reader.feed(Array(frame[split...]))
        XCTAssertEqual(1, r.count)
        XCTAssertEqual(1023, r[0].type)
    }

    func testGarbageBeforeValidFrameIsSkipped() {
        let r = Rtcm3FrameReader().feed([0x00, 0xFF, 0xD3, 0x01] + buildFrame(type: 1021))
        XCTAssertEqual(1, r.count)
        XCTAssertEqual(1021, r[0].type)
    }

    func testTwoBackToBackFrames() {
        let r = Rtcm3FrameReader().feed(buildFrame(type: 1021) + buildFrame(type: 1023))
        XCTAssertEqual([1021, 1023], r.map(\.type))
    }

    func testCorruptedCrcNotEmitted() {
        var frame = buildFrame(type: 1021)
        frame[frame.count - 1] = frame[frame.count - 1] &+ 1
        XCTAssertTrue(Rtcm3FrameReader().feed(frame).isEmpty)
    }
}

final class Rtcm1021DecoderTests: XCTestCase {
    func testDecodesHelmertParametersAtExpectedBitOffsets() {
        let dataLength = 39
        let w = BitWriter(sizeBytes: dataLength + 6)
        w.putUnsigned(0, 8, 0xD3)
        w.putUnsigned(14, 10, Int64(dataLength))
        w.putUnsigned(24, 12, 1021)

        var i = 36
        w.putUnsigned(i, 5, 0); i += 5
        w.putUnsigned(i, 5, 0); i += 5
        i += 23
        w.putUnsigned(i, 4, 0); i += 4
        w.putUnsigned(i, 2, 1); i += 2
        i += 67

        w.putSigned(i, 23, Int64(1.234 / 0.001)); i += 23
        w.putSigned(i, 23, Int64(-2.345 / 0.001)); i += 23
        w.putSigned(i, 23, Int64(3.456 / 0.001)); i += 23
        w.putSigned(i, 32, Int64(0.1 * 3600 / 0.00002)); i += 32
        w.putSigned(i, 32, Int64(-0.2 * 3600 / 0.00002)); i += 32
        w.putSigned(i, 32, Int64(0.05 * 3600 / 0.00002)); i += 32
        w.putSigned(i, 25, Int64(12.5 / 0.00001))

        let crc = Crc24Q.compute(w.bytes, 0..<(3 + dataLength))
        w.putUnsigned(Int((3 + dataLength) * 8), 24, Int64(crc))

        let p = Rtcm1021Decoder.decode(RtcmFrame(type: 1021, frameBytes: w.bytes, dataLengthBytes: dataLength))
        XCTAssertEqual(0, p.transformIndicator)
        XCTAssertEqual(1, p.heightIndicator)
        XCTAssertEqual(1.234, p.dXm, accuracy: 1e-3)
        XCTAssertEqual(-2.345, p.dYm, accuracy: 1e-3)
        XCTAssertEqual(3.456, p.dZm, accuracy: 1e-3)
        XCTAssertEqual(0.1 * .pi / 180, p.rXRad, accuracy: 1e-6)
        XCTAssertEqual(-0.2 * .pi / 180, p.rYRad, accuracy: 1e-6)
        XCTAssertEqual(0.05 * .pi / 180, p.rZRad, accuracy: 1e-6)
        XCTAssertEqual(12.5, p.scalePpm, accuracy: 1e-5)
    }
}

final class Rtcm1023DecoderTests: XCTestCase {
    func testDecodesResidualGridAtExpectedBitOffsets() {
        let dataLength = 70
        let w = BitWriter(sizeBytes: dataLength + 6)
        w.putUnsigned(0, 8, 0xD3)
        w.putUnsigned(14, 10, Int64(dataLength))
        w.putUnsigned(24, 12, 1023)

        func r(_ v: Double) -> Int64 { Int64(v.rounded()) }
        var i = 44
        w.putUnsigned(i, 1, 1); i += 1
        w.putUnsigned(i, 1, 1); i += 1
        w.putSigned(i, 21, r(24.05 * 3600 / 0.5)); i += 21
        w.putSigned(i, 22, r(121.5 * 3600 / 0.5)); i += 22
        w.putUnsigned(i, 12, r(0.02 * 3600 / 0.5)); i += 12
        w.putUnsigned(i, 12, r(0.02 * 3600 / 0.5)); i += 12
        w.putSigned(i, 8, r(0.00002 * 3600 / 0.001)); i += 8
        w.putSigned(i, 8, r(-0.00001 * 3600 / 0.001)); i += 8
        w.putSigned(i, 15, r(5.5 / 0.01)); i += 15
        for j in 0..<16 {
            w.putSigned(i, 9, r(Double(j) * 1e-7 * 3600 / 0.00003)); i += 9
            w.putSigned(i, 9, r(Double(j) * 0.5e-7 * 3600 / 0.00003)); i += 9
            w.putSigned(i, 9, r(Double(j) * 0.01 / 0.001)); i += 9
        }
        w.putUnsigned(i, 2, 1); i += 2
        w.putUnsigned(i, 2, 2)

        let crc = Crc24Q.compute(w.bytes, 0..<(3 + dataLength))
        w.putUnsigned(Int((3 + dataLength) * 8), 24, Int64(crc))

        let g = Rtcm1023Decoder.decode(RtcmFrame(type: 1023, frameBytes: w.bytes, dataLengthBytes: dataLength))
        XCTAssertEqual(1, g.horizontalIndicator)
        XCTAssertEqual(1, g.verticalIndicator)
        XCTAssertEqual(24.05, g.originLatDeg, accuracy: 1e-4)
        XCTAssertEqual(121.5, g.originLonDeg, accuracy: 1e-4)
        XCTAssertEqual(0.02, g.deltaNsDeg, accuracy: 1e-4)
        XCTAssertEqual(0.02, g.deltaEwDeg, accuracy: 1e-4)
        XCTAssertEqual(0.00002, g.meanLatDeg, accuracy: 1e-7)
        XCTAssertEqual(-0.00001, g.meanLonDeg, accuracy: 1e-7)
        XCTAssertEqual(5.5, g.meanHeightM, accuracy: 1e-2)
        XCTAssertEqual(1, g.interpolationHorizontal)
        XCTAssertEqual(2, g.interpolationVertical)
        XCTAssertEqual(16, g.residualPts.count)
        for j in 0..<16 {
            XCTAssertEqual(Double(j) * 1e-7, g.residualPts[j].dLatDeg, accuracy: 1e-9)
            XCTAssertEqual(Double(j) * 0.5e-7, g.residualPts[j].dLonDeg, accuracy: 1e-9)
            XCTAssertEqual(Double(j) * 0.01, g.residualPts[j].dHeightM, accuracy: 1e-3)
        }
    }
}

final class DatumTransformCalculatorTests: XCTestCase {
    private let taipei = LatLon(121.5170, 25.0478, 20.0)
    private let identity = HelmertParams(transformIndicator: 0, heightIndicator: 0, dXm: 0, dYm: 0, dZm: 0, rXRad: 0, rYRad: 0, rZRad: 0, scalePpm: 0)

    func testIdentityProducesNearZeroDelta() {
        let d = DatumTransformCalculator.computeDelta(measured: taipei, helmert: identity)
        XCTAssertEqual(0, d.deltaLonDeg, accuracy: 1e-9)
        XCTAssertEqual(0, d.deltaLatDeg, accuracy: 1e-9)
        XCTAssertEqual(0, d.deltaHeightM, accuracy: 1e-6)
    }

    func testTranslationOnlyShiftsPosition() {
        var h = identity; h.dXm = 100
        XCTAssertGreaterThan(abs(DatumTransformCalculator.computeDelta(measured: taipei, helmert: h).deltaLonDeg), 1e-9)
    }

    func testFlatResidualGridAddsConstantCorrection() {
        let c = ResidualGridPoint(dLonDeg: 0.00001, dLatDeg: 0.00002, dHeightM: 0.05)
        let grid = ResidualGrid(horizontalIndicator: 1, verticalIndicator: 1, originLatDeg: taipei.latDeg, originLonDeg: taipei.lonDeg,
                                deltaNsDeg: 0.01, deltaEwDeg: 0.01, meanLatDeg: 0.0001, meanLonDeg: 0.0002, meanHeightM: 1.0,
                                residualPts: Array(repeating: c, count: 16), interpolationHorizontal: 0, interpolationVertical: 0)
        let d = DatumTransformCalculator.computeDelta(measured: taipei, helmert: identity, grid: grid)
        XCTAssertEqual(grid.meanLonDeg + c.dLonDeg, d.deltaLonDeg, accuracy: 1e-9)
        XCTAssertEqual(grid.meanLatDeg + c.dLatDeg, d.deltaLatDeg, accuracy: 1e-9)
        XCTAssertEqual(0, d.deltaHeightM, accuracy: 1e-9)
    }

    /// 期望值取自 Kotlin 版測試(獨立以 Python 算出),防止嚴密/線性兩個分支被誤合併。
    func testStrictHelmertDiffersFromLinear() {
        let piR = Double.pi / (180.0 * 3600.0)
        let strict = HelmertParams(transformIndicator: 1, heightIndicator: 0, dXm: 1, dYm: 2, dZm: 3,
                                   rXRad: 20 * piR, rYRad: -15 * piR, rZRad: 10 * piR, scalePpm: 5)
        var linear = strict; linear.transformIndicator = 0
        let s = DatumTransformCalculator.computeDelta(measured: taipei, helmert: strict)
        let l = DatumTransformCalculator.computeDelta(measured: taipei, helmert: linear)
        XCTAssertEqual(-0.005793112333179806, s.deltaLonDeg, accuracy: 1e-9)
        XCTAssertEqual(-0.0025498523642148996, s.deltaLatDeg, accuracy: 1e-6)
        XCTAssertEqual(33.481288243085146, s.deltaHeightM, accuracy: 1e-4)
        XCTAssertEqual(-0.005793400873557175, l.deltaLonDeg, accuracy: 1e-9)
        XCTAssertEqual(-0.0025497951739694713, l.deltaLatDeg, accuracy: 1e-6)
        XCTAssertEqual(33.51429340336472, l.deltaHeightM, accuracy: 1e-4)
        XCTAssertGreaterThan(abs(s.deltaHeightM - l.deltaHeightM), 0.01)
    }

    func testUnsupportedTransformIndicatorLeavesEcefUnchanged() {
        var h = identity; h.transformIndicator = 3; h.dXm = 999
        let d = DatumTransformCalculator.computeDelta(measured: taipei, helmert: h)
        XCTAssertEqual(0, d.deltaLonDeg, accuracy: 1e-9)
        XCTAssertEqual(0, d.deltaLatDeg, accuracy: 1e-9)
        XCTAssertEqual(0, d.deltaHeightM, accuracy: 1e-6)
    }

    func testResidualGridIgnoredWhenSpanNotPositive() {
        let grid = ResidualGrid(horizontalIndicator: 1, verticalIndicator: 1, originLatDeg: taipei.latDeg, originLonDeg: taipei.lonDeg,
                                deltaNsDeg: 0, deltaEwDeg: 0, meanLatDeg: 5, meanLonDeg: 5, meanHeightM: 5,
                                residualPts: Array(repeating: ResidualGridPoint(dLonDeg: 1, dLatDeg: 1, dHeightM: 1), count: 16),
                                interpolationHorizontal: 0, interpolationVertical: 0)
        let d = DatumTransformCalculator.computeDelta(measured: taipei, helmert: identity, grid: grid)
        XCTAssertEqual(0, d.deltaLonDeg, accuracy: 1e-9)
        XCTAssertEqual(0, d.deltaLatDeg, accuracy: 1e-9)
    }

    func testWesternHemisphereLongitudeIsNotOffsetBy360() {
        // atan2 修正:原版 atan(y/x) 在 x>0 時會多加 2π。
        let d = DatumTransformCalculator.computeDelta(measured: LatLon(-73.9, 40.7, 10), helmert: identity)
        XCTAssertEqual(0, d.deltaLonDeg, accuracy: 1e-9)
    }
}

final class RtcmTransformTrackerTests: XCTestCase {
    private func frame1021(dXm: Double) -> [UInt8] {
        let dataLength = 39
        let w = BitWriter(sizeBytes: dataLength + 6)
        w.putUnsigned(0, 8, 0xD3)
        w.putUnsigned(14, 10, Int64(dataLength))
        w.putUnsigned(24, 12, 1021)
        var i = 36 + 10 + 23
        w.putUnsigned(i, 4, 0); i += 4 // 線性七參數
        w.putUnsigned(i, 2, 0); i += 2
        i += 67
        w.putSigned(i, 23, Int64(dXm / 0.001))
        let crc = Crc24Q.compute(w.bytes, 0..<(3 + dataLength))
        w.putUnsigned((3 + dataLength) * 8, 24, Int64(crc))
        return w.bytes
    }

    func testNoCorrectionUntil1021Received() {
        XCTAssertNil(RtcmTransformTracker().correction(for: LatLon(121.5, 25.0, 10)))
    }

    func testFeedingA1021FrameInTwoChunksProducesCorrection() throws {
        let tracker = RtcmTransformTracker()
        let bytes = frame1021(dXm: 50)
        tracker.feed(Data(bytes[0..<20]))
        XCTAssertNil(tracker.state)
        tracker.feed(Data(bytes[20...]))
        let delta = try XCTUnwrap(tracker.correction(for: LatLon(121.5, 25.0, 10)))
        XCTAssertGreaterThan(abs(delta.deltaLonDeg), 1e-7)
    }

    /// 任意型別的最小合法 frame(12-bit 型別 + 4 byte 內容)。
    private func frame(type: Int) -> [UInt8] {
        let dataLength = 6
        let w = BitWriter(sizeBytes: dataLength + 6)
        w.putUnsigned(0, 8, 0xD3)
        w.putUnsigned(14, 10, Int64(dataLength))
        w.putUnsigned(24, 12, Int64(type))
        let crc = Crc24Q.compute(w.bytes, 0..<(3 + dataLength))
        w.putUnsigned((3 + dataLength) * 8, 24, Int64(crc))
        return w.bytes
    }

    func testMessageCountsTrackEveryFrameTypeIncludingOnesThatAreNotDecoded() {
        let tracker = RtcmTransformTracker()
        tracker.feed(Data(frame(type: 1005) + frame(type: 1077) + frame(type: 1077)))
        tracker.feed(Data(frame(type: 1077)))
        XCTAssertEqual([1005: 1, 1077: 3], tracker.messageCounts)
        XCTAssertNil(tracker.state, "沒有 1021 就沒有轉換參數")
    }

    func testResetClearsMessageCountsToo() {
        let tracker = RtcmTransformTracker()
        tracker.feed(Data(frame(type: 1005)))
        tracker.reset()
        XCTAssertTrue(tracker.messageCounts.isEmpty)
    }

    func testResetClearsState() {
        let tracker = RtcmTransformTracker()
        tracker.feed(Data(frame1021(dXm: 1)))
        XCTAssertNotNil(tracker.state)
        tracker.reset()
        XCTAssertNil(tracker.state)
    }
}

/// 1021 的座標系統名稱與橢球、1025 投影參數。以規格欄位組出測試訊息(還沒有真實 caster 的樣本)。
final class RtcmBroadcastSystemTests: XCTestCase {
    private func frame(type: Int, dataLength: Int, _ fill: (BitWriter, inout Int) -> Void) -> RtcmFrame {
        let w = BitWriter(sizeBytes: dataLength + 6)
        w.putUnsigned(0, 8, 0xD3)
        w.putUnsigned(14, 10, Int64(dataLength))
        w.putUnsigned(24, 12, Int64(type))
        var i = 36
        fill(w, &i)
        return RtcmFrame(type: type, frameBytes: w.bytes, dataLengthBytes: dataLength)
    }

    func testDecodes1021NamesAndEllipsoids() {
        let f = frame(type: 1021, dataLength: 70) { w, i in
            for name in ["ITRF2014", "TWD97"] {
                w.putUnsigned(i, 5, Int64(name.utf8.count)); i += 5
                for c in name.utf8 { w.putUnsigned(i, 8, Int64(c)); i += 8 }
            }
            i += 23 + 4 + 2 + 67 + 23 * 3 + 32 * 3 + 25
            w.putUnsigned(i, 24, 8_137_000); i += 24      // a = 6378137.000
            w.putUnsigned(i, 25, 6_752_314); i += 25      // b = 6356752.314
            w.putUnsigned(i, 24, 8_137_000); i += 24
            w.putUnsigned(i, 25, 6_752_314)
        }
        let p = Rtcm1021Decoder.decode(f)
        XCTAssertEqual("ITRF2014", p.sourceName)
        XCTAssertEqual("TWD97", p.targetName)
        XCTAssertEqual(6_378_137, p.targetEllipsoid?.a ?? 0, accuracy: 1e-6)
        XCTAssertEqual(6_356_752.314, p.targetEllipsoid?.b ?? 0, accuracy: 1e-6)
    }

    func testDecodes1025TransverseMercator() throws {
        let f = frame(type: 1025, dataLength: 25) { w, i in
            i += 8
            w.putUnsigned(i, 6, 1); i += 6
            w.putSigned(i, 34, 0); i += 34
            w.putSigned(i, 35, Int64((121.0 / 0.000000011).rounded())); i += 35
            w.putUnsigned(i, 30, 690_000_000); i += 30    // 993000 + 6900 ppm = 0.9999
            w.putUnsigned(i, 36, 250_000_000); i += 36
            w.putSigned(i, 35, 0)
        }
        let p = try XCTUnwrap(Rtcm1025Decoder.decode(f))
        XCTAssertTrue(p.isTransverseMercator)
        XCTAssertEqual(121, p.longitudeOfOriginDeg, accuracy: 1e-8)
        XCTAssertEqual(0.9999, p.scaleFactor, accuracy: 1e-12)
        XCTAssertEqual(250_000, p.falseEasting, accuracy: 1e-6)
        XCTAssertNil(Rtcm1025Decoder.decode(RtcmFrame(type: 1025, frameBytes: f.frameBytes, dataLengthBytes: 10)), "長度不足")
    }

    func testTrackerKeeps1025ReceivedBefore1021() throws {
        let t = RtcmTransformTracker()
        let p1025 = frame(type: 1025, dataLength: 25) { w, i in i += 8; w.putUnsigned(i, 6, 1) }
        let p1021 = frame(type: 1021, dataLength: 39) { _, _ in }
        for f in [p1025, p1021] {
            var bytes = f.frameBytes
            let crc = Crc24Q.compute(bytes, 0..<(3 + f.dataLengthBytes))
            bytes[3 + f.dataLengthBytes] = UInt8((crc >> 16) & 0xFF)
            bytes[4 + f.dataLengthBytes] = UInt8((crc >> 8) & 0xFF)
            bytes[5 + f.dataLengthBytes] = UInt8(crc & 0xFF)
            t.feed(Data(bytes))
        }
        XCTAssertEqual(1, t.state?.projection?.projectionType)
        XCTAssertEqual([1021: 1, 1025: 1], t.messageCounts)
    }

    // 廣播參數隨位置改變:參數組代碼要穩定且分得出不同組,1023 網格只涵蓋附近一小塊。
    private func state(dXm: Double, grid: ResidualGrid? = nil) -> RtcmTransformState {
        var h = HelmertParams(transformIndicator: 0, heightIndicator: 0, dXm: dXm, dYm: 0, dZm: 0, rXRad: 0, rYRad: 0, rZRad: 0, scalePpm: 0)
        h.targetName = "TWD97"
        return RtcmTransformState(helmert: h, grid: grid, projection: nil)
    }

    func testFingerprintIsStableAndDistinguishesParameterSets() {
        XCTAssertEqual(state(dXm: 1).fingerprint, state(dXm: 1).fingerprint)
        XCTAssertEqual(8, state(dXm: 1).fingerprint.count)
        XCTAssertNotEqual(state(dXm: 1).fingerprint, state(dXm: 1.001).fingerprint)
    }

    func testGridCoverage() {
        let c = ResidualGridPoint(dLonDeg: 0, dLatDeg: 0, dHeightM: 0)
        let grid = ResidualGrid(horizontalIndicator: 1, verticalIndicator: 1, originLatDeg: 24, originLonDeg: 121,
                                deltaNsDeg: 0.1, deltaEwDeg: 0.1, meanLatDeg: 0, meanLonDeg: 0, meanHeightM: 0,
                                residualPts: Array(repeating: c, count: 16), interpolationHorizontal: 0, interpolationVertical: 0)
        let s = state(dXm: 0, grid: grid)
        XCTAssertTrue(s.gridCovers(LatLon(lonDeg: 121.14, latDeg: 23.86, altM: 0)))
        XCTAssertFalse(s.gridCovers(LatLon(lonDeg: 121.16, latDeg: 24, altM: 0)))
        XCTAssertFalse(s.gridCovers(LatLon(lonDeg: 121, latDeg: 24.2, altM: 0)))
        XCTAssertTrue(state(dXm: 0).gridCovers(LatLon(lonDeg: 0, latDeg: 0, altM: 0)))
        XCTAssertNotEqual(s.fingerprint, state(dXm: 0).fingerprint)
    }

    func testBroadcastParamLogRowsMatchHeaderColumnCount() {
        let columns = BroadcastParamLog.header.split(separator: ",", omittingEmptySubsequences: false).count
        let pos = LatLon(lonDeg: 120.79, latDeg: 24.49, altM: 188)
        func count(_ row: String) -> Int { row.split(separator: ",", omittingEmptySubsequences: false).count }
        XCTAssertEqual(columns, count(BroadcastParamLog.row(event: .gga, utc: Date(), position: nil, fixQuality: nil, state: nil, messageCounts: [:])))
        var full = state(dXm: 1, grid: ResidualGrid(horizontalIndicator: 1, verticalIndicator: 1, originLatDeg: 24.5, originLonDeg: 120.8,
                                                    deltaNsDeg: 0.1, deltaEwDeg: 0.1, meanLatDeg: 0, meanLonDeg: 0, meanHeightM: 0,
                                                    residualPts: [], interpolationHorizontal: 0, interpolationVertical: 0))
        full.projection = RtcmProjection(projectionType: 1, latitudeOfOriginDeg: 0, longitudeOfOriginDeg: 121, scaleFactor: 0.9999,
                                         falseEasting: 250000, falseNorthing: 0)
        full.helmert.targetEllipsoid = (a: 6378137, b: 6356752.314)
        let row = BroadcastParamLog.row(event: .params, utc: Date(), position: pos, fixQuality: 4, state: full, messageCounts: [1021: 2, 1025: 1])
        XCTAssertEqual(columns, count(row))
        XCTAssertTrue(row.contains(",params,") && row.hasSuffix("1021x2 1025x1"))
        XCTAssertTrue(row.contains(full.fingerprint))
    }

    /// 國土測繪中心 e-GNSS GNSS_TWD97 實際播發的 1021 + 1023(2026-10-18 以苗栗位置回報 GGA 錄得)。
    /// 以 Cube-a 同一位置的 RTCM 轉換點(樣本 20260430_97 的 o2,NetConvertType 2)驗證:
    /// 修正後投影(Cube 用 k0 0.99999)N/E 差 2 mm 內;高程差 22 mm(Cube 只用 1023 平均值)。
    func testRealEGnssBroadcastReproducesCubeConvertedPoint() throws {
        func bytes(_ hex: String) -> Data {
            var d = Data(), i = hex.startIndex
            while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); d.append(UInt8(hex[i..<j], radix: 16)!); i = j }
            return d
        }
        let t = RtcmTransformTracker()
        t.feed(bytes("d300473fd63296a3a729a9ad9918191aae9d515d10e4dd7d20020138a294f0d4b21c203840000000000000000000000000000000000000000000000007c292833841d3e149419c20e800a98011"))
        t.feed(bytes("d300493ff00c561e46a29301e01e047907bf00812bc0001e73fe04edffc0a1c0202b040304efc020901000124702837540406f90060d168081a7503043b406088900a103101020a8003b5ec02c3b0d"))
        let s = try XCTUnwrap(t.state)
        XCTAssertEqual("e-GNSS[2025]", s.helmert.sourceName)
        XCTAssertEqual("TWD97_H", s.helmert.targetName)
        XCTAssertEqual(1, s.helmert.transformIndicator)
        XCTAssertEqual(1, s.helmert.heightIndicator)
        XCTAssertNil(s.projection, "e-GNSS 不播 1025")
        let g = try XCTUnwrap(s.grid)
        XCTAssertEqual(24.495833, g.originLatDeg, accuracy: 1e-6)
        XCTAssertEqual(120.7875, g.originLonDeg, accuracy: 1e-6)
        XCTAssertEqual(30.0 / 3600, g.deltaNsDeg, accuracy: 1e-9)

        let measured = LatLon(lonDeg: 120.79021710483333, latDeg: 24.49360408, altM: 188.5309)
        XCTAssertTrue(s.gridCovers(measured))
        let d = try XCTUnwrap(t.correction(for: measured))
        let corrected = LatLon(lonDeg: measured.lonDeg + d.deltaLonDeg, latDeg: measured.latDeg + d.deltaLatDeg, altM: measured.altM + d.deltaHeightM)
        var cube = CoordinateSystem.twd97
        cube.projection = .transverseMercator(TransverseMercator(centralMeridianDeg: 121, scaleFactor: 0.99999, falseEasting: 250_000))
        let p = try XCTUnwrap(cube.grid(from: corrected))
        XCTAssertEqual(2709950.418534471, p.n, accuracy: 0.005)
        XCTAssertEqual(228736.22031015664, p.e, accuracy: 0.005)
        // 高程:Cube 的正高差正好是 1023 平均值 19.830 m(沒加網格殘差);DSSurveyor 照 RTCM 規格再加雙線性內插的殘差(+0.022 m)。
        XCTAssertEqual(188.5309 - 19.830, 168.70080006929243, accuracy: 0.0001)
        XCTAssertEqual(168.70080006929243 - 0.0224, p.h, accuracy: 0.001)
        // 正式 TWD97 TM2(k0 0.9999)與 Cube 的差:北 243.9 m
        let official = try XCTUnwrap(CoordinateSystem.twd97.grid(from: corrected))
        XCTAssertEqual(243.9, 2709950.418534471 - official.n, accuracy: 0.1)
    }

    func testForwardedPayloadWithOrWithoutFrameDecodesTheSame() {
        let hex = "d300473fd63296a3a729a9ad9918191aae9d515d10e4dd7d20020138a294f0d4b21c203840000000000000000000000000000000000000000000000007c292833841d3e149419c20e800a98011"
        var frame = Data(), i = hex.startIndex
        while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); frame.append(UInt8(hex[i..<j], radix: 16)!); i = j }
        let full = RtcmTransformTracker(), bare = RtcmTransformTracker()
        full.feedForwarded(frame)
        bare.feedForwarded(frame.subdata(in: 3..<(frame.count - 3)))
        XCTAssertEqual("TWD97_H", full.state?.helmert.targetName)
        XCTAssertEqual(full.state, bare.state)
        XCTAssertEqual([1021: 1], bare.messageCounts)
    }
}
