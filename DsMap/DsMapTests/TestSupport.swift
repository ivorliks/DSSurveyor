import CoordSys
import Foundation
import Gnss
import XCTest
@testable import DsMap

let testOrigin = LatLon(lonDeg: 121.5170, latDeg: 25.0478)

/// 以 TWD97 平面公尺偏移量從 `testOrigin` 推算一個 WGS84 點。
func offsetMeters(_ dx: Double, _ dy: Double) -> LatLon {
    let b = Twd97.fromWgs84(testOrigin)
    return Twd97.toWgs84(ProjectedPoint(x: b.x + dx, y: b.y + dy))
}

func knownPoint(_ name: String, _ p: LatLon) -> KnownPoint { KnownPoint(name: name, position: p, source: "test") }

func makeFix(_ p: LatLon, quality: Int = 4, ts: Int64 = 1_700_000_000_000) -> GnssFix {
    GnssFix(position: p, fixQuality: quality, satelliteCount: 12, hdop: 0.8, timestampMillis: ts)
}

/// 隔離的設定(不動到使用者真正的 UserDefaults)。
@MainActor func makeSettings() -> AppSettings {
    AppSettings(defaults: UserDefaults(suiteName: "dsmap-test-\(UUID().uuidString)")!)
}

func tempFile(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-test-\(UUID().uuidString)-\(name)")
}

extension XCTestCase {
    /// 反覆執行 `tick`(例如每 20 ms 送一筆定位)直到 `condition` 成立或逾時。
    @MainActor
    func pump(timeout: TimeInterval = 5, tick: () -> Void = {}, until condition: () -> Bool,
              file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("逾時:條件未成立", file: file, line: line); return }
            tick()
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
