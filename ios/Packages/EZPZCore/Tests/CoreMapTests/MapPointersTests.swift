import CoreMap
import Testing

/// A person's colour is the web's for them (Avatar.jsx: `h = (h * 31 + c.charCodeAt(0)) >>> 0` over each character).
@Suite struct MapPointersTests {
    @Test func aPersonIsTheWebsColour() {
        #expect(PersonColors.of("1") == 0xE8A25C)  // 49 % 8 = 1
        #expect(PersonColors.of("12") == 0xE8A25C)  // 49 * 31 + 50 = 1569, % 8 = 1
        #expect(PersonColors.of("") == 0x5AA7D4)
        #expect(PersonColors.of("\u{1F681}") == 0xE6B8A0)  // its first UTF-16 unit, 0xD83D, % 8 = 5
        #expect(PersonColors.of(user: nil, name: "1") == PersonColors.of(user: 1, name: "Sam"))
    }

    @Test func aLongKeyKeepsTo32Bits() {
        var hash: UInt64 = 0
        let name = String(repeating: "Colin McFadden", count: 9)
        for c in name.utf16 { hash = (hash * 31 + UInt64(c)) & 0xFFFF_FFFF }
        let palette: [UInt32] = [0x5AA7D4, 0xE8A25C, 0x6FD0A8, 0xD98BC3, 0x9DB8E8, 0xE6B8A0, 0xC7D36F, 0xA89AE6]
        #expect(PersonColors.of(name) == palette[Int(hash % 8)])
    }

    @Test func initialsAreWholeCharacters() {
        #expect(PersonColors.initials("Colin A McFadden") == "CM")
        #expect(PersonColors.initials("sam") == "S")
        #expect(PersonColors.initials("  ") == "?")
        #expect(PersonColors.initials("👩‍✈️ Smith") == "👩‍✈️S")
    }
}
