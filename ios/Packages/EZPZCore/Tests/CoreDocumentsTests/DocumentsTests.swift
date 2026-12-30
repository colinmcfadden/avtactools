import CoreFormats
import CoreJS
import CoreMissionPacks
import CoreModel
import CoreNetwork
import CoreTesting
import Foundation
import Synchronization
import Testing
import ZIPFoundation

@testable import CoreDocuments
@testable import CoreSync

/// The server's files, by address: what a test puts there, and how often each was asked for.
final class StubFiles: DocumentFileSource {
    let state = Mutex<(files: [String: Data], asked: [String], gate: ManualWait?)>(([:], [], nil))

    static func name(_ at: DocumentAddress) -> String {
        switch at {
        case .library(let id): "\(id)"
        case .pack(_, let item): item
        }
    }
    private func give(_ part: String, _ at: DocumentAddress) async throws -> Data {
        let key = "\(Self.name(at)).\(part)"
        let (found, gate) = state.withLock {
            $0.asked.append(key)
            return ($0.files[key], $0.gate)
        }
        if let gate { try await gate.wait(.zero) }
        guard let found else { throw ApiError(status: 404, code: "file_missing", message: "x") }
        return found
    }
    func pdf(_ at: DocumentAddress) async throws -> Data { try await give("pdf", at) }
    func text(_ at: DocumentAddress) async throws -> Data { try await give("text", at) }
    func original(_ at: DocumentAddress) async throws -> Data { try await give("original", at) }

    func put(_ key: String, _ bytes: Data) { state.withLock { $0.files[key] = bytes } }
    var asked: [String] { state.withLock { $0.asked } }
    func hold(_ gate: ManualWait?) { state.withLock { $0.gate = gate } }
}

func documentData(pdf: Data, text: Data? = nil, original: Data? = nil, type: String = "docx", pages: Int = 14) -> JSONObject {
    func file(_ bytes: Data) -> JSONTree {
        .object(["sha256": .string(FileHash.of(bytes)), "bytes": .number(Double(bytes.count)), "pages": .number(Double(pages))])
    }
    return JSONObject([
        ("version", .number(1)), ("pdf", file(pdf)), ("text", text.map(file) ?? .null), ("original", original.map(file) ?? .null),
        ("source", .object(["type": .string(type), "name": .string("OPORD.docx"), "bytes": .number(9)])),
    ])
}

func info(_ data: JSONObject) -> DocumentInfo { DocumentInfo(.object(data))! }

struct DocumentFilesTests {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ezpz-docs-\(UUID().uuidString)", directoryHint: .isDirectory)
    let server = StubFiles()
    let pdf = Data("%PDF-1.7 opord".utf8)

    func files() -> DocumentFiles { DocumentFiles(dir: dir, source: server) }

