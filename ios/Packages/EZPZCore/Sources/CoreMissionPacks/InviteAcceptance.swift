import CoreNetwork

/// Where an invitation link the app was opened with stands.
public enum InviteState: Sendable, Equatable {
    /// No link, or the person put the last answer away.
    case none
    /// A link, but it cannot be accepted for this account yet: it is kept.
    case waiting(String)
    case accepting
    /// Accepted: what the person joined, and the words that tell them.
    case joined(InviteAccepted, String)
    /// Not accepted: why, in the app's words; `retryable` when it may pass.
    case failed(String, retryable: Bool)
}

/// Accepts the invitation link the app was opened with, once the person can open packs: the web's `useInviteLink.js` (Android's
/// `InviteAcceptance`). The caller keeps the link and runs `run` once the person is signed in and past the `.mil` gate, and again whenever
/// whether they have Mission Packs changes or they ask to try again.
///
/// One request per link, however many times it is run meanwhile: a second accept of the same link would be refused as already used. A
/// caller that goes away does not end it.
///
/// It is for one account at a time: a run for another account, or `forget`, starts from nothing, and an answer that comes once its account
/// has gone is never said. **Not like the web**, a refusal about the account rather than the link keeps the link and says it waits.
@MainActor
public final class InviteAcceptance {
    private static let off = "Mission Packs are not turned on for your account yet, so the invitation is waiting."
    private static let forAccount = "The invitation is waiting until your account can open Mission Packs."

    private let accept: @Sendable (_ token: String, _ account: Int) async throws -> InviteAccepted
    private var account: Int?
    // The requests under way or answered: an answer stays with its token, a failure is forgotten once it comes.
    private var asked: [String: Task<InviteAccepted, any Error>] = [:]

    /// Where the link stands, for the screens; and how many times a link has been tried, so the same answer to a new try can be told again.
    public let state = Relay<InviteState>(.none)
    public private(set) var attempts = 0

    public init(accept: @escaping @Sendable (_ token: String, _ account: Int) async throws -> InviteAccepted) { self.accept = accept }

    /// Accepts `token` for `account` when `enabled` (the account has Mission Packs), or says it waits. True when the link is done with and
    /// the caller forgets it: accepted, or refused for good. With no link it does nothing: the last answer stays until `dismiss`.
    public func run(_ token: String?, enabled: Bool, account: Int) async -> Bool {
        if self.account != account { startOver(account) }
        guard let token else { return false }
        attempts += 1
        if !enabled {
            say(account, .waiting(Self.off))
            return false
        }
        say(account, .accepting)
        do {
            let answer = try await once(token, account)
            say(account, .joined(answer, PackMessages.joined(answer)))
            return true
        } catch {
            let failure = PackFailure(error)
            // Asked before retryable: a call never sent because someone else is signed in now is both, and about the account.
            if failure.pauses {
                say(account, .waiting(failure.code == "feature_disabled" ? Self.off : Self.forAccount))
                return false
            }
            say(account, .failed(PackMessages.words(failure), retryable: failure.retryable))
            return !failure.retryable
        }
    }

    /// Puts the answer away.
    public func dismiss() { state.set(.none) }

    /// Forgets the account and all of its (a sign-out): a request still out goes on, its answer unsaid.
    public func forget() { startOver(nil) }

    private func startOver(_ account: Int?) {
        self.account = account
        asked = [:]
        state.set(.none)
    }

    private func say(_ account: Int, _ state: InviteState) { if self.account == account { self.state.set(state) } }

    private func once(_ token: String, _ account: Int) async throws -> InviteAccepted {
        if let known = asked[token] { return try await known.value }
        let request = Task { [accept] in try await accept(token, account) }
        asked[token] = request
        do {
            return try await request.value
        } catch {
            if asked[token] == request { asked[token] = nil }
            throw error
        }
    }
}
