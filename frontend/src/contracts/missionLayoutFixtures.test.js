import { MISSION_PAPERS, MISSION_SCALES, OVERLAP_CM, missionGeometry, missionPdfBody } from "../feature/missionPdf/missionPdf";
import { defaultRoutePlan } from "../feature/msnxImport/routeCalc";
import { RADAR_TYPES, defaultRadar } from "../feature/threats/threatModel";
import { UPDATE, writeFixture } from "./fixtureIO";
import { readFixture } from "./readFixture";

// contracts/fixtures/brief/mission-layouts.json: the Export menu's mission PDF, by paper: the page (landscape) and the map's box on it,
// in inches, and the most pages at a set scale printed at once; the scales offered and how far pages overlap. The web lays the pages
// out by it (feature/missionPdf's MISSION_PAPERS) and the server draws each page to the same box (backend/brief/mission.py's PAPERS,
// held to this file by tests/test_mission_pdf.py), so a page's scale holds on paper. Regenerate with
//   cd frontend && UPDATE_CONTRACTS=1 npx vitest run src/contracts/missionLayout
// and change the server's table to match.

const FIXTURE = "brief/mission-layouts.json";

// contracts/fixtures/brief/mission-body.json: one request the web makes of POST /api/mission/pdf, from a small mission in north Georgia
// (two routes, a FLOT, a phase line, a threat, an LZ/PZ and two local points), Letter at 1:50,000 on the topographic map. The server
// prints it in tests/test_mission_pdf.py, so a field renamed on either side fails there. Its grids are compared here by what they hold,
// not point by point: the map's grid samples its curves to a tolerance, which a platform's maths can move by a point.
const BODY = "brief/mission-body.json";

const point = (id, name, lat, lon, ptType = "turn") => ({ id, name, lat, lon, kind: "amps", ptType });
const ROUTES = [
  {
    id: "r1", setId: "s1", name: "ALPHA", color: "#3b82f6",
    points: [point("p1", "SP", 34.62, -84.75, "ip"), { id: "p2", lat: 34.63, lon: -84.7, kind: "shaping" }, point("p3", "CP1", 34.66, -84.62),
      point("p4", "CP2", 34.7, -84.52), point("p5", "TGT", 34.7, -84.43, "target")],
    plan: { ...defaultRoutePlan(), airspeed: { value: 100, type: "true" }, altitude: { value: 500, ref: "agl" }, perPoint: { p1: { clock: "05:30:00" } } },
    elevations: { p1: 1200, p3: 1500, p4: 1800, p5: 1650 },
  },
  {
    id: "r2", setId: "s1", name: "BRAVO", color: "#f97316",
    points: [point("q1", "TGT", 34.7, -84.43, "target"), point("q2", "CP5", 34.64, -84.48), point("q3", "RP", 34.58, -84.58, "ip")],
    plan: { ...defaultRoutePlan(), airspeed: { value: 110, type: "indicated" }, altitude: { value: 2500, ref: "msl" } },
  },
];
const THREATS = [{
  id: "t1", name: "SA-8", lat: 34.75, lon: -84.5, color: "#ef4444", visible: true, information: "Mobile", source: "SOF",
  radars: [{ ...defaultRadar(RADAR_TYPES.detection), rangeNmi: 8 }, { ...defaultRadar(RADAR_TYPES.engagement), rangeNmi: 4 }],
}];
const LZS = [{
  id: "d1", name: "LZ HAWK", target: { lat: 34.7002, lon: -84.4302 }, flightData: { landing_hdg: "090" }, graphics: {},
  analysis: { detectedLZ: [[34.7015, -84.432], [34.7015, -84.4285], [34.699, -84.4285], [34.699, -84.432]], gridElevation: "1650" },
}];
const body = () => {
  const geometry = missionGeometry({
    routes: ROUTES,
    flots: [{ id: "f1", points: [{ lat: 34.8, lon: -84.7 }, { lat: 34.79, lon: -84.55 }, { lat: 34.82, lon: -84.4 }] }],
    phaseLines: [{ id: "pl1", name: "RED", points: [{ lat: 34.6, lon: -84.55 }, { lat: 34.78, lon: -84.56 }] }],
    threats: THREATS,
    lzs: LZS,
    pointSets: [{ id: "ps1", color: "#22c55e", points: [{ name: "WELL", lat: 34.68, lon: -84.6 }, { name: "TOWER", lat: 34.65, lon: -84.52 }] }],
  });
  return missionPdfBody({ name: "OP DK", paper: "letter", scale: 50000, map: "topo", geometry, routes: ROUTES, threats: THREATS, lzs: LZS });
};

/** The body with its numbers to 0.1 m and each grid as what it holds: its spacing, squares, and its lines' kinds and digits. */
const shape = (value, key) => {
  if (typeof value === "number") return Math.round(value * 1e5) / 1e5;
  if (key === "grid" && value) {
    const lines = value.lines.map((l) => `${l.kind}:${l.axis}:${l.text}`).sort();
    return { spacing: value.spacing, squares: value.squares, lines };
  }
  if (Array.isArray(value)) return value.map((v) => shape(v));
  if (value && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, shape(v, k)]));
  return value;
};

const document_ = () => ({
  generatedBy: "frontend/src/contracts/missionLayoutFixtures.test.js (UPDATE_CONTRACTS=1)",
  papers: Object.fromEntries(Object.entries(MISSION_PAPERS).map(([id, { title, ...paper }]) => [id, paper])),
  scales: MISSION_SCALES,
  overlapCm: OVERLAP_CM,
});

describe("brief/mission-layouts.json", () => {
  if (UPDATE) {
    it("writes the fixture", () => {
      writeFixture(FIXTURE, `${JSON.stringify(document_(), null, 2)}\n`);
      writeFixture(BODY, `${JSON.stringify(body())}\n`);
    });
    return;
  }

  it("and the request the web makes for a small mission", () => {
    expect(shape(readFixture(BODY))).toEqual(shape(JSON.parse(JSON.stringify(body()))));
  });

  it("is the web's table of papers", () => {
    expect(readFixture(FIXTURE)).toEqual(JSON.parse(JSON.stringify(document_())));
  });

  it("leaves each page's margins and the column beside the map", () => {
    Object.values(MISSION_PAPERS).forEach((paper) => {
      expect(paper.mapWidth).toBeCloseTo(paper.width - 1 - 2.15, 6);
      expect(paper.mapHeight).toBeCloseTo(paper.height - 1.24 - 0.12, 6);
    });
  });
});
