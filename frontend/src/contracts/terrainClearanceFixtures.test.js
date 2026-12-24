import {
  belowGround,
  belowGroundOf,
  exportedBelowGroundWords,
  needsGround,
  openedBelowGroundWords,
  raiseBelowGround,
  raisedAltitudeFt,
  raisedWords,
  raiseLabel,
  uncheckedWords,
} from "../feature/msnxImport/terrainClearance";

const fs = require("fs");
const { UPDATE, dumps, fixturePath, writeFixture } = require("./fixtureIO");

// The guard on an MSL altitude planned below the ground (terrainClearance.js): which named points are below the ground,
// what each is raised to, what the route then holds, and what is said. When to check is each client's; what is checked
// and the words are held here.

const NAME = "routes/clearance.json";
const GENERATED_BY = "frontend/src/contracts/terrainClearanceFixtures.test.js (UPDATE_CONTRACTS=1)";
const saved = (value) => JSON.parse(JSON.stringify(value));

const named = (id, name, ptType = "turn", extra = {}) => ({ id, lat: 34.6, lon: -84.4, kind: "amps", ptType, name, ...extra });
const shaping = (id) => ({ id, lat: 34.61, lon: -84.41, kind: "shaping" });
const POINTS = [named("p1", ".SP", "ip"), named("p2", ".CP1"), shaping("s1"), named("p3", ".CP2"), named("p4", ".RP", "ip"), named("p5", ".TGT", "target")];
const AGL = { value: 50, ref: "agl" };
const msl = (value) => ({ altitude: { value, ref: "msl" } });
const route = ({ points = POINTS, altitude = AGL, perPoint = {}, elevations = {} } = {}) => ({
  id: "sketch-1",
  name: "ROUTE 1",
  color: "#FF453A",
  points,
  plan: { airspeed: { value: 100, type: "true" }, altitude, wind: { dirTrue: 0, speedKts: 0 }, tempC: 15, date: "", perPoint },
  elevations,
});

const check = (label, input, ids = null) => {
  const { route: next, raised } = raiseBelowGround(input, ids);
  return {
    label,
    route: saved(input),
    ids,
    expected: {
      belowGround: saved(belowGround(input, ids)),
      needsGround: needsGround(input, ids),
      // Each raised point's whole entry after, and the route-wide altitude after (which is never changed).
      raisedPerPoint: saved(Object.fromEntries(raised.map((p) => [p.id, next.plan.perPoint[p.id]]))),
      altitude: saved(next.plan.altitude),
      unchanged: next === input,
      words: raised.length > 0 ? raisedWords(raised) : null,
    },
  };
};

const GROUNDS = [0, 1, 1234, 1240, 1233.6, 1239.9, 1240.1, 99.5, -100, -105, -282, 10000, 14505];

const FOUND_ONE = [{ id: "p2", name: ".CP1", altitudeFt: 1200, groundFt: 1234, raisedFt: 1340 }];
const FOUND_ROUTES = [
  { route: "ROUTE 1", id: "p2", name: ".CP1", altitudeFt: 1200, groundFt: 1234, raisedFt: 1340 },
  { route: "ROUTE 1", id: "p5", name: ".TGT", altitudeFt: 980.4, groundFt: 1012.7, raisedFt: 1120 },
  { route: "ROUTE 2", id: "q1", name: "start point", altitudeFt: -20, groundFt: 15, raisedFt: 120 },
];

const words = (label, found) => ({
  label,
  found,
  expected: {
    raised: raisedWords(found),
    opened: openedBelowGroundWords(found),
    raiseLabel: raiseLabel(found),
    exported: exportedBelowGroundWords(found),
  },
});

