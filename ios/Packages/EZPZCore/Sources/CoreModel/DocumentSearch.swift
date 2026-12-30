import CoreJS
import Foundation

/// One place a query was found: on `page` (from 1), from code point `start` of the page's own text to just before `end`, with the text
/// itself and up to the context's code points either side. `cutBefore` and `cutAfter` say the page goes on past them.
public struct DocumentHit: Sendable, Equatable {
    public var page: Int
    public var start: Int
    public var end: Int
    public var before: String
    public var match: String
    public var after: String
    public var cutBefore: Bool
    public var cutAfter: Bool
}

/// What a find came to: the hits listed, in page order; `count`, every hit, listed or not; and `more`, that some were not listed.
public struct DocumentHits: Sendable, Equatable {
    public var hits: [DocumentHit]
    public var count: Int
    public var more: Bool

    public static let none = DocumentHits(hits: [], count: 0, more: false)
}

/// Find in a document (docs/DOCUMENTS.md §8.2): where a query occurs in a document's page text, the text the server read once at upload,
/// so every client finds the same hits the same way, offline too. The web's `documentSearch.js` function for function (Android's
/// `DocumentSearch`), held to every case of `contracts/fixtures/documents/search.json`.
///
/// The query and the text are each folded one code point at a time: Unicode NFKD, its combining marks taken out, then each code point
/// lower-cased alone, and a run of white space one space. A hit is where the folded query occurs in the folded text, scanning from the
/// start; hits never overlap. Each is given in the page's own text by code point (a Swift `Unicode.Scalar`), as JavaScript's
/// `[...text]` counts, never by `Character`.
public enum DocumentSearch {
    public static let context = 40
    public static let limit = 1000

    private static let space: Unicode.Scalar = " "

    public static func foldForSearch(_ text: String?) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: fold(text ?? "").chars)
        return String(out)
    }

    /// Every hit of `query` in `pages`, page by page; a page that is not text (nil) is passed over.
    public static func find(
        _ query: String?, in pages: [String?]?, context: Int = context, limit: Int = limit
    ) -> DocumentHits {
        precondition(context >= 0, "a context is a number of code points")
        let wanted = Array(Js.trim(foldForSearch(query)).unicodeScalars)
        guard !wanted.isEmpty, let pages else { return .none }
        var hits: [DocumentHit] = []
        var count = 0
        var more = false
        for (index, page) in pages.enumerated() {
            guard let page, !page.isEmpty else { continue }
            let (chars, from) = fold(page)
            var own: [Unicode.Scalar]?  // needed only for a hit that is listed
            var at = 0
            while at + wanted.count <= chars.count {
                guard chars[at] == wanted[0], chars[at..<at + wanted.count].elementsEqual(wanted) else {
                    at += 1
                    continue
                }
                count += 1
                if hits.count < limit {
                    let points = own ?? Array(page.unicodeScalars)
                    own = points
                    let start = from[at]
                    let end = from[at + wanted.count - 1] + 1
                    let first = max(0, start - context)
                    let last = min(points.count, end + context)
                    hits.append(
                        DocumentHit(
                            page: index + 1, start: start, end: end, before: text(points[first..<start]), match: text(points[start..<end]),
                            after: text(points[end..<last]), cutBefore: first > 0, cutAfter: last < points.count))
                } else {
                    more = true
                }
                at += wanted.count
            }
        }
        return DocumentHits(hits: hits, count: count, more: more)
    }

    private static func text(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// `text` folded, with the index in its own code points each folded one came from. A run of white space is one, from its first.
    private static func fold(_ text: String) -> (chars: [Unicode.Scalar], from: [Int]) {
        var chars: [Unicode.Scalar] = []
        var from: [Int] = []
        chars.reserveCapacity(text.utf8.count)
        from.reserveCapacity(text.utf8.count)
        func emit(_ char: Unicode.Scalar, _ index: Int) {
            if char == space, chars.last == space { return }
            chars.append(char)
            from.append(index)
        }
        for (index, scalar) in text.unicodeScalars.enumerated() {
            if scalar.properties.isWhitespace {
                emit(space, index)
            } else if scalar.value < 0x80 {  // for speed: NFKD leaves ASCII as it is, and only its capitals change
                emit(("A"..."Z").contains(scalar) ? Unicode.Scalar(UInt8(scalar.value) + 32) : scalar, index)
            } else {
                for part in String(Character(scalar)).decomposedStringWithCompatibilityMapping.unicodeScalars where !isMark(part) {
                    for char in part.properties.lowercaseMapping.unicodeScalars where !isMark(char) {
                        emit(char.properties.isWhitespace ? space : char, index)
                    }
                }
            }
        }
        return (chars, from)
    }

    /// `\p{M}`.
    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }
}
