import Foundation

/// An app version, `major.minor.patch` with an optional `-suffix`, compared the way the server's `minAppVersion` is meant: the numbers
/// first, and a pre-release (`1.4.0-beta.2`) below the release of the same numbers (Android's `AppVersion`).
public struct AppVersion: Sendable, Comparable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let preRelease: String?

    /// The version in `text`, or nil if it is not one. Spaces and control characters round it are let go, as Kotlin's `trim` does.
    public static func parse(_ text: String?) -> AppVersion? {
        guard let text else { return nil }
        var scalars = Substring(text).unicodeScalars[...]
        while let first = scalars.first, first.value <= 0x20 { scalars.removeFirst() }
        while let last = scalars.last, last.value <= 0x20 { scalars.removeLast() }
        let trimmed = String(String.UnicodeScalarView(scalars))
        var main = Substring(trimmed)
        var pre: String?
        if let dash = main.firstIndex(of: "-") {
            let suffix = main[main.index(after: dash)...]
            guard (1...20).contains(suffix.count), suffix.allSatisfy({ Ascii.isAlphanumeric($0) || $0 == "." }) else { return nil }
            pre = String(suffix)
            main = main[..<dash]
        }
        let parts = main.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard (1...4).contains(part.count), part.allSatisfy(Ascii.isDigit), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        return AppVersion(major: numbers[0], minor: numbers[1], patch: numbers[2], preRelease: pre)
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        if (a.major, a.minor, a.patch) != (b.major, b.minor, b.patch) { return (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        switch (a.preRelease, b.preRelease) {
        case (nil, _): return false  // a release is above its own pre-releases
        case (_, nil): return true
        case (let x?, let y?): return x.utf16.lexicographicallyPrecedes(y.utf16)
        }
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        (a.major, a.minor, a.patch) == (b.major, b.minor, b.patch) && a.preRelease == b.preRelease
    }

    public var description: String { "\(major).\(minor).\(patch)" + (preRelease.map { "-" + $0 } ?? "") }
}

/// Whether `version` is below `minimum`, a minimum the server gave (perhaps some time ago, as the device remembers it). No minimum,
/// or either one unreadable, is not: an unreadable value must never lock everyone out.
public func isBelowMinimum(_ version: String, _ minimum: String?) -> Bool {
    guard let floor = AppVersion.parse(minimum), let current = AppVersion.parse(version) else { return false }
    return current < floor
}

extension AppConfig {
    /// Whether the server no longer supports this app: `version` is below the minimum it set for `platform`.
    public func updateRequired(platform: String, version: String) -> Bool {
        let minimum: String? =
            switch platform {
            case "android": minAppVersion.android
            case "ios": minAppVersion.ios
            default: nil
            }
        return isBelowMinimum(version, minimum)
    }

    /// The API majors this config says the server serves: its list, else its version's major, else 1, for a server from before
    /// either field (API 1 is what those served). A version this cannot read is nil: nothing known, so nothing is held back.
    public var servedApiMajors: [Int]? {
        if let majors = apiMajors, !majors.isEmpty { return majors }
        guard let version = apiVersion else { return [1] }
        guard let parsed = AppVersion.parse(version), parsed.preRelease == nil else { return nil }
        return [parsed.major]
    }
}

/// How a client build stands with the API a server serves (`contracts/scripts/api_version.py`).
public enum ApiStanding: Sendable, Equatable {
    /// The server serves a major this build talks: everything works.
    case supported
    /// The server has moved past every major this build talks: the way out is an update.
    case appTooOld
    /// This build talks only majors newer than any the server serves: the way out is the server's update, not the app's.
    case serverTooOld
}

/// The API majors a client build can talk to (`EZPZ_API_MAJORS` in `ios/Config/Version.xcconfig`, held to what the server serves by
/// `contracts/scripts/api_version.py check`). A major is the server's promise that nothing this build reads or sends stops working.
public struct ApiSupport: Sendable, Equatable, CustomStringConvertible {
    public let majors: [Int]

    /// Nil unless every major is a whole number above 0 and there is at least one.
    public init?(_ majors: [Int]) {
        guard !majors.isEmpty, majors.allSatisfy({ $0 > 0 }) else { return nil }
        self.majors = Array(Set(majors)).sorted()
    }

    /// Where this build stands with a server serving `served`. Nothing known is `.supported`: an unreadable value must never lock a
    /// crew out, as with the minimum version.
    public func standing(with served: [Int]?) -> ApiStanding {
        guard let served, !served.isEmpty else { return .supported }
        if served.contains(where: { majors.contains($0) }) { return .supported }
        return served.max()! > majors.max()! ? .appTooOld : .serverTooOld
    }

    /// The majors a build was made with, separated by commas or spaces (`EZPZ_API_MAJORS = 1 2`).
    public static func parse(_ text: String) -> ApiSupport? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == " " })
        let numbers = parts.compactMap { part -> Int? in part.allSatisfy(Ascii.isDigit) ? Int(part) : nil }
        guard numbers.count == parts.count else { return nil }
        return ApiSupport(numbers)
    }

    public var description: String { majors.map(String.init).joined(separator: ",") }
}
