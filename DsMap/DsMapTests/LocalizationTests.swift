import XCTest
@testable import DsMap

/// 字串目錄:原文為繁體中文,英文譯文放在 en.lproj。這裡直接指定英文 bundle 驗證,不受模擬器語言影響。
final class LocalizationTests: XCTestCase {
    private var en: Bundle!

    override func setUpWithError() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"), "App 必須含英文在地化")
        en = try XCTUnwrap(Bundle(path: path))
    }

    func testEnglishTranslationIsUsedAndPercentSignsSurvive() {
        XCTAssertEqual("Cancel", String(localized: "取消", bundle: en))
        // 純文字(無插值)含 % 不可被當成格式字串吃掉
        let s = String(localized: "縮放偏離 1 超過 0.1%(正常現場校正應非常接近 1)。請檢查已知座標與量測值是否對應到同一個點。", bundle: en)
        XCTAssertTrue(s.contains("more than 0.1% ("), s)
    }

    func testInterpolatedStringsKeepTheirArguments() {
        let n = 3
        XCTAssertEqual("Collecting… 2/3", String(localized: "收集中…第 \(2)/\(n) 筆", bundle: en))
        XCTAssertEqual("Stakeout: P1", String(localized: "放樣:\("P1")", bundle: en))
    }

    func testFormatStringsTranslateAndStillFormat() {
        let f = String(localized: "縮放 %.6f 偏離 1 超過 0.1%%,已知座標與量測值可能不是同一批點。", bundle: en)
        XCTAssertTrue(String(format: f, 3.276).hasPrefix("Scale 3.276000 differs from 1 by more than 0.1%."))
    }

    func testEveryEnglishValueKeepsTheFormatSpecifiersOfItsKey() throws {
        let path = try XCTUnwrap(en.path(forResource: "Localizable", ofType: "strings"))
        let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
        XCTAssertGreaterThan(table.count, 300)
        let spec = try NSRegularExpression(pattern: "%(?:\\d+\\$)?[-+ 0#]*\\d*(?:\\.\\d+)?(?:ll|l|h)?[@dfsu]|%%")
        func specs(_ s: String) -> [String] {
            spec.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }.sorted()
        }
        for (key, value) in table {
            XCTAssertEqual(specs(key), specs(value), "格式符不一致:\(key)")
        }
    }
}
