import CoreJS
import CoreMissionPacks
import Foundation

/// What a document's JSON says of it (docs/DOCUMENTS.md §2; Android's `DocumentInfo`), a Library record's and a pack item's alike: its
/// PDF, page text and original by their SHA-256, and what was uploaded. The server writes it, but a pack item is one any member's client
/// could have touched, so it is read loosely, and a hash that is not 64 lower-case hex digits is no file (it names one on this device).
public struct DocumentInfo: Sendable, Equatable {
    public var pdf: String
    public var pdfBytes: Int
    public var pages: Int
    /// The page text's hash, or nil for a scan (nothing to search).
    public var text: String?
    /// The hash of the file it was made from, where that is kept (docs/DOCUMENTS.md §16.3).
    public var original: String?
    /// What was uploaded: `pdf`, `docx`, …, or what a newer server adds.
    public var sourceType: String?
    public var sourceName: String?

    /// A hash a file on this device may be named by.
    public static func isHash(_ value: String?) -> Bool {
        guard let value, value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// The document `data` describes, or nil when it names no PDF this device could keep.
    public init?(_ data: JSONTree?) {
        guard let doc = data?.objectValue, let pdf = doc["pdf"]?.objectValue, let hash = pdf["sha256"]?.stringValue, Self.isHash(hash)
        else { return nil }
        func whole(_ value: JSONTree?) -> Int { value?.numberValue.flatMap { Int(exactly: $0.value) }.map { max(0, $0) } ?? 0 }
        func hashIn(_ key: String) -> String? { doc[key]?["sha256"]?.stringValue.flatMap { Self.isHash($0) ? $0 : nil } }
        self.pdf = hash
        pdfBytes = whole(pdf["bytes"])
        pages = whole(pdf["pages"])
        text = hashIn("text")
        original = hashIn("original")
        sourceType = doc["source"]?["type"]?.stringValue
        sourceName = doc["source"]?["name"]?.stringValue
    }

    /// Every file it names.
    public var hashes: [String] { [pdf, text, original].compactMap { $0 } }

    /// "14 pages · from Word", or what of it is known (the web's `documentDetail`).
    public var detail: String {
        [DocumentWords.pages(pages), sourceType.flatMap(DocumentWords.source)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The web's `documentWords.js`.
public enum DocumentWords {
    static let names = [
        "doc": "Word", "docx": "Word", "docm": "Word", "xls": "Excel", "xlsx": "Excel", "xlsm": "Excel", "ppt": "PowerPoint",
        "pptx": "PowerPoint", "pptm": "PowerPoint", "odt": "OpenDocument", "ods": "OpenDocument", "odp": "OpenDocument", "rtf": "RTF",
        "txt": "text", "csv": "CSV", "jpeg": "JPEG", "png": "PNG",
    ]

    public static func pages(_ pages: Int) -> String? { pages > 0 ? PackPanelWords.count(pages, "page") : nil }

    /// What a document was made from; nothing for a type this version does not know.
    public static func source(_ type: String) -> String? {
        switch type {
        case "pdf": "PDF"
        case "jpeg", "png": "from a picture"
        default: names[type].map { "from \($0)" }
        }
    }

    /// Whether the server's converter makes this type into a PDF: all but a PDF and a picture.
    public static func needsConversion(_ type: String) -> Bool { !["pdf", "jpeg", "png"].contains(type) }

    /// "Open original (Word)".
    public static func original(_ type: String?) -> String { "Open original\(type.flatMap { names[$0] }.map { " (\($0))" } ?? "")" }

    /// The extension an original of `type` is saved under.
    public static func originalExtension(_ type: String?) -> String {
        guard let type, names[type] != nil else { return "bin" }
        return type == "jpeg" ? "jpg" : type
    }

    /// What is kept of a document of this type, for the import review (docs/DOCUMENTS.md §16.3).
    public static func kept(_ type: String) -> String? {
        switch type {
        case "pdf": nil
        case "jpeg", "png":
            "The picture is laid on a page and kept too, with its location and camera details taken out."
        case "docm", "xlsm", "pptm":
            "The server turns it into a PDF, which is what is kept: the file itself is not, since it has macros."
        case "doc", "xls", "ppt", "office":
            "The server turns it into a PDF, which is what is kept: an Office 97–2003 file is not, since what could run in it cannot be checked."
        default:
            "The server turns it into a PDF to read and search, and keeps the file itself, with anything hidden in it (tracked changes, comments, speaker notes), unless it holds something that could run when it is opened."
        }
    }

}

/// Which document is read: one of the Library's, by its record's uuid, or one of a pack's, by the pack and the item. `Codable`, since
/// the iPad gives each a window of its own.
public enum DocumentKey: Hashable, Sendable, Codable {
    case library(uuid: String)
    case pack(String, item: String)
}

/// Where the server keeps a document's files: a Library record by its server id, or a pack's item.
public enum DocumentAddress: Hashable, Sendable {
    case library(id: Int)
    case pack(String, item: String)
}
