import Foundation
import Observation

/// Where a working set of record ids is kept between launches. The app keeps it in `UserDefaults`; a test in memory.
public protocol IdListStore: AnyObject {
    func load() -> [String]
    func save(_ ids: [String])
}

public final class InMemoryIdListStore: IdListStore {
    public var kept: [String]
    public init(_ kept: [String] = []) { self.kept = kept }
    public func load() -> [String] { kept }
    public func save(_ ids: [String]) { kept = ids }
}

/// The LZ/PZs the person has open now: the redesign's "this session" (Android's `OpenDiagrams`). One is on the map (the open
/// diagram); the rest are "also open", in the order they were opened. Kept on the device so it outlives a restart, and leaving it
/// deletes nothing. Record uuids only: a random id names no place, and one the signed-in account does not have is never found. A
/// mission pack's items are the pack's and are not kept here.
@MainActor
@Observable
public final class OpenDiagrams {
    /// Past this the oldest go first.
    public static let max = 20

    public private(set) var ids: [String]
    @ObservationIgnored private let store: IdListStore

    public init(store: IdListStore) {
        self.store = store
        ids = Self.clean(store.load())
    }

    /// `id` has been opened: it joins the end of the set, unless it is in it already (its place is kept).
    public func add(_ id: String) {
        guard Self.keepable(id), !ids.contains(id) else { return }
        set(Array((ids + [id]).suffix(Self.max)))
    }

    /// `id` is closed (or deleted): out of the set. The LZ/PZ itself is untouched.
    public func remove(_ id: String) {
        if ids.contains(id) { set(ids.filter { $0 != id }) }
    }

    private func set(_ new: [String]) {
        store.save(new)
        ids = new
    }

    /// A pack item's editor id (`pack:<pack>:<item>`) is the pack's, never kept here.
    static func keepable(_ id: String) -> Bool { !id.trimmingCharacters(in: .whitespaces).isEmpty && !id.hasPrefix("pack:") }

    static func clean(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return Array(ids.filter { keepable($0) && seen.insert($0).inserted }.suffix(max))
    }
}
