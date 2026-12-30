import CoreJS
import CoreNetwork

/// Why a call about a pack did not succeed, as the session reads it: the web's `failureOf` (packApi.js), which gives `{status, code,
/// reason, finished_by, finished_at, taken}` from a refusal's status and body, and `{status: 0}` when no answer came.
///
/// `finishedBy`, `finishedAt` and `taken` are the body's own JSON, and nil is a key the body did not have: a 423 may say
/// `finished_by: null` (whoever finished the pack has since deleted their account), which is not the same as not saying.
public struct PackFailure: Sendable, Equatable {
    public var status: Int
    public var code: String?
    public var reason: String?
    public var finishedBy: JSONTree?
    public var finishedAt: JSONTree?
    public var taken: JSONTree?
    /// The item a 413 names.
    public var item: String?
    /// What a 429 asked for.
    public var retryAfterSeconds: Int?

    public init(
        status: Int, code: String? = nil, reason: String? = nil, finishedBy: JSONTree? = nil, finishedAt: JSONTree? = nil,
        taken: JSONTree? = nil, item: String? = nil, retryAfterSeconds: Int? = nil
    ) {
        self.status = status
        self.code = code
        self.reason = reason
        self.finishedBy = finishedBy
        self.finishedAt = finishedAt
        self.taken = taken
        self.item = item
        self.retryAfterSeconds = retryAfterSeconds
    }

    private init(status: Int, body: JSONObject?, code: String?) {
        self.init(
            status: status, code: code, reason: body?.text("reason"), finishedBy: body?["finished_by"], finishedAt: body?["finished_at"],
            taken: body?["taken"], item: body?.text("item"))
    }

    /// A failure written out as JSON, as the fixtures give one (packs/session.json): a status that is not there is 0.
    public init(json: JSONObject) {
        self.init(status: Js.numberOf(json["status"]).map { Int($0) } ?? 0, body: json, code: json.text("code"))
    }

    /// What a pack call's error says. Anything that is not the server's answer is "no answer" (status 0).
    public init(_ error: any Error) {
        guard let error = error as? ApiError else {
            self.init(status: 0)
            return
        }
        switch error.kind {
        case .network: self.init(status: 0)
        // Nothing was sent: the device is signed in as someone else now.
        case .otherAccount: self.init(status: 0, code: error.code)
        case .rateLimited(let seconds): self.init(status: 429, code: error.code, retryAfterSeconds: seconds)
        case .sessionEnded, .affiliationRequired: self.init(status: error.status, code: error.code)
        case .server, .revisionConflict:
            // A 2xx that could not be read was an answer: the server may have taken the batch, so it goes again, unchanged, and the
            // server answers that from its log.
            if error.code == "unreadable_response", (200..<300).contains(error.status) {
                self.init(status: 0, code: error.code)
            } else {
                self.init(status: error.status, body: error.body, code: error.code)
            }
        }
    }

    /// Worth asking again later, unchanged: no answer came (the server may have taken it), too many requests, or a server fault.
    public var retryable: Bool { status == 0 || status == 429 || status >= 500 }

    /// About the account, not the pack: signed out (or never sent, because someone else is signed in now), not through the `.mil` gate,
    /// or Mission Packs turned off for this person. Nothing about the pack is decided by it: the edits wait, whole, for the account to
    /// be able to send them (owner decision: paused, never dropped). Asked before anything else, since the web's batchFailed reads a
    /// 403 of these as the pack being gone.
    public var pauses: Bool { status == 401 || ["other_account", "affiliation_required", "feature_disabled"].contains(code) }
}
