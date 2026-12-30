import CoreModel
import Foundation

/// Someone else in the open mission pack pointing at `at`, named `label`, in their colour; `key` is their session.
public struct MapPointer: Equatable, Sendable, Identifiable {
    public var key: String
    public var at: LatLon
    public var label: String
    /// `0xRRGGBB`.
    public var color: UInt32
    public var id: String { key }

    public init(key: String, at: LatLon, label: String, color: UInt32) {
        self.key = key
        self.at = at
        self.label = label
        self.color = color
    }

    public static func == (a: MapPointer, b: MapPointer) -> Bool {
        a.key.utf16.elementsEqual(b.key.utf16) && a.at == b.at && a.label.utf16.elementsEqual(b.label.utf16) && a.color == b.color
    }
}

/// The colours people are drawn in (the web's Avatar.jsx, Android's `PersonColors`): each person's chosen by their id, else their name, so
/// the same person is the same colour everywhere.
public enum PersonColors {
    static let palette: [UInt32] = [0x5AA7D4, 0xE8A25C, 0x6FD0A8, 0xD98BC3, 0x9DB8E8, 0xE6B8A0, 0xC7D36F, 0xA89AE6]

    /// Over each character (a code point), 31 times the hash and its first UTF-16 unit, kept to 32 bits.
    public static func of(_ key: String) -> UInt32 {
        var hash: UInt32 = 0
        for scalar in key.unicodeScalars { hash = hash &* 31 &+ UInt32(scalar.utf16.first ?? 0) }
        return palette[Int(hash % UInt32(palette.count))]
    }

    public static func of(user: Int?, name: String) -> UInt32 { of(user.map(String.init) ?? name) }

    /// A person's letters: the first of their first and last names, by whole characters.
    public static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        guard let first = words.first?.first else { return "?" }
        let last = words.count > 1 ? words.last?.first.map(String.init) ?? "" : ""
        return (String(first) + last).uppercased()
    }
}
