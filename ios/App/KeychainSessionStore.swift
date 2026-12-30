import CoreNetwork
import Foundation
import Security

/// The session in the Keychain, this device only (`…AfterFirstUnlockThisDeviceOnly`: a sync the system starts while the phone is locked
/// can still read it, and it never goes to iCloud or another device's backup). One item holds the session or the note of an ended one,
/// never both, so ending a session is one write (Android's `EncryptedSessionStore`). What is kept is also held in memory, read from the
/// Keychain once: a Keychain that refuses a write (a build with no entitlement to it) then costs the next launch its session, never this
/// one's, where the first call after signing in would otherwise find nobody signed in.
actor KeychainSessionStore: SessionStore {
    private enum Kept: Codable {
        case session(StoredSession)
        case ended(EndedSession)
    }

    private let service: String
    private let account = "session"

    init(service: String = "app.ezpztac.session", defaults: UserDefaults = .standard) {
        self.service = service
        // The Keychain outlives the app's deletion, its preferences do not: a reinstall starts signed out, as Android's does.
        let installed = "ezpz.installed"
        if !defaults.bool(forKey: installed) {
            Self.delete(service: service, account: account)
            defaults.set(true, forKey: installed)
        }
    }

    private var held: Kept??

    private var current: Kept? {
        if case .some(let kept) = held { return kept }
        let kept = load()
        held = .some(kept)
        return kept
    }

    func read() -> StoredSession? { if case .session(let s) = current { s } else { nil } }
    func ended() -> EndedSession? { if case .ended(let e) = current { e } else { nil } }
    func write(_ session: StoredSession) { keep(.session(session)) }
    func end(_ ended: EndedSession) { keep(.ended(ended)) }
    func clear() {
        held = .some(nil)
        Self.delete(service: service, account: account)
    }

    private func keep(_ kept: Kept) {
        held = .some(kept)
        save(kept)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private func load() -> Kept? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        // Anything unreadable is no session: the person signs in again.
        return try? JSONDecoder().decode(Kept.self, from: data)
    }

    private func save(_ kept: Kept) {
        guard let data = try? JSONEncoder().encode(kept) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { a, _ in a } as CFDictionary, nil)
        }
    }

    private static func delete(service: String, account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
