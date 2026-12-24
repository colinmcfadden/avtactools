import Foundation
import ZIPFoundation

extension ContentPack {
    /// A pack's files zipped, each deflated and dated `now`. Nil when the zip could not be written.
    public static func zip(_ pack: Pack, now: Date) -> Data? {
        do {
            let archive = try Archive(data: Data(), accessMode: .create)
            for file in pack.files {
                let data = file.bytes ?? Data((file.text ?? "").utf8)
                try archive.addEntry(
                    with: file.path, type: .file, uncompressedSize: Int64(data.count), modificationDate: now, compressionMethod: .deflate
                ) { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            }
            return archive.data
        } catch {
            return nil
        }
    }
}
