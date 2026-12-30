import CoreJS
import CoreModel
import CoreSync
import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import CoreDocuments

/// A store whose writes can be made to fail, as a full disk's do.
final class FullDiskStore: SyncStore {
    let inner = InMemorySyncStore()
    let full = Mutex(false)
    func transaction<T: Sendable>(_ block: @Sendable (any SyncTransaction) throws -> T) async throws -> T {
        if full.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        return try await inner.transaction(block)
    }
}

/// A device's threats over one Library: `restart` is the app opened again on the same device.
@MainActor
final class ThreatRig {
    let disk = FullDiskStore()
    let sync: SyncRepository
    let ids = CountingIds()
    let vault: InMemoryThreatVault
    let openIds = InMemoryIdListStore()
    let pause = ManualWait()
    var store: ThreatStore

    init(vault: ThreatPicture? = nil) {
        let ids = ids
        sync = SyncRepository(store: disk, ids: ids, clock: { "2026-12-18T12:00:00Z" })
        self.vault = InMemoryThreatVault(vault)
        store = ThreatStore(
            vault: self.vault, library: ThreatSetRepository(sync: sync, newId: { ids.newUuid() }), open: OpenDiagrams(store: openIds),
            clock: { 1000 }, wait: pause.wait)
    }

    func restart() {
        let ids = ids
        store = ThreatStore(
            vault: vault, library: ThreatSetRepository(sync: sync, newId: { ids.newUuid() }), open: OpenDiagrams(store: openIds),
            clock: { 2000 }, wait: pause.wait)
    }

    func saved() async throws -> [LocalRecord] { try await sync.records(.threatSet) }
    func names(_ record: LocalRecord?) -> [String] {
        (record?.data["threats"]?.arrayValue?.elements ?? []).compactMap { $0.objectValue?["name"]?.stringValue }
    }

    /// The pause runs out, and what it waited for is written.
    func pauseEnds() async {
        await settle()
        pause.release()
        await settle()
    }
}

func sam(_ name: String = "SA-6", lat: Double = 34.5, lon: Double = -84.2) -> Threat {
    Threat(
        name: name, milstdId: Radars.defaultMilstdId, lat: lat, lon: lon, information: "", source: "SOF", radars: Radars.defaultPair())
}

/// Android's `ThreatStoreTest` and `ThreatStoreLibraryTest`.
@MainActor
@Suite struct ThreatStoreTests {
    @Test func aCommonSymbolIsKnownWhateverItsTrailingDashes() {
        // The presets are a character short of the fifteen AMPS writes and a new threat has.
        #expect(ThreatWords.symbol("SHGPEWMAI------") == ThreatWords.symbol("SHGPEWMAI-----"))
        #expect(ThreatWords.symbol("SHGPEWMAI------") != "Custom symbol")
        #expect(ThreatWords.symbol("SHAPMFF-------") == "Custom symbol")
    }

