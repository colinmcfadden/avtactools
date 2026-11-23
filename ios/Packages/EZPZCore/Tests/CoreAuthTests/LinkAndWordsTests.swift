import CoreNetwork
import Foundation
import Testing

@testable import CoreAuth

enum UserDefaultsForTest {
    static func make() -> UserDefaults {
        let name = "ezpz-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

/// Android's `AuthLogicTest`.
struct AuthLinkTests {
    @Test func theLinksInTheServersEmailsOpenTheRightScreenWithTheirToken() {
        #expect(AuthLinks.parse("https://ezpztac.app/?auth=verify&token=abc123") == .verify(token: "abc123"))
        #expect(AuthLinks.parse("https://ezpztac.app/?token=xyz&auth=reset") == .reset(token: "xyz"))
        #expect(AuthLinks.parse("https://ezpztac.app/?auth=verify&token=a%20b%2Bc") == .verify(token: "a b+c"))
        #expect(AuthLinks.parse("https://ezpztac.app/?auth=verify&token=first&token=second&auth=reset") == .verify(token: "first"))
    }

    @Test func aLinkWithNoTokenOpensTheScreenThatSaysItIsIncomplete() {
        #expect(AuthLinks.parse("https://ezpztac.app/?auth=verify") == .verify(token: ""))
        #expect(AuthLinks.parse("https://ezpztac.app/?auth=reset&token=") == .reset(token: ""))
    }

    @Test(
        arguments: [
            nil, "", "https://ezpztac.app/", "https://ezpztac.app/?auth=login&token=x", "https://ezpztac.app/?token=x",
            "not a url at all %%%",
            "https://ezpztac.app/r/abc", "https://evil.example/?auth=reset&token=attackers", "http://ezpztac.app/?auth=reset&token=x",
            "https://ezpztac.app.evil.example/?auth=reset&token=x", "https://user@evil.example/?auth=reset&token=x",
            "ezpz://reset?auth=reset&token=x", "https://ezpztac.app/?auth=verify&token=%E0%A4%A",
        ] as [String?])
    func anythingElseIsNotForTheSignInScreens(_ link: String?) { #expect(AuthLinks.parse(link) == nil) }

    @Test func theSiteIsReadInAnyCaseAndWithWww() {
        #expect(AuthLinks.parse("HTTPS://EZPZTAC.APP/?auth=reset&token=x") == .reset(token: "x"))
        #expect(AuthLinks.parse("https://www.ezpztac.app/?auth=reset&token=x") == .reset(token: "x"))
        #expect(AuthLinks.parse("https://staging.example/?auth=reset&token=x", hosts: ["staging.example"]) == .reset(token: "x"))
    }
}

/// Android's `InviteLinksTest` (the web's `inviteLink.test.js` cases).
struct InviteLinkTests {
    let token = "Xq3v_8yQm2LZk9-WbT4sPa7Rr1Nd5Cf6Hg0Jj2Kk3Ll"

    @Test func anInvitationLinkGivesItsToken() {
        #expect(InviteLinks.parse("https://ezpztac.app/?invite=\(token)") == token)
        #expect(InviteLinks.parse("https://www.ezpztac.app/?invite=\(token)&view=sat#map") == token)
        #expect(InviteLinks.parse("https://ezpztac.app/?view=sat&invite=\(token)") == token)
        #expect(InviteLinks.parse("https://ezpztac.app/?invite=\(token)&invite=Zz9_another-token-0001") == token)
        #expect(InviteLinks.parse("https://ezpztac.app/?&&invite=\(token)&") == token)
        #expect(InviteLinks.parse("HTTPS://EZPZTAC.APP/?invite=\(token)") == token)
        #expect(InviteLinks.parse("https://staging.example/?invite=\(token)", hosts: ["staging.example"]) == token)
        #expect(InviteLinks.parse("https://ezpztac.app/?invite=" + String(repeating: "a", count: 16)) == String(repeating: "a", count: 16))
        #expect(
            InviteLinks.parse("https://ezpztac.app/?invite=" + String(repeating: "a", count: 200)) == String(repeating: "a", count: 200))
    }

    @Test func theFirstInviteIsTheOneReadEvenWhenEmpty() {
        #expect(InviteLinks.parse("https://ezpztac.app/?invite&invite=\(token)") == nil)
        #expect(InviteLinks.parse("https://ezpztac.app/?invite=&invite=\(token)") == nil)
    }

    @Test func onlyATokenOfTheServersShapeFromTheSiteIsKept() {
        let refused = [
            "https://ezpztac.app/?invite=<script>", "https://ezpztac.app/?invite=%3Cscript%3E",
            "https://ezpztac.app/?invite=" + String(repeating: "a", count: 15),
            "https://ezpztac.app/?invite=" + String(repeating: "a", count: 201),
            "https://ezpztac.app/?invite=", "https://ezpztac.app/?invite=\(token)%20", "https://ezpztac.app/?invite=\(token).x",
            "http://ezpztac.app/?invite=\(token)", "https://evil.example/?invite=\(token)",
            "https://ezpztac.app.evil.example/?invite=\(token)",
            "https://ezpztac.app@evil.example/?invite=\(token)", "ezpz://open?invite=\(token)", "https://ezpztac.app/?invite=%E0%A4%A",
            "https://ezpztac.app/?auth=verify&token=\(token)", "", "https://ezpztac.app/", "not a url at all %%%",
        ]
        for link in refused { #expect(InviteLinks.parse(link) == nil, "\(link)") }
        #expect(InviteLinks.parse(nil) == nil)
        #expect(AuthLinks.parse("https://ezpztac.app/?invite=\(token)") == nil)
    }
}

struct AuthWordsTests {
    @Test func anEmailAddressIsCheckedForItsShapeNotForBeingReal() {
        #expect(AuthValidation.emailError("pilot@example.com") == nil)
        #expect(AuthValidation.emailError("  pilot@example.com  ") == nil)
        for bad in ["", "pilot", "pilot@example", "pi lot@example.com", "a@" + String(repeating: "b", count: 120) + ".com"] {
            #expect(AuthValidation.emailError(bad) != nil, "\(bad)")
        }
    }

    @Test func aMilAddressMustEndInMilInAnyCase() {
        for good in ["name@army.mil", "name@us.army.mil", "name@MAIL.MIL"] { #expect(AuthValidation.milEmailError(good) == nil) }
        for bad in ["name@army.com", "name@milk.com", ""] { #expect(AuthValidation.milEmailError(bad) != nil) }
    }

    @Test func aNewPasswordIsAPassphraseOfFifteenToAHundredAndTwentyEight() {
        #expect(AuthValidation.newPasswordError(String(repeating: "a", count: 14)) != nil)
        #expect(AuthValidation.newPasswordError(String(repeating: "a", count: 15)) == nil)
        #expect(AuthValidation.newPasswordError(String(repeating: "a", count: 128)) == nil)
        #expect(AuthValidation.newPasswordError(String(repeating: "a", count: 129)) != nil)
        #expect(AuthValidation.newPasswordError("correct horse battery staple") == nil)
    }

    @Test func theConfirmationMustMatchExactly() {
        #expect(AuthValidation.confirmationError("same passphrase here", "same passphrase here") == nil)
        #expect(AuthValidation.confirmationError("same passphrase here", "Same passphrase here") != nil)
        #expect(AuthValidation.confirmationError("same passphrase here", "") != nil)
    }

    @Test func aNameIsRequiredAndNotTooLong() {
        #expect(AuthValidation.nameError("Test Pilot") == nil)
        #expect(AuthValidation.nameError("   ") != nil)
        #expect(AuthValidation.nameError(String(repeating: "x", count: 121)) != nil)
    }

    @Test func anAddressIsMaskedEnoughToRecogniseButNotToReadOverAShoulder() {
        #expect(AuthValidation.maskEmail("pilot@example.com") == "pi•••@example.com")
        #expect(AuthValidation.maskEmail("ab@x.mil") == "ab•••@x.mil")
        #expect(AuthValidation.maskEmail("pilot.long.name@example.com") == "pi" + String(repeating: "•", count: 13) + "@example.com")
        #expect(AuthValidation.maskEmail("") == "your email address")
        #expect(AuthValidation.maskEmail("nonsense") == "your email address")
    }

    @Test func theServersOwnWordsAreUsedAndAMissingConnectionIsExplained() {
        #expect(
            describe(ApiError(status: 401, code: "invalid_credentials", message: "Invalid email or password."), fallback: "f")
                == "Invalid email or password.")
        #expect(
            describe(ApiError.network("timeout", requestMayHaveBeenSent: true), fallback: "f")
                == "There is no connection to the server. Check your signal and try again.")
        #expect(describe(ApiError(status: 500, message: ""), fallback: "fallback") == "fallback")
        struct Boom: Error {}
        #expect(describe(Boom(), fallback: "fallback") == "fallback")
    }

    @Test func aRateLimitSaysHowLongToWaitInAPersonsUnits() {
        func wait(_ seconds: Int?) -> String {
            describe(ApiError(.rateLimited(retryAfterSeconds: seconds), status: 429, message: "x"), fallback: "f")
        }
        #expect(wait(nil) == "Too many attempts. Try again later.")
        #expect(wait(30) == "Too many attempts. Try again in a minute.")
        #expect(wait(600) == "Too many attempts. Try again in about 10 minutes.")
        #expect(wait(91) == "Too many attempts. Try again in about 2 minutes.")
        #expect(wait(3600) == "Too many attempts. Try again in about 1 hours.")
        #expect(wait(7200) == "Too many attempts. Try again in about 2 hours.")
    }

    @Test func anEndedSessionIsNotShownAsAServerError() {
        #expect(
            describe(ApiError.sessionEnded(.sessionEnded, code: "x", message: "raw words"), fallback: "f")
                == "Your session has ended. Sign in again.")
    }
}
