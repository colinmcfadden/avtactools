import Foundation

/// Which app is calling, sent as `X-EZPZ-Client` on every request: `platform/version (build)`, for example `ios/0.1.0 (12)`. The
/// server records it against sign-ins so the owner can see which versions are in the field before changing an endpoint, and issues
/// refresh tokens only to the native platforms. A value that does not match the server's pattern is ignored there, so this refuses to
/// make one (Android's `ClientInfo`).
public struct ClientInfo: Sendable, Equatable {
    public static let header = "X-EZPZ-Client"
    private static let maxLength = 64

    public let platform: String
    /// `major.minor.patch`, with an optional `-suffix`.
    public let version: String
    public let build: Int?
    /// The header's value.
    public let value: String

    /// Nil for anything the server's pattern (`client_header.py`) would not keep.
    public init?(platform: String, version: String, build: Int? = nil) {
        var text = platform + "/" + version
        if let build { text += " (\(build))" }
        guard text.utf8.count <= Self.maxLength, Self.matches(text) else { return nil }
        self.platform = platform
        self.version = version
        self.build = build
        self.value = text
    }

    public static func ios(version: String, build: Int?) -> ClientInfo? { ClientInfo(platform: "ios", version: version, build: build) }

    /// `^(android|ios|web)/\d{1,4}\.\d{1,4}\.\d{1,4}(-[0-9A-Za-z.]{1,20})?( \(\d{1,9}\))?$`, with ASCII digits only.
    static func matches(_ text: String) -> Bool {
        var rest = Substring(text)
        guard let slash = rest.firstIndex(of: "/"), ["android", "ios", "web"].contains(String(rest[..<slash])) else { return false }
        rest = rest[rest.index(after: slash)...]
        var build: Substring?
        if let space = rest.firstIndex(of: " ") {
            let tail = rest[rest.index(after: space)...]
            guard tail.first == "(", tail.last == ")", tail.count >= 3 else { return false }
            build = tail.dropFirst().dropLast()
            rest = rest[..<space]
        }
        if let build, !(1...9).contains(build.count) || !build.allSatisfy(Ascii.isDigit) { return false }
        return AppVersion.parse(String(rest)) != nil
    }
}

/// ASCII classes spelled out: Swift's and ICU's `\d` take every script's digits (docs/IOS_PLAN.md §6).
enum Ascii {
    static func isDigit(_ c: Character) -> Bool { c.unicodeScalars.count == 1 && ("0"..."9").contains(c) }
    static func isAlphanumeric(_ b: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(b)
    }
    static func isAlphanumeric(_ c: Character) -> Bool {
        guard c.unicodeScalars.count == 1, let s = c.unicodeScalars.first, s.isASCII else { return false }
        return ("0"..."9").contains(c) || ("a"..."z").contains(c) || ("A"..."Z").contains(c)
    }
}
