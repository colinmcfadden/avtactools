import CoreJS
import Foundation

/// `legs.xml` edited as **text**, never as a DOM.
///
/// A real mission's `legs.xml` is most of the file (tens of megabytes: every leg carries calculation blobs). The app wants to change
/// three short things in it, and a DOM of it would cost far more memory than a phone has to spare, so this finds each `<leg>…</leg>`
/// once and changes only the text of the leg it is asked about. Everything else is written back exactly as it came. It works on the
/// part's UTF-8 bytes: every tag it looks for is ASCII, and a byte offset is cheap where a `String` index is not.
///
/// What it can do is what the web's `mutateMsnx.js` does to the legs part:
/// - set one value of one leg (`AirspeedValue`, `CruiseWind`, `ClimbDescentWind`),
/// - split a leg in two (inserting a point on it), which clones the whole leg, as the web does,
/// - move the leg trackpoint that mirrors a dragged serpentine point.
///
/// It trusts the same shape the reader does: the first `<id>`, `<startpt>` and `<endpt>` in a leg are the leg's own.
final class LegsText {
    /// A piece of the document: a stretch of the original, or text made here. Edited text replaces the stretch.
    private final class Piece {
        let start: Int
        let end: Int
        var edited: [UInt8]?
        let isLeg: Bool
        var id: String?

        init(start: Int, end: Int, edited: [UInt8]? = nil, isLeg: Bool = false) {
            self.start = start
            self.end = end
            self.edited = edited
            self.isLeg = isLeg
        }
    }

    private let text: [UInt8]
    private var pieces: [Piece] = []
    private var byId: [UTF16Key: Piece] = [:]

    private static let legOpen = Array("<leg>".utf8)
    private static let legClose = Array("</leg>".utf8)
    private static let trackKey = Array("<key>TrackPtCoordinate</key>".utf8)

    init(_ text: [UInt8]) {
        self.text = text
        var cursor = 0
        while let open = indexOf(Self.legOpen, in: text, from: cursor), let close = indexOf(Self.legClose, in: text, from: open) {
            let end = close + Self.legClose.count
            // What lies between the legs (nothing, or the whitespace a formatter left) is its own piece, so the legs can be changed
            // without touching it.
            if open > cursor { pieces.append(Piece(start: cursor, end: open)) }
            let leg = Piece(start: open, end: end, isLeg: true)
            leg.id = textOf(leg, "id")
            pieces.append(leg)
            if let id = leg.id, !id.isEmpty, byId[UTF16Key(id)] == nil { byId[UTF16Key(id)] = leg }
            cursor = end
        }
        pieces.append(Piece(start: cursor, end: text.count))
    }

    convenience init(_ text: String) { self.init(Array(text.utf8)) }

    private func body(_ piece: Piece) -> [UInt8] { piece.edited ?? Array(text[piece.start..<piece.end]) }

    func hasLeg(_ legId: String) -> Bool { byId[UTF16Key(legId)] != nil }

    func startOf(_ legId: String) -> String? { byId[UTF16Key(legId)].flatMap { textOf($0, "startpt") } }

    func endOf(_ legId: String) -> String? { byId[UTF16Key(legId)].flatMap { textOf($0, "endpt") } }

    /// Sets the value of the first item with this key in the leg, as the DOM version does. A leg or an item that is not there is left
    /// alone.
    func setItemValue(_ legId: String, _ key: String, _ value: String) {
        guard let piece = byId[UTF16Key(legId)] else { return }
        let b = body(piece)
        guard let keyAt = indexOf(Array("<key>\(key)</key>".utf8), in: b), let valueAt = indexOf(Array("<value".utf8), in: b, from: keyAt),
            let replaced = valueElement(b, valueAt, value)
        else { return }
        piece.edited = replaced
    }

