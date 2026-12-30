import CoreJS
import CoreNetwork
import Foundation

/// Why a sync stopped before it finished. The changes it had not sent are still queued.
public enum StopReason: Sendable, Equatable {
    /// No signal, or a dropped connection. Try again when there is.
    case offline
    /// The session is over: the person must sign in.
    case sessionEnded(code: String?)
    case rateLimited(retryAfterSeconds: Int?)
    /// Signed in, but not through the `.mil` / approval gate: nothing can sync yet.
    case affiliationRequired
    /// The server failed (5xx). Try again later.
    case serverError(status: Int)
}

/// A record that conflicted: the server's copy stays in `original`, and what was changed here is kept in `copy`.
public struct Conflict: Sendable, Equatable {
    public var kind: RecordKind
    public var original: String
    public var copy: String

    public init(kind: RecordKind, original: String, copy: String) {
        self.kind = kind
        self.original = original
        self.copy = copy
    }
}

/// What a sync did.
public struct SyncReport: Sendable {
    public var pushed = 0
    /// Changes read from the server and applied (or deliberately left alone) this time.
    public var pulled = 0
    public var conflicts: [Conflict] = []
    /// Records deleted here that someone had edited elsewhere: the server's copy was restored.
    public var restored: [String] = []
    /// Records edited here that were deleted elsewhere: kept, under a new identity. Old uuid → new uuid.
    public var recreated: [String: String] = [:]
    /// Entries the server refused for good, which the person has to look at.
    public var blocked: [OutboxEntry] = []
    public var stopped: StopReason?
    /// True when another sync was already running, so nothing was done.
    public var skipped = false

    public init() {}

    func merging(_ other: SyncReport) -> SyncReport {
        var out = self
        out.conflicts += other.conflicts
        out.restored += other.restored
        out.recreated.merge(other.recreated) { _, new in new }
        return out
    }
}

/// Settles a conflict the engine kept beside a record: a seam, so a screen that offers the choice is tried without an engine.
public protocol ConflictResolver: Sendable {
    func resolve(_ kind: RecordKind, copy: String, _ resolution: Resolution) async throws
}

public enum Resolution: Sendable {
    /// Keep what was changed here: it replaces the server's copy (as an edit on top of it).
    case keepMine
    /// Keep the server's copy and let what was changed here go.
    case keepTheirs
    /// Keep both: the copy becomes an ordinary record beside the other.
    case keepBoth
}

