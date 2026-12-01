import { combineRoutes, routesMeet, whyNotCombined } from "../feature/msnxImport/routeSetOps";
import { defaultRoutePlan } from "../feature/msnxImport/routeCalc";

const fs = require("fs");
const { UPDATE, dumps, fixturePath, writeFixture } = require("./fixtureIO");

// Two routes of a set joined into one (the web's `combineRoutes`), over the cases that are fragile: the second beginning on the first's
// last point (to about a metre) or not, the clock one point keeps, the altitude, speed and wind the second's legs were planned at, and
// points the two share by id. New ids are a counter (n1, n2, ...), so nothing here depends on a random id. The native apps are held to
// every case.

const NAME = "routes/combine.json";
const saved = (value) => JSON.parse(JSON.stringify(value));

const amps = (id, lat, lon, name, ptType = "turn", role = "waypoint") => ({ id, lat, lon, ele: null, role, kind: "amps", ptType, name });
const shaping = (id, lat, lon) => ({ id, lat, lon, ele: null, role: "waypoint", kind: "shaping", ptType: null, name: "" });
const plan = (extra = {}) => ({ ...defaultRoutePlan(), ...extra });

const A = {
  id: "sketch-a",
  name: "ROUTE 3",
  color: "#FFD60A",
  visible: true,
  elevations: { a1: 1200, a3: 1500 },
  plan: plan({ date: "2026-12-01", tempC: 10, perPoint: { a3: { altitude: { value: 500, ref: "AGL" } } } }),
  points: [amps("a1", 34.5, -84.5, ".TGT", "target", "start"), shaping("a2", 34.55, -84.45), amps("a3", 34.6, -84.4, ".RP", "ip"), amps("a4", 34.65, -84.35, ".TGT", "target")],
};
const B = {
  id: "sketch-b",
  name: "ROUTE 4",
  color: "#BF5AF2",
  visible: false,
  elevations: { b1: 1800, b2: 1900, b3: 2000 },
  plan: plan({ date: "2026-12-02", tempC: 20, perPoint: { b3: { wind: { dirTrue: 270, speedKts: 12 } } } }),
  points: [amps("b1", 34.7, -84.3, ".TGT", "target", "start"), amps("b2", 34.75, -84.25, ".SP", "ip"), shaping("b3x", 34.78, -84.22), amps("b3", 34.8, -84.2, ".LZ", "target")],
};
const startingAt = (route, lat, lon) => ({ ...route, points: [{ ...route.points[0], lat, lon }, ...route.points.slice(1)] });
const onto = startingAt(B, 34.65, -84.35);
const slow = { ...B, plan: plan({ airspeed: { value: 80, type: "IAS" }, altitude: { value: 300, ref: "AGL" }, perPoint: { b3: { airspeed: { value: 60, type: "IAS" } } } }) };
const firstClocked = (pointId) => ({ ...A, plan: plan({ date: "2026-12-01", perPoint: { [pointId]: { clock: "09:00:00" } } }) });
const twin = { ...A, id: "sketch-twin", name: "TWIN", elevations: { a1: 1111, a4: 4444 }, plan: plan({ perPoint: { a3: { clock: "12:00:00" } } }) };

const CASES = [
  ["two routes apart", A, B],
  ["the other way round", B, A],
  ["the second begins on the first's last point", A, onto],
  ["the same place to about a metre", A, startingAt(B, 34.650005, -84.350005)],
  ["two clicks near each other are two points", A, startingAt(B, 34.6502, -84.35)],
  ["the second's clock at the shared point goes to it", A, { ...onto, plan: plan({ perPoint: { b1: { clock: "10:00:00" } } }) }],
  ["the first's own clock stands", firstClocked("a1"), { ...onto, plan: plan({ perPoint: { b1: { clock: "10:00:00" } } }) }],
  ["the second's legs keep the values they were planned at", A, slow],
  ["nothing is written where both fly the same", A, { ...B, plan: plan() }],
  ["the second's clock is kept when the first has none", A, { ...B, plan: plan({ perPoint: { b2: { clock: "11:30:00" } } }) }],
  ["the second's clock is dropped when the first has one", firstClocked("a3"), { ...B, plan: plan({ perPoint: { b2: { clock: "11:30:00" } } }) }],
  ["points shared by id get new ones", { ...A, points: A.points.slice(0, 3) }, twin],
  ["the same route twice", A, { ...A, id: "sketch-again" }],
  ["a first with no points", { ...A, points: [], elevations: {}, plan: plan() }, slow],
  ["a second with no points", A, { ...B, points: [] }],
  ["a route that only bends at the join", A, { ...onto, points: [onto.points[0], shaping("s1", 34.66, -84.34), amps("s2", 34.67, -84.33, ".CP")] }],
];

const fixture = () => ({
  generatedBy: "frontend/src/contracts/routeSetOpsFixtures.test.js (UPDATE_CONTRACTS=1)",
  description:
    "combineRoutes(first, second, newPointId): the second route's points after the first's, the one route being the first grown longer. meet is "
    + "routesMeet(first, second): the second's first point within 1e-5 degrees of latitude and of longitude of the first's last, which is then one point, the first's. "
    + "newPointId gives n1, n2, ... in the order asked. why is whyNotCombined(first, second).",
  combine: CASES.map(([label, first, second]) => {
    let n = 0;
    const result = combineRoutes(saved(first), saved(second), () => `n${(n += 1)}`);
    return { label, first: saved(first), second: saved(second), meet: routesMeet(first, second), result: saved(result) };
  }),
  why: [
    { label: "two routes", first: "sketch-a", second: "sketch-b", why: whyNotCombined(A, B) },
    { label: "itself", first: "sketch-a", second: "sketch-a", why: whyNotCombined(A, A) },
    { label: "no second", first: "sketch-a", second: null, why: whyNotCombined(A, null) },
    { label: "no first", first: null, second: "sketch-b", why: whyNotCombined(undefined, B) },
  ],
});

describe("the fixture of routes combined", () => {
  it(NAME, () => {
    const text = dumps(fixture());
    if (UPDATE) {
      writeFixture(NAME, text);
      return;
    }
    expect(fs.readFileSync(fixturePath(NAME), "utf8")).toBe(text);
  });
});
