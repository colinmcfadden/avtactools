import CoreModel
import CoreSync
import Foundation

/// What an LZ/PZ is called before the person names it, and how a name is kept apart from one already in the Library (Android's
/// `LzNames`). Every LZ/PZ is saved on the device and synced as soon as it exists, so *Save* names one: an LZ/PZ still called by its
/// made-up name (`LZ/PZ 3`, the web's title for one not yet saved) offers it, a named one says it is saved.
public enum LzNames {
    /// Whether `name` is still the made-up one.
    public static func isMadeUp(_ name: String) -> Bool {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("LZ/PZ ") else { return false }
        let digits = t.dropFirst(6)
        return !digits.isEmpty && digits.allSatisfy { ("0"..."9").contains($0) }
    }

    /// Saved as the web's `savedId` says one is: named, analysed, and not the copy kept beside a conflict.
    public static func isSaved(name: String, status: DiagramStatus, conflictOf: String?) -> Bool {
        conflictOf == nil && status == .analyzed && !isMadeUp(name)
    }

    public static let madeUpRefused =
        "Give it a name of its own: LZ/PZ and a number is what an LZ/PZ is called until it is saved."

    /// The first `LZ/PZ n` no LZ/PZ in `taken` is called.
    public static func next(_ taken: some Collection<String>) -> String {
        let used = Set(taken.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var n = 1
        while used.contains("lz/pz \(n)") { n += 1 }
        return "LZ/PZ \(n)"
    }

    /// `name`, or when one in `taken` is already called that, the first of `NAME 2`, `NAME 3` … that is free (the web's *Keep both*),
    /// within the server's 100 characters: the name is cut, never the number.
    public static func free(_ name: String, _ taken: some Collection<String>) -> String {
        let used = Set(taken.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let whole = trimEnd(cutToCharacters(name, maxName))
        if !used.contains(whole.lowercased()) { return whole }
        var n = 2
        while true {
            let suffix = " \(n)"
            let candidate = trimEnd(cutToCharacters(name, maxName - suffix.count)) + suffix
            if !used.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    private static func trimEnd(_ s: String) -> String {
        var s = Substring(s)
        while let last = s.last, last.isWhitespace { s = s.dropLast() }
        return String(s)
    }

    /// An ISO time as an instant: with an offset as it says, and without one as UTC, which is what the server writes.
    public static func instantOf(_ iso: String?) -> Date? {
        guard let text = iso?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let withOffset = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let d = try? withOffset.parse(text) { return d }
        if let d = try? Date.ISO8601FormatStyle().parse(text) { return d }
        // No offset: read as UTC, with or without a fraction (Python's microseconds included).
        let parts = text.split(separator: ".", maxSplits: 1)
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = .gmt
        plain.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard var date = plain.date(from: String(parts[0])) else { return nil }
        if parts.count == 2 {
            let digits = parts[1].prefix { ("0"..."9").contains($0) }
            guard digits.count == parts[1].count, let fraction = Double("0." + digits) else { return nil }
            date += fraction
        }
        return date
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// When it last changed as the design writes it, `Aug 25 · 17:34`, in `zone`, with no locale's digits or month names.
    public static func updated(_ iso: String?, zone: TimeZone = .current) -> String? {
        guard let at = instantOf(iso) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.month, .day, .hour, .minute], from: at)
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return "\(months[c.month! - 1]) \(c.day!) · \(two(c.hour!)):\(two(c.minute!))"
    }
}
