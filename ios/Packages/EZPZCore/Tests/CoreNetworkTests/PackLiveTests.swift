import CoreJS
import Foundation
import Network
import Synchronization
import Testing

@testable import CoreNetwork

/// The live service's end of one socket, over Network.framework's own WebSocket on this Mac: what the app sent, in order, and what is
/// said back.
private final class Service: Sendable {
    private struct State {
        var connection: NWConnection?
        var frames: [String] = []
        var closedWith: NWProtocolWebSocket.CloseCode?
        var upgrades = 0
    }

    private let listener: NWListener
    private let state = Mutex(State())
    var url: String { "ws://127.0.0.1:\(listener.port!.rawValue)/live" }
    var upgrades: Int { state.withLock { $0.upgrades } }

    init() async throws {
        let parameters = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        let ready = AsyncStream<Void>.makeStream()
        listener.stateUpdateHandler = { if case .ready = $0 { ready.continuation.finish() } }
        listener.newConnectionHandler = { [weak self] connection in
            self?.state.withLock {
                $0.connection = connection
                $0.upgrades += 1
            }
            connection.start(queue: .global())
            self?.read(connection)
        }
        listener.start(queue: .global())
        for await _ in ready.stream {}
    }

    deinit { listener.cancel() }

    private func read(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil else { return }
            let frame = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            self.state.withLock {
                if frame?.opcode == .close { $0.closedWith = frame?.closeCode }
                if frame?.opcode == .text, let data { $0.frames.append(String(decoding: data, as: UTF8.self)) }
            }
            if frame?.opcode != .close { self.read(connection) }
        }
    }

    private func send(_ data: Data?, _ frame: NWProtocolWebSocket.Metadata) {
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [frame])
        state.withLock { $0.connection }?.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    func say(_ texts: String...) { for text in texts { send(Data(text.utf8), .init(opcode: .text)) } }
    func say(binary: Data) { send(binary, .init(opcode: .binary)) }

    func close(_ code: UInt16, _ reason: String = "") {
        let frame = NWProtocolWebSocket.Metadata(opcode: .close)
        frame.closeCode = code < 4000 ? .protocolCode(.init(rawValue: code)!) : .privateCode(code)
        send(reason.isEmpty ? nil : Data(reason.utf8), frame)
    }

    /// The connection cut, with no close frame.
    func cut() { state.withLock { $0.connection }?.forceCancel() }

    /// The next frame the app sent, or nil when none comes in time.
    func next(_ seconds: Double = 5) async -> String? {
        let until = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < until {
            if let frame = state.withLock({ $0.frames.isEmpty ? nil : $0.frames.removeFirst() }) { return frame }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    func quiet() async -> Bool { await next(0.2) == nil }

    var closedNormally: Bool {
        get async {
            for _ in 0..<400 {
                if let code = state.withLock({ $0.closedWith }) { return code == .protocolCode(.normalClosure) }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }
    }
}

/// A mission pack's live stream against a stand-in for the live service (Android's PackLiveTest): what the app sends and in what order,
/// and what it makes of what the service says (docs/MISSION_PACKS.md §6), closes with, or fails to.
@Suite struct PackLiveTests {
    private static let pack = "6d1c2e8a-4b3f-4a51-9e07-2f8b1c5d7a90"
    private static let me = Recorded.user().id
    private static let welcome = #"{"type": "welcome", "pack": "\#(pack)", "head_seq": 7, "role": "editor", "status": "active"}"#
    private static func head(_ seq: String) -> String { #"{"type": "head", "pack": "\#(pack)", "seq": \#(seq)}"# }
    private static func hello(_ token: String) -> String { #"{"type":"hello","pack":"\#(pack)","token":"\#(token)"}"# }

    private func open(_ service: Service, _ rig: Rig) async throws -> any PackLiveConnection {
        try #require(await rig.client.openPackLive(service.url, pack: Self.pack, asUser: Self.me))
    }

    /// The whole stream, to its end, as words.
    private func all(_ live: any PackLiveConnection) async -> [String] {
        var out: [String] = []
        for await message in live.messages { out.append(Self.word(message)) }
        return out
    }

    private static func word(_ message: LiveMessage) -> String {
        switch message {
        case .welcome(let head): "welcome \(head)"
        case .event(let seq, let event): "event \(seq) \(event["summary"]?.stringValue ?? "-")"
        case .head(let seq): "head \(seq)"
        case .resync: "resync"
        case .presence(let people): "presence \(people.map { $0["name"]?.stringValue ?? "?" }.joined(separator: ","))"
        case .closed(let closed):
            "closed \(closed.code) \(closed.reason ?? "-") \(closed.packGone ? "gone" : closed.reconnect ? "again" : "stop")"
        }
    }

    @Test func theHelloIsTheFirstFrame() async throws {
        let service = try await Service()
        let live = try await open(service, Rig())
        #expect(await service.next() == Self.hello("access-1"))
        #expect(await service.quiet())
        live.close(1000)
        #expect(await all(live) == ["closed 1000 - again"])
        #expect(await service.closedNormally)
    }

    @Test func thereIsNoStreamForABadAddressOrPackOrAnotherAccount() async throws {
        let service = try await Service()
        let rig = Rig()
        for url in ["http://127.0.0.1/live", "https://example.com/live", "", "live", "ws://", "wss://"] {
            #expect(await rig.client.openPackLive(url, pack: Self.pack, asUser: Self.me) == nil, "\(url)")
        }
        for bad in ["..", "a/b", "", "has space", "\(Self.pack)/../teams"] {
            #expect(await rig.client.openPackLive(service.url, pack: bad, asUser: Self.me) == nil, "\(bad)")
        }
        #expect(await rig.client.openPackLive(service.url, pack: Self.pack, asUser: Self.me + 1) == nil)
        #expect(await Rig(session: nil).client.openPackLive(service.url, pack: Self.pack, asUser: Self.me) == nil)
        #expect(service.upgrades == 0)
    }

    @Test func everyMessageArrivesAndWhatCannotBeReadIsPassedOver() async throws {
        let service = try await Service()
        let live = try await open(service, Rig())
        _ = await service.next()
        #expect(!live.presence(nil))  // before the welcome
        // An event exactly as `GET …/events` gives it, recorded from the real server.
        let event = Recorded.body("events: a page")["events"]!.arrayValue!.elements[0]
        let pack = Self.pack
        service.say(
            Self.welcome, #"{"type": "event", "pack": "\#(pack)", "seq": 1, "event": \#(event.serialized)}"#, Self.head("9"),
            #"{"type": "resync", "pack": "\#(pack)"}"#,
            #"{"type": "presence", "pack": "\#(pack)", "people": [{"name": "Test Pilot"}, {"name": "Sam", "focus": null}, "nobody"]}"#,
            // Passed over: another pack's, none's, the notice its close frame repeats, a newer type, and what cannot be read.
            #"{"type": "event", "pack": "another-pack", "seq": 2, "event": {}}"#, #"{"type": "head", "seq": 2}"#,
            #"{"type": "closed", "reason": "forbidden"}"#, #"{"type": "typing", "pack": "\#(pack)", "who": "Sam"}"#, "not json", "[1, 2]",
            #"{"type": "event", "pack": "\#(pack)", "event": {}}"#, #"{"type": "event", "pack": "\#(pack)", "seq": "2", "event": {}}"#,
            #"{"type": "event", "pack": "\#(pack)", "seq": 2, "event": "an event"}"#, Self.head("2.5"),
            #"{"type": "welcome", "pack": "\#(pack)"}"#, #"{"type": "presence", "pack": "\#(pack)", "people": "everyone"}"#)
        service.say(binary: Data("binary".utf8))
        service.say(Self.head("10"))
        service.close(4404, "gone")
        #expect(
            await all(live) == [
                "welcome 7", "event 1 \(event["summary"]!.stringValue!)", "head 9", "resync", "presence Test Pilot,Sam", "head 10",
                "closed 4404 gone gone",
            ])
        #expect(!live.presence(nil))  // after the end
    }

    @Test(arguments: [
        (4401, "again"), (4403, "stop"), (4404, "gone"), (4410, "gone"), (4400, "stop"), (1001, "again"), (1011, "again"), (4500, "again"),
    ])
    func theServicesCloseCodeArrives(code: UInt16, then: String) async throws {
        let service = try await Service()
        let live = try await open(service, Rig())
        _ = await service.next()
        service.close(code)
        #expect(await all(live) == ["closed \(code) - \(then)"])
    }

    @Test func aConnectionCutOrNeverMadeEndsAs1006() async throws {
        let service = try await Service()
        let live = try await open(service, Rig())
        _ = await service.next()
        service.cut()
        #expect(await all(live) == ["closed 1006 - again"])
        let nobody = try #require(await Rig().client.openPackLive("ws://127.0.0.1:9/live", pack: Self.pack, asUser: Self.me))
        #expect(await all(nobody) == ["closed 1006 - again"])
    }

    @Test func presenceGoesOnlyAfterTheWelcomeAndNeverTooLong() async throws {
        let service = try await Service()
        let live = try await open(service, Rig())
        _ = await service.next()
        service.say(Self.welcome)
        for await _ in live.messages { break }
        func focus(_ item: String) -> JSONObject { JSONObject([("item", .string(item))]) }
        #expect(live.presence(focus("lz-1")))
        #expect(await service.next() == #"{"type":"presence","focus":{"item":"lz-1"}}"#)
        #expect(live.presence(nil))
        #expect(await service.next() == #"{"type":"presence","focus":null}"#)
        // 1,024 at most, measured as the service's Python writes it: every character outside ASCII a six-character escape.
        for (text, most) in [("x", 1013), ("é", 168), ("🚁", 84)] {
            #expect(live.presence(focus(String(repeating: text, count: most))))
            #expect(!live.presence(focus(String(repeating: text, count: most + 1))))
            #expect(await service.next() != nil)
        }
        live.close(1000)
    }

    @Test func aRefreshedTokenIsPassedOnOnce() async throws {
        let service = try await Service()
        let rig = Rig()
        let lapsed = Mutex(false)
        rig.transport.serve { request in
            if request.path == "/api/auth/refresh" {
                lapsed.withLock { $0 = false }
                return Rig.refreshed("access-2", "refresh-2")
            }
            return lapsed.withLock { $0 } ? Rig.json(401, #"{"msg": "Token has expired"}"#) : Recorded.response("pack: get")
        }
        let live = try await open(service, rig)
        #expect(await service.next() == Self.hello("access-1"))
        lapsed.withLock { $0 = true }
        _ = try await rig.client.packDocument(Self.pack, asUser: Self.me)
        #expect(await service.next() == #"{"type":"token","token":"access-2"}"#)
        #expect(await service.quiet())
        live.close(1000)
    }

    @Test(arguments: ["out", "ended", "someone else"]) func theStreamEndsWithItsAccount(how: String) async throws {
        let service = try await Service()
        let rig = Rig()
        let live = try await open(service, rig)
        #expect(await service.next() == Self.hello("access-1"))
        switch how {
        case "out":
            rig.transport.serve { _ in Recorded.response("logout") }
            await rig.client.logout()
        case "ended":  // signed out from another device: the refresh is refused
            rig.transport.serve {
                $0.path == "/api/auth/refresh"
                    ? Recorded.response("refresh: a spent token after the grace period") : Rig.json(401, #"{"msg": "Token has expired"}"#)
            }
            await #expect(throws: ApiError.self) { try await rig.client.packDocument(Self.pack, asUser: Self.me) }
        default:
            let login = Recorded.body("login: android").objectValue!
            let user = login["user"]!.objectValue!.setting("id", .number(Double(Self.me + 1)))
            let other = login.setting("access_token", .string("access-B")).setting("user", .object(user))
            rig.transport.serve { _ in Rig.json(200, JSONTree.object(other).serialized) }
            _ = try await rig.client.login(email: "someone.else@example.com", password: "a password")
        }
        #expect(await all(live) == ["closed 4401 signed_out stop"])
        #expect(await service.closedNormally)
        #expect(await service.quiet())  // their token never goes on it
    }

    @Test func aReaderTooFarBehindIsEnded() async throws {
        let service = try await Service()
        let live = try await open(service, Rig())
        _ = await service.next()
        for seq in 0..<1_100 { service.say(Self.head("\(seq)")) }
        #expect(await service.closedNormally)
        let heard = await all(live)
        #expect(heard.count == 1_002 && heard.last == "closed 1013 too_slow again")
    }
}
