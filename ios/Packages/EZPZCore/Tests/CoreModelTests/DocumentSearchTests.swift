import CoreJS
import CoreTesting
import Testing

@testable import CoreModel

/// Find in a document, held to the web's `contracts/fixtures/documents/search.json`.
struct DocumentSearchTests {
    @Test func everyCaseOfTheWebs() throws {
        let cases = try Fixtures.load("documents/search.json")["cases"]?.arrayValue ?? JSONArray()
        #expect(cases.count >= 24)
        for c in cases {
            let name = c["name"]?.stringValue ?? "?"
            let pages = c["pages"]?.arrayValue?.map(\.stringValue)
            let hits = DocumentSearch.find(
                c["query"]?.stringValue, in: pages,
                context: (c["options"]?["context"]?.numberValue?.value).map { Int($0) } ?? DocumentSearch.context,
                limit: (c["options"]?["limit"]?.numberValue?.value).map { Int($0) } ?? DocumentSearch.limit)
            let expected = try #require(c["expected"])
            #expect(hits.count == expected["count"]?.numberValue.map { Int($0.value) }, "\(name)")
            #expect(hits.more == expected["more"]?.boolValue, "\(name)")
            #expect(hits.hits.map(Self.tree) == expected["hits"]?.arrayValue.map(Array.init), "\(name)")
        }
    }

    static func tree(_ hit: DocumentHit) -> JSONTree {
        let at: [(String, JSONTree)] = [
            ("page", .number(Double(hit.page))), ("start", .number(Double(hit.start))), ("end", .number(Double(hit.end))),
        ]
        let words: [(String, JSONTree)] = [("before", .string(hit.before)), ("match", .string(hit.match)), ("after", .string(hit.after))]
        let cuts: [(String, JSONTree)] = [("cutBefore", .bool(hit.cutBefore)), ("cutAfter", .bool(hit.cutAfter))]
        return .object(JSONObject(at + words + cuts))
    }

    @Test func aPageThatIsNotTextIsPassedOver() {
        let hits = DocumentSearch.find("hawk", in: [nil, "", "LZ HAWK"])
        #expect(hits.hits.map(\.page) == [3])
        #expect(DocumentSearch.find("hawk", in: nil) == .none)
        #expect(DocumentSearch.find("  ", in: ["a b"]) == .none)
    }
}
