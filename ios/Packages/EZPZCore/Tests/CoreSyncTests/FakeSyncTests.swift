import CoreJS
import CoreSync
import CoreSyncTesting
import Testing

/// The shared scenarios against the in-memory server, with every device's records in memory.
struct FakeSyncScenarios {
    @Test(arguments: ScenarioBook.cases)
    func scenario(_ c: ScenarioCase) async throws { try await c.run(FakeEnv()) }
}
