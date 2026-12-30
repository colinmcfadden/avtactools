import CoreMissionPacks

/// A clock a test moves by hand: what sleeps on it wakes only as `advance` passes its time, in order. The packs' clients, their fakes and
/// the editors all live on the main actor, so letting them run (`settle`) is letting every task there have its turn, with a moment of
/// real time between turns: waiting on an `AsyncStream` leaves the main actor and comes back.
@MainActor
public final class HandClock {
    private struct Sleeper {
        let id: Int
        let due: Int
        let wake: CheckedContinuation<Void, any Error>
    }

    public private(set) var now = 0
    private var sleepers: [Sleeper] = []
    private var next = 0

    public init() {}

    public var clock: PackClock { PackClock(sleep: { try await self.sleep($0) }, now: { MainActor.assumeIsolated { self.now } }) }

    /// Waits until the clock has passed `milliseconds` more; throws when cancelled, as a real sleep does.
    public func sleep(_ milliseconds: Int) async throws {
        next += 1
        let id = next
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    wake.resume(throwing: CancellationError())
                } else {
                    self.sleepers.append(Sleeper(id: id, due: now + milliseconds, wake: wake))
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard let at = self.sleepers.firstIndex(where: { $0.id == id }) else { return }
                self.sleepers.remove(at: at).wake.resume(throwing: CancellationError())
            }
        }
    }

    /// Everything that can run now does.
    public func settle() async {
        for _ in 0..<4 {
            for _ in 0..<50 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Moves the clock on, waking whatever is due on the way at its own time, and lets it run.
    public func advance(_ milliseconds: Int) async {
        await settle()
        let until = now + milliseconds
        while let first = sleepers.filter({ $0.due <= until }).min(by: { ($0.due, $0.id) < ($1.due, $1.id) }) {
            now = max(now, first.due)
            sleepers.removeAll { $0.id == first.id }
            first.wake.resume()
            await settle()
        }
        now = until
    }
}
