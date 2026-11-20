import XCTest
@testable import DsMap

/// S599 鏡頭串流(port 6000)封包解析:分段到達、錯位重新同步、CRC 不符丟棄。
final class ReceiverCameraFrameParserTests: XCTestCase {
    private func packet(index: UInt32, jpeg: [UInt8], crc: UInt32? = nil) -> Data {
        var d = Data(ReceiverCameraFrameParser.magic)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        u32(0xFFFF_FFFF); u32(0xFFFF_FFFF)
        u32(UInt32(jpeg.count)); u32(index)
        d.append(contentsOf: jpeg)
        u32(crc ?? ReceiverCameraFrameParser.crc32(jpeg))
        return d
    }

    private let jpeg: [UInt8] = [0xFF, 0xD8, 0x01, 0x02, 0x03, 0xCC, 0x33, 0xDD, 0x44, 0xFF, 0xD9]

    func testCrcIsZlibPolynomialWithZeroInitAndNoFinalXor() {
        // zlib.crc32(b"123456789", 0xFFFFFFFF) ^ 0xFFFFFFFF
        XCTAssertEqual(0x2DFD_2D88, ReceiverCameraFrameParser.crc32(Array("123456789".utf8)))
        XCTAssertEqual(0, ReceiverCameraFrameParser.crc32([UInt8]()))
    }

    func testParsesFramesSplitAcrossChunks() {
        var parser = ReceiverCameraFrameParser()
        let stream = packet(index: 7, jpeg: jpeg) + packet(index: 8, jpeg: jpeg)
        var frames = [ReceiverCameraFrameParser.Frame]()
        for i in stride(from: 0, to: stream.count, by: 5) {
            frames += parser.append(stream.subdata(in: i..<min(i + 5, stream.count)))
        }
        XCTAssertEqual([7, 8], frames.map(\.index))
        XCTAssertEqual(Data(jpeg), frames.first?.jpeg)
    }

    func testResyncsAfterGarbageAndBadCrc() {
        var parser = ReceiverCameraFrameParser()
        let data = Data([0x00, 0xCC, 0x33]) + packet(index: 1, jpeg: jpeg, crc: 0xDEAD_BEEF) + packet(index: 2, jpeg: jpeg)
        XCTAssertEqual([2], parser.append(data).map(\.index))
        XCTAssertEqual(1, parser.crcFailures)
    }

    func testRejectsOversizedLength() {
        var parser = ReceiverCameraFrameParser()
        var bogus = Data(ReceiverCameraFrameParser.magic) + Data(repeating: 0xFF, count: 16)
        bogus.append(packet(index: 3, jpeg: jpeg))
        XCTAssertEqual([3], parser.append(bogus).map(\.index))
    }
}
