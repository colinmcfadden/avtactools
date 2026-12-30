import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreSync
import Foundation
import Observation

/// What a change to a document came to: done, or refused with why in words for the person.
public enum DocumentOutcome: Sendable, Equatable {
    case done
    case refused(String)

    public var refusal: String? { if case .refused(let why) = self { why } else { nil } }
}

/// The server's side of documents: `/api/documents` and a pack's own routes (docs/DOCUMENTS.md §6, §7).
public protocol DocumentApi: Sendable {
    func upload(_ file: DocumentFile, clientUuid: String, name: String?) async throws -> DocumentSummary
    func document(_ id: Int) async throws -> DocumentFull
    func rename(_ id: Int, _ revision: Int?, name: String) async throws -> DocumentSummary
    func newVersion(_ id: Int, _ revision: Int?, _ file: DocumentFile) async throws -> DocumentSummary
    func delete(_ id: Int, _ revision: Int?) async throws

    func uploadToPack(_ pack: String, item: String, _ file: DocumentFile, name: String?, user: Int) async throws
    func newPackVersion(_ pack: String, item: String, _ file: DocumentFile, user: Int) async throws
    func savePackItem(_ pack: String, item: String, name: String, user: Int) async throws
}

public struct ApiDocumentApi: DocumentApi {
    let client: ApiClient
    public init(_ client: ApiClient) { self.client = client }

    public func upload(_ file: DocumentFile, clientUuid: String, name: String?) async throws -> DocumentSummary {
        try await client.uploadDocument(file, clientUuid: clientUuid, name: name).value
    }
    public func document(_ id: Int) async throws -> DocumentFull { try await client.getDocument(id: id) }
    public func rename(_ id: Int, _ revision: Int?, name: String) async throws -> DocumentSummary {
        try await client.renameDocument(id: id, baseRevision: revision, name: name)
    }
    public func newVersion(_ id: Int, _ revision: Int?, _ file: DocumentFile) async throws -> DocumentSummary {
        try await client.newDocumentVersion(id: id, baseRevision: revision, file)
    }
    public func delete(_ id: Int, _ revision: Int?) async throws { try await client.deleteDocument(id: id, baseRevision: revision) }

    public func uploadToPack(_ pack: String, item: String, _ file: DocumentFile, name: String?, user: Int) async throws {
        _ = try await client.uploadPackDocument(pack, item: item, file, name: name, asUser: user)
    }
    public func newPackVersion(_ pack: String, item: String, _ file: DocumentFile, user: Int) async throws {
        _ = try await client.newPackDocumentVersion(pack, item: item, file, asUser: user)
    }
    public func savePackItem(_ pack: String, item: String, name: String, user: Int) async throws {
        _ = try await client.savePackItemToLibrary(pack, item, name: name, asUser: user)
    }
}

/// Where a document being read stands: not known yet (a pack still opening), there to read, or gone, with why in words.
public enum DocumentState: Equatable, Sendable {
    case waiting
    case shown(Shown)
    case gone(String)

    public struct Shown: Equatable, Sendable {
        public var key: DocumentKey
        public var name: String
        public var info: DocumentInfo
        public var at: DocumentAddress
    }

    public var shown: Shown? { if case .shown(let shown) = self { shown } else { nil } }
}