/// Keeps the local records in step with the server (docs/NATIVE_APPS_PLAN.md, "Sync and conflicts"), as Android's `SyncEngine`.
///
/// **Push** sends the outbox in order. A write is persisted *before* it is sent, with its idempotency key, so a crash or a dropped
/// connection leaves a repeat the server recognises rather than a second write. An update carries the revision it was based on, and
/// when the server has moved on **nothing is overwritten**: the server's copy becomes the record and what was changed here is kept
/// beside it, as a record of its own. **Pull** asks for everything after a cursor, deletions included, and never overwrites a record
/// with changes of its own. One sync runs at a time; edits made meanwhile are safe (each step is its own transaction).
public actor SyncEngine: ConflictResolver {
    let api: any SyncApi
    let store: any SyncStore
    let ids: any IdSource
    /// How a conflict copy says where it came from: "LZ HAWK (from iPhone, 14:32)".
    let deviceLabel: String
    let now: @Sendable () -> Date
    let zone: TimeZone
    private var running = false

    /// What a mission's file is called when the server does not say.
    static let defaultMissionFile = "mission.msnx"
    /// A page's files are held at most this much at once before the changes that bring them are applied.
    static let fileGroupBytes = 24 * 1024 * 1024

    public init(
        api: any SyncApi, store: any SyncStore, ids: any IdSource = RandomIds(), deviceLabel: String = "this device",
        now: @escaping @Sendable () -> Date = { Date() }, zone: TimeZone = .current
    ) {
        self.api = api
        self.store = store
        self.ids = ids
        self.deviceLabel = deviceLabel
        self.now = now
        self.zone = zone
    }

    public func sync() async -> SyncReport {
        guard !running else { return skipped() }
        running = true
        defer { running = false }
        let pushed = await push()
        // Offline or signed out: nothing more to learn, and the pull would fail the same way.
        if let stop = pushed.stopped, !stop.isServerError { return pushed }
        let pulled = await pull()
        var report = pushed.merging(pulled)
        report.conflicts = pushed.conflicts
        report.pulled = pulled.pulled
        report.stopped = pulled.stopped ?? pushed.stopped
        return report
    }

    /// Sends the outbox and learns nothing new (a copy into a mission pack needs the server to have the record's last change).
    public func send() async -> SyncReport {
        guard !running else { return skipped() }
        running = true
        defer { running = false }
        return await push()
    }

    private func skipped() -> SyncReport {
        var r = SyncReport()
        r.skipped = true
        return r
    }

    // MARK: Push

    private enum Outcome {
        case pushed(SyncReport)
        case failed(StopReason)
        case blocked
    }

    private func push() async -> SyncReport {
        var report = SyncReport()
        var blockedRecords = Set<String>()
        func key(_ e: OutboxEntry) -> String { e.kind.rawValue + "/" + e.uuid }
        while true {
            let entry: OutboxEntry?
            do {
                entry = try await store.transaction { try $0.outbox() }.first { !$0.blocked && !blockedRecords.contains(key($0)) }
            } catch {
                report.stopped = .serverError(status: 0)
                return report
            }
            guard let entry else { break }
            switch await pushOne(entry) {
            case .pushed(let r):
                report = report.merging(r)
                report.pushed += 1
            case .failed(let reason):
                report.stopped = reason
                report.blocked = await blockedEntries()
                return report
            case .blocked:
                blockedRecords.insert(key(entry))
            }
        }
        report.blocked = await blockedEntries()
        return report
    }

    private func blockedEntries() async -> [OutboxEntry] {
        (try? await store.transaction { try $0.outbox() }.filter(\.blocked)) ?? []
    }

    /// What is done with an answer runs whole: an answer taken and not recorded would leave the device and the server disagreeing.
    private func settled<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await Task { try await work() }.value
    }

    private func pushOne(_ initial: OutboxEntry) async -> Outcome {
        let ids = self.ids
        // Written down before it is sent. The attempt is a snapshot, repeated exactly until the server answers (`Attempt`).
        let prepared: (OutboxEntry, LocalRecord, Attempt)?
        do {
            prepared = try await store.transaction { tx -> (OutboxEntry, LocalRecord, Attempt)? in
                guard let record = try tx.record(initial.kind, initial.uuid) else {
                    try tx.dequeue(initial.seq)
                    return nil
                }
                let attempt =
                    initial.sent
                    ?? Attempt(
                        key: ids.newKey(), version: record.localVersion, baseRevision: record.baseRevision, name: record.name,
                        data: record.data,
                        file: record.file)
                var counted = initial
                counted.sent = attempt
                counted.attempts += 1
                try tx.update(counted)
                return (counted, record, attempt)
            }
        } catch {
            return .failed(.serverError(status: 0))
        }
        guard let (entry, record, attempt) = prepared else { return .pushed(SyncReport()) }
        var payload = record
        payload.name = attempt.name
        payload.data = attempt.data
        payload.file = attempt.file
        // The file goes as the attempt had it, which the store still holds (nothing drops a file a send in progress refers to).
        var part: FilePart?
        if let ref = attempt.file {
            guard let bytes = try? await store.transaction({ try $0.blob(ref.id) }) else {
                return await block(entry, message: "The file of this record is not on the device.")
            }
            part = FilePart(name: ref.name, bytes: bytes)
        }

        do {
            switch entry.operation {
            case .create:
                let remote = try await api.create(payload, key: attempt.key, file: part)
                return try await settled { try await self.afterCreate(entry, attempt, remote) }
            case .update:
                guard let base = attempt.baseRevision else {
                    return try await settled { try await self.afterCreateFallback(entry, record) }
                }
                let remote = try await api.update(payload, baseRevision: base, key: attempt.key, file: part)
                return try await settled { try await self.afterUpdate(entry, attempt, remote) }
            case .delete:
                try await api.delete(payload, baseRevision: attempt.baseRevision, key: attempt.key)
                return try await settled { try await self.afterDelete(entry, record) }
            }
        } catch let error as ApiError {
            return await (try? settled { await self.onFailure(entry, record, error) }) ?? .failed(.serverError(status: 0))
        } catch {
            // The store failed, or the task was cancelled: the attempt stays written, and the next sync repeats it.
            return .failed(.serverError(status: 0))
        }
    }

    private func onFailure(_ entry: OutboxEntry, _ record: LocalRecord, _ error: ApiError) async -> Outcome {
        switch error.kind {
        case .revisionConflict:
            return await onConflict(entry, record, error)
        case .network(let sent):
            // A request that never left cannot have been applied, so it is not counted: a record whose create was never sent can still
            // be thrown away without a trace.
            if !sent { await uncount(entry) }
            return .failed(.offline)
        case .sessionEnded:
            await uncount(entry)
            return .failed(.sessionEnded(code: error.code))
        case .otherAccount:
            await uncount(entry)
            return .failed(.sessionEnded(code: error.code))
        case .rateLimited(let after):
            await uncount(entry)
            return .failed(.rateLimited(retryAfterSeconds: after))
        case .affiliationRequired:
            await uncount(entry)
            return .failed(.affiliationRequired)
        case .server:
            if error.code == "unreadable_response" {
                // Applied, perhaps, and not understood: repeated under the same key, as a lost answer is.
                return .failed(.serverError(status: error.status))
            }
            // A create has no record on the server to be gone: a 404 there is a server that does not know the route, and re-creating
            // under a new identity would be answered the same way, again and again.
            if error.status == 404 && entry.operation == .create {
                await uncount(entry)
                return .failed(.serverError(status: 404))
            }
            if error.status == 404 { return await onGone(entry, record) }
            if error.status >= 500 { return .failed(.serverError(status: error.status)) }
            return await block(entry, message: error.message)
        }
    }

    /// Takes back the attempt counted before a send that turned out never to have been applied. If no earlier send is still in doubt,
    /// the snapshot goes too, so the next try sends what the record is now.
    private func uncount(_ entry: OutboxEntry) async {
        _ = try? await store.transaction { tx in
            guard var current = try tx.outbox().first(where: { $0.seq == entry.seq }) else { return }
            current.attempts = max(0, current.attempts - 1)
            if current.attempts == 0 { current.sent = nil }
            try tx.update(current)
        }
    }

    private func afterCreate(_ entry: OutboxEntry, _ sent: Attempt, _ remote: Remote) async throws -> Outcome {
        try await store.transaction { tx in
            let current = try tx.record(entry.kind, entry.uuid)
            try tx.dequeue(entry.seq)
            guard var current else { return }
            // What was sent is revision 1. A server already at revision 1 holds exactly what was sent (a repeat of a send whose answer
            // was lost). One further on has been edited since: the record stays based on revision 1 and is sent over it, which the
            // server answers with a conflict (kept side by side) rather than an overwrite.
            let ahead = remote.revision != 1
            let changed = current.localVersion != sent.version
            current.serverId = remote.serverId
            current.baseRevision = 1
            current.dirty = ahead || changed || current.deleted
            try tx.put(current)
            if (ahead || changed) && !current.deleted, try tx.entryFor(current.kind, current.uuid, .update) == nil {
                try tx.enqueue(OutboxEntry(kind: current.kind, uuid: current.uuid, operation: .update))
            }
        }
        return .pushed(SyncReport())
    }

    private func afterUpdate(_ entry: OutboxEntry, _ sent: Attempt, _ remote: Remote) async throws -> Outcome {
        try await store.transaction { tx in
            guard var current = try tx.record(entry.kind, entry.uuid) else {
                try tx.dequeue(entry.seq)
                return
            }
            let changedSince = current.localVersion != sent.version
            current.serverId = remote.serverId
            current.baseRevision = remote.revision
            current.dirty = changedSince || current.deleted
            try tx.put(current)
            // Answered. If the record has changed since, what it has become is the next send, fresh: its own key, on the new revision.
            if changedSince && !current.deleted {
                var fresh = entry
                fresh.sent = nil
                fresh.attempts = 0
                try tx.update(fresh)
            } else {
                try tx.dequeue(entry.seq)
            }
        }
        return .pushed(SyncReport())
    }

    /// An update for a record with no revision to base it on is really a create.
    private func afterCreateFallback(_ entry: OutboxEntry, _ record: LocalRecord) async throws -> Outcome {
        try await store.transaction { tx in
            try tx.dequeue(entry.seq)
            if try tx.entryFor(record.kind, record.uuid, .create) == nil {
                try tx.enqueue(OutboxEntry(kind: record.kind, uuid: record.uuid, operation: .create))
            }
        }
        return .pushed(SyncReport())
    }

    private func afterDelete(_ entry: OutboxEntry, _ sent: LocalRecord) async throws -> Outcome {
        try await store.transaction { tx in
            try tx.dequeue(entry.seq)
            if let r = try tx.record(sent.kind, sent.uuid), r.deleted { try tx.remove(r.kind, r.uuid) }
        }
        return .pushed(SyncReport())
    }

    private static func stopReason(_ error: Error) -> StopReason? {
        guard let error = error as? ApiError else { return .serverError(status: 0) }
        switch error.kind {
        case .network: return .offline
        case .sessionEnded, .otherAccount: return .sessionEnded(code: error.code)
        case .rateLimited(let after): return .rateLimited(retryAfterSeconds: after)
        case .affiliationRequired: return .affiliationRequired
        case .server, .revisionConflict: return error.status >= 500 ? .serverError(status: error.status) : nil
        }
    }

    /// The server refused an update or a delete because the record has changed there. Nothing was overwritten.
    private func onConflict(_ entry: OutboxEntry, _ sent: LocalRecord, _ error: ApiError) async -> Outcome {
        guard let theirs = api.copyFromConflict(sent.kind, error.server ?? JSONObject()) else {
            return await block(entry, message: error.message)  // a conflict that does not say what the server has: the person's
        }
        // The server's copy of a mission is its file, which the 409 does not carry: fetched before anything is recorded, so a record is
        // never left holding the server's revision and our file. A failure leaves the attempt as it is.
        var theirFile: FileRef?
        var theirBytes: Data?
        if sent.kind == .mission && theirs.hasFile {
            do {
                let bytes = try await api.fetchFile(sent.kind, serverId: theirs.serverId)
                theirBytes = bytes
                theirFile = FileRef(id: FileHash.of(bytes), name: theirs.fileName ?? sent.file?.name ?? Self.defaultMissionFile)
            } catch {
                if let reason = Self.stopReason(error) { return .failed(reason) }
                return await block(entry, message: (error as? ApiError)?.message ?? "\(error)")
            }
        }
        let ids = self.ids
        let result: SyncReport?
        do {
            result = try await store.transaction { [theirBytes, theirFile] tx -> SyncReport? in
                guard var current = try tx.record(sent.kind, sent.uuid) else {
                    try tx.dequeue(entry.seq)
                    return nil
                }
                if let theirBytes, let theirFile { try tx.putBlob(theirFile.id, theirBytes) }
                var report = SyncReport()
                let mine = current
                current.serverId = theirs.serverId
                current.baseRevision = theirs.revision
                current.name = theirs.name
                current.data = theirs.data
                current.file = theirFile ?? current.file
                current.dirty = false
                current.updatedAt = theirs.updatedAt ?? current.updatedAt
                switch entry.operation {
                case .delete:
                    // Deleted here, edited there: the edit wins, since a deletion is not worth more than somebody's work.
                    try tx.dequeue(entry.seq)
                    current.deleted = false
                    try tx.put(current)
                    report.restored = [mine.uuid]
                case .create, .update:
                    let copy = LocalRecord(
                        kind: mine.kind, uuid: ids.newUuid(), serverId: nil, baseRevision: nil, name: self.copyName(mine.name),
                        data: mine.data,
                        dirty: true, localVersion: 1, conflictOf: mine.uuid, file: mine.file, updatedAt: mine.updatedAt)
                    try tx.put(copy)
                    try tx.enqueue(OutboxEntry(kind: copy.kind, uuid: copy.uuid, operation: .create))
                    // The record itself takes the server's copy: that is what everyone else has.
                    try tx.put(current)
                    try tx.dequeue(entry.seq)
                    report.conflicts = [Conflict(kind: mine.kind, original: mine.uuid, copy: copy.uuid)]
                }
                return report
            }
        } catch {
            return .failed(.serverError(status: 0))
        }
        return .pushed(result ?? SyncReport())
    }

    /// 404: the record is not on the server. A delete is then already done. An edit is of a record someone deleted: the work is kept
    /// and goes up again as a new record, under a new identity, because the server holds the old one as a deletion.
    private func onGone(_ entry: OutboxEntry, _ sent: LocalRecord) async -> Outcome {
        let ids = self.ids
        let report = try? await store.transaction { tx -> SyncReport in
            var report = SyncReport()
            let current = try tx.record(sent.kind, sent.uuid)
            try tx.dequeue(entry.seq)
            guard let current else { return report }
            if entry.operation == .delete || current.deleted {
                try tx.remove(current.kind, current.uuid)
                return report
            }
            let freshUuid = ids.newUuid()
            report.recreated = [current.uuid: freshUuid]
            try Self.recreate(current, as: freshUuid, tx)
            return report
        }
        return .pushed(report ?? SyncReport())
    }

    /// Kept under a new identity, which the server can take: the old one it holds as a deletion.
    static func recreate(_ current: LocalRecord, as uuid: String, _ tx: any SyncTransaction) throws {
        var fresh = current
        fresh.uuid = uuid
        fresh.serverId = nil
        fresh.baseRevision = nil
        fresh.dirty = true
        fresh.localVersion = 1
        for e in try tx.outbox() where e.kind == current.kind && e.uuid == current.uuid { try tx.dequeue(e.seq) }
        try tx.remove(current.kind, current.uuid)
        try tx.put(fresh)
        try tx.enqueue(OutboxEntry(kind: fresh.kind, uuid: fresh.uuid, operation: .create))
    }

    /// A refusal for good (not a conflict, not the network): this entry waits for the person, and the rest of the queue goes on.
    private func block(_ entry: OutboxEntry, message: String) async -> Outcome {
        _ = try? await store.transaction { tx in
            guard var current = try tx.outbox().first(where: { $0.seq == entry.seq }) else { return }
            current.blocked = true
            current.lastError = message
            current.sent = nil
            try tx.update(current)
        }
        return .blocked
    }

    /// Lets the entries the server refused for good be tried again. Returns how many were released.
    @discardableResult
    public func retryBlocked() async throws -> Int {
        try await store.transaction { tx in
            let blocked = try tx.outbox().filter(\.blocked)
            for var e in blocked {
                e.blocked = false
                e.lastError = nil
                e.sent = nil
                try tx.update(e)
            }
            return blocked.count
        }
    }

    /// "NAME (from this device, 14:32)", kept within the `maxName` characters the server stores: the name is cut, never the part that
    /// says what the copy is; by characters, so none is split.
    nonisolated func copyName(_ name: String) -> String {
        let suffix = " (from \(deviceLabel), \(clock()))"
        var cut = cutToCharacters(name, max(0, maxName - suffix.unicodeScalars.count))
        while let last = cut.unicodeScalars.last, last.properties.isWhitespace { cut.unicodeScalars.removeLast() }
        return cut + suffix
    }

    nonisolated func clock() -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: now())
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    // MARK: Pull

    private func pull() async -> SyncReport {
        var report = SyncReport()
        do {
            while true {
                let since = try await store.transaction { try $0.cursor() }
                let feed = try await api.changes(since: since)
                let applied = try await applyPage(feed.changes, cursor: feed.cursor)
                report = report.merging(applied)
                report.pulled += feed.changes.count
                if !feed.hasMore { break }
            }
        } catch {
            report.stopped = Self.stopReason(error) ?? .serverError(status: (error as? ApiError)?.status ?? 0)
        }
        return report
    }

    /// Applies one page of the feed and moves the cursor past it. A mission's file is fetched (outside any transaction) before the
    /// change that brings it, and a page is applied in groups, so a first sync of many missions never holds all their files at once. A
    /// crash between groups replays the page, which is harmless. The cursor moves only when the whole page is done.
    private func applyPage(_ changes: [SyncChange], cursor: Int) async throws -> SyncReport {
        var report = SyncReport()
        var group: [SyncChange] = []
        var files: [String: Data] = [:]
        var held = 0
        for change in changes {
            if try await needsFile(change) {
                do {
                    let bytes = try await api.fetchFile(.mission, serverId: change.id)
                    files[change.clientUuid] = bytes
                    held += bytes.count
                } catch let error as ApiError where error.status == 404 && !error.isNetwork {
                    // Gone since the feed was read (a later change will say so): there is nothing to apply.
                }
            }
            group.append(change)
            if held >= Self.fileGroupBytes {
                report = report.merging(try await applyGroup(group, files))
                group = []
                files = [:]
                held = 0
            }
        }
        if !group.isEmpty { report = report.merging(try await applyGroup(group, files)) }
        try await store.transaction { try $0.setCursor(cursor) }
        return report
    }

    private func applyGroup(_ batch: [SyncChange], _ files: [String: Data]) async throws -> SyncReport {
        let ids = self.ids
        return try await store.transaction { tx in
            var step = SyncReport()
            for change in batch { step = step.merging(try Self.apply(change, files[change.clientUuid], ids: ids, tx)) }
            return step
        }
    }

    /// True for a mission this device does not hold at this revision and would take: its file has to come with it.
    private func needsFile(_ change: SyncChange) async throws -> Bool {
        guard change.type == "route", change.kind == "mission", !change.deleted, change.hasFile else { return false }
        guard let local = try await store.transaction({ try $0.record(.mission, change.clientUuid) }) else { return true }
        return !local.dirty && !local.deleted && (local.baseRevision ?? -1) < change.revision
    }

    static func apply(_ change: SyncChange, _ file: Data?, ids: any IdSource, _ tx: any SyncTransaction) throws -> SyncReport {
        let kind: RecordKind
        switch change.type {
        case "lz": kind = .lz
        case "aircraft": kind = .aircraft
        // A saved route is a set of sketched routes, or an AMPS mission with its file: one table on the server, two kinds here.
        case "route": kind = change.kind == "mission" ? .mission : .route
        case "pointset": kind = .pointSet
        case "brief": kind = .brief
        case "threatset": kind = .threatSet
        case "document": kind = .document
        default: return SyncReport()  // a collection a newer server adds: not ours to read
        }
        let local = try tx.record(kind, change.clientUuid)

        if change.deleted {
            guard let local else { return SyncReport() }
            if local.dirty && !local.deleted && local.serverId != nil {
                // Edited here and deleted there: the work is kept, as a new record the server can take.
                let freshUuid = ids.newUuid()
                try recreate(local, as: freshUuid, tx)
                var report = SyncReport()
                report.recreated = [local.uuid: freshUuid]
                return report
            }
            if local.serverId == nil { return SyncReport() }  // never sent: nothing to do
            for e in try tx.outbox() where e.kind == kind && e.uuid == local.uuid { try tx.dequeue(e.seq) }
            try tx.remove(kind, local.uuid)
            return SyncReport()
        }

        // A point set's points arrive as a bare list; every other document is an object already.
        guard let data = kind == .pointSet ? pointSetDocument(change.data) : change.data.objectValue else { return SyncReport() }
        // A mission is its file: without the file in hand there is nothing to hold.
        var ref: FileRef?
        if let file {
            let id = FileHash.of(file)
            try tx.putBlob(id, file)
            ref = FileRef(id: id, name: change.fileName ?? defaultMissionFile)
        }
        let holdable = kind != .mission || ref != nil
        guard holdable else { return SyncReport() }
        if var local {
            // Changes here that the server has not seen are never overwritten by a pull: the push finds out (409) and keeps both.
            if local.dirty || local.deleted { return SyncReport() }
            if (local.baseRevision ?? -1) < change.revision {
                local.serverId = change.id
                local.baseRevision = change.revision
                local.name = change.name
                local.data = data
                local.file = ref ?? local.file
                local.updatedAt = change.updatedAt ?? local.updatedAt
                try tx.put(local)
            }
        } else {
            try tx.put(
                LocalRecord(
                    kind: kind, uuid: change.clientUuid, serverId: change.id, baseRevision: change.revision, name: change.name, data: data,
                    file: ref, updatedAt: change.updatedAt))
        }
        return SyncReport()
    }

    // MARK: Conflicts the person resolves

    /// Settles a conflict kept beside a record, as the person chose.
    public func resolve(_ kind: RecordKind, copy copyUuid: String, _ resolution: Resolution) async throws {
        let stamp = isoNow(now())
        try await store.transaction { tx in
            guard var copy = try tx.record(kind, copyUuid), let originalUuid = copy.conflictOf else { return }
            switch resolution {
            case .keepBoth:
                copy.conflictOf = nil
                try tx.put(copy)
            case .keepTheirs:
                break
            case .keepMine:
                guard var original = try tx.record(kind, originalUuid) else {
                    copy.conflictOf = nil
                    try tx.put(copy)
                    return
                }
                // The copy's name carries "(from this device, 14:32)": mine is the original's own name with my content, at the time it
                // was done here (the copy's).
                original.data = copy.data
                original.file = copy.file ?? original.file
                original.dirty = true
                original.localVersion += 1
                original.updatedAt = copy.updatedAt ?? stamp
                try tx.put(original)
                if original.serverId != nil, try tx.entryFor(kind, originalUuid, .update) == nil {
                    try tx.enqueue(OutboxEntry(kind: kind, uuid: originalUuid, operation: .update))
                }
            }
        }
        if resolution != .keepBoth, try await store.transaction({ try $0.record(kind, copyUuid) })?.conflictOf != nil {
            try await SyncRepository(store: store, ids: ids).delete(kind, copyUuid)
        }
    }
}

extension StopReason {
    var isServerError: Bool { if case .serverError = self { true } else { false } }
}
