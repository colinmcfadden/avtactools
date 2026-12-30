import CoreFormats
import CoreModel
import Foundation
import Observation

/// Where a file brought in goes, as the review offers it.
public enum ImportDestination: String, Sendable, CaseIterable {
    /// Into the open Mission Pack.
    case pack
    /// Saved, and synced to the person's other devices.
    case library
    /// Held in memory for now only: never saved, gone at sign-out.
    case session
    /// In the sealed file on this device, gone at sign-out: where an account that cannot save threats keeps them.
    case device
}

/// One file waiting in the review: what it is, the name it would be brought in under (the person may change it), and where it goes.
public struct WaitingFile: Identifiable, Sendable {
    public let id: Int
    public var fileName: String
    public var size: Int
    public var detected: ImportDetect.Detected
    public var name: String
    public var destination: ImportDestination?
    /// The places this kind of file may go; one place is said, not offered.
    public var places: [ImportDestination]
    let bytes: Data
    /// A document's identity, made once and kept through every try of it, so one sent again after a lost answer is the same document.
    let identity = UUID().uuidString.lowercased()
    /// Why the last try to bring it in failed: it stays in the review, to be tried again.
    public var failure: String?

    /// What is kept of a document, said in the review.
    public var kept: String? {
        if case .document(let type)? = detected.found { DocumentWords.kept(type) } else { nil }
    }
}

/// What this account and server make of a document brought in (the web's `documentRules`).
public struct DocumentRules: Sendable, Equatable {
    /// The account has documents; it can keep them in a Library (cloud save); the server's converter runs.
    public var on: Bool
    public var saves: Bool
    public var converts: Bool
    /// The open pack's name, when this person can change it; or why it takes nothing.
    public var pack: String?
    public var packRefuses: String?

    public init(on: Bool = false, saves: Bool = false, converts: Bool = false, pack: String? = nil, packRefuses: String? = nil) {
        self.on = on
        self.saves = saves
        self.converts = converts
        self.pack = pack
        self.packRefuses = packRefuses
    }

    /// Where a document can go: the open pack first, else the Library, never this session.
    var places: [ImportDestination] { (pack == nil ? [] : [.pack]) + (saves ? [.library] : []) }

    /// Why a document of `type` cannot be brought in, or nil.
    func refusal(_ type: String) -> String? {
        if !on { return ImportDetect.notOurs }
        if DocumentWords.needsConversion(type), !converts {
            return "This server cannot turn this file into a PDF. Save it as a PDF and upload that."
        }
        if places.isEmpty {
            return
                "Cloud save is off for this account, so a document has nowhere to go. \(packRefuses ?? "Open a Mission Pack to upload it there.")"
        }
        return nil
    }
}

/// The files brought in and waiting for the person's answer (Android's `IncomingFiles` and `IncomingViewModel`, the web's `useImports`).
/// Every way in (the Import menu, a file another app opened with this one, a drop on the map) goes through the same review: nothing is
/// brought in until the person presses *Import*, and closing the review brings nothing in.
@MainActor
@Observable
public final class ImportQueue {
    public private(set) var waiting: [WaitingFile] = []
    /// Files refused before they were read (too many, too large), said once.
    public var refusedNote: String?
    /// What each file came to, said once the review has closed.
    public private(set) var outcomes: [String] = []
    public private(set) var importing = false
    @ObservationIgnored private var nextId = 1
    /// Moved on by a sign-out: what was read or brought in across one is dropped, not handed to the next person.
    @ObservationIgnored private var generation = 0

