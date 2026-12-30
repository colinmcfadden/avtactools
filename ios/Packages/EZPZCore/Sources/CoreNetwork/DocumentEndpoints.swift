import CoreJS
import Foundation

// Documents (docs/DOCUMENTS.md §6, §7; Android's `DocumentEndpoints.kt`). The server makes a document from the file it is sent and
// keeps it as a PDF with its page text: a client never sends a document's content, so nothing about one is queued in the sync engine's
// outbox. An upload, a rename, a new version and a deletion are made online, and the change then comes back through the feed like any
// other (`document`), or through the pack's log. Every Library route needs the `documents` entitlement (403 `feature_disabled` without
// it) and a write `cloud_save` too; a pack's document is read by every member.

/// The most each part of a document may hold, the server's own limits: a file sent, the PDF, its page text (2,000,000 characters of at
/// most four bytes, with the JSON round them), and the original (an upload, or a picture encoded again and a little larger).
public enum DocumentLimits {
    public static let upload = 25 * 1024 * 1024
    public static let pdf = 50 * 1024 * 1024
    public static let text = 9 * 1024 * 1024
    public static let original = pdf
}

/// A file to upload as a document: its name (the server takes the title from it) and its bytes.
public struct DocumentFile: Sendable, Equatable {
    public var name: String
    public var bytes: Data

    public init(name: String, bytes: Data) {
        self.name = name
        self.bytes = bytes
    }
}

/// A document without what names its files (`/api/documents`).
public struct DocumentSummary: ServerBody, Equatable {
    public var summary: RecordSummary
    public var pages: Int
    public var bytes: Int
    /// What was uploaded: `pdf`, `docx`, …, or what a newer server adds.
    public var sourceType: String
    public var hasText: Bool
    public var hasOriginal: Bool

    public init(
        summary: RecordSummary, pages: Int, bytes: Int, sourceType: String, hasText: Bool, hasOriginal: Bool = false
    ) {
        self.summary = summary
        self.pages = pages
        self.bytes = bytes
        self.sourceType = sourceType
        self.hasText = hasText
        self.hasOriginal = hasOriginal
    }

    public init(fields f: inout Fields) throws(BodyError) {
        summary = try RecordSummary(fields: &f)
        pages = try f.int("pages")
        bytes = try f.int("bytes")
        sourceType = try f.string("source_type")
        hasText = try f.bool("has_text")
        hasOriginal = try f.bool("has_original", default: false)
    }
}

/// One document with the JSON that names its files by their hashes, kept whole.
public struct DocumentFull: ServerBody {
    public var document: DocumentSummary
    public var data: JSONObject

    public init(document: DocumentSummary, data: JSONObject) {
        self.document = document
        self.data = data
    }

    public init(fields f: inout Fields) throws(BodyError) {
        document = try DocumentSummary(fields: &f)
        data = try f.object("data")
    }
}

/// Each page's text as the server read it, for find; `truncated` when reading stopped short and later pages have none.
public struct DocumentText: Sendable, Equatable {
    public var pages: [String?]
    public var truncated: Bool

    public init(pages: [String?], truncated: Bool = false) {
        self.pages = pages
        self.truncated = truncated
    }

    /// The page text of a file fetched as bytes. A page that is not text is none, as the web reads it.
    public init(reading bytes: Data) throws {
        guard let object = try? JSONTree.parse(utf8: bytes).objectValue, let pages = object["pages"]?.arrayValue else {
            throw ApiError(status: 200, code: "unreadable_response", message: "The document's text could not be read.")
        }
        self.pages = pages.map(\.stringValue)
        truncated = object["truncated"]?.boolValue == true
    }
}

extension ApiClient {
    private func upload(
        _ path: String, _ form: [(String, String)], _ file: DocumentFile, headers: [(String, String)] = [], asUser: Int? = nil
    ) async throws -> ApiResponse {
        // Refused here rather than after minutes of sending. The server converts an Office file, which can take a minute or two.
        guard file.bytes.count <= DocumentLimits.upload else {
            throw ApiError(status: 413, code: "file_too_large", message: "This file is larger than 25 MB, the most a document can be.")
        }
        return try await execute(
            Call(
                "POST", path, form: form, file: FormFile(field: "file", name: file.name, bytes: file.bytes), headers: headers,
                timeout: Self.heavyTimeoutSeconds, asUser: asUser))
    }

    private func bytes(_ path: String, _ max: Int, asUser: Int? = nil) async throws -> Data {
        try await execute(Call("GET", path, maxBytes: max, asUser: asUser)).body
    }

