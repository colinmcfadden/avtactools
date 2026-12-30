#if os(macOS)
    import CoreJS
    import CoreMissionPacks
    import CoreMissionPacksTesting
    import CoreNetwork
    import CoreTesting
    import Foundation
    import Testing

    /// The pack scenarios' world on the real server (`backend/tests/live_server.py`): every person a new account with Mission Packs
    /// ticked, every device its own signed-in client behind the connection the scenario controls. The owner adds people as the screens
    /// do, by an emailed invitation whose link is accepted. There is no live service here, so devices poll.
    @MainActor
    final class LivePackEnv: PackEnv {
        private let server: LiveServer
        private var accounts: [Int: ApiClient] = [:]

        init(_ server: LiveServer) { self.server = server }

        private func signedIn(_ email: String) async throws -> ApiClient {
            let client = ApiClient(
                base: server.base, transport: URLSessionTransport(), clientInfo: ClientInfo.ios(version: "0.1.0", build: 1)!,
                sessions: InMemorySessionStore())
            try await server.clearRateLimits()
            _ = try await client.login(email: email, password: LiveServer.password)
            return client
        }

        private func api(_ person: CoreMissionPacksTesting.PackPerson) -> ApiClient { accounts[person.user.id]! }

        func person(_ name: String) async throws -> CoreMissionPacksTesting.PackPerson {
            let letters = name.lowercased().filter(\.isLetter)
            let email = "\(letters)-\(UUID().uuidString.lowercased())@example.com"
            let id = try await server.makeAccount(email, features: ["mission_packs": true], name: name)
            accounts[id] = try await signedIn(email)
            return CoreMissionPacksTesting.PackPerson(user: PackUser(id: id, name: name), email: email)
        }

        func device(_ label: String, _ person: CoreMissionPacksTesting.PackPerson) async throws -> PackDevice {
            let network = Network()
            let api = ApiPackApi(try await signedIn(person.email))
            return PackDevice(
                label, person, api: DeviceApi(api, network), network: network, store: InMemoryPackStore(), timing: PackScenarioBook.timing)
        }

        func createPack(_ owner: CoreMissionPacksTesting.PackPerson, _ name: String) async throws -> String {
            try await api(owner).createPack(name: name).value.summary.uuid
        }

        func addMember(
            _ pack: String, _ owner: CoreMissionPacksTesting.PackPerson, _ member: CoreMissionPacksTesting.PackPerson, _ role: String
        ) async throws {
            try await server.clearRateLimits()
            _ = try await api(owner).inviteToPack(pack, email: member.email, role: role)
            _ = try await api(member).acceptInviteLink(try await server.emailed("pack_invite", to: member.email))
        }

        func setRole(
            _ pack: String, _ owner: CoreMissionPacksTesting.PackPerson, _ member: CoreMissionPacksTesting.PackPerson, _ role: String
        ) async throws {
            _ = try await api(owner).changePackMember(pack, user: member.user.id, role: role)
        }

        func removeMember(
            _ pack: String, _ owner: CoreMissionPacksTesting.PackPerson, _ member: CoreMissionPacksTesting.PackPerson
        ) async throws {
            _ = try await api(owner).removePackMember(pack, user: member.user.id)
        }

        func finish(_ pack: String, _ owner: CoreMissionPacksTesting.PackPerson) async throws { _ = try await api(owner).finishPack(pack) }

        func send(_ pack: String, _ by: CoreMissionPacksTesting.PackPerson, _ ops: [JSONObject]) async throws {
            let named = ops.map { JSONTree.object($0.setting("client_op_id", .string("env-\(UUID().uuidString.lowercased())"))) }
            _ = try await api(by).sendPackOps(pack, batch: JSONObject([("ops", .array(JSONArray(named)))]), asUser: by.user.id)
        }

        func log(_ pack: String, _ reader: CoreMissionPacksTesting.PackPerson) async throws -> [JSONObject] {
            var events: [JSONObject] = []
            var since = 0
            while true {
                let page = try await api(reader).packEventsDocument(
                    pack, since: since, limit: 500, background: false, asUser: reader.user.id)
                let got = (page["events"]?.arrayValue ?? JSONArray()).compactMap(\.objectValue)
                events += got
                guard let last = got.last, page["has_more"]?.boolValue == true else { return events }
                since = Int(last["seq"]!.numberValue!.value)
            }
        }

        func data(_ pack: String, _ reader: CoreMissionPacksTesting.PackPerson, _ item: String) async throws -> JSONTree? {
            do { return try await api(reader).packItem(pack, item).data } catch let e as ApiError where e.status == 404 { return nil }
        }

        func pageSize(_: Int) { Issue.record("The real server gives up to 500 events a page") }
        func limitItemSize(_: Int) { Issue.record("The real server's limit is 5 MB") }
    }

    /// Every pack scenario against the real Flask routes, but those that need what only the fake can be told.
    @MainActor
    @Suite(.enabled(if: LiveServer.available, "set EZPZ_LIVE_PYTHON to run the live-server tests"), .timeLimit(.minutes(3)))
    struct LivePackScenarios {
        nonisolated static let cases = PackScenarioBook.all.filter { !$0.fakeOnly }

        @Test(arguments: cases) func scenario(_ scenario: PackScenario) async throws {
            let server = try #require(try await LiveServers.shared.server(accessTokenSeconds: 3600))
            try await scenario.run(LivePackEnv(server))
        }
    }
#endif
