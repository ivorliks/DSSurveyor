import SwiftUI

/// Data Surpass 品牌色(與 App 圖示、功能圖示同一套):深灰底 + 橘色。
/// 橘色 #F39800 只用在深灰底上(對比 5:1);按鈕等白字底色用 AccentColor(較深的橘,白字對比 ≥ 3.5:1)。
enum Brand {
    static let orange = Color(red: 0xF3 / 255, green: 0x98 / 255, blue: 0x00 / 255)
    static let dark = Color(red: 0x3F / 255, green: 0x3A / 255, blue: 0x39 / 255)
}
