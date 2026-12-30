import CoreJS
import CoreModel
import CoreNetwork
import CoreTesting
import Testing

@testable import CoreMissionPacks

/// Every fixture in `contracts/fixtures/packs`, which the web wrote, replayed through the port (Android's PackXFixtureTest).
struct PackOpsFixtureTests {
    private func items(_ json: JSONTree?) -> PackItems {
        PackItems(
            (json?.objectValue?.entries ?? []).map { uuid, item in
                (
                    uuid,
                    PackItemState(
                        kind: item["kind"]?.stringValue ?? "", name: item["name"]?.stringValue ?? "", data: item["data"] ?? .null,
                        deleted: item["deleted"]?.boolValue ?? false)
                )
            })
    }

    private func expect(_ expected: JSONTree?, _ actual: PackItems, _ name: String) {
        for (uuid, item) in expected?.objectValue?.entries ?? [] {
            let got = actual[uuid]
            #expect(got?.kind == item["kind"]?.stringValue, "\(name): kind")
            #expect(got?.name == item["name"]?.stringValue, "\(name): name")
            #expect(got?.deleted == item["deleted"]?.boolValue, "\(name): deleted")
            expectSame(item["data"], got?.data, name, order: true)
        }
    }

    @Test(arguments: ["ops", "ops-brief", "ops-threatset", "ops-document", "ops-maplayer"])
    func `each operation does what the web's does, and leaves every other item alone`(file: String) throws {
        let cases = try PackFixtures.cases(file)
        #expect(cases.count >= 9)
        let first = PackItemState(kind: "lz", name: "FIRST", data: try JSONTree.parse(#"{"id": "a", "graphics": {"units": []}}"#))
        let last = PackItemState(kind: "pointset", name: "LAST", data: try JSONTree.parse(#"[{"id": "z"}]"#))
        for c in cases {
            let name = PackFixtures.name(c)
            let own = items(c["items"])
            let before = PackItems([("filler-a", first)] + own.entries.map { ($0.key, $0.value) } + [("filler-z", last)])
            let result = PackOps.apply(before, c["op"] ?? .null)
            #expect(result.status.rawValue == c["status"]?.stringValue, "\(name)")
            #expect(result.reason == c["reason"]?.stringValue, "\(name)")
            #expect(PackOps.validate(c["op"]) == (result.status == .invalid ? result.reason : nil), "\(name)")
            #expect(result.items["filler-a"]?.isIdentical(to: first) == true && result.items["filler-z"]?.isIdentical(to: last) == true)
            let expected = c["expected"]?.objectValue ?? JSONObject()
            let order = ["filler-a"] + own.keys + ["filler-z"] + expected.keys.filter { !own.has($0) }
            #expect(Js.orderedKeys(result.items.keys) == Js.orderedKeys(order), "\(name): the items, in order")
            expect(c["expected"], result.items, name)
        }
    }

    @Test func `a path through the wrong kind of value says which kind it needed`() throws {
        let data = try JSONTree.parse(#"{"flightData": {"landingHeading": 90}, "graphics": {"helicopters": [{"id": "h-1"}]}}"#)
        let items: PackItems = ["lz-1": PackItemState(kind: "lz", name: "LZ", data: data)]
        let element = #"{"id": "e-1"}"#
        for (op, reason) in [
            (#"{"type": "patch", "path": ["flightData", "landingHeading", "x"], "value": {"a": 1}}"#, "not_an_object"),
            (#"{"type": "patch", "path": ["flightData", {"id": "x"}], "value": {"a": 1}}"#, "not_an_array"),
            (#"{"type": "set", "path": ["flightData", "landingHeading", "x"], "value": 1}"#, "not_an_object"),
            (#"{"type": "set", "path": ["flightData", {"id": "x"}, "y"], "value": 1}"#, "not_an_array"),
            (#"{"type": "upsert", "path": ["graphics", "helicopters", "x"], "value": \#(element)}"#, "not_an_object"),
            (#"{"type": "insert", "path": ["flightData", {"id": "x"}], "after": null, "value": \#(element)}"#, "not_an_array"),
            (#"{"type": "upsert", "path": ["graphics", "helicopters", {"id": "h-1"}], "value": \#(element)}"#, "not_an_array"),
            (#"{"type": "upsert", "path": ["graphics", "helicopters", {"id": "h-9"}], "value": \#(element)}"#, "target_missing"),
            (#"{"type": "remove", "path": ["flightData", "landingHeading", {"id": "x"}]}"#, "not_an_array"),
            (#"{"type": "remove", "path": ["flightData", {"id": "x"}, {"id": "y"}]}"#, "not_an_array"),
        ] {
            let result = PackOps.apply(items, .object(try JSONTree.parse(op).objectValue!.setting("item", .string("lz-1"))))
            #expect(result.status == .skipped && result.reason == reason, "\(op)")
        }
    }

    @Test func `1 finds 1_0, but neither finds the text 1`() throws {
        let data = try JSONTree.parse(#"{"units": [{"id": "1", "tag": "text"}, {"id": 1.0, "tag": "number"}]}"#)
        func tagged(_ id: String) throws -> String? {
            let op = try JSONTree.parse(#"{"type": "set", "item": "lz-1", "path": ["units", {"id": \#(id)}, "hit"], "value": true}"#)
            let units = PackOps.apply(["lz-1": PackItemState(kind: "lz", name: "LZ", data: data)], op).items["lz-1"]?.data["units"]
            return units?.arrayValue?.first { $0["hit"] != nil }?["tag"]?.stringValue
        }
        #expect(try tagged("1") == "number")
        #expect(try tagged(#""1""#) == "text")
    }

    @Test func `an item id ends where it ends, line break or not`() {
        func why(_ item: JSONTree) -> String? { PackOps.validate(.object(["type": .string("item.delete"), "item": item])) }
        #expect(why(.string("lz-1")) == nil)
        #expect(why(.string("lz-1\n")) == "bad_item")
        #expect(why(.string("")) == "bad_item")
        #expect(why(.number(1)) == "bad_item")
    }
}

struct PackDiffFixtureTests {
    @Test func `each change is the web's operations, in order, and rebuilds the document`() throws {
        for c in try PackFixtures.cases("diff") {
            let name = PackFixtures.name(c)
            if PackFixtures.webBug(c) || c["throws"]?.boolValue == true { continue }
            let ops = try PackDiff.diffData(c["before"], c["after"])
            expectSame(c["ops"], .array(ops.map(JSONTree.object)), name, order: true)
        }
    }

    @Test func `whether two values are the same is the web's answer`() throws {
        for c in try PackFixtures.cases("diff", "sameData") where !PackFixtures.webBug(c) {
            #expect(PackDiff.sameData(c["a"], c["b"]) == c["same"]?.boolValue, "\(PackFixtures.name(c))")
        }
    }
}

struct PackEditFixtureTests {
    @Test func `each change is sent as the web sends it, and each kind works out the web's shapes`() throws {
        let cases = try PackFixtures.cases("edit")
        #expect(cases.count == 18)
        for c in cases {
            let name = PackFixtures.name(c)
            let item = PackFixtures.item(c["item"])
            let describe: ChangeSentence =
                switch item.kind {
                case "lz": PackLz.describeLzChange
                case "route": PackRoutes.describeRouteChange
                default: PackPoints.describePointsChange
                }
            func version(_ key: String) -> EditVersion { EditVersion(name: c[key]?["name"]?.stringValue, doc: c[key]?["doc"]) }
            func compose() throws -> ComposedEdit? {
                try PackEdit.composeEdit(
                    uuid: item.uuid, base: version("base"), mine: version("mine"), item: item, shared: { c["shared"] },
                    current: { c["current"] }, describe: describe, actor: c["actor"]?.stringValue)
            }
            if c["throws"]?.boolValue == true {
                #expect(throws: PackDiffError.self) { try compose() }
            } else if c["sent"]?.isNull == true {
                #expect(try compose() == nil, "\(name)")
            } else {
                let sent = try compose()
                expectSame(c["sent"]?["ops"], sent.map { .array($0.ops.map(JSONTree.object)) }, name)
                #expect(sent?.name == c["sent"]?["name"]?.stringValue, "\(name)")
            }
            let id = PackFixtures.localId(item)
            switch item.kind {
            case "lz":
                expectSame(c["shared"], PackFixtures.lz.shared(item.data), "\(name): shared")
                expectSame(c["current"], PackFixtures.lz.currentShape(id, item), "\(name): current")
            case "route":
                expectSame(c["shared"], RoutePackKind().shared(item.data), "\(name): shared")
                expectSame(c["current"], RoutePackKind().currentShape(id, item), "\(name): current")
            default: break
            }
        }
    }
}

struct PackSessionFixtureTests {
    @Test(arguments: ["session", "session-brief"])
    func `every scenario plays as the web's session plays it`(file: String) throws {
        let fixture = try Fixtures.load("packs/\(file).json")
        #expect(fixture["max_batch"]?.numberValue?.value == Double(PackSessions.maxBatch))
        let scenarios = try PackFixtures.cases(file, "scenarios")
        #expect(scenarios.count >= 5)
        for scenario in scenarios { try play(scenario) }
    }

    private func play(_ scenario: JSONObject) throws {
        let name = PackFixtures.name(scenario)
        var taken = 0
        func newId() -> String {
            taken += 1
            return "op-\(taken)"
        }
        let steps = scenario["steps"]!.arrayValue!.compactMap(\.objectValue)
        var session = try PackSessions.open(scenario["pack"]!.objectValue!, me: Int(scenario["me"]!.numberValue!.value))
        for (i, step) in steps.enumerated() {
            var result: JSONTree?
            switch step["do"]?.stringValue {
            case "open": break
            case "edit":
                let ops = step["ops"]?.arrayValue.map { Array($0) } ?? [step["ops"] ?? .null]
                let out = PackSessions.edit(session, ops, newId: newId)
                session = out.session
                result = .object(["refused": out.refused.map(JSONTree.string) ?? .null])
            case "nextBatch":
                let out = PackSessions.nextBatch(session)
                session = out?.session ?? session
                result = out.map { .object(["batch": .object($0.batch)]) } ?? .null
            case "receive":
                let out = PackSessions.receive(session, PackSessions.objects(step["events"]))
                session = out.session
                result = .object(["gap": .bool(out.gap)])
            case "batchAnswered":
                let out = PackSessions.batchAnswered(session, step["answer"]!.objectValue!)
                session = out.session
                result = .object(["catchUp": .bool(out.catchUp)])
            case "batchFailed": session = PackSessions.batchFailed(session, PackFailure(json: step["failure"]!.objectValue!))
            case "abandon": session = PackSessions.abandon(session, reason: step["reason"]!.stringValue!)
            case "reload": session = try PackSessions.reload(session, step["pack"]!.objectValue!)
            default: Issue.record("a step this test does not know")
            }
            let at = "\(name), step \(i) (\(step["do"]?.stringValue ?? ""))"
            expectSame(step["result"], result, "\(at): result", order: true)
            expectSame(step["session"], .object(PackSessions.json(session)), "\(at): session", order: true)
            expectSame(step["visible"], .array(PackSessions.visibleItems(session).map(JSONTree.object)), "\(at): visible", order: true)
        }
        let versions = PackSessions.droppedVersions(session).map {
            JSONTree.object(["uuid": .string($0.uuid), "kind": .string($0.kind), "name": .string($0.name), "data": $0.data])
        }
        expectSame(scenario["dropped_versions"], .array(versions), "\(name): dropped_versions", order: true)
    }

    @Test func `an item no event touched keeps its instance, and what is unreadable is refused`() throws {
        let scenario = try PackFixtures.cases("session", "scenarios").first { PackFixtures.name($0).contains("shows at once") }!
        let session = try PackSessions.open(scenario["pack"]!.objectValue!, me: 2)
        let op = try JSONTree.parse(#"{"type": "set", "item": "lz-1", "path": ["flightData", "callSign"], "value": "X"}"#)
        let edited = PackSessions.edit(session, [op], newId: { "op-1" }).session
        #expect(edited.view["ps-1"]!.isIdentical(to: session.view["ps-1"]))
        #expect(!edited.view["lz-1"]!.isIdentical(to: session.view["lz-1"]))
        #expect(edited.view["lz-1"]!.data["graphics"]!.isIdentical(to: session.view["lz-1"]!.data["graphics"]))
        #expect(throws: PackSessions.Unreadable.self) { try PackSessions.open(JSONObject(), me: 1) }
        // An event without a number is passed over.
        let odd = PackSessions.receive(session, [JSONObject([("type", .string("pack.finish"))])])
        #expect(odd.session.seq == session.seq && !odd.session.readOnly && !odd.gap)
    }
}

struct PackHistoryFixtureTests {
    @Test func `each log is read as the web reads it`() throws {
        for c in try PackFixtures.cases("history") {
            let events = try (c["events"]?.arrayValue ?? JSONArray()).map { try PackEvent.read($0) }
            let since = c["since"]?.numberValue.map { Int($0.value) }
            let lines = PackHistory.lines(events, since: since).map { $0.map(\.seq) }
            let expected = c["lines"]?.arrayValue?.map { $0.arrayValue?.compactMap { $0.numberValue.map { Int($0.value) } } ?? [] }
            #expect(lines == expected, "\(PackFixtures.name(c))")
        }
    }
}

struct PackSettingsFixtureTests {
    private func check<K: PackKind>(_ kind: K, _ c: JSONObject) throws -> Bool {
        let name = PackFixtures.name(c)
        func shape(_ data: JSONTree) -> JSONTree {
            let item =
                kind.kind == "lz"
                ? PackItemView(uuid: "b7e3c1a4-2d5f-4e6a-9b8c-0d1e2f3a4b5c", kind: "lz", name: "LZ HAWK", data: data)
                : PackItemView(uuid: "c8f4d2b5-3e6a-4f7b-8c9d-1e2f3a4b5c6d", kind: "route", name: "ROUTES 1", data: data)
            return kind.currentShape(PackFixtures.localId(item), item)
        }
        let before = c["before"]!
        let after = c["after"]!
        expectSame(before, shape(before), "\(name): before")
        expectSame(after, shape(after), "\(name): after")
        let ops = try PackDiff.diffData(before, after)
        expectSame(c["ops"], .array(ops.map(JSONTree.object)), "\(name): ops", order: true)
        let sent = kind.keepWhole(ops, after: after)
        #expect(PackDiff.sameData(PackFixtures.applyAll(kind.kind, before, sent), after), "\(name): rebuilt")
        return !StrictJSON.differences(c["ops"], .array(sent.map(JSONTree.object))).isEmpty
    }

    @Test func `each setting is read, written back, and becomes the web's operations or more where a value is kept whole`() throws {
        let cases = try PackFixtures.cases("settings")
        #expect(cases.count >= 60)
        var more: [String] = []
        for c in cases {
            let sendsMore = try c["kind"]?.stringValue == "lz" ? check(PackFixtures.lz, c) : check(RoutePackKind(), c)
            if sendsMore { more.append(PackFixtures.name(c)) }
        }
        #expect(
            more == [
                "a PZ marker's tip is dragged",  // its anchor goes with it
                "a point's altitude is typed",  // a point's first value: a set of its own
                "a point's altitude reference is chosen",  // part of a plan value: the whole of it
                "a point's speed type is chosen", "a point's wind speed is typed", "another point is given its first altitude",
                "the clock is set at a point", "winds are fetched for the route",
            ])
    }
}

struct PackDescribeFixtureTests {
    @Test func `each change is written as the web writes it, and never cut through a character`() throws {
        let sentences: [(String, ChangeSentence)] = [
            ("lz", PackLz.describeLzChange), ("routes", PackRoutes.describeRouteChange), ("points", PackPoints.describePointsChange),
        ]
        var marked = 0
        for (section, describe) in sentences {
            for c in try PackFixtures.cases("describe", section) {
                let said = describe(c["before"], c["after"], c["itemName"]?.stringValue, c["actor"]?.stringValue)
                let web = c["sentence"]?.stringValue ?? ""
                #expect(said.utf16.count <= PackLz.maxSentence)
                if PackFixtures.webBug(c) {
                    // The web leaves half an emoji, which reads as U+FFFD here; the port cuts the whole character.
                    marked += 1
                    #expect(web.hasSuffix("\u{FFFD}") && said == String(web.dropLast()), "\(PackFixtures.name(c))")
                } else {
                    #expect(said == web, "\(section): \(PackFixtures.name(c))")
                }
            }
        }
        #expect(marked == 3)
    }

    @Test func `every other sentence and operation is the web's`() throws {
        var played: Set<String> = []
        for c in try PackFixtures.cases("describe", "summaries") {
            let name = PackFixtures.name(c)
            func text(_ key: String) -> String { c[key]?.stringValue ?? "" }
            func kind() -> PackSentences.Kind { PackSentences.Kind(rawValue: text("kind"))! }
            func count(_ key: String) -> Int { Int(c[key]?.numberValue?.value ?? 0) }
            let actor = c["actor"]?.stringValue
            let summary = c["summary"]?.stringValue
            let helper = text("helper")
            played.insert(helper)
            switch helper {
            case "renameSummary": #expect(PackSentences.renameSummary(actor, text("from"), text("to")) == summary, "\(name)")
            case "deleteItemOp":
                expectSame(c["op"], .object(PackSentences.deleteItemOp(text("uuid"), name: text("itemName"), actor: actor)), name)
            case "copyFromLibrary":
                #expect(PackSentences.packItemId(kind(), text("newId")) == c["sent"]?["item"]?.stringValue)
                #expect(
                    PackSentences.copySummary(actor, kind(), record: c["record"]?["name"]?.stringValue)
                        == c["sent"]?["summary"]?.stringValue)
            case "actorName":
                #expect(
                    PackSentences.actorName(name: c["user"]?["name"]?.stringValue, email: c["user"]?["email"]?.stringValue)
                        == c["named"]?.stringValue)
            case "newItemOp":
                let op = PackSentences.newItemOp(
                    kind(), item: text("item"), name: c["itemName"]?.stringValue, count: count("count"), data: c["data"] ?? .null,
                    actor: actor)
                expectSame(c["op"], .object(op), name)
            case "newPointSetOp":
                var taken = 0
                let made = PackPoints.newPointSetOp(name: c["itemName"]?.stringValue, points: c["points"], actor: actor) {
                    taken += 1
                    return text("newId")
                }
                expectSame(c["made"]?["op"], made.map(JSONTree.object), name)
                #expect(taken == count("idsTaken"))
            case "createSummary":
                #expect(
                    PackSentences.createSummary(actor, kind(), name: text("itemName"), count: count("pointCount")) == summary, "\(name)")
            case "measuresCreateSummary": #expect(PackSentences.measuresCreateSummary(actor, name: text("itemName")) == summary)
            case "updateFromOriginalSummary": #expect(PackSentences.updateFromOriginalSummary(actor, name: text("itemName")) == summary)
            case "emptySetOp":
                expectSame(c["op"], .object(PackSentences.emptySetOp(text("uuid"), name: text("itemName"), actor: actor)), name)
            case "routesIntoSummary":
                #expect(PackSentences.routesIntoSummary(actor, record: c["recordName"]?.stringValue, set: text("setName")) == summary)
            case "linesIntoSummary":
                #expect(PackSentences.linesIntoSummary(actor, record: c["recordName"]?.stringValue, set: text("setName")) == summary)
            case "routesIntoSetOps":
                var taken = 0
                let into = PackRoutes.RouteSetChoice(
                    uuid: c["into"]?["uuid"]?.stringValue ?? "", name: c["into"]?["name"]?.stringValue ?? "", routeCount: 0)
                let ops = PackRoutes.routesIntoSetOps(
                    c["data"], record: c["recordName"]?.stringValue, into: into,
                    items: (c["items"]?.arrayValue ?? JSONArray()).map { PackFixtures.item($0) }, actor: actor
                ) { prefix in
                    taken += 1
                    return "\(prefix)-new-\(taken)"
                }
                expectSame(c["ops"], .array(ops.map(JSONTree.object)), name)
            case "packRouteSetsOf":
                let sets = PackRoutes.routeSets(of: (c["items"]?.arrayValue ?? JSONArray()).map { PackFixtures.item($0) })
                let expected = c["sets"]?.arrayValue?.map {
                    PackRoutes.RouteSetChoice(
                        uuid: $0["uuid"]?.stringValue ?? "", name: $0["name"]?.stringValue ?? "",
                        routeCount: Int($0["routeCount"]?.numberValue?.value ?? -1))
                }
                #expect(sets == expected, "\(name)")
            default: Issue.record("a helper this port does not know: \(helper)")
            }
        }
        #expect(played.count == 14)
    }
}

struct PackSharedFixtureTests {
    private func each(_ section: String, _ check: (JSONObject, String) throws -> Void) throws {
        let cases = try PackFixtures.cases("shared", section)
        #expect(!cases.isEmpty)
        for c in cases where !PackFixtures.webBug(c) { try check(c, "\(section): \(PackFixtures.name(c))") }
    }

    @Test func `each person's own fields are left out, and what is kept is saved in the library's form`() throws {
        try each("lz") { c, name in expectSame(c["shared"], PackLz.sharedLzData(c["data"]), name) }
        try each("routes") { c, name in expectSame(c["shared"], PackRoutes.sharedRouteData(c["data"]), name) }
        try each("routeSet") { c, name in expectSame(c["data"], .object(PackRoutes.routeSetData(c["routes"])), name) }
        try each("points") { c, name in expectSame(c["forPack"], .array(PackPoints.pointsForPack(c["points"])), name) }
        try each("libraryData") { c, name in expectSame(c["saved"], PackActions.libraryData(c["kind"]?.stringValue ?? "", c["data"]), name)
        }
        try each("myEditsName") { c, name in
            #expect(PackSentences.myEditsName(c["input"]!.stringValue!) == c["output"]?.stringValue, "\(name)")
        }
        for c in try PackFixtures.cases("shared", "myEditsName") where PackFixtures.webBug(c) {
            #expect(PackSentences.myEditsName(c["input"]!.stringValue!) == String(c["output"]!.stringValue!.dropLast()))
        }
    }

    @Test func `the shapes are the web's editors', and a shape read back is itself`() throws {
        try each("lzShape") { c, name in
            let item = PackFixtures.item(c["item"])
            expectSame(c["shape"], PackFixtures.lz.currentShape(PackFixtures.localId(item), item), name)
        }
        try each("routeShape") { c, name in
            let item = PackFixtures.item(c["item"])
            expectSame(c["shape"], RoutePackKind().currentShape(PackFixtures.localId(item), item), name)
        }
        for c in try PackFixtures.cases("shared", "lzShape") {
            var item = PackFixtures.item(c["item"])
            let shape = PackFixtures.lz.currentShape(PackFixtures.localId(item), item)
            item.data = shape
            expectSame(shape, PackFixtures.lz.currentShape(PackFixtures.localId(item), item), PackFixtures.name(c))
        }
        for c in try PackFixtures.cases("shared", "routeShape") {
            var item = PackFixtures.item(c["item"])
            let shape = RoutePackKind().currentShape(PackFixtures.localId(item), item)
            item.data = shape
            expectSame(shape, RoutePackKind().currentShape(PackFixtures.localId(item), item), PackFixtures.name(c))
        }
    }

    @Test func `an LZ keeps the fields a newer version wrote, where the web drops them, and its first change sends no null for them`()
        throws
    {
        let marked = try PackFixtures.cases("shared", "lzShape").filter(PackFixtures.webBug)
        #expect(marked.count == 1)
        for c in marked {
            let item = PackFixtures.item(c["item"])
            let kind = PackFixtures.lz
            let id = PackFixtures.localId(item)
            let shape = kind.currentShape(id, item)
            let unknown: [[String]] = [
                ["weather"], ["target", "elevationFt"], ["analysis", "futureAnalysis"], ["graphics", "futureGraphics"],
            ]
            func at(_ tree: JSONTree, _ path: [String]) -> JSONTree? { path.reduce(tree) { $0?[$1] } }
            for path in unknown {
                #expect(at(item.data, path) != nil)
                expectSame(at(item.data, path), at(shape, path), "\(path)")
            }
            var changed = kind.fromItem(id, item, own: nil)
            changed.flightData = changed.flightData.setting("callSign", .string("HAWK 7"))
            let sent = try #require(
                try PackEdit.composeEdit(
                    uuid: item.uuid, base: EditVersion(name: item.name, doc: shape),
                    mine: EditVersion(name: item.name, doc: kind.docOf(changed, carryFrom: item.data)), item: item,
                    shared: { kind.shared(item.data) }, current: { shape }, describe: kind.describe, actor: "Sam B."))
            let after = PackFixtures.applyAll("lz", item.data, sent.ops)
            for path in unknown { expectSame(at(item.data, path), at(after, path), "\(path) arrives as it was") }
        }
    }

    @Test func `a set holding what the web's shape loses keeps it, sends nothing on open, and sends a change whole`() throws {
        let marked = try PackFixtures.cases("shared", "routeShape").filter(PackFixtures.webBug)
        #expect(marked.count == 3)
        let kind = RoutePackKind()
        for c in marked {
            let name = PackFixtures.name(c)
            let item = PackFixtures.item(c["item"])
            let id = PackFixtures.localId(item)
            let opened = kind.fromItem(id, item, own: nil)
            let current = kind.currentShape(id, item)
            expectSame(current, kind.docOf(opened, carryFrom: item.data), "\(name): the document is the shape")
            func compose(_ mine: JSONTree) throws -> ComposedEdit? {
                try PackEdit.composeEdit(
                    uuid: item.uuid, base: EditVersion(name: item.name, doc: current), mine: EditVersion(name: item.name, doc: mine),
                    item: item, shared: { kind.shared(item.data) }, current: { current }, describe: kind.describe, actor: "Sam B.")
            }
            #expect(try compose(current) == nil, "\(name): nothing is sent on open")
            var mine = opened
            #expect(mine.routes.count == 1)
            mine.routes[0].points[0].lat = 34.71
            let sent = try #require(try compose(kind.docOf(mine, carryFrom: item.data)))
            let arrived = PackFixtures.applyAll("route", item.data, sent.ops)
            for key in item.data.objectValue!.keys where key != "routes" { expectSame(item.data[key], arrived[key], "\(name): \(key)") }
            #expect(arrived["routes"]?.arrayValue?.count == item.data["routes"]?.arrayValue?.count, "\(name)")
        }
    }
}

struct PackThreatsFixtureTests {
    private func cases(_ section: String) throws -> [JSONObject] { try PackFixtures.cases("threats", section) }

    @Test func `what everyone shares, how an item is read and written back, and which masks are kept`() throws {
        for c in try cases("sharedThreat") { expectSame(c["expected"], PackThreats.sharedThreat(c["value"]!), "shared", order: true) }
        for c in try cases("sharedData") {
            expectSame(c["expected"] ?? .null, PackThreats.sharedThreatData(c["value"]) ?? .null, "shared data", order: true)
        }
        for c in try cases("read") {
            let read = PackThreats.threatSetFromItem(c["data"], previous: c["previous"].flatMap { $0.isNull ? nil : $0 })
            expectSame(
                c["expected"],
                .object([
                    "threats": .array(read.threats.map(JSONTree.object)), "unreadable": .array(read.unreadable), "version": read.version,
                    "extras": .object(read.extras),
                ]), PackFixtures.name(c), order: true)
            expectSame(c["doc"], .object(PackThreats.threatSetDoc(read)), PackFixtures.name(c), order: true)
        }
        for c in try cases("masks") {
            let previous = c["previous"].flatMap { $0.isNull ? nil : JSONTree.object(["threats": .array([$0])]) }
            let read = PackThreats.threatSetFromItem(.object(["threats": .array([c["threat"]!])]), previous: previous).threats.first
            for (key, value) in c["expected"]!.objectValue! { expectSame(value, read?[key], "\(PackFixtures.name(c)): \(key)") }
        }
    }

    @Test func `the sentences, names and operation for a set of threats`() throws {
        for c in try cases("describe") {
            let set = c.has("setName") ? c["setName"]?.stringValue : "AIR DEFENCE"
            let actor = c.has("actor") ? c["actor"]?.stringValue : "Colin M."
            #expect(
                PackThreats.describeThreatChange(c["before"], c["after"], set, actor) == c["expected"]?.stringValue,
                "\(PackFixtures.name(c))")
        }
        for c in try cases("newItemName") {
            #expect(
                PackSentences.newItemName(.threatset, name: c["name"]?.stringValue, count: Int(c["count"]!.numberValue!.value))
                    == c["expected"]?.stringValue)
        }
        for c in try cases("createSummary") {
            #expect(
                PackSentences.createSummary(
                    c["actor"]?.stringValue, .threatset, name: c["name"]!.stringValue!, count: Int(c["count"]!.numberValue!.value))
                    == c["expected"]?.stringValue)
        }
        for c in try cases("newOp") {
            let input = c["input"]!
            let op = PackThreats.newThreatSetOp(
                name: input["name"]?.stringValue, threats: Array(input["threats"]!.arrayValue!), actor: input["actor"]?.stringValue,
                count: Int(input["count"]?.numberValue?.value ?? 0)
            ) { "fixed" }
            expectSame(c["expected"], .object(op), "op", order: true)
        }
    }
}
