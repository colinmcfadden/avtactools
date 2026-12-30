import CoreMissionPacks
import CoreMissionPacksTesting
import Testing

@MainActor @Suite struct PackScenarioTests {
    @Test(arguments: PackScenarioBook.all) func onTheFakeServer(_ scenario: PackScenario) async throws {
        try await scenario.run(FakePackEnv())
    }

    @Test(arguments: PackStoreContract.cases) func theStoreInMemory(_ rule: PackStoreContract.Case) async throws {
        try await rule.run(InMemoryPackStore())
    }
}
