import CoreJS
import CoreTesting
import Testing

@testable import CoreNetwork

struct VersionTests {
    @Test func versionsCompareByNumberThenRelease() {
        let v = { (t: String) in AppVersion.parse(t)! }
        #expect(v("1.2.3") < v("1.10.0"))
        #expect(v("1.4.0-beta.2") < v("1.4.0"))
        #expect(v("1.4.0-beta.10") < v("1.4.0-beta.2"))  // text, as Android compares it
        #expect(v(" 2.0.0\n") == v("2.0.0"))
        for bad in ["", "1.2", "1.2.3.4", "1.2.x", "12345.0.0", "1.2.3-", "1.2.3-a b", "١.2.3"] {
            #expect(AppVersion.parse(bad) == nil, "\(bad)")
        }
    }

    @Test func belowTheMinimumOnlyWhenBothAreReadable() {
        #expect(isBelowMinimum("0.1.0", "0.2.0"))
        #expect(!isBelowMinimum("0.2.0", "0.2.0"))
        #expect(!isBelowMinimum("0.1.0", nil))
        #expect(!isBelowMinimum("0.1.0", "soon"))
        #expect(!isBelowMinimum("garbage", "9.0.0"))
    }

    @Test func theRecordedConfigIsRead() throws {
        let config = try AppConfig.read(Recorded.body("config"))
        #expect(!config.updateRequired(platform: "ios", version: "999.0.0"))
        #expect(config.servedApiMajors != nil)
    }

    @Test func aServerFromBeforeTheFieldsServesApiOne() {
        let config = AppConfig()
        #expect(config.servedApiMajors == [1])
    }

    @Test func standingWithTheServer() {
        let support = ApiSupport.parse("1 2")!
        #expect(support.majors == [1, 2])
        #expect(support.standing(with: [2, 3]) == .supported)
        #expect(support.standing(with: [3]) == .appTooOld)
        #expect(ApiSupport.parse("2")!.standing(with: [1]) == .serverTooOld)
        #expect(support.standing(with: nil) == .supported)
        #expect(ApiSupport.parse("1,x") == nil)
        #expect(ApiSupport.parse("0") == nil)
    }

    @Test func theClientHeaderHasTheServersShape() {
        #expect(ClientInfo.ios(version: "0.1.0", build: 12)?.value == "ios/0.1.0 (12)")
        #expect(ClientInfo(platform: "ios", version: "0.1.0 beta", build: 1) == nil)
        #expect(ClientInfo(platform: "windows", version: "0.1.0", build: 1) == nil)
    }

    @Test func theBuildsMajorsAreThoseTheContractNames() throws {
        let xcconfig = String(decoding: try Fixtures.repositoryBytes("ios/Config/Version.xcconfig"), as: UTF8.self)
        let line = try #require(xcconfig.split(separator: "\n").first { $0.hasPrefix("EZPZ_API_MAJORS") })
        let value = line.split(separator: "=", maxSplits: 1)[1]
        #expect(ApiSupport.parse(String(value).trimmingCharacters(in: .whitespaces)) != nil)
    }
}

struct PriorityTests {
    @Test func heavyPathsAreTheWebs() throws {
        let file = try Fixtures.load("network/priority.json")
        #expect(file["heavyPaths"]!.arrayValue!.compactMap(\.stringValue) == PriorityPaths.heavy)
        for item in file["cases"]!.arrayValue! {
            let url = item["url"]!.stringValue!
            #expect(PriorityPaths.isHeavy(url, method: item["method"]?.stringValue ?? "GET") == item["heavy"]!.boolValue!, "\(url)")
        }
    }

    @Test func backgroundWorkWaitsForHeavyWork() async {
        let gate = PriorityGate()
        let ticket = await gate.begin()
        let waited = Task { await gate.whenIdle() }
        #expect(await gate.isBusy)
        await gate.end(ticket)
        await gate.end(ticket)  // ending twice is harmless
        await waited.value
        #expect(await !gate.isBusy)
    }
}
