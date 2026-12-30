/// One at a time, on the main actor: what Android's coroutine `Mutex` does for a session's open, close and save. A caller that finds
/// it held waits its turn, in order. Not re-entrant, as the `Mutex` is not.
@MainActor
public final class AsyncLock {
    private var held = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func run<T>(_ body: () async throws -> T) async rethrows -> T {
        if held {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            held = true
        }
        defer {
            if waiting.isEmpty { held = false } else { waiting.removeFirst().resume() }
        }
        return try await body()
    }
}
