import GisIO
import XCTest
@testable import DsMap

/// 需要選座標系統的檔案:重試讀的是 App 的副本,不依賴原檔(其他 App 資料夾的存取權、zip 解壓暫存在重試時都已失效)。
@MainActor
final class LayerImporterTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-importer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// TM2 範圍、沒有 INSUNITS 的 DXF:無法分辨 TWD97/TWD67,要使用者選
    private func tm2Dxf(named name: String) throws -> URL {
        let pairs: [(Int, Any)] = [
            (0, "SECTION"), (2, "ENTITIES"),
            (0, "LINE"), (8, "0"), (10, 217_000.0), (20, 2_670_000.0), (11, 217_010.0), (21, 2_670_000.0),
            (0, "ENDSEC"), (0, "EOF"),
        ]
        let url = root.appendingPathComponent(name)
        try Data(pairs.map { "\($0.0)\n\($0.1)\n" }.joined().utf8).write(to: url)
        return url
    }

    func testRetryReadsPendingCopyAfterSourceIsGone() async throws {
        let repo = LayerRepository(stateURL: root.appendingPathComponent("layers.json"), documentsRoot: root)
        let importer = LayerImporter(repository: repo)
        let source = try tm2Dxf(named: "Pending.dxf")

        let first = await importer.importItems([source])
        let pending = try XCTUnwrap(first.needsCrs.first)
        XCTAssertTrue(LayerImporter.isPending(pending), "等待中的候選指向副本")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.primary.path))
        XCTAssertEqual("Pending", pending.name)

        // 原檔讀不到了(模擬存取權結束、暫存被刪)
        try FileManager.default.removeItem(at: source)
        let second = await importer.retry(pending, crs: .twd97)
        XCTAssertEqual(1, second.imported.count, "\(second.failed)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.primary.deletingLastPathComponent().path), "重試後刪掉副本")

        if let record = repo.sources.first { try? FileManager.default.removeItem(at: PhotoStore.documents.appendingPathComponent(record.directory)) }
    }
}