    /// Splits `legId` in two. The new leg is a copy of the whole leg (the web's `cloneNode(true)`) that starts at `newPointId` and has
    /// `newLegId` for an id, placed straight after the original; the original now ends at `newPointId`.
    func splitLeg(_ legId: String, _ newLegId: String, _ newPointId: String) {
        guard let piece = byId[UTF16Key(legId)] else { return }
        let original = body(piece)
        let clone = setChild(setChild(original, "id", newLegId), "startpt", newPointId)
        piece.edited = setChild(original, "endpt", newPointId)
        let made = Piece(start: 0, end: 0, edited: clone, isLeg: true)
        made.id = newLegId
        // Straight after the leg and before the whitespace that follows it, as the DOM's `insertBefore(nextSibling)` puts it.
        let at = pieces.firstIndex { $0 === piece }!
        pieces.insert(made, at: at + 1)
        byId[UTF16Key(newLegId)] = made
    }

    /// Rewrites the first trackpoint whose coordinate reads `oldCoord` to `newCoord`, as the web does when a serpentine point is dragged.
    func swapTrackpoint(_ oldCoord: String, _ newCoord: String) {
        let old = Array(oldCoord.utf8)
        let valueOpen = Array("<value>".utf8)
        let valueClose = Array("</value>".utf8)
        for piece in pieces where piece.isLeg {
            let b = body(piece)
            var from = 0
            while let keyAt = indexOf(Self.trackKey, in: b, from: from), let valueAt = indexOf(valueOpen, in: b, from: keyAt),
                let close = indexOf(valueClose, in: b, from: valueAt)
            {
                if b[(valueAt + valueOpen.count)..<close].elementsEqual(old) {
                    piece.edited = Array(b[..<valueAt]) + valueOpen + Self.escape(newCoord) + Array(b[close...])
                    return
                }
                from = close
            }
        }
    }

    func build() -> Data {
        var out = Data(capacity: text.count + 1024)
        for piece in pieces {
            if let edited = piece.edited { out.append(contentsOf: edited) } else { out.append(contentsOf: text[piece.start..<piece.end]) }
        }
        return out
    }

    // MARK: The text of one leg

    /// The text of the first `<tag>` in the piece, read in place when the piece is still the original's (a leg is not copied to be
    /// read).
    private func textOf(_ piece: Piece, _ tag: String) -> String? {
        let (b, lo, hi) = piece.edited.map { ($0, 0, $0.count) } ?? (text, piece.start, piece.end)
        let open = Array("<\(tag)>".utf8)
        guard let at = indexOf(open, in: b, from: lo, to: hi) else { return nil }
        let from = at + open.count
        guard let close = indexOf(Array("</\(tag)>".utf8), in: b, from: from, to: hi) else { return nil }
        return utf8Text(b[from..<close])
    }

    /// Replaces the text of the first `<tag>` in `b` (an element written empty, `<tag/>`, is filled).
    private func setChild(_ b: [UInt8], _ tag: String, _ value: String) -> [UInt8] {
        let open = Array("<\(tag)>".utf8)
        let close = Array("</\(tag)>".utf8)
        if let at = indexOf(open, in: b) {
            let from = at + open.count
            if let end = indexOf(close, in: b, from: from) { return Array(b[..<from]) + Self.escape(value) + Array(b[end...]) }
        }
        let empty = Array("<\(tag)/>".utf8)
        if let at = indexOf(empty, in: b) { return Array(b[..<at]) + open + Self.escape(value) + close + Array(b[(at + empty.count)...]) }
        return b
    }

    /// The leg with the `<value>` element at `valueAt` given `value`: the text of `<value>old</value>`, or `<value/>` filled.
    private func valueElement(_ b: [UInt8], _ valueAt: Int, _ value: String) -> [UInt8]? {
        let afterTag = valueAt + "<value".utf8.count
        if b[afterTag...].starts(with: [0x2F, 0x3E]) {
            return Array(b[..<valueAt]) + Array("<value>".utf8) + Self.escape(value) + Array("</value>".utf8) + Array(b[(afterTag + 2)...])
        }
        if b[afterTag...].starts(with: [0x3E]) {
            guard let close = indexOf(Array("</value>".utf8), in: b, from: afterTag) else { return nil }
            return Array(b[...afterTag]) + Self.escape(value) + Array(b[close...])
        }
        // `<valueX …>`: some other element.
        return nil
    }

    private static func escape(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        for b in s.utf8 {
            switch b {
            case 0x26: out += Array("&amp;".utf8)
            case 0x3C: out += Array("&lt;".utf8)
            case 0x3E: out += Array("&gt;".utf8)
            default: out.append(b)
            }
        }
        return out
    }
}
