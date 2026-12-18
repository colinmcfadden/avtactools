import CoreJS
import CoreModel
import Testing

@testable import CoreDocuments

@Suite struct LzCardFormTests {
    private func analysed(_ name: String) throws -> Diagram {
        var d = DiagramNormalizer.normalize(
            try JSONTree.parse(
                """
                {"id":"a","name":"\(name)","status":"analyzed","target":{"lat":34.54568,"lon":-84.12346,"mgrs":"16S GC 28864 55349"},
                 "flightData":{"landing_hdg":"270","takeoff_hdg":"090"},
                 "analysis":{"gridElevation":"1450","latLong":"34° 32' 44\\" N","detectedLZ":[[34.5,-84.1],[34.6,-84.1],[34.6,-84.2]]},
                 "graphics":{"goArounds":[{"id":"g","direction":"right"}]}}
                """))
        d.name = name
        return d
    }

    @Test func itIsFilledFromTheLz() throws {
        let form = LzCardForm(try analysed("PZ OAK GROVE"), named: true)
        #expect(form.label == "PZ")
        #expect(form.name == "OAK GROVE")
        #expect(form.mgrs == "16S GC 28864 55349")
        #expect(form.latLong == "34° 32' 44\" N")
        #expect(form.elevation == "1450' MSL")
        #expect(form.landDir == "270")
        #expect(form.takeoffDir == "090")
        #expect(form.goAround == "RIGHT")
        #expect(LzCardForm(try analysed("LZ/PZ 1"), named: false).name.isEmpty)
    }

    @Test func itSendsWhatTheServersRouteReads() throws {
        var form = LzCardForm(try analysed("HAWK"), named: true)
        form.spacing = "TIGHT"
        let sent = Dictionary(uniqueKeysWithValues: form.fields)
        #expect(sent.count == 19)
        #expect(sent["lz_name"] == "HAWK")
        #expect(sent["spacing"] == "TIGHT")
        #expect(form.landing == "STAG RIGHT/TIGHT")
        #expect(form.weapons == "STOWED/HOLD")
        form.spacing = "N/A"
        form.weaponsControl = "NONE"
        #expect(form.takeoff == "STAG RIGHT")
        #expect(form.weapons == "STOWED")
        // Every choice a form starts on is among its choices.
        #expect(LzCardForm.doors.contains { $0.value == LzCardForm().door })
        #expect(LzCardForm.formations.contains { $0.value == LzCardForm().landingFormation })
    }

    @Test func aNotamGoesInAndComesOutOfTheRemarks() {
        var form = LzCardForm()
        form.remarks = "WIRES N"
        form.toggle(notam: "A1 TOWER")
        form.toggle(notam: "B2 CRANE")
        #expect(form.remarks == "WIRES N\n\nA1 TOWER\n\nB2 CRANE")
        form.toggle(notam: "A1 TOWER")
        #expect(form.remarks == "WIRES N\n\nB2 CRANE")
        #expect(form.notams == ["B2 CRANE"])
    }

    @Test func theFilesNameIsPlain() {
        var form = LzCardForm()
        form.name = "../HAWK 2"
        #expect(form.fileName("Card.xlsx") == "LZ____HAWK_2_Card.xlsx")
        form.name = ""
        #expect(form.fileName("Card.pdf") == "LZ_CARD_Card.pdf")
    }

    @Test func namesAreBirdsForAnLzAndTreesForAPz() {
        #expect(LzCardNames.birds.count == 114)
        #expect(LzCardNames.trees.count == 100)
        #expect(LzCardNames.suggestions("LZ", "ha").first == "HARRIER")
        #expect(LzCardNames.suggestions("PZ", "").first == "ACACIA")
    }
}