    @Test func aFileIsFetchedOnceCheckedAndThereAfterARestart() async throws {
        let text = Data(#"{"version":1,"pages":["LZ HAWK",""],"truncated":false}"#.utf8)
        let doc = info(documentData(pdf: pdf, text: text))
        server.put("7.pdf", pdf)
        server.put("7.text", text)
        let store = files()
        let file = try await store.pdf(doc, at: .library(id: 7))
        #expect(try Data(contentsOf: file) == pdf && file.lastPathComponent == "\(doc.pdf).pdf")
        #expect(try await store.text(doc, at: .library(id: 7))?.pages == ["LZ HAWK", ""])
        _ = try await store.pdf(doc, at: .library(id: 7))
        // Another launch, and the same document in a pack: the file is the same one.
        let again = files()
        _ = try await again.pdf(doc, at: .pack("p", item: "doc-1"))
        #expect(server.asked == ["7.pdf", "7.text"])
        let backup = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(backup == true)
    }

    @Test func aFileThatIsNotTheOneNamedIsRefusedAndNotKept() async throws {
        let doc = info(documentData(pdf: pdf))
        server.put("7.pdf", Data("%PDF-1.7 another".utf8))
        let store = files()
        await #expect(throws: DocumentFileError.self) { try await store.pdf(doc, at: .library(id: 7)) }
        #expect(await !store.isKept(doc.pdf))
        server.put("7.pdf", pdf)
        _ = try await store.pdf(doc, at: .library(id: 7))
        #expect(await store.isKept(doc.pdf))
    }

    @Test func theLongestUnopenedGoesFirstAndAPinnedOneStays() async throws {
        let now = Mutex(1_000_000.0)
        let store = DocumentFiles(
            dir: dir, source: server, maxBytes: 250,
            clock: {
                now.withLock {
                    $0 += 10
                    return Date(timeIntervalSince1970: $0)
                }
            })
        let docs = (0..<4).map { i in Data(repeating: UInt8(i), count: 100) }
        for (i, bytes) in docs.enumerated() { server.put("\(i).pdf", bytes) }
        let all = docs.map { info(documentData(pdf: $0)) }
        _ = try await store.pdf(all[0], at: .library(id: 0))
        await store.pin(all[0], true)
        for i in 1..<4 { _ = try await store.pdf(all[i], at: .library(id: i)) }
        #expect(await store.isKept(all[0].pdf))
        #expect(await !store.isKept(all[1].pdf))
        #expect(await store.isKept(all[3].pdf))
        #expect(await DocumentFiles(dir: dir, source: server).pinned() == [all[0].pdf])
        await store.pin(all[0], false)
        #expect(await store.heldBytes <= 250)
    }

    @Test func whatALibraryDocumentDeletedSinceNamedGoesAndAPacksIsLeft() async throws {
        let (mine, theirs) = (info(documentData(pdf: pdf)), info(documentData(pdf: Data("%PDF- pack".utf8))))
        server.put("7.pdf", pdf)
        server.put("doc-1.pdf", Data("%PDF- pack".utf8))
        let store = files()
        _ = try await store.pdf(mine, at: .library(id: 7))
        _ = try await store.pdf(theirs, at: .pack("p", item: "doc-1"))
        await store.prune(library: [mine.pdf])
        #expect(await store.isKept(mine.pdf))
        await store.prune(library: [])
        #expect(await !store.isKept(mine.pdf))
        #expect(await store.isKept(theirs.pdf))
    }

    @Test func aFileFetchedAcrossASignOutIsNotKept() async throws {
        let doc = info(documentData(pdf: pdf))
        server.put("7.pdf", pdf)
        let gate = ManualWait()
        server.hold(gate)
        let store = files()
        let asking = Task { try await store.pdf(doc, at: .library(id: 7)) }
        while gate.count == 0 { await Task.yield() }
        await store.clear()
        gate.release()
        await #expect(throws: DocumentFileError.self) { try await asking.value }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func aHashThatIsNotOneIsNoFile() {
        #expect(DocumentInfo(.object(["pdf": .object(["sha256": .string("../../etc/passwd")])])) == nil)
        #expect(!DocumentInfo.isHash(String(repeating: "A", count: 64)))
        #expect(info(documentData(pdf: pdf)).detail == "14 pages · from Word")
        #expect(info(documentData(pdf: pdf, type: "pdf", pages: 1)).detail == "1 page · PDF")
        #expect(info(documentData(pdf: pdf, type: "newer", pages: 1203)).detail == "1,203 pages")
    }
}

@MainActor
final class StubDocuments: DocumentApi {
    var calls: [String] = []
    var error: (any Error)?
    var revision = 1
    var data = documentData(pdf: Data("%PDF- one".utf8))
    var wholeFails = false
    var name = "OPORD"

