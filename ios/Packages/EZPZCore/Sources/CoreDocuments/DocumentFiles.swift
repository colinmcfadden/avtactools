import CoreModel
import CoreNetwork
import CoreSync
import CryptoKit
import Foundation

/// The server's side of `DocumentFiles`: a document's PDF, its page text file and its original, each as the bytes its hash names.
public protocol DocumentFileSource: Sendable {
    func pdf(_ at: DocumentAddress) async throws -> Data
    func text(_ at: DocumentAddress) async throws -> Data
    func original(_ at: DocumentAddress) async throws -> Data
}

public struct ApiDocumentFileSource: DocumentFileSource {
    let client: ApiClient
    public init(_ client: ApiClient) { self.client = client }

    public func pdf(_ at: DocumentAddress) async throws -> Data {
        switch at {
        case .library(let id): try await client.documentPdf(id: id)
        case .pack(let pack, let item): try await client.packDocumentPdf(pack, item: item)
        }
    }
    public func text(_ at: DocumentAddress) async throws -> Data {
        switch at {
        case .library(let id): try await client.documentTextFile(id: id)
        case .pack(let pack, let item): try await client.packDocumentTextFile(pack, item: item)
        }
    }
    public func original(_ at: DocumentAddress) async throws -> Data {
        switch at {
        case .library(let id): try await client.documentOriginal(id: id)
        case .pack(let pack, let item): try await client.packDocumentOriginal(pack, item: item)
        }
    }
}

