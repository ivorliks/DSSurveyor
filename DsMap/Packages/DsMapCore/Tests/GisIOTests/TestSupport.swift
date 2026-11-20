import Foundation
import XCTest

extension XCTestCase {
    func tempDir(_ label: String = "gisio") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// 把 Fixtures 底下的檔案複製到暫存目錄(讀取器需要真實檔案路徑與同目錄的 side-car 檔)。
    func copyFixtures(_ folder: String, base: String, extensions: [String]) throws -> URL {
        let dir = try tempDir()
        let src = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/\(folder)")
        for ext in extensions {
            let from = src.appendingPathComponent("\(base).\(ext)")
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            try FileManager.default.copyItem(at: from, to: dir.appendingPathComponent("\(base).\(ext)"))
        }
        return dir
    }
}