const clearanceFixture = () => ({
  generatedBy: GENERATED_BY,
  raisedAltitude: GROUNDS.map((groundFt) => ({ groundFt, raisedFt: raisedAltitudeFt(groundFt) })),
  check: [
    check("an own MSL altitude below the ground is raised to 100 ft above it, up to the next 10 ft", route({ perPoint: { p2: msl(1200) }, elevations: { p2: 1234 } })),
    check("one at the ground is left as it is", route({ perPoint: { p2: msl(1234) }, elevations: { p2: 1234 } })),
    check("one a foot above the ground is left as it is", route({ perPoint: { p2: msl(1235) }, elevations: { p2: 1234 } })),
    check("an AGL altitude is never checked", route({ perPoint: { p2: { altitude: { value: -40, ref: "agl" } } }, elevations: { p2: 1234 } })),
    check(
      "a point taking the route-wide MSL altitude is given its own, and the route-wide altitude stays",
      route({ altitude: { value: 1500, ref: "msl" }, elevations: { p1: 900, p2: 1600, p3: 1400, p4: 1700, p5: 1550 } }),
    ),
    check(
      "the point's other values stay as they were",
      route({ perPoint: { p2: { altitude: { value: 1000, ref: "msl" }, airspeed: { value: 90, type: "indicated" }, wind: { dirTrue: 270, speedKts: 15 }, clock: "12:30:00" } }, elevations: { p2: 1100 } }),
    ),
    check(
      "a charted elevation is the ground before the one fetched",
      route({ points: POINTS.map((p) => (p.id === "p3" ? { ...p, chartElevationFt: 2000 } : p)), perPoint: { p3: msl(1800) }, elevations: { p3: 1500 } }),
    ),
    check(
      "a charted elevation below the altitude clears it, whatever was fetched",
      route({ points: POINTS.map((p) => (p.id === "p3" ? { ...p, chartElevationFt: 1700 } : p)), perPoint: { p3: msl(1800) }, elevations: { p3: 1900 } }),
    ),
    check("a point whose ground is not known is not below it, but needs its ground", route({ perPoint: { p2: msl(1200) } })),
    check("AGL altitudes need no ground", route()),
    check("an MSL route-wide altitude needs the ground of every point it is in force at", route({ altitude: { value: 1500, ref: "msl" }, perPoint: { p2: { altitude: AGL } }, elevations: { p1: 900 } })),
    check("only the points asked about are looked at", route({ perPoint: { p2: msl(1200), p3: msl(1300) }, elevations: { p2: 1234, p3: 1400 } }), ["p3"]),
    check("a point asked about that is fine changes nothing", route({ perPoint: { p2: msl(1200), p3: msl(1500) }, elevations: { p2: 1234, p3: 1400 } }), ["p3"]),
    check("ground still to come for a point asked about", route({ perPoint: { p2: msl(1200), p3: msl(1500) }, elevations: { p3: 1400 } }), ["p2"]),
    check("a shaping point is never checked", route({ perPoint: { s1: msl(100) }, elevations: { s1: 3000 } })),
    check("a point with no id is never checked", route({ points: [named("p1", ".SP", "ip"), { ...named(undefined, ".X"), id: undefined }, named("p5", ".TGT", "target")], altitude: { value: 100, ref: "msl" }, elevations: { p1: 50, p5: 60 } })),
    check("below sea level", route({ perPoint: { p4: msl(-400) }, elevations: { p4: -282 } })),
    check("a ground with a fraction", route({ perPoint: { p4: msl(1233.5) }, elevations: { p4: 1233.6 } })),
    check(
      "a mission pack's nulls are none",
      route({ perPoint: { p2: null, p3: msl(500) }, elevations: { p2: null, p3: 800 } }),
    ),
    check(
      "a point with no name is called as the route's plan calls it",
      route({ points: [named("p1", "", "ip"), named("p2", ".CP1"), named("p3", "")], altitude: { value: 100, ref: "msl" }, elevations: { p1: 300, p2: 50, p3: 450 } }),
    ),
    check("several points at once", route({ perPoint: { p1: msl(700), p3: msl(1400), p5: msl(1200) }, elevations: { p1: 750, p2: 900, p3: 1500, p4: 1600, p5: 1288 } })),
  ],
  words: [
    words("one point", FOUND_ONE),
    words("one point with no name starts the sentence with a capital", [{ id: "p1", name: "start point", altitudeFt: 0, groundFt: 12.2, raisedFt: 120 }]),
    words("points of several routes, named with their routes", FOUND_ROUTES),
  ],
  // A mission or a set's routes at once (an export, a mission opened): a point is named with its route only among several.
  routes: [
    { label: "one route", routes: [route({ perPoint: { p2: msl(1200) }, elevations: { p2: 1234 } })] },
    {
      label: "two routes",
      routes: [
        route({ perPoint: { p2: msl(1200) }, elevations: { p2: 1234 } }),
        { ...route({ altitude: { value: 900, ref: "msl" }, elevations: { p1: 950, p5: 400 } }), id: "sketch-2", name: "ROUTE 2" },
      ],
    },
  ].map(({ label, routes }) => ({ label, routes: saved(routes), expected: saved(belowGroundOf(routes)) })),
  unchecked: [".CP1", "point 3"].map((name) => ({ name, expected: uncheckedWords(name) })),
});

describe("MSL altitudes below the ground", () => {
  it("are what the fixture says (and the committed fixture is current)", () => {
    const text = dumps(clearanceFixture());
    if (UPDATE) {
      writeFixture(NAME, text);
      return;
    }
    const file = fixturePath(NAME);
    if (!fs.existsSync(file)) throw new Error(`${NAME} is missing; run with UPDATE_CONTRACTS=1 to create it`);
    expect(JSON.parse(fs.readFileSync(file, "utf8"))).toEqual(JSON.parse(text));
    expect(fs.readFileSync(file, "utf8")).toBe(text);
  });

  it("raise to 100 ft above the ground, up to the next 10 ft", () => {
    expect(raisedAltitudeFt(1234)).toBe(1340);
    expect(raisedAltitudeFt(1240)).toBe(1340);
    expect(raisedAltitudeFt(1240.1)).toBe(1350);
    expect(Object.is(raisedAltitudeFt(-105), 0)).toBe(true); // never -0 in a plan
    expect(raisedAltitudeFt(-282)).toBe(-180);
  });

  it("hold the cases they claim to", () => {
    const f = clearanceFixture();
    const by = (start) => f.check.find((c) => c.label.startsWith(start)).expected;
    expect(by("an own MSL altitude").raisedPerPoint).toEqual({ p2: { altitude: { value: 1340, ref: "msl" } } });
    expect(by("one at the ground").unchanged).toBe(true);
    expect(by("a point taking the route-wide").raisedPerPoint).toEqual({
      p2: { altitude: { value: 1700, ref: "msl" } },
      p4: { altitude: { value: 1800, ref: "msl" } },
      p5: { altitude: { value: 1650, ref: "msl" } },
    });
    expect(by("a point taking the route-wide").altitude).toEqual({ value: 1500, ref: "msl" });
    expect(by("a point whose ground is not known")).toMatchObject({ belowGround: [], needsGround: true, unchanged: true });
    expect(by("AGL altitudes need no ground").needsGround).toBe(false);
    expect(by("only the points asked about").belowGround.map((p) => p.id)).toEqual(["p3"]);
    expect(by("ground still to come").needsGround).toBe(true);
    expect(by("a shaping point").unchanged).toBe(true);
    expect(by("a point with no name").belowGround.map((p) => p.name)).toEqual(["start point", "point 3"]);
  });
});