    private func made(_ call: String) throws -> DocumentSummary {
        calls.append(call)
        if let error { throw error }
        return summary
    }
    private var summary: DocumentSummary {
        try! DocumentSummary.read(
            JSONTree.parse(
                """
                {"id": 7, "name": "\(name)", "client_uuid": "u", "revision": \(revision), "created_at": "2026-12-01T10:00:00",
                 "updated_at": "2026-12-01T10:00:00", "pages": 14, "bytes": 9, "source_type": "docx", "has_text": true, "has_original": true}
                """))
    }
    func upload(_ file: DocumentFile, clientUuid: String, name: String?) async throws -> DocumentSummary {
        try made("upload \(file.name) \(clientUuid) \(name ?? "-")")
    }
    func document(_ id: Int) async throws -> DocumentFull {
        if wholeFails { throw ApiError.network("x", requestMayHaveBeenSent: false) }
        return DocumentFull(document: summary, data: data)
    }
    func rename(_ id: Int, _ revision: Int?, name: String) async throws -> DocumentSummary {
        self.revision += 1
        self.name = name
        return try made("rename \(id) \(revision ?? -1) \(name)")
    }
    func newVersion(_ id: Int, _ revision: Int?, _ file: DocumentFile) async throws -> DocumentSummary {
        self.revision += 1
        return try made("version \(id) \(revision ?? -1)")
    }
    func delete(_ id: Int, _ revision: Int?) async throws { _ = try made("delete \(id)") }
    func uploadToPack(_ pack: String, item: String, _ file: DocumentFile, name: String?, user: Int) async throws {
        _ = try made("pack \(pack) \(item) \(user)")
    }
    func newPackVersion(_ pack: String, item: String, _ file: DocumentFile, user: Int) async throws { _ = try made("packversion \(item)") }
    func savePackItem(_ pack: String, item: String, name: String, user: Int) async throws { _ = try made("save \(item) \(name)") }
}

@MainActor
struct DocumentsWorkspaceTests {
    let api = StubDocuments()
    let store = InMemorySyncStore()
    let files = StubFiles()
    let documents: DocumentsWorkspace
    let file = DocumentFile(name: "OPORD.docx", bytes: Data("x".utf8))

    init() async {
        documents = DocumentsWorkspace(
            api: api, sync: SyncRepository(store: store),
            files: DocumentFiles(
                dir: FileManager.default.temporaryDirectory.appending(path: "ezpz-docs-\(UUID().uuidString)"), source: files))
        await documents.allowed(documents: true, cloudSave: true)
    }

    @Test func anUploadIsHeldAtOnceAndItsFileIsRead() async throws {
        #expect(await documents.upload(file, name: " OPORD 24-03 ", uuid: "u") == .done)
        #expect(api.calls == ["upload OPORD.docx u OPORD 24-03"])
        #expect(documents.library.map(\.name) == ["OPORD"])
        #expect(documents.library[0].status == .synced)
        let shown = try #require(documents.state(.library(uuid: "u")).shown)
        #expect(shown.at == .library(id: 7) && shown.info.pages == 14)
        #expect(try await store.transaction { try $0.outbox().count } == 0, "nothing is ever queued")
        // One whose record could not be asked for now comes with the pull.
        api.wholeFails = true
        #expect(await documents.upload(file, name: nil, uuid: "v") == .done)
        #expect(documents.library.map(\.uuid) == ["u"])
    }

    @Test func aRenameKeepsTheFilesAndAnOlderAnswerChangesNothing() async throws {
        _ = await documents.upload(file, name: nil, uuid: "u")
        #expect(await documents.rename("u", to: " Annex C ") == .done)
        #expect(api.calls.last == "rename 7 1 Annex C")
        #expect(documents.library[0].name == "Annex C" && documents.library[0].baseRevision == 2)
        #expect(documents.state(.library(uuid: "u")).shown?.info.pages == 14)
        try await SyncRepository(store: store).take(.document, "u", serverId: 7, revision: 1, name: "OLD", data: nil)
        await documents.reload()
        #expect(documents.library[0].name == "Annex C")
        #expect(await documents.rename("u", to: "  ").refusal == "Enter a name.")
    }

    @Test func refusalsAreInWordsAndNothingWaits() async {
        api.error = ApiError.network("offline", requestMayHaveBeenSent: false)
        #expect(await documents.upload(file, name: nil, uuid: "u").refusal == DocumentsWorkspace.Words.offline)
        api.error = ApiError(status: 400, code: "password_protected", message: "This PDF needs a password.")
        #expect(await documents.upload(file, name: nil, uuid: "u").refusal == "This PDF needs a password.")
        api.error = ApiError(status: 500, code: nil, message: "TypeError: NoneType")
        #expect(await documents.upload(file, name: nil, uuid: "u").refusal == DocumentsWorkspace.Words.uploadFailed)
        let large = DocumentFile(name: "a.pdf", bytes: Data(count: DocumentLimits.upload + 1))
        #expect(await documents.upload(large, name: nil, uuid: "u").refusal == DocumentsWorkspace.Words.tooLarge)
        #expect(await documents.rename("nobody", to: "X").refusal == DocumentsWorkspace.Words.gone)
        #expect(documents.library.isEmpty && documents.working.isEmpty)
    }

