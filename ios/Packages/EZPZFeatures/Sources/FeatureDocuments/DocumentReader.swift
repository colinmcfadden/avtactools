import CoreDocuments
import CoreModel
import CoreNetwork
import Foundation
import Observation
import PDFKit

/// The document being read in one viewer (docs/DOCUMENTS.md §8; Android's `DocumentViewerViewModel`): its PDF opened from the file kept on
/// the device, the page shown, and find over the page text the server read. It follows its document: a new version's PDF opens in place
/// of the old one.
@MainActor
@Observable
public final class DocumentReader {
    public enum Stage {
        case opening
        case shown(PDFDocument)
        case failed(String)
    }

    /// What find has: nothing asked for yet, the text on its way, none to search (a scan), the text, or why it could not be had.
    enum Text {
        case none, fetching, scan
        case pages([String?])
        case failed(String)
    }

    let documents: DocumentsWorkspace
    let key: DocumentKey
    private(set) var stage = Stage.opening
    /// The page in the middle of the view, from 1, and where the person asked to go.
    var page = 1 { didSet { Self.places[key] = page } }
    /// Where each document was left, while the app runs: one moved to a window of its own, or opened again, opens at its page.
    private static var places: [DocumentKey: Int] = [:]
    private(set) var pages = 0
    var goTo: PageAsked?
    private(set) var text = Text.none
    private(set) var hits = DocumentHits.none
    /// The hit gone to last, of `hits.hits`.
    private(set) var at: Int?
    var query = "" { didSet { if query != oldValue { look() } } }

    struct PageAsked: Equatable {
        var page: Int
        var asked = UUID()
    }

    @ObservationIgnored private var opened: String?
    @ObservationIgnored private var textOf: String?
    /// Return was pressed before the matches came: the first is gone to once they do.
    @ObservationIgnored private var goToFirst = false
    @ObservationIgnored private var looking: Task<Void, Never>?

    public init(_ documents: DocumentsWorkspace, _ key: DocumentKey) {
        self.documents = documents
        self.key = key
        page = Self.places[key] ?? 1
    }

    var state: DocumentState { documents.state(key) }

    /// Opens the PDF `shown` names, fetched first when it is not kept; again when it names another (a new version).
    func open(_ shown: DocumentState.Shown, again: Bool = false) async {
        guard opened != shown.info.pdf || again else { return }
        opened = shown.info.pdf
        if textOf != shown.info.text { (text, textOf, hits, at) = (.none, nil, .none, nil) }
        stage = .opening
        do {
            let file = try await documents.files.pdf(shown.info, at: shown.at)
            guard opened == shown.info.pdf else { return }
            // Opened in place: PDFKit reads a page as it is drawn. The server refused one with a password, so a locked one is damaged.
            guard let pdf = PDFDocument(url: file), !pdf.isLocked, pdf.pageCount > 0 else {
                stage = .failed("This document cannot be opened on this device.")
                return
            }
            pages = pdf.pageCount
            page = min(page, pages)
            stage = .shown(pdf)
            if !query.isEmpty { look() }
        } catch {
            if opened == shown.info.pdf {
                opened = nil
                stage = .failed(DocumentsWorkspace.words(error))
            }
        }
    }

    // MARK: Find

    /// Finds what is typed once the typing pauses, in the text fetched the first time it is asked for.
    func look() {
        looking?.cancel()
        goToFirst = false
        (hits, at) = (.none, nil)
        guard let shown = state.shown, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        looking = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await fetchText(shown)
            guard !Task.isCancelled, case .pages(let pages) = text else { return }
            let query = query
            let found = await Task.detached { DocumentSearch.find(query, in: pages) }.value
            guard !Task.isCancelled else { return }
            hits = found
            if goToFirst { step(1) }
            goToFirst = false
        }
    }

    private func fetchText(_ shown: DocumentState.Shown) async {
        if textOf == shown.info.text, case .pages = text { return }
        guard shown.info.text != nil else {
            text = .scan
            return
        }
        text = .fetching
        do {
            let read = try await documents.files.text(shown.info, at: shown.at)
            textOf = shown.info.text
            text = read.map { .pages($0.pages) } ?? .scan
        } catch {
            if !Task.isCancelled {
                text = .failed("Its text could not be fetched, so nothing can be found in it now. Try again when you are online.")
            }
        }
    }

    /// Goes to a hit's page.
    func go(to index: Int) {
        guard hits.hits.indices.contains(index) else { return }
        at = index
        goTo = PageAsked(page: hits.hits[index].page)
    }

    func step(_ by: Int) {
        guard !hits.hits.isEmpty else {
            goToFirst = true
            return
        }
        let count = hits.hits.count
        // The first press goes to the first hit from the page being read.
        let next = at.map { ($0 + by + count) % count } ?? hits.hits.firstIndex { $0.page >= page } ?? 0
        go(to: next)
    }

    var countWords: String {
        switch text {
        case .fetching: return "Looking…"
        case .scan: return "No text to search"
        case .failed: return "Not available"
        case .none: return ""
        case .pages: break
        }
        if query.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
        let count = hits.count.formatted(.number.locale(Locale(identifier: "en_US")))
        if hits.count == 0 { return "No matches" }
        return at.map { "\($0 + 1) of \(count)" } ?? "\(count) match\(hits.count == 1 ? "" : "es")"
    }
}

/// The name a document's file is given as it leaves the app: its own, with what a file system trips over made an underscore.
public enum DocumentFileName {
    public static func of(_ name: String, _ ext: String) -> String {
        var stem = String(
            name.unicodeScalars.map { scalar -> Character in
                "\\/:*?\"<>|".unicodeScalars.contains(scalar) || scalar.properties.generalCategory == .control ? "_" : Character(scalar)
            }
        ).trimmingCharacters(in: .whitespaces)
        while stem.hasPrefix(".") { stem.removeFirst() }
        while stem.hasSuffix(".") { stem.removeLast() }
        return "\(stem.isEmpty ? "Document" : stem).\(ext)"
    }
}
