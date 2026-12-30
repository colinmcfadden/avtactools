import CoreDocuments
import CoreFormats
import CoreModel
import CoreSync
import CoreTesting
import Foundation
import Testing

@MainActor
func pointsRig() -> (sync: SyncRepository, points: PointsWorkspace, views: InMemoryPointViewStore) {
    let ids = CountingIds()
    let sync = SyncRepository(store: ObservedSyncStore(InMemorySyncStore()), ids: ids, clock: { "2026-11-26T12:00:00Z" })
    let views = InMemoryPointViewStore()
    return (sync, PointsWorkspace(repository: PointSetRepository(sync: sync, newId: { ids.newUuid() }), views: views), views)
}

/// The local points (Android's `LocalPointsTest`, `PointsViewModelTest`; the web's `customPoints.test.js`).
@MainActor
@Suite struct PointsWorkspaceTests {
    let parsed = LocalPointSet(
        name: "X",
        points: [
            LocalPoint(name: "HAWK", description: "", group: "A", icon: "", elevationFt: 1200, lat: 34.5, lon: -84.2),
            LocalPoint(name: "EAGLE", description: "", group: "A", icon: "", elevationFt: nil, lat: 34.6, lon: -84.3),
        ])

    @Test func pointsBroughtInToTheLibraryAreSavedAndDrawnInAColourOfTheirOwn() async throws {
        let r = pointsRig()
        let made = try #require(await r.points.bringIn(parsed, name: " ridge ", toLibrary: true))
        #expect(made.name == "RIDGE")
        #expect(try await r.sync.record(.pointSet, made.id)?.name == "RIDGE")
        let second = try #require(await r.points.bringIn(parsed, name: "VALLEY", toLibrary: true))
        let sets = r.points.sets
        #expect(sets.count == 2)
        #expect(sets[0].color != sets[1].color)
        // Each keeps its colour for good, kept on the device.
        #expect(r.views.kept[made.id]?.color == sets[0].color)
        r.points.toggleShown(second.id)
        #expect(r.points.sets.first { $0.id == second.id }?.shown == false)
        // A name typed on a route point finds them, a hidden set's too.
        #expect(r.points.names.match(".eagle").at == LatLon(lat: 34.6, lon: -84.3))
    }

    @Test func aSessionsSetIsNeverSavedUntilAskedAndGoesAtSignOut() async throws {
        let r = pointsRig()
        let made = try #require(await r.points.bringIn(parsed, name: "TEMP", toLibrary: false))
        #expect(try await r.sync.records(.pointSet).isEmpty)
        #expect(r.points.sets.first?.session == true)
        await r.points.saveToLibrary(made.id)
        #expect(try await r.sync.record(.pointSet, made.id) != nil)
        #expect(r.points.sessionSets.isEmpty)
        _ = await r.points.bringIn(parsed, name: "ANOTHER", toLibrary: false)
        r.points.signedOut()
        #expect(r.points.sets.isEmpty)
    }

    @Test func aPointMadeByHandGoesIntoANewSetAndIsHeld() async throws {
        let r = pointsRig()
        var draft = LocalPointDraft(name: "", position: "nowhere", elevation: "lots")
        let problems = await r.points.addPoint(draft, to: nil)
        #expect(problems?.words[.name] == "Give the point a name.")
        #expect(problems?.words[.position] != nil)
        #expect(problems?.words[.elevation] != nil)
        draft = LocalPointDraft(name: "hawk", position: "34.5, -84.2", elevation: "")
        #expect(await r.points.addPoint(draft, to: nil) == nil)
        let set = try #require(r.points.library.first)
        #expect(set.name == "CUSTOM POINTS")
        #expect(set.points.first?.name == "HAWK")
        #expect(set.points.first?.elevationFt == nil)
        #expect(set.points.first?.group == "Default")
        #expect(r.points.held?.setId == set.id)
        // The last point taken out takes the set with it: the server keeps none empty.
        await r.points.deletePoint(try #require(r.points.held))
        #expect(r.points.library.isEmpty)
        #expect(try await r.sync.records(.pointSet).isEmpty)
    }

    @Test func aSetGoesOutAsGpx() async throws {
        let r = pointsRig()
        let made = try #require(await r.points.bringIn(parsed, name: "RIDGE", toLibrary: true))
        let file = try #require(r.points.gpx(made.id))
        #expect(file.fileName == "RIDGE.gpx")
        // What goes out comes back in as the same points.
        guard case .points(let back) = ImportDetect.detect(fileName: file.fileName, bytes: file.bytes).found else {
            Issue.record("read back")
            return
        }
        #expect(back.points.map(\.name) == ["HAWK", "EAGLE"])
        #expect(back.points.first?.elevationFt.map { ($0 - 1200).magnitude < 0.1 } == true)
    }
}

/// The review every file brought in goes through.
@MainActor
@Suite struct ImportQueueTests {
    @Test func nothingIsBroughtInUntilImportAndEachGoesWhereTheReviewSays() async throws {
        let q = ImportQueue()
        var brought: [String] = []
        q.bringPoints = { set, name, library in
            brought.append("points \(name) \(library)")
            return true
        }
        q.bringMission = { name, _ in
            brought.append("mission \(name)")
            return true
        }
        await q.add([
            (name: "pts.lps", bytes: try Fixtures.bytes("sqlite/local-points.lps")),
            (name: "m.msnx", bytes: try Fixtures.bytes("msnx/sketch-two-routes.msnx")),
            (name: "t.ths", bytes: try Fixtures.bytes("sqlite/threats.ths")),
        ])
        #expect(q.waiting.count == 3)
        #expect(q.importable == 2)
        #expect(brought.isEmpty)
        // Threats are said to arrive later, not offered.
        #expect(q.waiting[2].detected.error?.contains("turned off for this account") == true)
        let points = q.waiting[0]
        #expect(points.places == [.library, .session])
        q.setDestination(points.id, .session)
        q.rename(points.id, "RIDGE")
        await q.run()
        #expect(brought == ["points RIDGE false", "mission m.msnx"])
        #expect(!q.isOpen)
        #expect(q.takeOutcomes().count == 2)
    }

    @Test func tooManyOrTooLargeAreLeftOutAndSaidSo() async {
        let q = ImportQueue()
        await q.add(Array(repeating: (name: "x.txt", bytes: Data("x".utf8)), count: 7))
        #expect(q.waiting.count == ImportQueue.maxFiles)
        #expect(q.refusedNote?.hasPrefix("2 files were left out") == true)
        q.cancel()
        #expect(!q.isOpen)
    }
}