    @Test func aDeleteLetsGoOfTheRecordAndItsFile() async throws {
        let pdf = Data("%PDF- one".utf8)
        files.put("7.pdf", pdf)
        _ = await documents.upload(file, name: nil, uuid: "u")
        let shown = try #require(documents.state(.library(uuid: "u")).shown)
        _ = try await documents.files.pdf(shown.info, at: shown.at)
        api.error = ApiError(status: 404, code: "not_found", message: "x")  // gone there already
        #expect(await documents.delete("u") == .done)
        #expect(documents.library.isEmpty)
        #expect(await !documents.files.isKept(shown.info.pdf))
        #expect(documents.state(.library(uuid: "u")) == .gone(DocumentsWorkspace.Words.gone))
    }

    @Test func aPacksDocumentIsMadeForTheAccountThePacksRunFor() async {
        #expect(await documents.upload(file, name: nil, to: "p", item: "doc-1").refusal == DocumentsWorkspace.Words.packNotOpen)
        documents.packUser = { 3 }
        var asked = 0
        documents.refreshPack = { asked += 1 }
        #expect(await documents.upload(file, name: nil, to: "p", item: "doc-1") == .done)
        #expect(api.calls == ["pack p doc-1 3"] && asked == 1)
        api.error = ApiError(status: 423, code: "pack_finished", message: "x")
        #expect(await documents.newVersion(of: "doc-1", in: "p", file).refusal?.isEmpty == false)
        #expect(documents.state(.pack("p", item: "doc-1")) == .gone(DocumentsWorkspace.Words.packClosed))
    }