/// The documents (docs/DOCUMENTS.md §6 to §9; Android's `DocumentRepository`, `DocumentViewing` and `PackDocuments`): the Library's, each a
/// record the sync engine pulls, and the open pack's, each an item. **A change is made online**: the server makes a document from the
/// file it is sent, so an upload, a rename, a new version and a deletion are calls of their own, and what the server answered is held at
/// once, so the Library shows it before the next pull. With no signal they are refused in words, never queued: a file waiting in an outbox
/// would be a file the person thinks is uploaded.
@MainActor
@Observable
public final class DocumentsWorkspace {
    /// The Library's documents, as it lists them.
    public private(set) var library: [LocalRecord] = []
    /// Read at least once for this account: before that a document asked for is not said to be gone.
    public private(set) var loaded = false
    /// The hashes kept on this device past the limit.
    public private(set) var pinned: Set<String> = []
    /// Whether the account has documents, and whether it can keep them in a Library (cloud save).
    public private(set) var offered = false
    public private(set) var saves = false
    /// Whether the server turns Word, Excel and PowerPoint files, and the rest its converter reads, into PDFs.
    public var converts = false
    /// The Library documents a change is under way for, by uuid (an upload's too), so a second waits.
    public private(set) var working: Set<String> = []
    /// The open pack, read as the panels read it.
    @ObservationIgnored public var glance: () -> PackGlance? = { nil }
    /// The account the packs run for, and the open pack asked for what is new once the server has made a change.
    @ObservationIgnored public var packUser: () -> Int? = { nil }
    @ObservationIgnored public var refreshPack: () -> Void = {}

    @ObservationIgnored private let api: any DocumentApi
    @ObservationIgnored private let sync: SyncRepository
    @ObservationIgnored private let requests: any SyncRequests
    @ObservationIgnored public let files: DocumentFiles
    @ObservationIgnored private var generation = 0

    public init(api: any DocumentApi, sync: SyncRepository, requests: any SyncRequests = NoSyncRequests(), files: DocumentFiles) {
        self.api = api
        self.sync = sync
        self.requests = requests
        self.files = files
    }

    // MARK: The account

    public func allowed(documents: Bool, cloudSave: Bool) async {
        offered = documents
        saves = documents && cloudSave
        pinned = await files.pinned()
        await reload()
    }

    /// Reads the Library again and lets go of the files of documents deleted since, so another device's deletion reaches this one's files.
    public func reload() async {
        let started = generation
        guard let records = try? await sync.records(.document), started == generation else { return }
        library = records
        loaded = true
        await files.prune(library: Set(records.flatMap { DocumentInfo(.object($0.data))?.hashes ?? [] }))
        let kept = await files.pinned()
        if started == generation { pinned = kept }
    }

    public func signedOut() async {
        generation += 1
        library = []
        loaded = false
        pinned = []
        working = []
        offered = false
        saves = false
        await files.clear()
    }

    // MARK: The Library's

    /// Uploads `file` as a document called `name` (nil: the file's name less its extension), under `uuid`: the identity a try again after
    /// a lost answer is sent under, so it is the same record. Kept by the caller for as long as the person may try again.
    public func upload(_ file: DocumentFile, name: String?, uuid: String) async -> DocumentOutcome {
        await online(uuid, file, Words.uploadFailed) { [self] in
            let trimmed = Js.trim(name ?? "")
            try await hold(uuid, try await api.upload(file, clientUuid: uuid, name: trimmed.isEmpty ? nil : trimmed))
        }
    }

    /// Renames `uuid` on the revision this device holds. Documents may share a name, so nothing is asked of one already taken.
    public func rename(_ uuid: String, to name: String) async -> DocumentOutcome {
        let name = Js.trim(name)
        if name.isEmpty { return .refused("Enter a name.") }
        if name.unicodeScalars.count > maxName { return .refused("Enter a name of up to \(maxName) characters.") }
        return await online(uuid, nil, Words.renameFailed) { [self] in
            let (id, record) = try await held(uuid)
            let renamed = try await api.rename(id, record.baseRevision, name: name)
            try await take(uuid, renamed, nil)
        }
    }

    /// A new version of `uuid` from `file`, under its name and identity. A pack's copy keeps the version it was copied as.
    public func newVersion(_ uuid: String, _ file: DocumentFile) async -> DocumentOutcome {
        await online(uuid, file, Words.versionFailed) { [self] in
            let (id, record) = try await held(uuid)
            try await hold(uuid, try await api.newVersion(id, record.baseRevision, file))
        }
    }

