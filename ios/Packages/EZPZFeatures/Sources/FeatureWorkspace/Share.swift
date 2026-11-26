import CoreDocuments
import CoreTemplates
import Foundation
import SwiftUI
import UIKit

/// What the app builds exports on: the bundled copy of the web's AMPS mission.
public enum ExportTemplates {
    public static func mission() -> Data? { Templates.mission() }
}

/// A file made to be shared, written where the share sheet can hand it on (Android's `ShareExport`): the app's temporary
/// `exports` folder, its name cut to a plain file name, files there older than a day cleared first. Nothing leaves the device but
/// what the person sends from the sheet.
public enum SharedFiles {
    static func write(_ file: ExportFile) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "exports", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        clearOld(folder)
        let name = (file.fileName as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let url = folder.appending(path: name)
        do {
            try file.bytes.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            return nil
        }
    }

    /// Everything in the folder: at sign-out, so one crew's files do not stay for the next.
    public static func clearAll() {
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appending(path: "exports"))
    }

    private static func clearOld(_ folder: URL) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let old = Date().addingTimeInterval(-86_400)
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [] {
            if let date = try? url.resourceValues(forKeys: keys).contentModificationDate, date < old {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

/// The system's share sheet over a file (AirDrop, Files, Mail, ForeFlight, ATAK...).
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A file being shared, for `.sheet(item:)`.
struct SharedURL: Identifiable {
    let url: URL
    var id: URL { url }
}
