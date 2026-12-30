import CoreJS
import Foundation
import ZIPFoundation

#if canImport(ImageIO)
    import ImageIO
    import UniformTypeIdentifiers
#endif

/// Whether a file is a document (docs/DOCUMENTS.md §16.2), told by its content as the web's `detectImport.js` and the server's
/// `documents/core.py` tell it: a PDF, a JPEG or a PNG, or a file the server's converter turns into a PDF. Only text is taken by its name.
/// The server reads each again and decides; this is what the review can say before anything is sent.
public enum DocumentDetect {
    /// The most a document can be, and a text or CSV one.
    public static let maxBytes = 25 * 1024 * 1024
    public static let textMaxBytes = 5 * 1024 * 1024
    static let tooLarge = "This file is larger than 25 MB, the most a document can be."

    static let labels = [
        "pdf": "PDF", "docx": "Word document · turned into a PDF", "doc": "Word document · turned into a PDF",
        "docm": "Word document with macros · turned into a PDF", "xlsx": "Excel workbook · turned into a PDF, a page a sheet",
        "xls": "Excel workbook · turned into a PDF, a page a sheet",
        "xlsm": "Excel workbook with macros · turned into a PDF, a page a sheet",
        "pptx": "PowerPoint presentation · turned into a PDF", "ppt": "PowerPoint presentation · turned into a PDF",
        "pptm": "PowerPoint presentation with macros · turned into a PDF", "odt": "OpenDocument text · turned into a PDF",
        "ods": "OpenDocument spreadsheet · turned into a PDF, a page a sheet", "odp": "OpenDocument presentation · turned into a PDF",
        "rtf": "Rich text · turned into a PDF", "txt": "Text · turned into a PDF", "csv": "CSV · turned into a PDF, a page a sheet",
        "jpeg": "JPEG picture · laid on a page", "png": "PNG picture · laid on a page", "office": "Office file · turned into a PDF",
    ]

    /// A type told by the mark at a file's very start, before anything else is tried.
    static func marked(_ bytes: Data, ext: String) -> String? {
        if bytes.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
            return ["doc", "xls", "ppt"].contains(ext) ? ext : "office"
        }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if bytes.starts(with: Array("{\\rtf".utf8)) { return "rtf" }
        return nil
    }

    /// A PDF's header, which readers allow a little way in: within the first 1 KB.
    static func isPdf(_ bytes: Data) -> Bool { bytes.prefix(1024).range(of: Data("%PDF-".utf8)) != nil }

    static func isTiff(_ bytes: Data) -> Bool {
        [[0x49, 0x49, 0x2A, 0x00], [0x4D, 0x4D, 0x00, 0x2A], [0x49, 0x49, 0x2B, 0x00], [0x4D, 0x4D, 0x00, 0x2B]].contains {
            bytes.starts(with: $0 as [UInt8])
        }
    }

    /// An Office or OpenDocument zip's type, or nil. Looked at before a zip is taken for a mission, or it would be refused as a broken one.
    /// One holding a macro project is its macro-enabled type, whatever it is called.
    static func office(_ zip: Data) -> String? {
        guard let archive = try? Archive(data: zip, accessMode: .read, pathEncoding: nil) else { return nil }
        if archive["[Content_Types].xml"] != nil {
            let kind = [("word/document.xml", "docx"), ("xl/workbook.xml", "xlsx"), ("ppt/presentation.xml", "pptx")]
                .first { archive[$0.0] != nil }?.1
            if let kind {
                let macros = archive.contains { $0.path.lowercased().hasSuffix("vbaproject.bin") }
                return macros ? kind.dropLast() + "m" : kind
            }
        }
        // Only its first bytes: the entry comes from anyone, and its size can lie.
        guard let entry = archive["mimetype"] else { return nil }
        struct Enough: Error {}
        var said = Data()
        _ = try? archive.extract(entry, bufferSize: 128, skipCRC32: true) { chunk in
            said.append(chunk)
            if said.count >= 80 { throw Enough() }
        }
        switch Js.trim(String(decoding: said.prefix(80), as: UTF8.self)) {
        case "application/vnd.oasis.opendocument.text": return "odt"
        case "application/vnd.oasis.opendocument.spreadsheet": return "ods"
        case "application/vnd.oasis.opendocument.presentation": return "odp"
        default: return nil
        }
    }

    /// The start of a text file holds no control character but a tab, a line's end, a form feed and DOS's end of file; UTF-16, with its
    /// mark, is left to the server, which reads the whole file.
    static func readsAsText(_ bytes: Data) -> Bool {
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) { return true }
        return bytes.prefix(1024).allSatisfy { ($0 >= 0x20 && $0 != 0x7F) || [0x09, 0x0A, 0x0C, 0x0D, 0x1A].contains($0) }
    }

    // MARK: A phone's photo

    /// A HEIC picture, the format an iPhone's camera writes, which the server does not take.
    public static func isHeic(_ bytes: Data) -> Bool {
        let head = [UInt8](bytes.prefix(12))
        guard head.count == 12, head[4..<8].elementsEqual("ftyp".utf8) else { return false }
        return ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"].contains(String(decoding: head[8..<12], as: UTF8.self))
    }

    /// The picture as a JPEG, upright and with **no metadata** (a photo's GPS position goes nowhere), its long side at most `maxPixels`.
    /// Nil when it cannot be read.
    public static func jpeg(ofHeic bytes: Data, maxPixels: Int = 6_000) -> Data? {
        #if canImport(ImageIO)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            let out = NSMutableData()
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            return CGImageDestinationFinalize(destination) ? out as Data : nil
        #else
            return nil
        #endif
    }
}
