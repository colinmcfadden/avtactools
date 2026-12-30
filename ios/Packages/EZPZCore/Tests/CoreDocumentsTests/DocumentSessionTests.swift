import CoreDocuments
import CoreJS
import CoreModel
import CoreSync
import CoreTesting
import Foundation
import Testing

/// What the open LZ/PZ does with edits (Android's `DiagramSessionTest`): written once still, undoable, never lost.
@MainActor
@Suite struct DocumentSessionTests {
    @Test func fiftyEditsAreOneWriteOnceStill() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "LZ/PZ 1")
        let wait = ManualWait()
        let session = DiagramSession.diagrams(r.repository, wait: wait.wait)
        #expect(try await session.open(created.id))
        let before = try await r.sync.record(.lz, created.id)!.localVersion
        for i in 0..<50 {
            session.edit("Rename") {
                var d = $0; d.name = "HAWK \(i)"; return d
            }
        }
        await settle { wait.count > 0 }
        #expect(try await r.sync.record(.lz, created.id)!.localVersion == before)  // nothing written while it is moving
        wait.release()
        await settle()
        let after = try await r.sync.record(.lz, created.id)!
        #expect(after.localVersion == before + 1)
        #expect(after.name == "HAWK 49")
    }

    @Test func undoAndRedoTakeAnEditBackAndForth() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        session.edit("Rename") {
            var d = $0; d.name = "B"; return d
        }
        session.edit("Rename") {
            var d = $0; d.name = "C"; return d
        }
        #expect(session.undoDepth == 2)
        #expect(session.undoLast() == "Rename")
        #expect(session.active?.name == "B")
        session.redoLast()
        #expect(session.active?.name == "C")
        session.edit("No change") { $0 }
        #expect(session.undoDepth == 2)
    }

    @Test func eachStepHasItsPlaceInTheOrderOfEverythingDone() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        session.edit("Rename") {
            var d = $0; d.name = "B"; return d
        }
        let first = try #require(session.undoTop)
        // A drag's later moves give its one step a later place: it is what was done last.
        session.edit("Move", coalesce: "drag", link: "moved") {
            var d = $0; d.name = "C"; return d
        }
        let dragged = try #require(session.undoTop)
        session.edit("Move", coalesce: "drag") {
            var d = $0; d.name = "D"; return d
        }
        let top = try #require(session.undoTop)
        #expect(first.seq < dragged.seq && dragged.seq < top.seq)
        #expect(top.label == "Move" && top.link == "moved")
        // Undone, it keeps its place and says when it was undone; made again, it is where it was.
        session.undoLast()
        let undone = try #require(session.redoTop)
        #expect(undone.seq == top.seq && (undone.undoneSeq ?? 0) > top.seq && undone.link == "moved")
        #expect(session.undoTop == first)
        session.redoLast()
        #expect(session.undoTop == top && session.redoTop == nil)
    }

    @Test func aDragIsOneStepAndOneBackToTheStartIsNone() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        for name in ["B", "C", "D"] {
            session.edit("Move", coalesce: "drag") {
                var d = $0; d.name = name; return d
            }
        }
        #expect(session.undoDepth == 1)
        session.edit("Move", coalesce: "drag") {
            var d = $0; d.name = "A"; return d
        }
        #expect(session.undoDepth == 0)
    }

    @Test func aQuietChangeIsInEveryStepSoUndoKeepsIt() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        session.edit("Rename") {
            var d = $0; d.name = "B"; return d
        }
        session.setQuietly {
            var d = $0; d.view.mapStyle = "topo"; return d
        }
        session.undoLast()
        #expect(session.active?.name == "A")
        #expect(session.active?.view.mapStyle == "topo")
    }

    @Test func retractTakesAModesStepsOutOfTheHistoryKeepingWhatCameBetween() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        session.edit("Place", coalesce: "mode") {
            var d = $0; d.mapData = d.mapData.setting("placed", .bool(true)); return d
        }
        session.edit("Rename") {
            var d = $0; d.name = "B"; return d
        }
        session.retract("mode") {
            var d = $0; d.mapData = d.mapData.removing("placed"); return d
        }
        #expect(session.active?.name == "B")
        #expect(session.active?.mapData["placed"] == nil)
        session.undoLast()
        #expect(session.active?.name == "A")
        #expect(session.active?.mapData["placed"] == nil)
        #expect(session.undoDepth == 0)
    }

    @Test func aRecordDeletedElsewhereKeepsTheWorkUnderANewId() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        try await r.sync.delete(.lz, created.id)
        session.edit("Rename") {
            var d = $0; d.name = "KEPT"; return d
        }
        try await session.flush()
        let kept = try #require(session.active)
        #expect(kept.id != created.id)
        #expect(try await r.sync.record(.lz, kept.id)?.name == "KEPT")
        session.undoLast()
        #expect(session.active?.id == kept.id)  // undo never goes back to the deleted identity
    }

    @Test func anUpdateForADiagramNotOpenGoesToItsRecord() async throws {
        let r = rig()
        let first = try await r.repository.create(target: target, name: "A")
        let second = try await r.repository.create(target: target, name: "B")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(second.id)
        #expect(
            try await session.update(first.id) {
                var d = $0; d.name = "ANALYSED"; return d
            })
        #expect(try await r.sync.record(.lz, first.id)?.name == "ANALYSED")
        #expect(session.active?.name == "B")
        #expect(try await session.update("gone") { $0 } == false)
    }

    @Test func aFailedSaveIsStillOwedAndCloseStillCloses() async throws {
        struct Refused: Error {}
        let session = DocumentSession<Diagram>(
            store: DocumentStore(
                open: { _ in DiagramNormalizer.fromTarget(.object(DiagramJson.encode(target)), id: "x", env: environment()) },
                save: { _ in throw Refused() }),
            idOf: { $0.id }, reidentify: { d, _ in d }, wait: ManualWait().wait)
        try await session.open("x")
        session.edit("Rename") {
            var d = $0; d.name = "B"; return d
        }
        await #expect(throws: Refused.self) { try await session.flush() }
        #expect(session.saveFailed)
        await #expect(throws: Refused.self) { try await session.close() }
        #expect(session.active == nil)
    }

    @Test func theFlightDataFollowsTheDoghousesInEveryVersion() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "A")
        let session = DiagramSession.diagrams(r.repository, wait: ManualWait().wait)
        try await session.open(created.id)
        // An analysis makes the standard doghouses, and the landing and takeoff headings follow them.
        try await session.update(created.id) {
            DiagramOps.afterAnalysis($0, .object(["detectedLZ": .array([.array([.number(34.6), .number(-84.2)])])]))
        }
        let analysed = try #require(session.active)
        #expect(!analysed.graphics.doghouses.isEmpty)
        #expect(analysed.flightData["landing_hdg"] != nil)
    }
}