    /// What each kind is brought in by; the app sets them.
    @ObservationIgnored public var bringMission: (_ fileName: String, _ bytes: Data) async -> Bool = { _, _ in false }
    @ObservationIgnored public var bringRoutes: (_ file: RouteFiles.RouteFile, _ name: String) async -> Bool = { _, _ in false }
    @ObservationIgnored public var bringPoints: (_ set: LocalPointSet, _ name: String, _ library: Bool) async -> Bool = { _, _, _ in false }
    @ObservationIgnored public var bringOverlay: (_ overlay: Overlay, _ name: String) -> Bool = { _, _ in false }
    /// Brings a `.ths` in as a set of its own called `name`.
    @ObservationIgnored public var bringThreats: (_ threats: [Threat], _ name: String) -> Bool = { _, _ in false }
    /// Where threats go on this account: its Library, only this device for one that saves nothing, or nil for an account without threats.
    @ObservationIgnored public var threatsPlace: () -> ImportDestination? = { nil }
    /// Uploads a document called `name` under the identity its file has here, to the Library or the open pack; why not, in words, or nil.
    @ObservationIgnored public var bringDocument:
        (_ fileName: String, _ bytes: Data, _ name: String, _ destination: ImportDestination, _ identity: String) async -> String? = {
            _, _, _, _, _ in "Documents are not turned on for your account."
        }
    /// What this account and server make of a document, asked as it is read and again as it goes.
    @ObservationIgnored public var documentRules: () -> DocumentRules = { DocumentRules() }
    /// Said once the review has closed, kept while a file that failed holds it open.
    @ObservationIgnored private var said: [String] = []

    public static let maxFiles = 5
    public nonisolated static let maxBytes = 32 * 1024 * 1024

    public init() {}

    public var isOpen: Bool { !waiting.isEmpty }

    /// Reads `files` and puts them in the review. Each is read off the main actor; the review opens once all are. One brought in from the
    /// Library's own page goes there first (`prefer`), where it may.
    public func add(_ files: [(name: String, bytes: Data)], prefer: ImportDestination? = nil) async {
        var refused = 0
        var kept = files
        if kept.count > Self.maxFiles {
            refused += kept.count - Self.maxFiles
            kept = Array(kept.prefix(Self.maxFiles))
        }
        let tooLarge = kept.filter { $0.bytes.count > Self.maxBytes }.count
        refused += tooLarge
        kept.removeAll { $0.bytes.count > Self.maxBytes }
        if refused > 0 {
            refusedNote =
                "\(refused) file\(refused == 1 ? " was" : "s were") left out: at most \(Self.maxFiles) at a time, each under 32 MB."
        }
        let started = generation
        for file in kept {
            let (file, detected) = await Task.detached {
                let file = Self.readable(file)
                return (file, ImportDetect.detect(fileName: file.name, bytes: file.bytes))
            }.value
            guard generation == started else { return }
            let threats = threatsPlace()
            let rules = documentRules()
            let places = Self.places(detected.found, threats: threats, documents: rules)
            waiting.append(
                WaitingFile(
                    id: nextId, fileName: file.name, size: file.bytes.count,
                    detected: Self.offered(detected, threats: threats, documents: rules),
                    name: detected.name, destination: prefer.flatMap { places.contains($0) ? $0 : nil } ?? places.first, places: places,
                    bytes: file.bytes))
            nextId += 1
        }
    }

    /// A phone's photo (HEIC), which the server does not take, as the JPEG it would be sent as: turned upright, with no metadata.
    nonisolated static func readable(_ file: (name: String, bytes: Data)) -> (name: String, bytes: Data) {
        guard DocumentDetect.isHeic(file.bytes), let jpeg = DocumentDetect.jpeg(ofHeic: file.bytes) else { return file }
        return (ImportDetect.documentName(file.name) + ".jpg", jpeg)
    }

    static func places(
        _ found: ImportDetect.Found?, threats: ImportDestination?, documents: DocumentRules = DocumentRules()
    ) -> [ImportDestination] {
        switch found {
        case .points: [.library, .session]
        case .mission, .routes: [.library]
        case .overlay: [.session]
        case .threats: threats.map { [$0] } ?? []
        case .document: documents.places
        case nil: []
        }
    }

