import CoreDocuments
import CoreJS
import CoreModel
import CoreNetwork
import CoreSync
import CoreTesting
import Foundation
import Synchronization

/// A pause before a write that ends only when the test says: `release` lets every waiting one go.
final class ManualWait: Sendable {
    private let waiting = Mutex<[CheckedContinuation<Void, any Error>]>([])

    var wait: @Sendable (Duration) async throws -> Void {
        { [self] _ in try await withCheckedThrowingContinuation { c in waiting.withLock { $0.append(c) } } }
    }

    var count: Int { waiting.withLock { $0.count } }

    func release() {
        for c in waiting.withLock({ w in
            defer { w = [] }; return w
        }) { c.resume() }
    }
}

/// Lets the main actor run what is queued on it (the session's write, a service's task) until `done` or a few hundred turns.
@MainActor
func settle(_ done: () -> Bool = { false }) async {
    for _ in 0..<400 {
        if done() { return }
        await Task.yield()
    }
}

/// Fixed ids and times, so a document's JSON can be compared.
final class CountingIds: IdSource {
    let n = Mutex(0)
    func newUuid() -> String {
        n.withLock {
            $0 += 1; return "uuid-\($0)"
        }
    }
    func newKey() -> String {
        n.withLock {
            $0 += 1; return "key-\($0)"
        }
    }
}

func environment() -> DiagramNormalizer.Environment {
    let ids = CountingIds()
    return DiagramNormalizer.Environment(now: { "2026-11-25T12:00:00.000Z" }, newId: { ids.newUuid() })
}

/// A repository over a store in memory.
@MainActor
func rig() -> (store: ObservedSyncStore, sync: SyncRepository, repository: DiagramRepository) {
    let store = ObservedSyncStore(InMemorySyncStore())
    let sync = SyncRepository(store: store, ids: CountingIds(), clock: { "2026-11-25T12:00:00Z" })
    return (store, sync, DiagramRepository(sync: sync, env: environment()))
}

let target = DiagramTarget(lat: 34.6, lon: -84.2, mgrs: "16S GC 12345 67890")

/// A server body from the recorded answers (contracts/fixtures/network/responses.json), by name.
func recorded<T: ServerBody>(_ name: String, as _: T.Type) throws -> T {
    let file = try Fixtures.load("network/responses.json")
    let entry = file["responses"]!.arrayValue!.first { $0["name"]?.stringValue == name }!
    return try T.read(entry["body"]!)
}
