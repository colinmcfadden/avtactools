import CoreFormats
import CoreNetwork
import Foundation
import UniformTypeIdentifiers

/// The file types a document may be chosen as (docs/DOCUMENTS.md §16.2): PDFs and pictures always (the server lays a picture on a page
/// itself; a phone's HEIC goes as a JPEG), and everything the server's converter reads only where it converts.
public enum DocumentTypes {
    public static func offered(converts: Bool) -> [UTType] {
        [.pdf, .jpeg, .png, .heic] + (converts ? converted : [])
    }

    private static let converted: [UTType] =
        [.rtf, .plainText, .commaSeparatedText]
        + ["doc", "docx", "docm", "xls", "xlsx", "xlsm", "ppt", "pptx", "pptm", "odt", "ods", "odp"].compactMap {
            UTType(filenameExtension: $0)
        }
}

/// A file chosen as a document's new version, read while the system lets it be read.
public enum PickedDocument {
    public struct Refused: Error {
        public let words: String
    }

    public static func read(_ url: URL) async throws(Refused) -> DocumentFile {
        let read = await Task.detached { () -> Result<DocumentFile, Refused> in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > ImportQueue.maxBytes {
                return .failure(Refused(words: DocumentsWorkspace.Words.tooLarge))
            }
            guard let bytes = try? Data(contentsOf: url) else { return .failure(Refused(words: "That file could not be read.")) }
            let file = ImportQueue.readable((url.lastPathComponent, bytes))
            guard file.bytes.count <= DocumentLimits.upload else { return .failure(Refused(words: DocumentsWorkspace.Words.tooLarge)) }
            return .success(DocumentFile(name: file.name, bytes: file.bytes))
        }.value
        return try read.get()
    }
}