    /// A threat file an account without threats, or any account, cannot bring in is refused in words.
    /// And so is a document this account or server has nowhere to put, or cannot turn into a PDF.
    static func offered(
        _ detected: ImportDetect.Detected, threats: ImportDestination?, documents: DocumentRules = DocumentRules()
    ) -> ImportDetect.Detected {
        if case .document(let type) = detected.found, let why = documents.refusal(type) {
            var refused = detected
            refused.found = nil
            refused.error = why
            return refused
        }
        guard case .threats(let found) = detected.found else { return detected }
        var refused = detected
        refused.found = nil
        if threats == nil {
            refused.error = "Threats are turned off for this account, so this file cannot be brought in."
        } else if found.count > ThreatsWorkspace.maxImport {
            refused.error =
                "This file holds \(found.count.formatted(.number.locale(Locale(identifier: "en_US")))) threats; the most it can import is 1,000."
        } else {
            return detected
        }
        return refused
    }

    public func rename(_ id: Int, _ name: String) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting[i].name = name
    }

    public func setDestination(_ id: Int, _ destination: ImportDestination) {
        guard let i = waiting.firstIndex(where: { $0.id == id }), waiting[i].places.contains(destination) else { return }
        waiting[i].destination = destination
    }

    public func remove(_ id: Int) { waiting.removeAll { $0.id == id } }

    /// How many of the waiting files would be brought in.
    public var importable: Int { waiting.filter { $0.detected.found != nil }.count }

    /// Brings in every file that can be, each where the review says, then closes the review and says what each came to.
    public func run() async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        let started = generation
        settleDocuments()
        for file in waiting {
            guard generation == started else { return }
            guard let found = file.detected.found else {
                if file.failure == nil { waiting.removeAll { $0.id == file.id } }
                continue
            }
            let name = file.name
            if case .document = found {
                guard let destination = file.destination else { continue }
                let why = await bringDocument(file.fileName, file.bytes, name, destination, file.identity)
                guard generation == started else { return }
                if let why {
                    if let i = waiting.firstIndex(where: { $0.id == file.id }) { waiting[i].failure = why }
                } else {
                    said.append("Uploaded “\(name)”.")
                    waiting.removeAll { $0.id == file.id }
                }
                continue
            }
            let ok: Bool
            switch found {
            case .mission: ok = await bringMission(file.fileName, file.bytes)
            case .routes(let routes): ok = await bringRoutes(routes, name)
            case .points(let set): ok = await bringPoints(set, name, file.destination == .library)
            case .overlay(let overlay): ok = bringOverlay(overlay, name)
            case .threats(let threats): ok = bringThreats(threats, name)
            case .document: continue
            }
            guard generation == started else { return }
            said.append(ok ? "Brought in \(file.fileName)." : "\(file.fileName) was not brought in.")
            waiting.removeAll { $0.id == file.id }
        }
        // A document that did not go stays, with why, to be tried again.
        if waiting.isEmpty { close() }
    }

    /// One meant for a pack that is no longer open, or no longer takes it, goes to the Library, or says it has nowhere to go.
    private func settleDocuments() {
        let rules = documentRules()
        for i in waiting.indices {
            guard case .document(let type)? = waiting[i].detected.found else { continue }
            waiting[i].failure = nil
            waiting[i].places = rules.places
            if waiting[i].destination.map(rules.places.contains) != true { waiting[i].destination = rules.places.first }
            if let why = rules.refusal(type) {
                waiting[i].detected.found = nil
                waiting[i].detected.error = why
                waiting[i].failure = why
            }
        }
    }

    private func close() {
        waiting = []
        outcomes += said
        said = []
    }

    /// Closes the review, bringing nothing more in.
    public func cancel() { close() }

    public func takeOutcomes() -> [String] {
        defer { outcomes = [] }
        return outcomes
    }

    public func signedOut() {
        generation += 1
        waiting = []
        outcomes = []
        said = []
        refusedNote = nil
    }
}
