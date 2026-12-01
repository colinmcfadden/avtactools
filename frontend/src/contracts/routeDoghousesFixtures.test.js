import { courseText, legTime, MIN_EXPORT_SCALE, roofName, routeDoghouses, scaleAt, sideOffset } from "../feature/routeDoghouses/routeDoghouses";

const fs = require("fs");
const { UPDATE, dumps, fixturePath, writeFixture } = require("./fixtureIO");

// A doghouse on each leg of a route (the web's `routeDoghouses`), what it says, where it stands and how large it is drawn. Places are
// written to a billionth of a degree and lengths to a billionth of a zoom-0 pixel, so the sine of an ARM build of V8 and an x86 one
// (AGENTS.md §11) write the same file.

const NAME = "routes/doghouses.json";
const round = (value, digits) => Number(value.toFixed(digits));
const saved = (value) => JSON.parse(JSON.stringify(value));

const point = (id, lat, lon, extra = {}) => ({ id, lat, lon, kind: "amps", ptType: "turn", name: `.${id}`, ...extra });
const ROUTE = {
  id: "r1",
  name: "ROUTE 1",
  color: "#ff0000",
  points: [
    point("SP", 34.6, -84.5, { ptType: "ip" }),
    { id: "s1", lat: 34.62, lon: -84.45, kind: "shaping" },
    point("CP1", 34.6, -84.4),
    point("TGT", 34.5, -84.4, { ptType: "target", name: ".TGT" }),
  ],
  plan: { airspeed: { value: 100, type: "true" }, wind: { dirTrue: 0, speedKts: 0 } },
};
const bentAt = (lon) => ({ ...ROUTE, points: ROUTE.points.map((p) => (p.id === "s1" ? { ...p, lon } : p)) });

const ROUTES = [
  ["three legs, one bent", [ROUTE]],
  ["bent near its end", [bentAt(-84.42)]],
  ["bent near its start", [bentAt(-84.48)]],
  ["a wind, an altitude of its own and a slower leg", [{
    ...ROUTE,
    plan: { airspeed: { value: 120, type: "IAS" }, altitude: { value: 500, ref: "AGL" }, wind: { dirTrue: 270, speedKts: 25 }, tempC: 5, perPoint: { TGT: { airspeed: { value: 70, type: "IAS" } } } },
    elevations: { SP: 1200, CP1: 1500, TGT: 1800 },
  }]],
  ["a point named only by its type", [{ ...ROUTE, points: [point("A", 34.6, -84.5, { name: "" }), point("B", 34.7, -84.5, { name: "..TWO" })] }]],
  ["two routes, one hidden", [ROUTE, { ...ROUTE, id: "r2", visible: false }]],
  ["a route of one route point", [{ ...ROUTE, points: ROUTE.points.slice(0, 2) }]],
  ["a place that is not one", [{ ...ROUTE, points: [...ROUTE.points, { id: "x", lat: null, lon: 1 }] }]],
  ["two route points on one place", [{ ...ROUTE, points: [point("A", 34.6, -84.5), point("B", 34.6, -84.5), point("C", 34.7, -84.5)] }]],
  ["across the antimeridian", [{ ...ROUTE, points: [point("E", 10, 179.9), point("W", 10.1, -179.9)] }]],
];

const written = (doghouse) => ({
  key: doghouse.key,
  lat: round(doghouse.lat, 9),
  lon: round(doghouse.lon, 9),
  rotation: round(doghouse.rotation, 9),
  offset: doghouse.offset,
  lengthPx0: round(doghouse.lengthPx0, 12),
  box: doghouse.box,
});

const fixture = () => ({
  generatedBy: "frontend/src/contracts/routeDoghousesFixtures.test.js (UPDATE_CONTRACTS=1)",
  description:
    "routeDoghouses(routes): a doghouse on each leg between two route points of each route shown, from the route's plan (routeCalc.computeRoutePlan). "
    + "lat, lon to 1e-9 degrees, rotation (the leg's true course) to 1e-9, offset in CSS pixels in the box's frame, lengthPx0 the leg's length at zoom 0 to 1e-12. "
    + "scale is scaleAt(doghouse, zoom, min) for the first doghouse of the case; sideOffset, legTime, courseText and roofName are each function over its inputs.",
  routes: ROUTES.map(([label, routes]) => ({ label, routes: saved(routes), doghouses: routeDoghouses(saved(routes)).map(written) })),
  scales: [-4, 6, 9, 10, 10.36, 10.6, 10.86, 11, 20, null].flatMap((zoom) => [null, MIN_EXPORT_SCALE].map((min) => {
    const [, second] = routeDoghouses([ROUTE]);
    const lengthPx0 = round(second.lengthPx0, 12);
    return { lengthPx0, zoom, min, scale: min === null ? scaleAt({ lengthPx0 }, zoom ?? undefined) : scaleAt({ lengthPx0 }, zoom ?? undefined, min) };
  })),
  sideOffsets: [[90, 90], [0, 90], [0, -90], [59, 15], [180, 200], [350, 10], [10, 350], [0, 180], [45, 45.0001]].map(([course, stretch]) => ({ course, stretch, offset: sideOffset(course, stretch) })),
  legTimes: [425, 3725.4, 0, 59.5, 0.4, null, Number.NaN].map((seconds) => ({ seconds: Number.isNaN(seconds) ? "NaN" : seconds, time: legTime(seconds) })),
  courses: [4.6, 359.7, 0, 0.5, 1.5, 45.4999, null].map((degrees) => ({ degrees, text: courseText(degrees) })),
  roofs: [".CP3", "..TWO", "", null, " .X ", "TGT", ". SP"].map((name) => ({ name, roof: roofName(name) })),
});

describe("the fixture of a route's doghouses", () => {
  it(NAME, () => {
    const text = dumps(fixture());
    if (UPDATE) {
      writeFixture(NAME, text);
      return;
    }
    expect(fs.readFileSync(fixturePath(NAME), "utf8")).toBe(text);
  });
});