    /// Deletes `uuid` on every device; its files go from this one at once.
    public func delete(_ uuid: String) async -> DocumentOutcome {
        await online(uuid, nil, Words.deleteFailed) { [self] in
            guard let record = try await sync.record(.document, uuid), let id = record.serverId else { return }
            do { try await api.delete(id, record.baseRevision) } catch let error as ApiError where error.status == 404 && !error.isNetwork {
                // Gone there already: gone here too.
            }
            try await sync.forget(.document, uuid)
        }
    }

    private struct Gone: Error {}

    private func held(_ uuid: String) async throws -> (Int, LocalRecord) {
        guard let record = try await sync.record(.document, uuid), let id = record.serverId else { throw Gone() }
        return (id, record)
    }

    /// An answer that names no files (an upload's, a new version's) is held with the whole record, asked for at once; one that cannot be
    /// asked for now comes with the pull.
    private func hold(_ uuid: String, _ summary: DocumentSummary) async throws {
        let full = try? await api.document(summary.summary.id)
        try await take(uuid, full?.document ?? summary, full?.data)
    }

    private func take(_ uuid: String, _ document: DocumentSummary, _ data: JSONObject?) async throws {
        let s = document.summary
        try await sync.take(.document, uuid, serverId: s.id, revision: s.revision, name: s.name, data: data, updatedAt: s.updatedAt)
    }

    private func online(
        _ uuid: String, _ file: DocumentFile?, _ failed: String, _ change: @escaping () async throws -> Void
    ) async -> DocumentOutcome {
        if let file, file.bytes.count > DocumentLimits.upload { return .refused(Words.tooLarge) }
        guard !working.contains(uuid) else { return .refused(PackChecks.stillWorking) }
        let started = generation
        working.insert(uuid)
        defer { if started == generation { working.remove(uuid) } }
        do {
            try await change()
            guard started == generation else { return .refused(Words.signedOut) }
            await reload()
            requests.requestSync()
            return .done
        } catch is Gone {
            return .refused(Words.gone)
        } catch { return .refused(Words.refusal(error, failed)) }
    }

    // MARK: The open pack's

    /// An id for a new item, made once for each file and kept for every try of it.
    public static func newItem() -> String { PackSentences.packItemId(.document, UUID().uuidString.lowercased()) }

    /// Uploads `file` into `pack` as `item`, the id a try again after a lost answer is sent under.
    public func upload(_ file: DocumentFile, name: String?, to pack: String, item: String) async -> DocumentOutcome {
        await inPack(file, Words.packUploadFailed) { [api] user in
            let trimmed = Js.trim(name ?? "")
            try await api.uploadToPack(pack, item: item, file, name: trimmed.isEmpty ? nil : trimmed, user: user)
        }
    }

    public func newVersion(of item: String, in pack: String, _ file: DocumentFile) async -> DocumentOutcome {
        await inPack(file, Words.versionFailed) { [api] user in try await api.newPackVersion(pack, item: item, file, user: user) }
    }

    /// A copy of a pack's document in this person's Library, made by the server and naming the same files; the next sync brings it.
    public func saveToLibrary(_ pack: String, item: String, name: String) async -> DocumentOutcome {
        let outcome = await inPack(nil, Words.saveFailed) { [api] user in
            try await api.savePackItem(pack, item: item, name: name, user: user)
        }
        if outcome == .done { requests.requestSync() }
        return outcome
    }

    /// Each is made for the account the packs run for, never under another's session.
    private func inPack(_ file: DocumentFile?, _ failed: String, _ change: @escaping (Int) async throws -> Void) async -> DocumentOutcome {
        if let file, file.bytes.count > DocumentLimits.upload { return .refused(Words.tooLarge) }
        guard let user = packUser() else { return .refused(Words.packNotOpen) }
        do {
            try await change(user)
            refreshPack()
            return .done
        } catch { return .refused(Words.packRefusal(error, failed)) }
    }

    // MARK: Reading

