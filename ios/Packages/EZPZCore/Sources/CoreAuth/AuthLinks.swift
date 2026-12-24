import Foundation

/// Where in the sign-up and recovery flow the person is: the web's `AUTH_MODES` (AuthScreen.jsx), as Android's `AuthRoute`.
public enum AuthRoute: Sendable, Equatable {
    case signIn
    case register
    /// Registered: the verification link has been emailed to `email`.
    case checkEmail(email: String)
    /// The verification link was followed: `token` is its one-time token.
    case verify(token: String)
    case resend(email: String)
    case forgot
    case reset(token: String)
}

/// The links in the server's emails open `https://<site>/?auth=verify&token=…` or `?auth=reset&token=…` (`backend/email_service.py`).
/// This reads one into a route. Anything else is not for the sign-in screens.
///
/// Only `https` links to the site's own hosts count. Any app can open this one with any address, and a link that says "reset" from
/// somewhere else must not put the person on a screen that takes a token an attacker chose.
public enum AuthLinks {
    /// The hosts the server's emails link to (its `FRONTEND_URL`).
    public static let siteHosts: Set<String> = ["ezpztac.app", "www.ezpztac.app"]

    public static func parse(_ link: String?, hosts: Set<String> = siteHosts) -> AuthRoute? {
        guard let query = siteQuery(link, hosts: hosts) else { return nil }
        // The first of each name, as the web's `searchParams.get` reads it.
        func first(_ name: String) -> String? { query.first { $0.0 == name }?.1 }
        let token = AuthValidation.trimmed(first("token") ?? "")
        switch first("auth") {
        case "verify": return .verify(token: token)
        case "reset": return .reset(token: token)
        default: return nil
        }
    }

    /// The decoded query parameters of `link`, in order, when it is an `https` link to one of `hosts`; nil for anything else. Every link
    /// the app takes from outside goes through this (`InviteLinks` too), so only the site's own links are read.
    static func siteQuery(_ link: String?, hosts: Set<String>) -> [(String, String)]? {
        guard let link, let parts = URLComponents(string: link), parts.scheme?.lowercased() == "https",
            let host = parts.host?.lowercased(), hosts.contains(host), parts.percentEncodedQuery != nil
        else { return nil }
        // The query as written: URLComponents mends a broken escape ("%A" becomes "%25A"), which would read it as something it is not.
        let afterMark = link[link.index(after: link.firstIndex(of: "?")!)...]
        let query = afterMark[..<(afterMark.firstIndex(of: "#") ?? afterMark.endIndex)]
        // As the web's URLSearchParams reads a query: a name with no "=" has an empty value, an empty piece is nothing, "+" is a space.
        // A broken escape makes the link not ours, as Android's decoder refuses it.
        var pairs: [(String, String)] = []
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let eq = pair.firstIndex(of: "=")
            guard let name = decode(pair[..<(eq ?? pair.endIndex)]) else { return nil }
            guard let value = eq.map({ decode(pair[pair.index(after: $0)...]) }) ?? "" else { return nil }
            pairs.append((name, value))
        }
        return pairs
    }

    private static func decode(_ text: Substring) -> String? {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
}

/// A mission-pack or team invitation link, `https://<site>/?invite=<token>`, read into its token (the web's `inviteLink.js`). Never for
/// the sign-in screens. As for `AuthLinks`, only the site's own links count, and only a token of the shape the server makes: anything
/// else is dropped, never sent.
public enum InviteLinks {
    public static let param = "invite"

    /// What the server issues (`secrets.token_urlsafe(32)`: 43 characters) and accepts (at most 200), as the web checks it.
    public static func isToken(_ text: String) -> Bool {
        (16...200).contains(text.utf8.count)
            && text.unicodeScalars.allSatisfy {
                ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
            }
    }

    public static func parse(_ link: String?, hosts: Set<String> = AuthLinks.siteHosts) -> String? {
        guard let token = AuthLinks.siteQuery(link, hosts: hosts)?.first(where: { $0.0 == param })?.1, isToken(token) else { return nil }
        return token
    }
}
