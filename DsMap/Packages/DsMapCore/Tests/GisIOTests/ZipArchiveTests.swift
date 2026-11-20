import XCTest
@testable import GisIO

final class ZipArchiveTests: XCTestCase {
    func testRoundTripPreservesNamesAndBytes() throws {
        let entries = [
            ZipArchive.Entry(name: "survey.csv", data: Data("Time,Name\r\n".utf8)),
            ZipArchive.Entry(name: "photos/照片_1.jpg", data: Data((0..<5000).map { UInt8($0 % 251) })),
            ZipArchive.Entry(name: "empty.txt", data: Data()),
        ]
        let zip = ZipArchive.create(entries)
        XCTAssertTrue(ZipArchive.isZip(zip))
        XCTAssertEqual(entries, try ZipArchive.entries(from: zip))
    }

    func testExtractWritesFilesIntoNestedDirectories() throws {
        let dir = try tempDir()
        let zip = ZipArchive.create([ZipArchive.Entry(name: "photos/a.jpg", data: Data([1, 2, 3]))])
        let written = try ZipArchive.extract(zip, to: dir)
        XCTAssertEqual(1, written.count)
        XCTAssertEqual(Data([1, 2, 3]), try Data(contentsOf: dir.appendingPathComponent("photos/a.jpg")))
    }

    func testZipSlipEntriesAreSkipped() throws {
        let root = try tempDir()
        let dest = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let zip = ZipArchive.create([
            ZipArchive.Entry(name: "../evil.txt", data: Data("x".utf8)),
            ZipArchive.Entry(name: "/abs.txt", data: Data("x".utf8)),
            ZipArchive.Entry(name: "ok.txt", data: Data("ok".utf8)),
        ])
        let written = try ZipArchive.extract(zip, to: dest)
        XCTAssertEqual(["ok.txt"], written.map(\.lastPathComponent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("evil.txt").path))
    }

    func testGarbageIsRejected() {
        XCTAssertThrowsError(try ZipArchive.entries(from: Data("not a zip file at all, definitely not".utf8)))
    }

    func testCrc32KnownValue() {
        XCTAssertEqual(0xCBF43926, ZipArchive.crc32(Data("123456789".utf8)))
    }

    #if os(macOS)
    /// 用系統 unzip 驗證我們寫出的 zip 是標準格式。
    func testCreatedZipIsValidForSystemUnzip() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("t.zip")
        try ZipArchive.create([ZipArchive.Entry(name: "a/b.txt", data: Data("hello".utf8))]).write(to: file)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-t", file.path]
        p.standardOutput = Pipe()
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(0, p.terminationStatus)
    }

    /// 讀取其他工具(系統 zip,使用 DEFLATE)建立的壓縮檔。
    func testReadsDeflateZipCreatedBySystemZip() throws {
        let dir = try tempDir()
        let src = dir.appendingPathComponent("data.csv")
        let text = String(repeating: "Time,Name,X,Y,Z\r\n2022-01-01,P1,121.5,25.0,10\r\n", count: 200)
        try text.write(to: src, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = dir
        p.arguments = ["-q", "out.zip", "data.csv"]
        try p.run(); p.waitUntilExit()
        let entries = try ZipArchive.entries(from: try Data(contentsOf: dir.appendingPathComponent("out.zip")))
        XCTAssertEqual(["data.csv"], entries.map(\.name))
        XCTAssertEqual(text, String(decoding: entries[0].data, as: UTF8.self))
    }
    #endif
}
