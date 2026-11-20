import Foundation

/// 已儲存的 NTRIP 設定(一列)。密碼不在這裡,依 `id` 存 Keychain。
struct NtripProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var host: String
    var port: Int
    var mountpoint: String
    var username: String

    var keychainAccount: String { "ntrip_profile_password_\(id.uuidString)" }
    var password: String {
        get { Keychain.get(keychainAccount) ?? "" }
        nonmutating set { Keychain.set(newValue, for: keychainAccount) }
    }
}