    private func headers(_ revision: Int?, _ key: String) -> [(String, String)] {
        (revision.map { [("If-Match", "\"\($0)\"")] } ?? []) + [("Idempotency-Key", key)]
    }

    // MARK: The Library's

    /// The caller's documents, newest change first.
    public func listDocuments() async throws -> [DocumentSummary] { try decodeList(try await execute(Call("GET", "/api/documents"))) }

    public func getDocument(id: Int) async throws -> DocumentFull { try decode(try await execute(Call("GET", "/api/documents/\(id)"))) }

    /// Uploads `file`. `clientUuid` is this device's identity for the new record, so an upload sent again after a lost answer is the
    /// first record (`created` false) and nothing is converted twice. `name` defaults to the file's less its extension.
    public func uploadDocument(
        _ file: DocumentFile, clientUuid: String, name: String? = nil, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> Saved<DocumentSummary> {
        let form = [("client_uuid", clientUuid)] + (name.map { [("name", $0)] } ?? [])
        let response = try await upload("/api/documents", form, file, headers: headers(nil, idempotencyKey))
        return Saved(value: try decode(response), created: response.status == 201)
    }

    public func renameDocument(
        id: Int, baseRevision: Int?, name: String, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> DocumentSummary {
        try decode(
            try await execute(
                Call("PUT", "/api/documents/\(id)", body: .object(["name": .string(name)]), headers: headers(baseRevision, idempotencyKey)))
        )
    }

    /// A new version from `file`, under the same name and identity.
    public func newDocumentVersion(
        id: Int, baseRevision: Int?, _ file: DocumentFile, idempotencyKey: String = ApiClient.newKey()
    ) async throws -> DocumentSummary {
        try decode(try await upload("/api/documents/\(id)/version", [], file, headers: headers(baseRevision, idempotencyKey)))
    }

    public func deleteDocument(id: Int, baseRevision: Int? = nil, idempotencyKey: String = ApiClient.newKey()) async throws {
        _ = try await execute(Call("DELETE", "/api/documents/\(id)", headers: headers(baseRevision, idempotencyKey)))
    }

    public func documentPdf(id: Int) async throws -> Data { try await bytes("/api/documents/\(id)/pdf", DocumentLimits.pdf) }

    /// The page text file as the server keeps it, to check against the hash its record names. A scan has none: 404 `no_text`.
    public func documentTextFile(id: Int) async throws -> Data { try await bytes("/api/documents/\(id)/text", DocumentLimits.text) }

    /// The file a document was made from. One that keeps only its PDF is 404 `no_original`.
    public func documentOriginal(id: Int) async throws -> Data {
        try await bytes("/api/documents/\(id)/original", DocumentLimits.original)
    }

    // MARK: A pack's

    /// Uploads `file` into the pack as `item`, the id a try again after a lost answer is sent under, so it is the same item.
    public func uploadPackDocument(
        _ uuid: String, item: String, _ file: DocumentFile, name: String? = nil, summary: String? = nil, asUser: Int? = nil
    ) async throws -> Saved<PackItemReply> {
        _ = try PackPaths.item(uuid, item)
        let form = [("item", item)] + [("name", name), ("summary", summary)].compactMap { pair in pair.1.map { (pair.0, $0) } }
        let response = try await upload("\(PackPaths.pack(uuid))/documents", form, file, asUser: asUser)
        return Saved(value: try decode(response), created: response.status == 201)
    }

    /// A new version of a pack's document, under the same name and item. The same file again changes nothing.
    public func newPackDocumentVersion(_ uuid: String, item: String, _ file: DocumentFile, asUser: Int? = nil) async throws -> PackItemReply
    {
        try decode(try await upload("\(PackPaths.item(uuid, item))/version", [], file, asUser: asUser))
    }

    public func packDocumentPdf(_ uuid: String, item: String, asUser: Int? = nil) async throws -> Data {
        try await bytes("\(PackPaths.item(uuid, item))/pdf", DocumentLimits.pdf, asUser: asUser)
    }

    public func packDocumentTextFile(_ uuid: String, item: String, asUser: Int? = nil) async throws -> Data {
        try await bytes("\(PackPaths.item(uuid, item))/text", DocumentLimits.text, asUser: asUser)
    }

    public func packDocumentOriginal(_ uuid: String, item: String, asUser: Int? = nil) async throws -> Data {
        try await bytes("\(PackPaths.item(uuid, item))/original", DocumentLimits.original, asUser: asUser)
    }
}
