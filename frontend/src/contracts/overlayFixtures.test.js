import {
  describeArea, describeBytes, describeMinutes, describePixels, describeResolution, describeScale, estimateOverlay, layerName,
  overlayFileName, overlayPlans, project0,
} from "../feature/missionOverlay/overlayPlan";

// The mission overlay's arithmetic (feature/missionOverlay/overlayPlan.js): at what zoom an area is drawn, where it lies in that
// zoom's pixels, its pieces and tiles, and the words for it, so iOS sends the server the areas the web would.

const { UPDATE, dumps, fixturePath, writeFixture } = require("./fixtureIO");
const fs = require("fs");

const NAME = "overlay/plan.json";
const box = (south, west, north, east) => ({ south, west, north, east });

const AREAS = {
  "one LZ's worth of ground": box(34.78, -84.09, 34.79, -84.075),
  "a mission in north Georgia": box(34.5, -84.5, 34.9, -84.0),
  "a whole operation": box(34.0, -85.0, 35.26, -83.8),
  "a long thin route": box(34.7, -88.0, 34.72, -80.0),
  "a state and more": box(30.4, -88.5, 35.0, -80.8),
  "one point": box(34.783817, -84.08219, 34.783817, -84.08219),
  "south and east": box(-33.9, 151.1, -33.6, 151.5),
  "past the antimeridian": box(51.8, 179.4, 52.1, 180.7),
  "near the pole": box(84.0, 10.0, 85.5, 14.0),
};

// Nine places: a maths library may decide a double's last digit differently (AGENTS.md §11).
const nine = (value) => Number(value.toFixed(9));
const settled = (plan) => plan && { ...plan, metresPerPixel: nine(plan.metresPerPixel) };

const words = (plan) => {
  const estimate = estimateOverlay(plan);
  return {
    scale: describeScale(plan.metresPerPixel),
    resolution: describeResolution(plan.metresPerPixel),
    pixels: describePixels(plan),
    estimate: estimate && { size: describeBytes(estimate.bytes), time: describeMinutes(estimate.seconds) },
  };
};

const built = () => ({
  generatedBy: "frontend/src/contracts/overlayFixtures.test.js (UPDATE_CONTRACTS=1)",
  description:
    "The mission overlay's plans (feature/missionOverlay/overlayPlan.js) for an area: device zoom, the area in that zoom's global " +
    "pixels, its pieces of 2,048 and an MBTiles file's tiles, with the words the dialog says. Compare metresPerPixel with a tolerance.",
  points: [[34.783817, -84.08219], [0, 0], [-89, 10], [86, -180]].map(([lat, lon]) => {
    const at = project0(lat, lon);
    return { lat, lon, x: nine(at.x), y: nine(at.y) };
  }),
  plans: Object.entries(AREAS).flatMap(([name, bounds]) =>
    [["mbtiles", "none"], ["mbtiles", "usgs-topo"], ["geotiff", "none"], ["geotiff", "usgs-topo"]].map(([format, base]) => {
      const { finest, lighter, limitedBy } = overlayPlans(bounds, { format, base });
      return {
        name: `${name}: ${format}, ${base}`, bounds, format, base, limitedBy, area: describeArea(bounds),
        finest: { ...settled(finest), words: words(finest) },
        lighter: lighter && { ...settled(lighter), words: words(lighter) },
      };
    }),
  ),
  bytes: [1, 900_000, 14_000_000, 300_000_000, 1_048_576_000, 5_000_000_000].map((bytes) => ({ bytes, words: describeBytes(bytes) })),
  minutes: [0, 59.9, 60, 89, 90, 640].map((seconds) => ({ seconds, words: describeMinutes(seconds) })),
  names: ["OP DK", " .hidden. ", "A/1-75: <RGR>", "é ü 漢字 (1)", "", "***", "a".repeat(58) + " . bc", "😀".repeat(3) + "X", "tab\tand\nline"].map(
    (typed) => ({ typed, layer: layerName(typed), mbtiles: overlayFileName(typed, "mbtiles"), geotiff: overlayFileName(typed, "geotiff") }),
  ),
});

test("the overlay's plans and words are the fixture's", () => {
  const text = dumps(built());
  if (UPDATE) writeFixture(NAME, text);
  expect(fs.readFileSync(fixturePath(NAME), "utf8")).toBe(text);
});
