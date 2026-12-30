import CoreJS
import Foundation

/// A call that did not succeed (Android's `ApiException` and its subclasses, as one type with a `kind`). `status` is the HTTP
/// status (0 when there was none), `code` the server's stable machine-readable code if it sent one, and `message` the server's own
/// words, meant for the person (or a plain description when the server said nothing).
///
/// `body` is the refusal as the server wrote it, when it was a JSON object: some carry more than a code (a finished pack's
/// `finished_by`, a malformed operation's `index`).
public struct ApiError: Error, Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// The server answered, and refused.
        case server
        /// The call never got an answer: no signal, a timeout, a dropped connection. The session is untouched. A failure before the
        /// request left the device (no route, no DNS, a refused connection) cannot have changed anything on the server; one after it
        /// (a read timeout, a reset) might have.
        case network(requestMayHaveBeenSent: Bool)
        /// There is no session any more and the person must sign in. Raised after the stored session has been cleared and
        /// `AuthState.signedOut` announced, so a screen only has to show the sign-in.
        case sessionEnded(SignedOutReason)
        /// `403 affiliation_required`: signed in, but not through the `.mil` / approval gate yet.
        case affiliationRequired
        /// `409 revision_conflict`: the record changed on the server. Nothing was overwritten; `server` is its current copy.
        case revisionConflict
        /// The call was made for one account and the device is now signed in as another. Nothing was sent: one person's queued
        /// edits must never go up under someone else's session.
        case otherAccount
        /// `429`: too many requests. `retryAfterSeconds` is what the server asked for, if it said.
        case rateLimited(retryAfterSeconds: Int?)
    }

    public let kind: Kind
    public let status: Int
    public let code: String?
    public let message: String
    public let body: JSONObject?
    /// The server's copy of the record, for `.revisionConflict`.
    public let server: JSONObject?

    public init(
        _ kind: Kind = .server, status: Int, code: String? = nil, message: String, body: JSONObject? = nil, server: JSONObject? = nil
    ) {
        self.kind = kind
        self.status = status
        self.code = code
        self.message = message
        self.body = body
        self.server = server
    }

    public static func network(_ message: String, requestMayHaveBeenSent: Bool) -> ApiError {
        ApiError(.network(requestMayHaveBeenSent: requestMayHaveBeenSent), status: 0, code: "network", message: message)
    }

    public static func sessionEnded(_ reason: SignedOutReason, code: String?, message: String) -> ApiError {
        ApiError(.sessionEnded(reason), status: 401, code: code, message: message)
    }

    public var isNetwork: Bool { if case .network = kind { true } else { false } }
    public var requestMayHaveBeenSent: Bool { if case .network(let sent) = kind { sent } else { true } }
    public var isSessionEnded: Bool { if case .sessionEnded = kind { true } else { false } }
    public var retryAfterSeconds: Int? { if case .rateLimited(let seconds) = kind { seconds } else { nil } }

    public var description: String { "ApiError(\(kind), \(status), \(code ?? "-"): \(message))" }
}
