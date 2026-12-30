import CoreDocuments
import CoreTemplates
import Foundation
import SwiftUI
import UIKit

/// What the app builds exports on: the bundled copies of the web's AMPS mission and the server's AMPS threat file.
public enum ExportTemplates {
    public static func mission() -> Data? { Templates.mission() }
    public static func threats() -> Data? { Templates.threats() }
}

/// A file made to be shared, written where the share sheet can hand it on (Android's `ShareExport`): the app's temporary
/// `exports` folder, its name cut to a plain file name, files there older than a day cleared
/// first, and one that carries threats after an hour. Nothing leaves the device but
/// what the person sends from the sheet.
public enum SharedFiles {
    /// Where a file of `name` goes, the folder made and what is past keeping cleared; nil for no name at all.
    static func place(_ name: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "exports", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        clearOld(folder)
        let name = (name as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        return folder.appending(path: name)
    }

    public static func write(_ file: ExportFile) -> URL? {
        guard let url = place(file.fileName) else { return nil }
        do {
            try file.bytes.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            return nil
        }
    }

    /// A copy of a kept file under a name of its own, for another app.
    public static func copy(_ file: URL, _ name: String) -> URL? {
        guard let url = place(name) else { return nil }
        do {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.copyItem(at: file, to: url)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete, .modificationDate: Date()], ofItemAtPath: url.path)
            return url
        } catch { return nil }
    }

    /// Everything in the folder: at sign-out, so one crew's files do not stay for the next.
    public static func clearAll() {
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appending(path: "exports"))
    }

    /// Lets go of what is past keeping: asked for as the app comes to the front, and before each file is written.
    public static func clearPast() {
        clearOld(FileManager.default.temporaryDirectory.appending(path: "exports", directoryHint: .isDirectory))
    }

    /// The kinds that can carry threats, kept an hour; every other file is kept a day. A ForeFlight content pack (`zip`) and a mission
    /// overlay may hold them.
    private static let short: Set<String> = ["ths", "kmz", "kml", "zip", "mbtiles", "tif"]

    private static func clearOld(_ folder: URL) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let now = Date()
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [] {
            let keep: TimeInterval = short.contains(url.pathExtension.lowercased()) ? 3_600 : 86_400
            if let date = try? url.resourceValues(forKeys: keys).contentModificationDate, now.timeIntervalSince(date) > keep {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

/// The system's share sheet over a file (AirDrop, Files, Mail, ForeFlight, ATAK...).
public struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    public init(url: URL) { urls = [url] }
    public init(urls: [URL]) { self.urls = urls }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    public func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A file being shared, for `.sheet(item:)`.
public struct SharedURL: Identifiable {
    public let url: URL
    public var id: URL { url }

    public init(url: URL) { self.url = url }
}

/// Several files shared together (a GPX for each route of a set), for `.sheet(item:)`.
struct SharedURLs: Identifiable {
    let id = UUID()
    let urls: [URL]
}
