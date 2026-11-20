import XCTest
@testable import DsMap

/// DWG 轉換伺服器網址正規化。
final class DwgConverterClientTests: XCTestCase {
    func testAddsSchemeAndTrimsTrailingSlash() throws {
        let c = try XCTUnwrap(DwgConverterClient(urlString: " 192.168.68.87:5080/ ", apiKey: ""))
        XCTAssertEqual("http://192.168.68.87:5080", c.baseURL.absoluteString)
        XCTAssertNil(c.apiKey)
        XCTAssertEqual("https://dwg.example.com", DwgConverterClient(urlString: "https://dwg.example.com", apiKey: "k")?.baseURL.absoluteString)
        XCTAssertEqual("k", DwgConverterClient(urlString: "dwg.local", apiKey: "k")?.apiKey)
    }

    func testEmptyOrInvalidIsNil() {
        XCTAssertNil(DwgConverterClient(urlString: "   ", apiKey: ""))
        XCTAssertNil(DwgConverterClient(urlString: "http://", apiKey: ""))
    }
}
