import CoreJS
import CoreModel
import CryptoKit
import Foundation

/// The threats a device is holding, and when they were last changed: what an account that saves nothing keeps between launches.
public struct ThreatPicture: Equatable, Sendable {
    public var savedAtMillis: Int64
    public var entries: [ThreatEntry]

    public init(savedAtMillis: Int64, entries: [ThreatEntry]) {
        self.savedAtMillis = savedAtMillis
        self.entries = entries
    }

    var bytes: Data {
        let tree = JSONTree.object(
            JSONObject([
                ("savedAtMillis", .number(Double(savedAtMillis))), ("entries", .array(entries.map { ModelJSON().encode($0) })),
            ]))
        return Data(tree.serialized.utf8)
    }

    init?(bytes: Data) {
        guard let text = String(data: bytes, encoding: .utf8), let object = (try? JSONTree.parse(text))?.objectValue,
            case .number(let at)? = object["savedAtMillis"], let list = object["entries"],
            let entries = try? ModelJSON(ignoreUnknownKeys: true).decodeList(ThreatEntry.self, from: list)
        else { return nil }
        self.init(savedAtMillis: Int64(at.value), entries: entries)
    }
}

/// Where the threat picture is kept for an account that cannot save threats (`threats` or `cloud_save` turned off). One sealed file on the
/// device, never backed up, never sent anywhere; `ThreatStore` decides what is in it, and wipes it at sign-out.
public protocol ThreatVault: AnyObject {
    /// What is kept, or nil for nothing, or for what cannot be read (which is then removed).
    func load() -> ThreatPicture?
    /// Replaces what is kept, whole.
    func save(_ picture: ThreatPicture) throws
    /// Removes everything kept. Best effort, and never throws.
    func wipe()
}

public final class InMemoryThreatVault: ThreatVault {
    public var kept: ThreatPicture?
    public var failing = false
    public init(_ kept: ThreatPicture? = nil) { self.kept = kept }
    public func load() -> ThreatPicture? { kept }
    public func save(_ picture: ThreatPicture) throws {
        if failing { throw CocoaError(.fileWriteOutOfSpace) }
        kept = picture
    }
    public func wipe() { kept = nil }
}

/// The file, sealed with AES-GCM under a key of its own (the app keeps it in the Keychain, for this device and while it is unlocked), as
/// Android's `EncryptedThreatVault` is under a Keystore key. Written whole through a temporary file and renamed, protected while the
/// device is locked, and kept out of backups. A file whose bytes do not open is removed and is no picture; one that cannot be read at all
/// now (the device is locked), or whose key cannot be, is left as it is.
public final class SealedThreatVault: ThreatVault {
    private let url: URL
    private let key: () -> SymmetricKey?

    public init(url: URL, key: @escaping () -> SymmetricKey?) {
        self.url = url
        self.key = key
    }

    public func load() -> ThreatPicture? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let sealed = try? Data(contentsOf: url), let key = key() else { return nil }
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
            let opened = try? AES.GCM.open(box, using: key), let picture = ThreatPicture(bytes: opened)
        else {
            wipe()
            return nil
        }
        return picture
    }

    public func save(_ picture: ThreatPicture) throws {
        guard let key = key(), let sealed = try AES.GCM.seal(picture.bytes, using: key).combined else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
            try sealed.write(to: url, options: [.atomic, .completeFileProtection])
        #else
            try sealed.write(to: url, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try? file.setResourceValues(values)
    }

    public func wipe() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { try? Data().write(to: url) }
    }
}