@MainActor
@Suite struct DiagramRepositoryTests {
    /// The plan's check: an LZ/PZ saved by the web opens here unchanged, and one saved here is what the web's own serializer writes.
    @Test(arguments: try! Fixtures.load("workspace/diagram.json")["serialize"]!.arrayValue!.indices)
    func aDocumentTheWebSavedComesBackAsTheWebWouldSaveIt(_ index: Int) async throws {
        let fixture = try Fixtures.load("workspace/diagram.json")["serialize"]![index]!
        guard fixture["options"]?["includeTerrainData"]?.boolValue != true else { return }
        let r = rig()
        guard let saved = fixture["expected"]?.objectValue else { return }
        let record = try await r.sync.create(.lz, name: saved["name"]?.stringValue ?? "LZ", data: saved)
        let opened = try #require(try await r.repository.open(record.uuid))
        let written = DiagramJson.encode(DiagramNormalizer.serialize(opened))
        var expected = saved.setting("id", .string(record.uuid)).setting("name", .string(record.name))
        expected = expected.setting("dirty", .bool(false))
        #expect(JSONTree.object(written) == .object(expected))
    }

    @Test func aNewLzPzIsQueuedAndListed() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "LZ/PZ 1")
        let list = try await r.repository.summaries()
        #expect(list.map(\.uuid) == [created.id])
        #expect(list[0].sync == .pending)
        #expect(list[0].status == created.status)
        #expect(try await r.sync.pending() == 1)
    }

    @Test func aDuplicateHasEverythingUnderItsOwnIdentity() async throws {
        let r = rig()
        let created = try await r.repository.create(target: target, name: "HAWK")
        let copy = try #require(try await r.repository.duplicate(created.id, name: "HAWK 2"))
        let opened = try #require(try await r.repository.open(copy))
        #expect(opened.name == "HAWK 2")
        #expect(opened.target == created.target)
    }

    @Test func theFeedSaysWhichKindsChangedAndNotForReading() async throws {
        let r = rig()
        var changes = r.store.changes().makeAsyncIterator()
        _ = try await r.sync.records(.lz)
        _ = try await r.repository.create(target: target, name: "A")
        #expect(await changes.next() == [.lz])
    }
}
