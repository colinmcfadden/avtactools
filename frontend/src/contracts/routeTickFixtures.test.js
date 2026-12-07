import {
  clockSeconds,
  clockText,
  elapsedText,
  LABEL_GAP_PX,
  routeTicks,
  stepsFor,
  TICK_GAP_PX,
  TICK_INTERVALS,
  tickSteps,
} from "../feature/routeTicks/routeTicks";

const fs = require("fs");
const { UPDATE, dumps, fixturePath, writeFixture } = require("./fixtureIO");

// Tick marks along a route at a time interval (routeTicks.js), as the web works them out, for Android and the brief's strip
// charts to follow. Places and bearings are written to a billionth and seconds to a millionth, so an ARM build of V8 and an
// x86 one (AGENTS.md §11) write the same file; counts and labels are whole numbers and text.

const NAME = "routes/ticks.json";
const round = (value, digits) => (typeof value === "number" && Number.isFinite(value) ? Number(value.toFixed(digits)) + 0 : value);

const point = (id, lat, lon, extra = {}) => ({ id, lat, lon, kind: "amps", ptType: "turn", name: `.${id}`, ...extra });
const PLAN = { airspeed: { value: 100, type: "true" }, wind: { dirTrue: 0, speedKts: 0 } };
const route = (id, points, plan = PLAN, extra = {}) => ({ id, name: id.toUpperCase(), color: "#ff0000", points, plan, ...extra });
const clockAt = (pointId, clock, extra = {}) => ({ ...PLAN, ...extra, perPoint: { [pointId]: { clock } } });

// North to CP1, then east to the target: 6 nm and 4.9 nm at 100 kt.
const NORTH_EAST = [point("SP", 34.5, -84.5, { ptType: "ip", name: ".SP" }), point("CP1", 34.6, -84.5), point("TGT", 34.6, -84.4, { ptType: "target", name: ".TGT" })];

const CASES = {
  noClock: { interval: 30, routes: [route("plain", NORTH_EAST)] },
  clockAtTheSp: { interval: 30, routes: [route("clocked", NORTH_EAST, clockAt("SP", "14:31:47"))] },
  hoursAndMinutesOnly: { interval: 60, routes: [route("short-clock", NORTH_EAST, clockAt("SP", "14:31", { date: "2026-12-06" }))] },
  totAtTheTarget: { interval: 60, routes: [route("tot", NORTH_EAST, clockAt("TGT", "15:00:00"))] },
  pastMidnight: { interval: 30, routes: [route("midnight", NORTH_EAST, clockAt("SP", "23:58:50"))] },
  aDateThePlannerCannotRead: { interval: 30, routes: [route("bad-date", NORTH_EAST, clockAt("SP", "14:31:47", { date: "2026-13-45" }))] },
  aClockThePlannerCannotRead: { interval: 30, routes: [route("bad-clock", NORTH_EAST, clockAt("SP", "1431"))] },
  // Bent by a shaping point: the time follows the line as drawn.
  shaped: {
    interval: 15,
    routes: [route("bent", [NORTH_EAST[0], { id: "s1", lat: 34.55, lon: -84.45, kind: "shaping" }, ...NORTH_EAST.slice(1)])],
  },
  // A wind on the nose of the first leg and the target's leg flown at 60 kt: ticks close up on both.
  windAndOwnSpeeds: {
    interval: 30,
    routes: [route("windy", NORTH_EAST, {
      airspeed: { value: 90, type: "true" },
      wind: { dirTrue: 0, speedKts: 20 },
      perPoint: { TGT: { airspeed: { value: 60, type: "true" } } },
    })],
  },
  indicatedAirspeed: {
    interval: 60,
    routes: [route("ias", NORTH_EAST, { airspeed: { value: 100, type: "indicated" }, altitude: { value: 3000, ref: "msl" }, tempC: 25 })],
  },
  // The target's leg into a wind its airspeed cannot fly: no ticks past CP1.
  aLegWithNoTime: {
    interval: 30,
    routes: [route("blown", NORTH_EAST, { ...PLAN, perPoint: { TGT: { wind: { dirTrue: 90, speedKts: 150 } } } })],
  },
  // A degree north, and a degree north-east: straight on the screen, at their share of the way.
  longLegs: {
    interval: 300,
    routes: [
      route("north", [point("A", 34, -84.5), point("B", 35, -84.5)]),
      route("slant", [point("A", 34, -85), point("B", 35, -84)]),
    ],
  },
  twoRoutes: { interval: 120, routes: [route("one", NORTH_EAST), route("two", NORTH_EAST.map((p) => ({ ...p, lon: p.lon + 0.2 })), clockAt("CP1", "08:00:00"))] },
  anIntervalNotOffered: { interval: 45, routes: [route("odd", NORTH_EAST)] },
  hidden: { interval: 30, routes: [route("hidden", NORTH_EAST, PLAN, { visible: false })] },
  oneNamedPoint: { interval: 30, routes: [route("one-point", [NORTH_EAST[0], { id: "s", lat: 34.6, lon: -84.5, kind: "shaping" }])] },
  noLength: { interval: 30, routes: [route("still", [NORTH_EAST[0], { ...NORTH_EAST[0], id: "B" }])] },
  aPointThatIsNoPlace: { interval: 30, routes: [route("bad", [NORTH_EAST[0], { ...NORTH_EAST[1], lat: "34.6" }])] },
};

