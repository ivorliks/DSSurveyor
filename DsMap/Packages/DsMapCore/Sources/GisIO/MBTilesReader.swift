import Foundation
import SQLite3

/// MBTiles(SQLite)離線圖磚讀取。座標採 TMS(y 由南向北),與 XYZ/WMTS(y 由北向南)互轉:
/// `tile_row = 2^z - 1 - y`。僅讀取,不修改檔案。
public final class MBTilesReader {
    private var db: OpaquePointer?
    private let lock = NSLock()

    public let metadata: [String: String]

    /// 檔案不存在、非 SQLite、或缺少 `tiles` 資料表時回傳 nil。
    public init?(url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var handle: OpaquePointer?
        // FULLMUTEX:AppKit/MapKit 會從多執行緒同時要圖磚。
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            return nil
        }
        db = handle

        var check: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT 1 FROM tiles LIMIT 1", -1, &check, nil) == SQLITE_OK else {
            sqlite3_finalize(check)
            sqlite3_close(handle)
            return nil
        }
        sqlite3_finalize(check)

        var meta: [String: String] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, "SELECT name, value FROM metadata", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let n = sqlite3_column_text(stmt, 0), let v = sqlite3_column_text(stmt, 1) {
                    meta[String(cString: n)] = String(cString: v)
                }
            }
        }
        sqlite3_finalize(stmt)
        metadata = meta
    }

    deinit { sqlite3_close(db) }

    /// 讀取一張圖磚(XYZ 座標);沒有這張圖磚回傳 nil。
    public func tile(z: Int, x: Int, y: Int) -> Data? {
        guard z >= 0, z < 31, x >= 0, y >= 0 else { return nil }
        let row = (1 << z) - 1 - y
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(z))
        sqlite3_bind_int(stmt, 2, Int32(x))
        sqlite3_bind_int(stmt, 3, Int32(row))
        guard sqlite3_step(stmt) == SQLITE_ROW, let blob = sqlite3_column_blob(stmt, 0) else { return nil }
        return Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
    }

    public var name: String? { metadata["name"] }
    /// "png" / "jpg" / "pbf"(向量圖磚本 App 不支援)。
    public var format: String? { metadata["format"]?.lowercased() }
    public var isRasterFormat: Bool { ["png", "jpg", "jpeg", "webp"].contains(format ?? "png") }
    public var minZoom: Int? { metadata["minzoom"].flatMap { Int($0.trimmed) } }
    public var maxZoom: Int? { metadata["maxzoom"].flatMap { Int($0.trimmed) } }

    /// `center` 欄位:經度,緯度,縮放層級。
    public var center: (lon: Double, lat: Double, zoom: Int)? {
        guard let parts = metadata["center"]?.components(separatedBy: ","), parts.count >= 3,
              let lon = Double(parts[0].trimmed), let lat = Double(parts[1].trimmed), let z = Double(parts[2].trimmed) else { return nil }
        return (lon, lat, Int(z))
    }

    /// `bounds` 欄位:西,南,東,北。
    public var bounds: (west: Double, south: Double, east: Double, north: Double)? {
        guard let p = metadata["bounds"]?.components(separatedBy: ",").compactMap({ Double($0.trimmed) }), p.count == 4 else { return nil }
        return (p[0], p[1], p[2], p[3])
    }
}
