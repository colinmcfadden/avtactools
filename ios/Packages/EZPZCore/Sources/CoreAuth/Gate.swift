import CoreNetwork
import CoreSync
import Foundation
import Synchronization

/// What the app shows in place of its own screens, if anything stands in the way: Android's `Gate` (AGENTS.md §17, *The shell's rules*).
public enum Gate: Sendable, Equatable {
    /// The session has not been read yet.
    case starting
    /// The server no longer supports this version: it is below the minimum, or past every API major this build talks. Nothing else
    /// works until the app is updated.
    case updateRequired(minimum: String?)
    case signedOut(SignedOutReason, code: String?)
    /// Signed in, but not through the `.mil` / approval gate.
    case needsAffiliation(ApiUser)
    /// Signed in as someone other than the person whose plans are on this device. They are not shown nor uploaded under this account;
    /// the person chooses between clearing them (losing `unsyncedChanges` changes that never reached the server) and signing out.
    case dataBelongsToSomeoneElse(ApiUser, unsyncedChanges: Int)
    /// Everything is in order. `maintenance` is the server's notice: a banner, never a block, since planning is local. `tooOld` is that
    /// this version is below the minimum (or past the API) as last heard, with no config to say so: planning opens, nothing is sent,
    /// a banner says why. `serverBehind` is the same, but the update is the server's.
    case ready(ApiUser, maintenance: String?, tooOld: Bool = false, serverBehind: Bool = false)
}

/// Whether this app must send nothing now: below the server's minimum as last heard (the owner's decision, 2026-10-10), or the server
/// serves none of this build's API majors, whichever of the two is behind. What waits stays on the device.
public func holdsBack(_ version: String, minimum: String?, served: [Int]?, api: ApiSupport) -> Bool {
    isBelowMinimum(version, minimum) || api.standing(with: served) != .supported
}

/// Decides the gate from what is known. A missing `config` (no signal at launch) blocks nothing: an unreachable server must never lock
/// a crew out of planning. Order matters: an update first (an app the server no longer supports must not talk to it at all, even to sign
/// in); then who is signed in; then the gate; then whose plans are on the device.
public func gateFor(
    config: AppConfig?, auth: AuthState, ownership: Ownership?, version: String, remembered: String? = nil, rememberedApi: [Int]? = nil,
    api: ApiSupport
) -> Gate {
    let standing = api.standing(with: config?.servedApiMajors ?? rememberedApi)
    if let config, config.updateRequired(platform: "ios", version: version) || standing == .appTooOld {
        return .updateRequired(minimum: config.minAppVersion.ios)
    }
    switch auth {
    case .unknown: return .starting
    case .signedOut(let reason, let code): return .signedOut(reason, code: code)
    case .signedIn(let user):
        if !user.accessOk { return .needsAffiliation(user) }
        guard let ownership else { return .starting }
        if case .someoneElses(let changes) = ownership { return .dataBelongsToSomeoneElse(user, unsyncedChanges: changes) }
        return .ready(
            user, maintenance: maintenanceNotice(config), tooOld: isBelowMinimum(version, remembered) || standing == .appTooOld,
            serverBehind: standing == .serverTooOld)
    }
}

let defaultMaintenance = "The server is down for maintenance. Planning on this device still works."

/// The server's notice while it is in maintenance (its own words if it gave any), else none.
func maintenanceNotice(_ config: AppConfig?) -> String? {
    guard let maintenance = config?.maintenance, maintenance.active else { return nil }
    if let message = maintenance.message, !AuthValidation.isBlank(message) { return message }
    return defaultMaintenance
}

/// The oldest version the server last said it supports, and the API majors it last served, kept on the device: every look at the
/// config is remembered here first, and it is what the shell and a background sync go by, so a raised minimum one hears stops the other
/// at once and a launch with no signal obeys the last one heard. Android's `MinimumVersion`.
public protocol MinimumVersion: Sendable {
    var remembered: String? { get }
    var rememberedApi: [Int]? { get }
    func remember(_ minimum: String?, apiMajors: [Int]?)
}

/// The minimum in `UserDefaults`: it is the server's public config, nothing about the person.
public final class StoredMinimumVersion: MinimumVersion, @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = Mutex(())
    static let minimumKey = "minAppVersionIos"
    static let majorsKey = "apiMajorsServed"

    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var remembered: String? { lock.withLock { _ in defaults.string(forKey: Self.minimumKey) } }

    /// What was kept, or nil for nothing or anything this cannot read (which must hold nothing back).
    public var rememberedApi: [Int]? {
        lock.withLock { _ in
            guard let text = defaults.string(forKey: Self.majorsKey) else { return nil }
            let parts = text.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
            return parts.compactMap { $0 }
        }
    }

    public func remember(_ minimum: String?, apiMajors: [Int]?) {
        lock.withLock { _ in
            defaults.set(minimum, forKey: Self.minimumKey)
            defaults.set(apiMajors.map { $0.map(String.init).joined(separator: ",") }, forKey: Self.majorsKey)
        }
    }
}

public final class InMemoryMinimumVersion: MinimumVersion {
    private let state = Mutex<(String?, [Int]?)>((nil, nil))
    public init(_ minimum: String? = nil, apiMajors: [Int]? = nil) { state.withLock { $0 = (minimum, apiMajors) } }
    public var remembered: String? { state.withLock { $0.0 } }
    public var rememberedApi: [Int]? { state.withLock { $0.1 } }
    public func remember(_ minimum: String?, apiMajors: [Int]?) { state.withLock { $0 = (minimum, apiMajors) } }
}
