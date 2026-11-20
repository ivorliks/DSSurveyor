import Foundation
import NetworkExtension
import Observation

/// 從 App 內連上接收機的 Wi-Fi 熱點(NEHotspotConfiguration)。
///
/// iOS 不允許一般 App 掃描附近的 Wi-Fi,只能指定名稱(或名稱開頭)請系統去連;第一次連某個熱點時系統會問使用者是否允許。
/// 連上後 iOS 會記住這個熱點(`joinOnce = false`),密碼存在鑰匙圈,下次一鍵連線。
@MainActor
@Observable
final class WifiHotspotJoiner {
    enum State: Equatable {
        case idle
        case joining(String)
        case joined(String)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// 目前 iPhone 連著的 Wi-Fi 名稱;只有這個 App 設定過的熱點讀得到,其他為 nil。
    private(set) var currentSSID: String?

    func refreshCurrent() async {
        currentSSID = await NEHotspotNetwork.fetchCurrent()?.ssid
    }

    /// 連上熱點;`isPrefix` 時連名稱以 `name` 開頭的熱點(例如 "S880")。成功回傳實際連上的名稱。
    func join(_ name: String, isPrefix: Bool, passphrase: String) async -> String? {
        let config: NEHotspotConfiguration
        switch (isPrefix, passphrase.isEmpty) {
        case (true, true): config = NEHotspotConfiguration(ssidPrefix: name)
        case (true, false): config = NEHotspotConfiguration(ssidPrefix: name, passphrase: passphrase, isWEP: false)
        case (false, true): config = NEHotspotConfiguration(ssid: name)
        case (false, false): config = NEHotspotConfiguration(ssid: name, passphrase: passphrase, isWEP: false)
        }
        config.joinOnce = false
        state = .joining(name)
        dlog("WIFI", "連熱點 \(isPrefix ? "開頭 " : "")\(name)")
        do {
            try await NEHotspotConfigurationManager.shared.apply(config)
        } catch let e as NSError where e.domain == NEHotspotConfigurationErrorDomain
            && e.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
            // 已經連著
        } catch let e as NSError where e.domain == NEHotspotConfigurationErrorDomain
            && e.code == NEHotspotConfigurationError.userDenied.rawValue {
            state = .failed(String(localized: "已取消"))
            return nil
        } catch {
            state = .failed(error.localizedDescription)
            return nil
        }
        // apply 成功不代表真的連上(附近沒有這個熱點時也可能不報錯),實際確認目前的 Wi-Fi
        for _ in 0..<12 {
            await refreshCurrent()
            if let ssid = currentSSID, isPrefix ? ssid.hasPrefix(name) : ssid == name {
                state = .joined(ssid)
                return ssid
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        state = .failed(String(localized: "找不到熱點「\(name)」,請確認接收機已開機、在附近,密碼是否正確"))
        return nil
    }
}
