import CoreNetwork
import Foundation

/// The checks made on the device before a request is sent, so a typo does not cost a round trip. The server checks again; its words
/// win. Android's `AuthValidation`, word for word.
public enum AuthValidation {
    /// The server's rule (`PASSWORD_MIN_LENGTH` in `backend/routes/auth.py`): a passphrase, not a word.
    public static let passwordMinLength = 15
    public static let passwordMaxLength = 128

    /// JavaScript's and Kotlin's `\s`, which `trim` also takes: the space characters and the line ends.
    static func isSpace(_ c: Unicode.Scalar) -> Bool { c.properties.isWhitespace || c == "\u{FEFF}" }

    static func trimmed(_ text: String) -> String {
        var s = Substring(text).unicodeScalars[...]
        while let f = s.first, f.value <= 0x20 || isSpace(f) { s.removeFirst() }
        while let l = s.last, l.value <= 0x20 || isSpace(l) { s.removeLast() }
        return String(String.UnicodeScalarView(s))
    }

    static func isBlank(_ text: String) -> Bool { trimmed(text).isEmpty }

    /// `^[^\s@]+@[^\s@]+\.[^\s@]+$`, and with `mil` the last part `mil` in any case.
    static func shaped(_ email: String, mil: Bool) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !email.unicodeScalars.contains(where: isSpace) else { return false }
        let domain = parts[1]
        guard let dot = domain.lastIndex(of: ".") else { return false }
        let before = domain[..<dot]
        let after = domain[domain.index(after: dot)...]
        guard !before.isEmpty, !after.isEmpty else { return false }
        return !mil || after.lowercased() == "mil"
    }

    public static func emailError(_ email: String) -> String? {
        if isBlank(email) { return "Enter your email address." }
        if email.utf16.count > 120 || !shaped(trimmed(email), mil: false) { return "Enter a valid email address." }
        return nil
    }

    public static func milEmailError(_ email: String) -> String? {
        if isBlank(email) { return "Enter your .mil email address." }
        if email.utf16.count > 120 || !shaped(trimmed(email), mil: true) { return "Enter a valid .mil email address." }
        return nil
    }

    public static func nameError(_ name: String) -> String? {
        if isBlank(name) { return "Enter your name." }
        if trimmed(name).utf16.count > 120 { return "Use 120 characters or fewer." }
        return nil
    }

    /// For a password being chosen. (Signing in never checks its length: an old short one must still work.) Counted as the server
    /// counts it, by characters.
    public static func newPasswordError(_ password: String) -> String? {
        let length = password.unicodeScalars.count
        if length < passwordMinLength { return "Use a password of at least \(passwordMinLength) characters. A passphrase works well." }
        if length > passwordMaxLength { return "Use \(passwordMaxLength) characters or fewer." }
        return nil
    }

    public static func confirmationError(_ password: String, _ confirmation: String) -> String? {
        password.unicodeScalars.elementsEqual(confirmation.unicodeScalars) ? nil : "The passwords do not match."
    }

    public static func codeError(_ code: String) -> String? { isBlank(code) ? "Enter the code from the email." : nil }

    /// "pilot@example.com" → "pi•••@example.com": enough to recognise, not enough to read over a shoulder.
    public static func maskEmail(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@"), at != email.startIndex else { return "your email address" }
        let local = email[..<at]
        let visible = local.prefix(2)
        return String(visible) + String(repeating: "•", count: max(3, local.count - visible.count)) + email[at...]
    }
}

/// What to tell the person about a failed call. The server's own words where it wrote them for people (its `message`); a missing
/// connection and a rate limit get plain explanations; anything else falls back to `fallback`. Never a stack trace, never a code.
public func describe(_ error: Error, fallback: String) -> String {
    guard let error = error as? ApiError else { return fallback }
    switch error.kind {
    case .network: return "There is no connection to the server. Check your signal and try again."
    case .rateLimited(let after): return "Too many attempts. " + waitText(after)
    case .sessionEnded: return "Your session has ended. Sign in again."
    default:
        let words = AuthValidation.trimmed(error.message)
        // The client's own placeholder for a server that wrote nothing is not words for a person.
        if words.isEmpty || words.hasPrefix("The server answered ") { return fallback }
        return error.message
    }
}

/// What actually went wrong, in a developer's words: the status and the server's code, or what the network said. **Debug builds
/// only**: the server answers a wrong password, an unknown account and an unverified one with one sentence on purpose.
public func detail(_ error: Error) -> String {
    guard let error = error as? ApiError else { return "\(type(of: error)): \(error)" }
    if error.isNetwork { return "no answer: " + error.message }
    return "HTTP \(error.status)" + (error.code.map { " · \($0)" } ?? "") + " · \"\(error.message)\""
}

func waitText(_ seconds: Int?) -> String {
    guard let seconds, seconds > 0 else { return "Try again later." }
    if seconds < 90 { return "Try again in a minute." }
    if seconds < 3600 { return "Try again in about \((seconds + 59) / 60) minutes." }
    return "Try again in about \((seconds + 1799) / 3600) hours."
}