/// Why a document's file is not to hand, in words for the person.
public struct DocumentFileError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// The documents' files kept on this device (docs/DOCUMENTS.md §9.2; Android's `DocumentFiles`): each PDF, page text and original in `dir`
/// under the SHA-256 its record names, so a document opens with no signal once it has been opened, and a Library document and its copy in
/// a pack, which name the same files, are one file. Each is downloaded whole, **its hash checked against its name before it is kept** (a
/// file that is not the one named is refused, never shown), and written beside and moved into place, so a reader never meets half of one.
/// At most `maxBytes`, the longest unopened let go of first; one *kept on this device* stays past that. `clear` empties it at sign-out,
/// and a file fetched across a clear is not kept: it was the last account's. Nothing but a hash names a file, so a name the server sends
/// cannot reach outside `dir`, which is kept out of backups.
public actor DocumentFiles {
    enum Part: String, CaseIterable {
        case pdf
        case text = "json"
        case original = "bin"
    }

    private struct Entry {
        var bytes: Int
        var lastUsed: Date
    }

    /// The most the documents kept on the device may take, pinned ones apart.
    public static let maxBytes = 500 * 1024 * 1024
    private static let pins = "pins.txt"
    private static let packs = "packs.txt"

    private let dir: URL
    private let source: any DocumentFileSource
    private let maxBytes: Int
    private let clock: @Sendable () -> Date
    private var index: [String: Entry]?
    private var fetching: [String: Task<Data, any Error>] = [:]
    private var generation = 0
    private var pinnedSet: Set<String>?
    /// The hashes a pack's document was opened with, which `prune` leaves to the limit: a closed pack is not read to see whether it still
    /// names one, and its members may open it again.
    private var packSet: Set<String>?

    public init(
        dir: URL, source: any DocumentFileSource, maxBytes: Int = DocumentFiles.maxBytes, clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dir = dir
        self.source = source
        self.maxBytes = maxBytes
        self.clock = clock
    }

    // MARK: Reading

    /// The PDF `info` names, from the device when it is kept there, else fetched from `at` and checked first.
    public func pdf(_ info: DocumentInfo, at: DocumentAddress) async throws -> URL {
        try await kept(info.pdf, .pdf, at) { [source] in try await source.pdf(at) }
    }

    /// The page text `info` names, for find, or nil for a scan. One that cannot be read is let go of and refused.
    public func text(_ info: DocumentInfo, at: DocumentAddress) async throws -> DocumentText? {
        guard let hash = info.text else { return nil }
        let file = try await kept(hash, .text, at) { [source] in try await source.text(at) }
        do { return try DocumentText(reading: Data(contentsOf: file)) } catch {
            forgetFile(name(hash, .text))
            throw DocumentFileError("The document's text could not be read.")
        }
    }

    /// The file it was made from, where that is kept; nil where only its PDF is.
    public func original(_ info: DocumentInfo, at: DocumentAddress) async throws -> URL? {
        guard let hash = info.original else { return nil }
        return try await kept(hash, .original, at) { [source] in try await source.original(at) }
    }

    /// Whether the PDF `hash` names is on the device, so it opens with no signal.
    public func isKept(_ hash: String) -> Bool { indexed()[name(hash, .pdf)] != nil }

    // MARK: Keeping

    /// The files kept past the limit (*Keep on this device*), by hash.
    public func pinned() -> Set<String> {
        if let pinnedSet { return pinnedSet }
        let read = lines(Self.pins)
        pinnedSet = read
        return read
    }

    /// *Keep on this device*: `info`'s files are kept past the limit while `on`, and let go of by the limit again once not.
    public func pin(_ info: DocumentInfo, _ on: Bool) {
        let hashes = Set(info.hashes)
        let now = on ? pinned().union(hashes) : pinned().subtracting(hashes)
        pinnedSet = now
        write(Self.pins, now)
        if !on { trim(keeping: nil) }
    }

    /// Lets go of what a Library document deleted since named; `library` is every hash a live one names.
    public func prune(library: Set<String>) {
        let packs = packHashes()
        let gone = Set(indexed().keys.map(Self.hash)).subtracting(library).subtracting(packs)
        guard !gone.isEmpty else { return }
        for hash in gone { for part in Part.allCases { forgetFile(name(hash, part)) } }
        if !pinned().isDisjoint(with: gone) {
            let left = pinned().subtracting(gone)
            pinnedSet = left
            write(Self.pins, left)
        }
    }

    public func clear() {
        generation += 1
        for task in fetching.values { task.cancel() }
        fetching = [:]
        index = [:]
        pinnedSet = []
        packSet = []
        try? FileManager.default.removeItem(at: dir)
    }

    var heldBytes: Int { indexed().values.reduce(0) { $0 + $1.bytes } }

    // MARK: On disk

    private func name(_ hash: String, _ part: Part) -> String { "\(hash).\(part.rawValue)" }
    private static func hash(_ name: String) -> String { String(name.prefix(64)) }

    /// The file from the disk when it is whole there, else fetched, checked and kept. One fetch a file at a time, whoever asks.
    private func kept(
        _ hash: String, _ part: Part, _ at: DocumentAddress, _ fetch: @escaping @Sendable () async throws -> Data
    ) async throws -> URL {
        guard DocumentInfo.isHash(hash) else { throw DocumentFileError("This document names no file this device can keep.") }
        if case .pack = at, !packHashes().contains(hash) {
            packSet?.insert(hash)
            write(Self.packs, packHashes())
        }
        let name = name(hash, part)
        if let file = onDisk(name) { return file }
        let started = generation
        // A task of its own: a viewer closed while it runs does not end a fetch another window waits for, and the file is then here.
        let task =
            fetching[name]
            ?? Task {
                let bytes = try await fetch()
                guard FileHash.of(bytes) == hash else {
                    throw DocumentFileError("What came from the server was not this document. Try again.")
                }
                return bytes
            }
        fetching[name] = task
        let bytes: Data
        do { bytes = try await task.value } catch {
            if fetching[name] == task { fetching[name] = nil }
            if generation != started { throw Self.signedOut }
            throw error
        }
        guard generation == started else { throw Self.signedOut }
        if fetching[name] == task { fetching[name] = nil }
        if let file = onDisk(name) { return file }  // the other one waiting kept it first
        return try keep(name, bytes)
    }

    private static let signedOut = DocumentFileError("You signed out while the document was being fetched.")

    private func onDisk(_ name: String) -> URL? {
        guard var entry = indexed()[name] else { return nil }
        let file = dir.appending(path: name)
        guard size(file) == entry.bytes else {
            forgetFile(name)
            return nil
        }
        entry.lastUsed = clock()
        index?[name] = entry
        try? FileManager.default.setAttributes([.modificationDate: entry.lastUsed], ofItemAtPath: file.path)
        return file
    }

    private func size(_ file: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue
    }

    private func keep(_ name: String, _ bytes: Data) throws -> URL {
        let target = dir.appending(path: name)
        do {
            try makeFolder()
            try bytes.write(to: target, options: [.atomic])
        } catch { throw DocumentFileError("There is no room on this device to keep the document.") }
        _ = indexed()
        index?[name] = Entry(bytes: bytes.count, lastUsed: clock())
        trim(keeping: name)
        return target
    }

    /// The folder, made with its exclusion from backups: a mission's papers never reach a consumer cloud.
    private func makeFolder() throws {
        guard !FileManager.default.fileExists(atPath: dir.path) else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var folder = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    /// The longest unopened let go of until what is held is within the limit, never the file just asked for nor a pinned one.
    private func trim(keeping: String?) {
        var held = heldBytes
        guard held > maxBytes else { return }
        let pins = pinned()
        for (name, entry) in indexed().sorted(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            if held <= maxBytes { return }
            if name == keeping || pins.contains(Self.hash(name)) { continue }
            held -= entry.bytes
            forgetFile(name)
        }
    }

    private func forgetFile(_ name: String) {
        index?[name] = nil
        try? FileManager.default.removeItem(at: dir.appending(path: name))
    }

    private func indexed() -> [String: Entry] {
        if let index { return index }
        var found: [String: Entry] = [:]
        let parts = Set(Part.allCases.map(\.rawValue))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let pieces = name.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count == 2, DocumentInfo.isHash(String(pieces[0])), parts.contains(String(pieces[1])),
                let told = try? FileManager.default.attributesOfItem(atPath: dir.appending(path: name).path)
            else { continue }
            found[name] = Entry(
                bytes: (told[.size] as? NSNumber)?.intValue ?? 0, lastUsed: told[.modificationDate] as? Date ?? .distantPast)
        }
        index = found
        return found
    }

    private func packHashes() -> Set<String> {
        if let packSet { return packSet }
        let read = lines(Self.packs)
        packSet = read
        return read
    }

    private func lines(_ name: String) -> Set<String> {
        let text = (try? String(contentsOf: dir.appending(path: name), encoding: .utf8)) ?? ""
        return Set(text.split(separator: "\n").map(String.init).filter(DocumentInfo.isHash))
    }

    /// Kept in memory for this run if it cannot be written; after a restart the worst is a file let go of early, which costs a fetch.
    private func write(_ name: String, _ lines: Set<String>) {
        try? makeFolder()
        try? lines.sorted().joined(separator: "\n").write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
    }
}