    /// The document `key` names as it is now: a rename is shown at once, a new version names new files, and one deleted, removed from its
    /// pack or whose pack is left is gone, with why.
    public func state(_ key: DocumentKey) -> DocumentState {
        switch key {
        case .library(let uuid):
            guard loaded else { return .waiting }
            guard let record = library.first(where: { $0.uuid == uuid }), let info = DocumentInfo(.object(record.data)),
                let id = record.serverId
            else { return .gone(Words.gone) }
            return .shown(.init(key: key, name: record.name, info: info, at: .library(id: id)))
        case .pack(let pack, let id):
            guard let glance = glance(), glance.uuid == pack else { return .gone(Words.packClosed) }
            guard glance.loaded else { return .waiting }
            guard let item = glance.items.first(where: { $0.uuid == id && $0.kind == "document" }), let info = DocumentInfo(item.data)
            else { return .gone(Words.notInPack) }
            return .shown(.init(key: key, name: item.name, info: info, at: .pack(pack, item: id)))
        }
    }

    public func isPinned(_ info: DocumentInfo) -> Bool { pinned.contains(info.pdf) }

    public func pin(_ info: DocumentInfo, _ on: Bool) async {
        let started = generation
        await files.pin(info, on)
        let kept = await files.pinned()
        if started == generation { pinned = kept }
    }

    // MARK: Words

    enum Words {
        static let tooLarge = "This file is larger than 25 MB, the most a document can be."
        static let gone = "That document is no longer in your Library."
        static let notInPack = "That document is no longer in the pack."
        static let packClosed = "The pack it is in is no longer open here."
        static let packNotOpen = "The pack is not open here."
        static let offline = "The document did not reach the server. Check the connection and try again."
        static let changed = "That document was changed on another device. Look at it again and try once more."
        static let off = "Documents are not turned on for your account."
        static let signedOut = "You signed out before that was finished."
        static let uploadFailed = "The document could not be uploaded. Try again."
        static let renameFailed = "The document could not be renamed. Try again."
        static let versionFailed = "The new version could not be uploaded. Try again."
        static let deleteFailed = "The document could not be deleted. Try again."
        static let packUploadFailed = "The document could not be uploaded to the pack. Try again."
        static let saveFailed = "The document could not be saved to your Library. Try again."

        /// The refusals whose sentence the server writes for the person (`routes/document_routes.py`). Anything else is said in the
        /// app's words, so nothing from inside a failure is shown.
        static let spoken: Set<String> = [
            "missing_file", "empty_file", "invalid_name", "document_deleted", "file_too_large", "pdf_too_large", "too_many_pages",
            "library_full", "pack_full", "unsupported_type", "unreadable", "password_protected", "no_pages", "conversion_refused",
            "conversion_failed", "conversion_unavailable", "converter_busy",
        ]

        static func own(_ error: ApiError) -> String? {
            guard let code = error.code, spoken.contains(code), !error.message.isEmpty else { return nil }
            return error.message
        }

        static func refusal(_ error: any Error, _ failed: String) -> String {
            guard let error = error as? ApiError else { return failed }
            if error.isNetwork { return offline }
            if error.kind == .revisionConflict { return changed }
            if error.code == "feature_disabled" { return off }
            return own(error) ?? (error.status == 404 ? gone : failed)
        }

        static func packRefusal(_ error: any Error, _ failed: String) -> String {
            guard let error = error as? ApiError else { return failed }
            if error.isNetwork { return offline }
            if error.code == "feature_disabled" { return off }
            return own(error) ?? ((400..<500).contains(error.status) ? PackMessages.words(error) : failed)
        }
    }

    /// Why a document's file could not be had, for the viewer: the store's own words, or the app's for a call that failed.
    public static func words(_ error: any Error) -> String {
        if let error = error as? DocumentFileError { return error.description }
        guard let error = error as? ApiError else { return "The document could not be opened. Try again." }
        if error.isNetwork { return "This document is not on this device yet, and there is no connection to fetch it." }
        if error.code == "file_missing" { return "The server no longer has this document's file." }
        if error.code == "feature_disabled" { return Words.off }
        return error.status == 404 ? "The server no longer has this document." : "The document could not be opened. Try again."
    }
}
