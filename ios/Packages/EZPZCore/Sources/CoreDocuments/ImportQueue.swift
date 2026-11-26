import CoreFormats
import CoreModel
import Foundation
import Observation

/// Where a file brought in goes, as the review offers it.
public enum ImportDestination: String, Sendable, CaseIterable {
    /// Saved, and synced to the person's other devices.
    case library
    /// Held in memory for now only: never saved, gone at sign-out.
    case session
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
    /// Whether threats may be brought in on this account and build.
    @ObservationIgnored public var threatsOffered: () -> Bool = { false }

    public static let maxFiles = 5
    public static let maxBytes = 32 * 1024 * 1024

    public init() {}

    public var isOpen: Bool { !waiting.isEmpty }

    /// Reads `files` and puts them in the review. Each is read off the main actor; the review opens once all are.
    public func add(_ files: [(name: String, bytes: Data)]) async {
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
            let detected = await Task.detached { ImportDetect.detect(fileName: file.name, bytes: file.bytes) }.value
            guard generation == started else { return }
            let places = Self.places(detected.found)
            waiting.append(
                WaitingFile(
                    id: nextId, fileName: file.name, size: file.bytes.count, detected: Self.offered(detected, threats: threatsOffered()),
                    name: detected.name, destination: places.first, places: places, bytes: file.bytes))
            nextId += 1
        }
    }

    static func places(_ found: ImportDetect.Found?) -> [ImportDestination] {
        switch found {
        case .points: [.library, .session]
        case .mission, .routes: [.library]
        case .overlay: [.session]
        case .threats, nil: []
        }
    }

    /// Threats are not brought in on iOS yet (I6): a threat file says so rather than offering a place.
    static func offered(_ detected: ImportDetect.Detected, threats: Bool) -> ImportDetect.Detected {
        guard case .threats = detected.found else { return detected }
        var refused = detected
        refused.found = nil
        refused.error = "Threats (\(detected.summary)) arrive in a later build: bring this file in on the web for now."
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
        var said: [String] = []
        for file in waiting {
            guard generation == started else { return }
            guard let found = file.detected.found else { continue }
            let name = file.name
            let ok: Bool
            switch found {
            case .mission: ok = await bringMission(file.fileName, file.bytes)
            case .routes(let routes): ok = await bringRoutes(routes, name)
            case .points(let set): ok = await bringPoints(set, name, file.destination == .library)
            case .overlay(let overlay): ok = bringOverlay(overlay, name)
            case .threats: ok = false
            }
            said.append(ok ? "Brought in \(file.fileName)." : "\(file.fileName) was not brought in.")
        }
        guard generation == started else { return }
        waiting = []
        outcomes = said
    }

    /// Closes the review, bringing nothing in.
    public func cancel() { waiting = [] }

    public func takeOutcomes() -> [String] {
        defer { outcomes = [] }
        return outcomes
    }

    public func signedOut() {
        generation += 1
        waiting = []
        outcomes = []
        refusedNote = nil
    }
}
