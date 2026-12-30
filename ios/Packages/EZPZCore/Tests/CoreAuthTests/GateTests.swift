import CoreNetwork
import CoreSync
import Testing

@testable import CoreAuth

/// Android's `GateTest`, case for case (AGENTS.md §17, *The shell's rules*).
struct GateTests {
    static func user(accessOk: Bool = true) -> ApiUser {
        ApiUser(id: 1, email: "pilot@example.com", name: "Pilot", accessOk: accessOk)
    }

    static func config(minimum: String? = nil, maintenance: Bool = false, message: String? = nil) -> AppConfig {
        AppConfig(
            serverVersion: "1.7.6", minAppVersion: .init(ios: minimum), maintenance: .init(active: maintenance, message: message),
            mapbox: .init(publicToken: "pk.x"))
    }

    let signedIn = AuthState.signedIn(user())
    let one = ApiSupport([1])!
    let two = ApiSupport([2])!

    func gate(
        _ config: AppConfig?, _ auth: AuthState, _ ownership: Ownership?, _ version: String = "1.7.6", remembered: String? = nil,
        rememberedApi: [Int]? = nil, api: ApiSupport? = nil
    ) -> Gate {
        gateFor(
            config: config, auth: auth, ownership: ownership, version: version, remembered: remembered, rememberedApi: rememberedApi,
            api: api ?? one)
    }

    func isReady(_ gate: Gate) -> Bool { if case .ready = gate { true } else { false } }

    // MARK: An update comes before everything

    @Test func aServerPastEveryApiMajorThisBuildTalksNeedsAnUpdateEvenBeforeAnyoneSignsIn() {
        var moved = Self.config()
        moved.apiVersion = "2.0.0"
        moved.apiMajors = [2]
        #expect(gate(moved, .signedOut(.notSignedIn, code: nil), nil, "0.1.0") == .updateRequired(minimum: nil))
        #expect(gate(moved, signedIn, .yours, "0.1.0") == .updateRequired(minimum: nil))
    }

    @Test func aServerThatStillServesThisBuildsMajorIsFineAsIsOneFromBeforeTheField() {
        var kept = Self.config()
        kept.apiVersion = "2.0.0"
        kept.apiMajors = [1, 2]
        #expect(gate(kept, signedIn, .yours, "0.1.0") == .ready(Self.user(), maintenance: nil))
        #expect(gate(Self.config(), signedIn, .yours, "0.1.0") == .ready(Self.user(), maintenance: nil))
    }

    @Test func aServerBehindThisBuildsApiOpensPlanningMarkedForItsOwnBanner() {
        var behind = Self.config()
        behind.apiVersion = "1.4.0"
        behind.apiMajors = [1]
        #expect(gate(behind, signedIn, .yours, "0.1.0", api: two) == .ready(Self.user(), maintenance: nil, serverBehind: true))
        #expect(gate(Self.config(), signedIn, .yours, "0.1.0", api: two) == .ready(Self.user(), maintenance: nil, serverBehind: true))
    }

    @Test func apiMajorsLastHeardMarkTheBannerWithNoConfigAndUnreadableOnesMarkNothing() {
        #expect(gate(nil, signedIn, .yours, "0.1.0", rememberedApi: [2]) == .ready(Self.user(), maintenance: nil, tooOld: true))
        var unreadable = Self.config()
        unreadable.apiVersion = "two"
        #expect(gate(unreadable, signedIn, .yours, "0.1.0") == .ready(Self.user(), maintenance: nil))
    }

    @Test func nothingIsSentWhileTheApiHasNothingInCommonEitherWay() {
        #expect(holdsBack("0.1.0", minimum: nil, served: [2], api: one))
        #expect(holdsBack("0.1.0", minimum: nil, served: [1], api: two))
        #expect(!holdsBack("0.1.0", minimum: nil, served: [1, 2], api: one))
        #expect(!holdsBack("0.1.0", minimum: nil, served: nil, api: one))
        #expect(holdsBack("0.1.0", minimum: "0.2.0", served: [1], api: one))
    }

    @Test func anAppTheServerNoLongerSupportsIsStoppedEvenBeforeAnyoneSignsIn() {
        let raised = Self.config(minimum: "1.8.0")
        #expect(gate(raised, .signedOut(.notSignedIn, code: nil), nil) == .updateRequired(minimum: "1.8.0"))
        #expect(gate(raised, signedIn, .yours) == .updateRequired(minimum: "1.8.0"))
        #expect(gate(raised, .unknown, nil) == .updateRequired(minimum: "1.8.0"))
    }

    @Test func androidsMinimumIsNotThisAppsMinimum() {
        let android = AppConfig(minAppVersion: .init(android: "9.0.0"))
        #expect(isReady(gate(android, signedIn, .yours)))
    }