    @Test func theFirstThreatStartsASetThatSavesItselfAfterThePause() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        r.store.add(sam())
        #expect(r.store.sets.map(\.name) == ["THREATS"])
        #expect(r.store.sets[0].standing == .saving)
        #expect(try await r.saved().isEmpty)
        r.store.add(sam("SA-8"))
        await r.pauseEnds()
        let record = try #require(try await r.saved().first)
        #expect(r.names(record) == ["SA-6", "SA-8"])
        #expect(record.localVersion == 1)  // two changes in one pause are one write
        #expect(r.store.sets[0].standing == .saved)
        #expect(r.openIds.kept == [record.uuid])
    }

    @Test func aDraggedThreatIsWrittenOnceTheFingerLifts() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        let id = r.store.add(sam())
        await r.pauseEnds()
        r.store.previewMove(id, to: LatLon(lat: 35, lon: -85))
        #expect(r.store.entry(id)?.threat.lat == 35)
        await settle()
        #expect(r.pause.count == 0)
        r.store.settle()
        await r.pauseEnds()
        #expect(try await r.saved().first?.data["threats"]?.arrayValue?[0].objectValue?["lat"] == .number(35))
    }

    @Test func aSetEmptiedBeforeItWasSavedLeavesNothingInTheLibrary() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        let id = r.store.add(sam())
        r.store.remove(id)
        await r.pauseEnds()
        #expect(try await r.saved().isEmpty)
        // One emptied once saved is saved empty, and stays.
        let second = r.store.add(sam())
        await r.pauseEnds()
        r.store.remove(second)
        await r.pauseEnds()
        #expect(try await r.saved().count == 1)
        #expect(r.names(try await r.saved().first).isEmpty)
    }

    @Test func aChangeThatCannotBeWrittenIsKeptAndWrittenWithTheNextOne() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        r.store.add(sam())
        r.disk.full.withLock { $0 = true }
        await r.pauseEnds()
        let set = try #require(r.store.sets.first)
        #expect(set.standing == .notSaved)
        #expect(await r.store.close(set.id) == false)
        #expect(r.store.entries.count == 1)
        r.disk.full.withLock { $0 = false }
        r.store.add(sam("SA-8"))
        await r.pauseEnds()
        #expect(r.store.sets.first?.standing == .saved)
        #expect(r.names(try await r.saved().first) == ["SA-6", "SA-8"])
        #expect(await r.store.close(set.id))
        #expect(r.store.sets.isEmpty)
        #expect(try await r.saved().count == 1)
        #expect(r.openIds.kept.isEmpty)
    }

    @Test func theOpenSetsComeBackAfterARestartAndASignOut() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        let a = r.store.add(sam())
        r.store.addAsSet([sam("SA-2"), sam("SA-3")], name: "north ga")
        await r.store.flush()
        let before = r.store.entries
        r.restart()
        #expect(r.store.entries.isEmpty)
        await r.store.attach("1", saves: true)
        #expect(r.store.entries == before)
        #expect(r.store.entry(a) != nil)
        #expect(r.store.sets.map(\.name) == ["THREATS", "NORTH GA"])
        r.store.add(sam("LATE"))
        let wipes = r.store.wipes
        await r.store.signedOut()
        #expect(r.store.entries.isEmpty)
        #expect(r.store.wipes > wipes)
        #expect(try await r.saved().count == 2)
        // What waited as the person signed out was written, and a write already queued brings nothing back.
        r.pause.release()
        await settle()
        #expect(r.store.entries.isEmpty)
        await r.store.attach("1", saves: true)
        #expect(r.store.entries.map(\.threat.name) == ["SA-6", "SA-2", "SA-3", "LATE"])
    }

    @Test func anAccountThatCannotSaveKeepsThemOnTheDeviceAndLosesThemAtSignOut() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: false)
        let id = r.store.add(sam())
        #expect(r.store.sets.isEmpty)
        #expect(!r.store.saves)
        #expect(r.vault.kept?.entries.map(\.threat.name) == ["SA-6"])
        #expect(try await r.saved().isEmpty)
        // Its masks are held in memory only.
        r.store.setMask(id, JSONObject([("a", .bool(true))]))
        #expect(r.store.masks[id] != nil)
        r.restart()
        #expect(r.store.entries.count == 1)
        #expect(r.store.masks.isEmpty)
        // An empty picture is removed, not saved; and a vault that fails costs the session nothing.
        r.vault.failing = true
        r.store.add(sam("SA-8"))
        #expect(r.store.entries.count == 2)
        await r.store.signedOut()
        #expect(r.vault.kept == nil)
        #expect(r.store.entries.isEmpty)
    }

    @Test func aDevicesPictureBecomesOneSetOfTheAccountsThatCanSave() async throws {
        let picture = ThreatPicture(savedAtMillis: 5, entries: [ThreatEntry(id: "threat-1", threat: sam())])
        let r = ThreatRig(vault: picture)
        #expect(r.store.entries.count == 1)
        await r.store.attach("1", saves: true)
        #expect(r.vault.kept == nil)
        #expect(r.store.sets.map(\.name) == ["THREATS"])
        let uuid = try #require(try await r.saved().first?.uuid)
        // The app ended before the file was wiped: the same picture makes no second set.
        r.vault.kept = picture
        r.restart()
        await r.store.attach("1", saves: true)
        #expect(try await r.saved().map(\.uuid) == [uuid])
        #expect(r.store.entries.count == 1)
    }

    @Test func savingTurnedOffTakesTheSetsOffTheMapAndLeavesThemInTheLibrary() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        r.store.add(sam())
        await r.store.attach("1", saves: false)
        #expect(r.store.entries.isEmpty)
        #expect(try await r.saved().count == 1)
        #expect(r.vault.kept == nil)
    }

    @Test func newThreatsGoIntoTheSetChosenElseTheLastOpened() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        r.store.add(sam("A"))
        r.store.addAsSet([sam("B")], name: "NORTH")
        r.store.add(sam("C"))
        #expect(r.store.sets[1].entries.map(\.threat.name) == ["B", "C"])
        r.store.setActive(r.store.sets[0].id)
        r.store.add(sam("D"))
        #expect(r.store.sets[0].entries.map(\.threat.name) == ["A", "D"])
        // No two threats share an id, made in one millisecond or not.
        #expect(Set(r.store.entries.map(\.id)).count == 4)
    }

    @Test func aSetIsRenamedInCapitalsOpenOrClosedAndATakenNameIsMadeFree() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        r.store.add(sam())
        await r.store.flush()
        let id = r.store.sets[0].id
        #expect(!r.store.rename(id, to: "  "))
        #expect(r.store.rename(id, to: "south "))
        await r.store.flush()
        #expect(try await r.sync.record(.threatSet, id)?.name == "SOUTH")
        r.store.addAsSet([sam()], name: "south")
        await r.store.flush()
        #expect(r.store.sets.map(\.name) == ["SOUTH", "SOUTH 2"])
        #expect(await r.store.close(id))
        #expect(try await r.store.renameSaved(id, to: "old"))
        #expect(try await r.sync.record(.threatSet, id)?.name == "OLD")
        // Opened again beside the other, once; and a set and its copy share no threat id.
        let copy = try #require(try await r.store.library.duplicate(id))
        #expect(try await r.store.openSaved(id))
        #expect(try await r.store.openSaved(id))
        #expect(try await r.store.openSaved(copy))
        #expect(r.store.sets.map(\.name) == ["SOUTH 2", "OLD", "OLD 2"])
        #expect(Set(r.store.entries.map(\.id)).count == 3)
    }

    @Test func deletingASetTakesItOffTheMapAndNothingMoreOfItIsSaved() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        let id = r.store.add(sam())
        await r.store.flush()
        r.store.move(id, to: LatLon(lat: 1, lon: 1))
        try await r.store.delete(r.store.sets[0].id)
        await r.pauseEnds()
        #expect(r.store.entries.isEmpty)
        #expect(try await r.saved().isEmpty)
    }

    @Test func removeAllEmptiesTheOpenSetsAndLeavesThem() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        r.store.add(sam())
        r.store.addAsSet([sam()], name: "B")
        await r.store.flush()
        let wipes = r.store.wipes
        r.store.removeAll()
        #expect(r.store.sets.count == 2)
        #expect(r.store.entries.isEmpty)
        #expect(r.store.wipes == wipes + 1)
    }

    // MARK: Two devices

    private func theirs(_ r: ThreatRig, _ id: String, _ change: (inout ThreatSetDocument) -> Void) async throws {
        var document = ThreatSets.read(try #require(try await r.sync.record(.threatSet, id)).data)
        change(&document)
        try await r.sync.edit(.threatSet, id, data: ThreatSets.write(document))
        await r.store.followed()
    }

    @Test func aChangeAnotherDeviceMadeShowsHereAndOneNotYetSavedHereIsKeptWithIt() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        let ids = r.store.addAll([sam("A"), sam("B")])
        await r.store.flush()
        let set = r.store.sets[0].id
        r.store.move(ids[0], to: LatLon(lat: 40, lon: -90))  // not written yet
        try await theirs(r, set) {
            $0.threats[1].entry.threat.name = "B2"
            $0.threats.append(StoredThreat(entry: ThreatEntry(id: "threat-x", threat: sam("C"))))
        }
        #expect(r.store.entries.map(\.threat.name) == ["A", "B2", "C"])
        #expect(r.store.entry(ids[0])?.threat.lat == 40)
        await r.store.flush()
        let written = ThreatSets.read(try #require(try await r.sync.record(.threatSet, set)).data)
        #expect(written.threats.map(\.entry.threat.name) == ["A", "B2", "C"])
        #expect(written.threats[0].entry.threat.lat == 40)
    }

    @Test func aSetDeletedElsewhereGoesAndOneBeingChangedHereIsKeptUnderANewIdentity() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        let id = r.store.add(sam())
        r.store.addAsSet([sam("B")], name: "B")
        await r.store.flush()
        let sets = r.store.sets.map(\.id)
        r.store.move(id, to: LatLon(lat: 40, lon: -90))
        try await r.sync.delete(.threatSet, sets[0])
        try await r.sync.delete(.threatSet, sets[1])
        await r.store.followed()
        #expect(r.store.sets.map(\.id) == [sets[0]])
        await r.store.flush()
        let kept = try #require(try await r.saved().first)
        #expect(kept.uuid != sets[0])
        #expect(r.store.sets.map(\.id) == [kept.uuid])
        #expect(r.openIds.kept == [kept.uuid])
    }

    @Test func afterAConflictThisDevicesVersionIsACopyShownBesideIt() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        r.store.add(sam("MINE"))
        await r.store.flush()
        let set = r.store.sets[0].id
        let mine = try #require(try await r.sync.record(.threatSet, set))
        // What the sync engine leaves: the record the server's, and this device's version a copy of its own.
        var server = ThreatSets.read(mine.data)
        server.threats[0].entry.threat.name = "THEIRS"
        let changed = ThreatSets.write(server)
        try await r.disk.transaction { tx in
            var copy = mine
            copy.uuid = "copy-1"
            copy.conflictOf = set
            copy.name = "THREATS (from this iPad, 12:00)"
            try tx.put(copy)
            var record = mine
            record.data = changed
            try tx.put(record)
        }
        await r.store.followed()
        #expect(r.store.entries.map(\.threat.name) == ["THEIRS", "MINE"])
        await r.store.followed()
        #expect(r.store.sets.count == 2)
    }

    @Test func whatANewerVersionWroteComesThroughAChange() async throws {
        let r = ThreatRig()
        await r.store.attach("1", saves: true)
        let id = r.store.add(sam())
        await r.store.flush()
        let set = r.store.sets[0].id
        try await theirs(r, set) {
            $0.extras = JSONObject([("owner", .string("ops"))])
            $0.threats[0].extras = JSONObject([("priority", .number(2))])
        }
        r.store.move(id, to: LatLon(lat: 40, lon: -90))
        await r.store.flush()
        let data = try #require(try await r.sync.record(.threatSet, set)).data
        #expect(data["owner"] == .string("ops"))
        #expect(data["threats"]?.arrayValue?[0].objectValue?["priority"] == .number(2))
    }

    // MARK: The sealed file

    @Test func theSealedFileReadsBackAndHoldsNothingInTheClear() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)/threats.bin")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let key = SymmetricKey(size: .bits256)
        let vault = SealedThreatVault(url: url) { key }
        #expect(vault.load() == nil)
        let picture = ThreatPicture(
            savedAtMillis: 1_765_000_000_123, entries: [ThreatEntry(id: "t", threat: sam("SECRET NAME"), visible: false)])
        try vault.save(picture)
        #expect(vault.load() == picture)
        let raw = try Data(contentsOf: url)
        #expect(raw.range(of: Data("SECRET".utf8)) == nil)
        // Another key, or a file changed: no picture, and the file is removed.
        #expect(SealedThreatVault(url: url) { SymmetricKey(size: .bits256) }.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try vault.save(picture)
        vault.wipe()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(throws: (any Error).self) { try SealedThreatVault(url: url) { nil }.save(picture) }
    }
}
