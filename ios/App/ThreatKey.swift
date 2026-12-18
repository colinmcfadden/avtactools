import CryptoKit
import Foundation
import Security

/// The key of the sealed threat file (`SealedThreatVault`), made once and kept in the Keychain for this device while it is unlocked: it
/// never goes to iCloud or a backup, and a file copied off the device opens nowhere.
enum ThreatKey {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.ezpztac.threats",
            kSecAttrAccount as String: "key",
        ]
    }

    /// The key, made the first time; nil when the Keychain cannot be read or written now.
    static func read() -> SymmetricKey? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess: return (out as? Data).flatMap { $0.count == 32 ? SymmetricKey(data: $0) : nil }
        case errSecItemNotFound: return make()
        default: return nil
        }
    }

    private static func make() -> SymmetricKey? {
        let key = SymmetricKey(size: .bits256)
        let attributes: [String: Any] = [
            kSecValueData as String: key.withUnsafeBytes { Data($0) },
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemAdd(query.merging(attributes) { a, _ in a } as CFDictionary, nil)
        return status == errSecSuccess ? key : nil
    }
}
