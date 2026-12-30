import CoreDocuments
import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreSync
import CoreSyncTesting
import Foundation
import Testing

/// Copies between the Library and a pack (Android's `LibraryToPackTest`, `PackRouteSetsTest`'s Library half and `LibraryPackKeeperTest`).
@MainActor
@Suite(.timeLimit(.minutes(2))) struct LibraryToPackTests {
    @MainActor
    final class Copies {
        var uploads = 0
        var onUpload: (() async -> Uploaded) = { Uploaded(ran: false) }
        var copied: [(pack: String, kind: String, record: String, item: String)] = []
    }

    private func copier(_ r: PackRig, _ c: Copies) -> LibraryToPack {
        LibraryToPack(
            records: r.sync, api: r.server, workspace: r.workspace,
            upload: { _ in
                c.uploads += 1
                return await c.onUpload()
            },
            copy: { pack, kind, record, item, _ in
                let again = c.copied.contains { $0.item == item }
                c.copied.append((pack, kind, record, item))
                return ("LZ HAWK", !again)
            })
    }

    @Test func aRecordTheServerHasNotHadIsUploadedFirstAndNeverCopiedOlder() async throws {
        let r = PackRig()
        let c = Copies()
        let copies = copier(r, c)
        let own = try #require(await r.lz.newAt(LatLon(lat: 35, lon: -85)))
        r.lz.session.edit("Name") { DiagramOps.setName($0, "HAWK") }
        // No way through: nothing is copied, and the open document was written all the same.
        c.onUpload = {
            var report = SyncReport()
            report.stopped = .offline
            return Uploaded(ran: true, report: report)
        }
        #expect(try await copies.copyIn("p-1", .lz, own.id, item: "i-1", user: 2) == .notUploaded(why: .offline, ran: true))
        #expect(try await r.sync.record(.lz, own.id)?.name == "HAWK")
        #expect(c.copied.isEmpty)
        // Another device changed it too: settled in the Library first.
        c.onUpload = {
            var report = SyncReport()
            report.conflicts = [Conflict(kind: .lz, original: own.id, copy: "x")]
            return Uploaded(ran: true, report: report)
        }
        #expect(try await copies.copyIn("p-1", .lz, own.id, item: "i-1", user: 2) == .conflicted)
        #expect(try await copies.copyIn("p-1", .lz, "nowhere", item: "i-1", user: 2) == .gone)
        #expect(c.copied.isEmpty)
    }

    @Test func aRouteSetsRoutesGoIntoOneThePackHasOnceEvenAfterALostAnswer() async throws {
        let r = PackRig()
        let c = Copies()
        let copies = copier(r, c)
        let own = try #require(await r.routes.newSet("mine"))
        r.routes.session.edit("Add") { set in
            var set = set
            set.routes =
                RoutePackKind().fromItem(
                    set.id, PackItemView(uuid: "", kind: "route", name: "", data: .object(PackRig.routeSet)), own: nil
                ).routes
            return set
        }
        try r.pack(PackRig.pack, [PackRig.create("rt-1", "route", "SERIAL 1", PackRig.routeSet)])
        let into = try #require(try await copies.setsOf(PackRig.pack, user: 2).first)
        #expect(into.routeCount == 2)
        r.server.loseAnswers = 1
        await #expect(throws: (any Error).self) { try await copies.addInto(PackRig.pack, own, into, user: 2) }
        #expect(try await copies.addInto(PackRig.pack, own, into, user: 2) == .added)
        let ids = r.server.data(PackRig.pack, "rt-1")!["routes"]!.arrayValue!.map { $0["id"]!.stringValue! }
        #expect(ids.count == 4 && Set(ids).count == 4)
        // Into the open pack it is an edit like any other.
        try await r.start()
        await r.openPack()
        #expect(try await copies.addInto(PackRig.pack, own, into, user: 2) == .added)
        await r.time.settle()
        #expect(r.server.data(PackRig.pack, "rt-1")!["routes"]!.arrayValue!.count == 6)
        // Gone from the pack: said, and nothing goes in.
        try await r.theirs(op(#"{"type": "item.delete", "item": "rt-1"}"#))
        #expect(try await copies.addInto(PackRig.pack, own, into, user: 2) == .setGone)
    }

    @Test func aVersionKeptIsARecordOfThePersonsOwnOnce() async throws {
        let store = InMemorySyncStore()
        let keeper = LibraryPackKeeper(store: store, clock: { "2026-12-30T12:00:00Z" })
        let version = KeptVersion(key: "p-1:lz-1:3", kind: "lz", name: "LZ HAWK (my edits)", data: .object(PackRig.hawk))
        let first = try await keeper.keep("p-1", [version])
        let again = try await keeper.keep("p-1", [version])
        #expect(first == again)
        let records = try await SyncRepository(store: store).records(.lz)
        #expect(records.map(\.name) == ["LZ HAWK (my edits)"] && records[0].dirty)
        #expect(try await SyncRepository(store: store).pending() == 1)
        let empty = KeptVersion(key: "p-1:ps-1:3", kind: "pointset", name: "P", data: .array(JSONArray()))
        #expect(try await SyncRepository(store: store).records(.pointSet).isEmpty)
        _ = try await keeper.keep("p-1", [empty])
        #expect(try await SyncRepository(store: store).records(.pointSet).isEmpty, "a set with no points is nothing to keep")
    }
}