    @Test func aPulledDocumentIsHeldAndOneIsNeverQueued() async throws {
        let sync = SyncRepository(store: store)
        await #expect(throws: StoreError.self) { try await sync.create(.document, name: "X", data: JSONObject()) }
        await #expect(throws: StoreError.self) { try await sync.edit(.document, "u", name: "X") }
        await #expect(throws: StoreError.self) { try await sync.delete(.document, "u") }
        await #expect(throws: StoreError.self) { try await sync.forget(.lz, "u") }
        let data = api.data
        try await store.transaction { tx in
            let change = SyncChange(
                type: "document", id: 9, clientUuid: "w", revision: 2, deleted: false, name: "ANNEX", seq: 4, data: .object(data))
            _ = try SyncEngine.apply(change, nil, ids: RandomIds(), tx)
        }
        await documents.reload()
        #expect(documents.library.map(\.name) == ["ANNEX"])
        try await store.transaction { tx in
            let gone = SyncChange(type: "document", id: 9, clientUuid: "w", revision: 3, deleted: true, name: "", seq: 5)
            _ = try SyncEngine.apply(gone, nil, ids: RandomIds(), tx)
        }
        await documents.reload()
        #expect(documents.library.isEmpty)
    }
}

/// What a file is, and where a document may go (the web's detectImport.js and documentRules).
@MainActor
struct DocumentImportTests {
    static func zip(_ entries: [(String, String)]) throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        for (name, text) in entries {
            let bytes = Data(text.utf8)
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(bytes.count)) { at, size in
                bytes.subdata(in: Int(at)..<Int(at) + size)
            }
        }
        return archive.data!
    }

    static func type(_ name: String, _ bytes: Data) -> String? {
        if case .document(let type)? = ImportDetect.detect(fileName: name, bytes: bytes).found { type } else { nil }
    }

    @Test func aDocumentIsToldByItsContent() throws {
        let office = "[Content_Types].xml"
        #expect(Self.type("x.bin", Data("junk\n%PDF-1.7".utf8)) == "pdf")
        #expect(Self.type("OPORD.zip", try Self.zip([(office, ""), ("word/document.xml", "")])) == "docx")
        #expect(Self.type("a.docx", try Self.zip([(office, ""), ("word/document.xml", ""), ("word/vbaProject.bin", "")])) == "docm")
        #expect(Self.type("a", try Self.zip([(office, ""), ("xl/workbook.xml", "")])) == "xlsx")
        #expect(Self.type("a", try Self.zip([("mimetype", "application/vnd.oasis.opendocument.presentation")])) == "odp")
        #expect(Self.type("a.msnx", try Self.zip([("mimetype", "application/epub+zip")])) == nil)
        let ole = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        #expect(Self.type("a.xls", ole) == "xls" && Self.type("a", ole) == "office")
        #expect(Self.type("a.pgw", Data([0xFF, 0xD8, 0xFF, 0xE0])) == "jpeg")
        #expect(Self.type("a", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) == "png")
        #expect(Self.type("a", Data("{\\rtf1".utf8)) == "rtf")
        #expect(Self.type("a.csv", Data("a,b\r\n".utf8)) == "csv" && Self.type("a.log", Data("a,b".utf8)) == nil)
        #expect(ImportDetect.detect(fileName: "a.txt", bytes: Data([0x41, 0x00])).error?.contains("not text") == true)
        #expect(ImportDetect.detect(fileName: "a.tif", bytes: Data([0x49, 0x49, 0x2A, 0x00])).error?.contains("on the web only") == true)
        #expect(ImportDetect.documentName("/tmp/OPORD 24-03.final.pdf") == "OPORD 24-03.final")
        #expect(ImportDetect.documentName(".pdf") == ".pdf")
    }

    let queue = ImportQueue()
    let pdf = Data("%PDF-1.7".utf8)

    @Test func aDocumentGoesToTheOpenPackElseTheLibraryNeverTheSession() async {
        queue.documentRules = { DocumentRules(on: true, saves: true, pack: "OP DK") }
        await queue.add([("OPORD.pdf", pdf), ("a.docx", try! Self.zip([("[Content_Types].xml", ""), ("word/document.xml", "")]))])
        #expect(queue.waiting[0].places == [.pack, .library] && queue.waiting[0].destination == .pack)
        #expect(queue.waiting[1].detected.error?.contains("cannot turn this file into a PDF") == true)
        queue.documentRules = { DocumentRules(on: true, packRefuses: "This pack is finished.") }
        await queue.add([("b.pdf", pdf)])
        #expect(queue.waiting[2].detected.error?.hasSuffix("nowhere to go. This pack is finished.") == true)
        queue.documentRules = { DocumentRules() }
        await queue.add([("c.pdf", pdf)])
        #expect(queue.waiting[3].detected.error == ImportDetect.notOurs)
    }

    @Test func oneThatFailedStaysUnderItsIdentityAndIsTriedAgain() async {
        queue.documentRules = { DocumentRules(on: true, saves: true) }
        var tries: [String] = []
        var answer: String? = "The document did not reach the server."
        queue.bringDocument = { _, _, name, destination, identity in
            tries.append("\(name) \(destination) \(identity)")
            return answer
        }
        await queue.add([("OPORD.pdf", pdf)])
        await queue.run()
        #expect(queue.isOpen && queue.waiting[0].failure == answer && queue.outcomes.isEmpty)
        answer = nil
        await queue.run()
        #expect(!queue.isOpen && queue.takeOutcomes() == ["Uploaded “OPORD”."])
        #expect(tries.count == 2 && tries[0] == tries[1])
    }

    @Test func oneMeantForAPackThatWentGoesToTheLibrary() async {
        queue.documentRules = { DocumentRules(on: true, saves: true, pack: "OP DK") }
        await queue.add([("OPORD.pdf", pdf)])
        queue.documentRules = { DocumentRules(on: true, saves: true) }
        var went: ImportDestination?
        queue.bringDocument = { _, _, _, destination, _ in
            went = destination
            return nil
        }
        await queue.run()
        #expect(went == .library)
    }
}
