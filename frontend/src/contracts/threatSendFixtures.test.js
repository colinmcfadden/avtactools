import { exportBody, exportFileName, exportGroups, threatCount } from "../feature/threats/threatExport";

// What the web asks the server for when threats are sent to ForeFlight, ATAK or Aero App (POST /api/threats-kmz): every
// open set in one file or the one chosen, hidden threats too, each threat as the server reads it (no id, mask or
// colour). An app that sends threats sends the same body for the same sets. What the server makes of each body is
// threats/kmz.json, which backend/tests/test_threat_kmz_fixture.py records from this file.

const { UPDATE, dumps, fixturePath, writeFixture } = require("./fixtureIO");
const fs = require("fs");

const NAME = "threats/send.json";
const GENERATED_BY = "frontend/src/contracts/threatSendFixtures.test.js (UPDATE_CONTRACTS=1)";

const band = (altFt, color, alpha, colorIndex, viewable = true) => ({ altFt, color, alpha, colorIndex, viewable });
const radar = (type, over = {}) => ({
  type, rangeNmi: type === 0 ? 5 : 2.5, antennaHeightFt: 20, aglNotMsl: true, showMask: true, showRangeRings: true,
  bands: [band(50, "#fbbf24", 0.32, 1), band(250, "#f97316", 0.28, 3), band(500, "#facc15", 0.24, 5, false)],
  ...over,
});
const threat = (over = {}) => ({
  id: "t-1", name: "SA-6", milstdId: "SHGPEWMAI------", lat: 34.5, lon: -84.25, information: "2 launchers", source: "SOF",
  showThreat: true, color: "#ef4444", visible: true, radars: [radar(0), radar(1)], ...over,
});

const SETS = [
  {
    id: "set-north", name: "NORTH <A&B>", threats: [
      threat(),
      // Hidden on the map, and with a mask kept beside it: the file holds it all the same, and the mask stays here.
      threat({ id: "t-2", name: "ZSU-23 & \"friends\"", lat: 34.52, visible: false, radars: [radar(1, { showRangeRings: false })], mask: { bounds: [], radars: [], for: {} } }),
    ],
  },
  { id: "set-empty", name: "EMPTY", threats: [] },
  { id: "set-south", name: "SÜD \u{1F600}", threats: [threat({ id: "t-3", name: "", lat: 34.4, information: "", radars: [radar(0, { showMask: false }), radar(1, { showMask: false, rangeNmi: 12.25 })] })] },
];

const CASES = [
  ["every open set as one KMZ", null, "threats", "kmz"],
  ["one set alone", "set-north", "NORTH <A&B>", "kmz"],
  ["one set as KML", "set-south", "SÜD \u{1F600}", "kml"],
  ["a set with no threats is nothing to send", "set-empty", "EMPTY", "kmz"],
];

const NAMES = [
  ["OP DK.msnx", "kmz"], ["OP DK.KMZ", "kmz"], ["OP DK.kml", "kmz"], ["OP DK.ths", "ths"], ["two.kmz.kmz", "kmz"], ["", "kmz"], ["   ", "kmz"],
  ['A\\B/C:D*E?F"G<H>I|J', "kml"], ["a///b", "kmz"], ["tab\there", "kmz"], [" padded ", "kmz"], ["..", "kmz"], ["a".repeat(120), "kmz"],
  ["straße", "kmz"], ["\u{1F600} one", "kmz"],
];

test("what the web sends for a threats file", () => {
  const document = {
    description:
      "What the web asks POST /api/threats-kmz for. `sets` are the open sets of threats, as the web holds them. Each of `cases` is `exportBody(exportGroups(sets, setId), " +
      "exportFileName(base, format), format)` (feature/threats/threatExport.js): every open set (`setId` null) or the one chosen, sets with no threats left out, hidden " +
      "threats in, each threat without its id, colour or terrain mask; `count` is how many threats go. `names` are the file names made from a set's name. What the " +
      "server answers to each body is threats/kmz.json.",
    generatedBy: GENERATED_BY,
    sets: SETS,
    cases: CASES.map(([name, setId, base, format]) => {
      const groups = exportGroups(SETS, setId);
      return { name, setId, base, format, count: threatCount(groups), body: exportBody(groups, exportFileName(base, format), format) };
    }),
    names: NAMES.map(([base, extension]) => ({ base, extension, fileName: exportFileName(base, extension) })),
  };
  const text = dumps(document);
  if (UPDATE) writeFixture(NAME, text);
  expect(fs.readFileSync(fixturePath(NAME), "utf8")).toBe(text);
});
