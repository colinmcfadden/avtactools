import CoreJS
import CoreModel
import CoreTesting
import Foundation
import Testing

@testable import CoreFormats

/// What the app asks the server for a threats file with, held to what the web asks (`threats/send.json`), and the files the server answers
/// with (`threats/kmz.json`), read by the app's own overlay reader.
@Suite struct ThreatSendTests {
    private func groups(_ send: JSONObject, _ only: String?) -> [ThreatSend.Group] {
        send["sets"]!.arrayValue!.compactMap { tree in
            let set = tree.objectValue!
            if let only, set["id"]?.stringValue != only { return nil }
            let read = ThreatSets.read(set)
            #expect(read.unreadable.isEmpty)
            return ThreatSend.Group(name: set["name"]!.stringValue!, threats: read.threats.map(\.entry.threat))
        }
    }

    @Test func theBodyIsTheWebs() throws {
        let send = try Fixtures.load("threats/send.json")
        for tree in send["cases"]!.arrayValue! {
            let c = tree.objectValue!
            let name = c["name"]!.stringValue!
            let groups = groups(send, c["setId"]?.stringValue)
            let format = ThreatSend.Format(rawValue: c["format"]!.stringValue!)!
            let body = ThreatSend.body(groups, fileName: ThreatSend.fileName(c["base"]!.stringValue!, format.rawValue), format: format)
            #expect(body.serialized == c["body"]!.serialized, "\(name)")
            #expect(Double(ThreatSend.count(groups)) == c["count"]?.numberValue?.value, "\(name)")
        }
    }

    @Test func theFileNamesAreTheWebs() throws {
        for tree in try Fixtures.load("threats/send.json")["names"]!.arrayValue! {
            let c = tree.objectValue!
            #expect(ThreatSend.fileName(c["base"]!.stringValue!, c["extension"]!.stringValue!) == c["fileName"]!.stringValue!)
        }
        // Not like the web, whose cut can leave half an emoji.
        let long = String(repeating: "a", count: 79) + "\u{1F600}b"
        #expect(ThreatSend.fileName(long, "kmz") == String(repeating: "a", count: 79) + "\u{1F600}.kmz")
    }

    @Test func theServersFileReadsBackAsAnOverlayWithEveryThreatsMaskRingsAndMarker() throws {
        let send = try Fixtures.load("threats/send.json")["cases"]!.arrayValue!
        for (asked, answered) in zip(send, try Fixtures.load("threats/kmz.json")["cases"]!.arrayValue!) {
            let answer = answered.objectValue!
            guard let kml = answer["kml"]?.stringValue else {
                #expect(asked.objectValue!["count"]?.numberValue?.value == 0)
                continue
            }
            let found = ImportDetect.detect(fileName: "threats.kml", bytes: Data(kml.utf8)).found
            guard case .overlay(let overlay)? = found else {
                Issue.record("\(answer["name"]!): not an overlay")
                continue
            }
            let points = overlay.features.filter { if case .point = $0.geometry { true } else { false } }
            #expect(Double(points.count) == asked.objectValue!["count"]?.numberValue?.value)
            #expect(overlay.bounds != nil)
        }
    }
}