    @Test func aVersionAtOrAboveTheMinimumIsSupported() {
        #expect(isReady(gate(Self.config(minimum: "1.7.6"), signedIn, .yours, "1.7.6")))
        #expect(isReady(gate(Self.config(minimum: "1.7.6"), signedIn, .yours, "2.0.0")))
        #expect(!isReady(gate(Self.config(minimum: "1.7.6"), signedIn, .yours, "1.7.6-beta.1")))  // a pre-release is below its release
    }

    @Test func noSignalAtLaunchBlocksNothingAndNeitherDoesAMinimumNobodyCanRead() {
        #expect(isReady(gate(nil, signedIn, .yours)))
        #expect(isReady(gate(Self.config(minimum: "soon"), signedIn, .yours)))
        #expect(isReady(gate(Self.config(minimum: nil), signedIn, .yours)))
    }

    /// The owner's decision: below the server's minimum nothing is sent. With no config to show the update screen, the minimum last
    /// heard blocks nothing on the screen (planning is local), and only marks the gate for the banner that says why nothing goes.
    @Test func aMinimumLastHeardOpensPlanningWithNoConfigMarkedForTheBanner() {
        #expect(gate(nil, signedIn, .yours, remembered: "1.8.0") == .ready(Self.user(), maintenance: nil, tooOld: true))
        #expect(gate(nil, signedIn, .yours, remembered: "1.7.6") == .ready(Self.user(), maintenance: nil))
        #expect(gate(nil, signedIn, .yours, remembered: nil) == .ready(Self.user(), maintenance: nil))
        #expect(gate(Self.config(minimum: "1.8.0"), signedIn, .yours, remembered: "1.8.0") == .updateRequired(minimum: "1.8.0"))
    }

    // MARK: Who is signed in

    @Test func theSessionIsNotKnownUntilItHasBeenRead() { #expect(gate(nil, .unknown, nil) == .starting) }

    @Test func signedOutSaysWhy() {
        #expect(gate(nil, .signedOut(.sessionEnded, code: "session_expired"), nil) == .signedOut(.sessionEnded, code: "session_expired"))
        #expect(gate(nil, .signedOut(.notSignedIn, code: nil), nil) == .signedOut(.notSignedIn, code: nil))
    }

    @Test func signedInButOutsideTheGateIsHeldAtTheGateWhoeversPlansAreHere() {
        let outside = AuthState.signedIn(Self.user(accessOk: false))
        #expect(gate(nil, outside, nil) == .needsAffiliation(Self.user(accessOk: false)))
        #expect(gate(nil, outside, .someoneElses(unsyncedChanges: 3)) == .needsAffiliation(Self.user(accessOk: false)))
    }

    // MARK: Whose plans are on the device

    @Test func nothingIsShownUntilItIsKnownWhosePlansAreHere() { #expect(gate(nil, signedIn, nil) == .starting) }

    @Test func someoneElsesPlansAreNotShownAndTheCostOfClearingThemIs() {
        #expect(gate(nil, signedIn, .someoneElses(unsyncedChanges: 4)) == .dataBelongsToSomeoneElse(Self.user(), unsyncedChanges: 4))
    }

    @Test func anUnclaimedDeviceOrOneThatIsTheirsIsReady() {
        #expect(gate(Self.config(), signedIn, .unclaimed) == .ready(Self.user(), maintenance: nil))
        #expect(gate(Self.config(), signedIn, .yours) == .ready(Self.user(), maintenance: nil))
    }

    // MARK: Maintenance is a notice, never a block

    @Test func aServerInMaintenanceIsABannerBecausePlanningIsLocal() {
        let down = Self.config(maintenance: true, message: "Back at 1500Z.")
        #expect(gate(down, signedIn, .yours) == .ready(Self.user(), maintenance: "Back at 1500Z."))
    }

    @Test func aMaintenanceNoticeWithNoWordsStillSaysSomething() {
        for message in ["  ", nil] {
            guard case .ready(_, let notice, _, _) = gate(Self.config(maintenance: true, message: message), signedIn, .yours) else {
                Issue.record("not ready")
                return
            }
            #expect(notice?.contains("maintenance") == true)
        }
    }

    @Test func aMessageWhileMaintenanceIsOffIsNotShown() {
        #expect(gate(Self.config(maintenance: false, message: "stale words"), signedIn, .yours) == .ready(Self.user(), maintenance: nil))
    }

    // MARK: The minimum is remembered

    @Test func theMinimumIsKeptAndWhatCannotBeReadHoldsNothingBack() {
        let defaults = UserDefaultsForTest.make()
        let stored = StoredMinimumVersion(defaults)
        #expect(stored.remembered == nil && stored.rememberedApi == nil)
        stored.remember("1.8.0", apiMajors: [1, 2])
        #expect(StoredMinimumVersion(defaults).remembered == "1.8.0")
        #expect(StoredMinimumVersion(defaults).rememberedApi == [1, 2])
        defaults.set("1,x", forKey: StoredMinimumVersion.majorsKey)
        #expect(stored.rememberedApi == nil)
        stored.remember(nil, apiMajors: nil)
        #expect(stored.remembered == nil && stored.rememberedApi == nil)
    }
}