// Zooms (Leaflet's) at which each case's steps are written: right out, far, the planning zooms, close.
const ZOOMS = [null, 0, 6, 8, 10, 11, 12, 13, 16];

const shownTick = (tick) => ({
  key: tick.key,
  routeId: tick.routeId,
  lat: round(tick.lat, 9),
  lon: round(tick.lon, 9),
  bearing: round(tick.bearing, 9),
  seconds: round(tick.seconds, 6),
  count: tick.count,
  clock: tick.clock,
  label: tick.label,
});

const tickCase = (name, { interval, routes }) => {
  const ticks = routeTicks(routes, interval);
  return {
    name,
    interval,
    routes,
    ticks: ticks.map(shownTick),
    steps: ZOOMS.map((zoom) => ({ zoom, routes: Object.fromEntries(tickSteps(ticks, zoom ?? Number.NaN, interval)) })),
  };
};

const fixture = () => ({
  generatedBy: "frontend/src/contracts/routeTickFixtures.test.js (UPDATE_CONTRACTS=1)",
  description:
    "cases: the ticks along each route shown (routeTicks) for an interval in seconds (one of intervals, else 30): key (route id and count), routeId, its place "
    + "(lat, lon) on the line as the map draws it (straight on the screen between two points, at the share of the way its time gives), bearing (that stretch on "
    + "the screen, degrees clockwise from north), seconds since the first point, count (a whole multiple of the interval: seconds of the day on the route's clock, "
    + "past a day or below 0 across midnight, where it has one; else seconds since the first point), clock (whether count is the clock's) and label. steps: for "
    + `each Leaflet zoom (null: not a number), each route's { tick, label } (tickSteps): the finest of stepsFor(interval) at which no two of its ticks on that step are `
    + `closer than ${TICK_GAP_PX} px on the screen (Web Mercator, 256 px tiles), and no two labelled ones closer than ${LABEL_GAP_PX} px, at or above the tick's; `
    + "the coarsest where none is. A tick is drawn where its count is a multiple of tick, labelled where of label. texts: clockText(seconds of the day), "
    + "elapsedText(seconds), clockSeconds(text, null for none). stepsFor: the steps of each interval offered.",
  intervals: TICK_INTERVALS,
  tickGapPx: TICK_GAP_PX,
  labelGapPx: LABEL_GAP_PX,
  cases: Object.entries(CASES).map(([name, c]) => tickCase(name, c)),
  stepsFor: TICK_INTERVALS.map((interval) => ({ interval, steps: stepsFor(interval) })),
  texts: {
    clockText: [0, 59.4, 59.5, 52320, 86399, 86400, 90061, -30].map((seconds) => ({ seconds, text: clockText(seconds) })),
    elapsedText: [0, 30, 59.5, 330, 3599, 3600, 3720, -5].map((seconds) => ({ seconds, text: elapsedText(seconds) })),
    clockSeconds: ["14:32", "14:32:30", " 7:05:09 ", "24:00", "99:99:99", "14:32:3", "1432", "", 1432, null].map((text) => ({
      text,
      seconds: clockSeconds(text),
    })),
  },
});

describe("the route tick fixture", () => {
  it(NAME, () => {
    const text = dumps(fixture());
    if (UPDATE) {
      writeFixture(NAME, text);
      return;
    }
    expect(fs.readFileSync(fixturePath(NAME), "utf8")).toBe(text);
  });
});
