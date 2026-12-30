/// Whose saved plans are on this device.
public enum Ownership: Sendable, Equatable {
    /// Nobody has signed in here yet, or the data was wiped.
    case unclaimed
    case yours
    /// Another account's. Signing in as someone else must not show them that account's plans, nor upload them under the new one;
    /// `unsyncedChanges` says how much would be lost by clearing them, so the person can be asked first.
    case someoneElses(unsyncedChanges: Int)
}

/// Keeps one account's plans on a device from leaking into another's (AGENTS.md §17, *The shell's rules*). Sign-out leaves the plans,
/// so a person who signs out and back in finds their work; this stops a *different* person who signs in on the device from finding it.
public protocol AccountScope: Sendable {
    func ownership(_ userId: Int) async throws -> Ownership
    /// Records `userId` as the owner. Only for data that is unclaimed or already theirs; wipe first otherwise.
    func claim(_ userId: Int) async throws
    /// Removes every saved plan, every queued change, the sync cursor and the claim. Irreversible.
    func wipe() async throws
}
