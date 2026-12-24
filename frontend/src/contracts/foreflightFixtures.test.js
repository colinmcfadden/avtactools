import { contentPackFiles, missionExtent, packContents, safeFileName, waypointNames, waypointsCsv } from "../feature/foreflight/contentPack";
import { arrowLines, circlePoints, dashedLines, kmlColor, kmlEscape } from "../feature/foreflight/kml";
import { gridKml, lzsKml, measuresKml, routesKml, scallopLines } from "../feature/foreflight/missionKml";
import { isSimple } from "../feature/foreflight/simpleRing";
import { createDefaultDoghouses } from "../feature/doghouses/useDoghouses";

// The ForeFlight content pack (docs/IOS_PLAN.md §3.3–3.4, feature/foreflight): what the web writes for a mission, byte for byte,
// so the native apps write the same files. The threats layer is the server's KML (threats/kmz.json), put in as it comes.

const { UPDATE, dumps, fixturePath, writeFixture } = require("./fixtureIO");
const fs = require("fs");

const GENERATED_BY = "frontend/src/contracts/foreflightFixtures.test.js (UPDATE_CONTRACTS=1)";

const check = (name, document) => {
  const text = dumps(document);
  if (UPDATE) writeFixture(name, text);
  expect(fs.readFileSync(fixturePath(name), "utf8")).toBe(text);
};

const round = (points) => points.map((p) => ({ lat: p.lat, lon: p.lon }));

const TARGET = { lat: 34.783817, lon: -84.08219, mgrs: "16S GD 66993 52949" };

const LZ = {
  schemaVersion: 2,
  id: "lz-hawk",
  name: "LZ HAWK",
  target: TARGET,
  analysis: {
    detectedLZ: [[34.7842, -84.0828], [34.7842, -84.0815], [34.7834, -84.0815], [34.7834, -84.0828]],
    customLZ: null,
  },
  graphics: {
    doghouses: createDefaultDoghouses([TARGET.lat, TARGET.lon], "lz-hawk"),
    helicopters: [
      { id: 1, lat: 34.7838, lon: -84.0824, rotation: 90, type: "helo", profileId: "uh60l", label: "CHALK 1" },
      { id: 2, lat: 34.7838, lon: -84.0818, rotation: 90, type: "helo", profileId: "ch47f" },
      { id: 3, lat: 34.7836, lon: -84.0821, rotation: 0, type: "helo", profileId: "nobody-knows" },
    ],
    pzMarkers: [{ id: "pz-1", lat: 34.7835, lon: -84.0822, tipLat: 34.7835, tipLon: -84.0842 }],
    sectorsOfFire: [
      { id: "sec-1", points: [{ lat: 34.785, lng: -84.0822 }, { lat: 34.783, lng: -84.0812 }, { lat: 34.783, lng: -84.0832 }], color: "#ff0000" },
      // A bow tie: left out, and said so.
      { id: "sec-2", points: [[34.785, -84.083], [34.783, -84.081], [34.785, -84.081], [34.783, -84.083]] },
    ],
    goArounds: [{ id: "ga-1", lat: 34.7828, lon: -84.08219, direction: "left", rotation: 0 }, { id: "ga-2", lat: 34.7828, lon: -84.081, direction: "right" }],
    units: [{ id: "u-1", lat: 34.79, lon: -84.09, sidc: "SFGPUCI----D---", uniqueDesignation: "A/1-75 <RGR>" }, { id: "u-2", lat: 34.791, lon: -84.091, sidc: "SHGPUCI----D---" }],
    backstops: [
      // Its arrow from the line's middle to the target.
      { id: "bs-1", points: [{ lat: 34.8, lon: -84.1 }, { lat: 34.801, lon: -84.09 }, { lat: 34.8, lon: -84.08 }] },
      // Moved and aimed off the target.
      { id: "bs-2", points: [{ lat: 34.77, lon: -84.07 }, { lat: 34.771, lon: -84.06 }], arrow: { tail: { lat: 34.772, lon: -84.065 }, tip: { lat: 34.78, lon: -84.075 } } },
    ],
    measurements: [],
  },
};

const DRAWN = {
  schemaVersion: 2,
  id: "lz-drawn",
  name: "",
  target: { lat: 34.7, lon: -84.2 },
  analysis: { detectedLZ: null, customLZ: [[34.701, -84.201], [34.701, -84.199], [34.699, -84.2]] },
  graphics: {},
};

const point = (id, lat, lon, kind, ptType, name) => ({ id, lat, lon, kind, ...(ptType ? { ptType } : {}), ...(name ? { name } : {}) });

const ROUTE_SETS = [
  {
    name: "ASSAULT",
    routes: [
      {
        id: "sketch-1", name: "BLUE", color: "#0A84FF", visible: true,
        points: [
          point("p1", 34.75, -84.2, "amps", "ip", ".SP"),
          point("p2", 34.76, -84.17, "shaping"),
          point("p3", 34.77, -84.14, "amps", "turn", ".CP1"),
          point("p4", 34.78, -84.11, "amps", "turn", ".CP1"),
          point("p5", 34.783817, -84.08219, "amps", "target", ".LZ HAWK"),
        ],
      },
      // Hidden on the map: it goes all the same.
      { id: "sketch-2", name: "", color: "#FF453A", visible: false, points: [point("q1", 34.7, -84.3, "amps", "ip"), point("q2", 34.72, -84.25, "amps", "target", "&<\"objective\">")] },
      // One point: nothing to draw.
      { id: "sketch-3", name: "STUB", color: "#30D158", points: [point("s1", 34.7, -84.3, "amps", "ip", "ALONE")] },
    ],
    flots: [{ id: "f-1", points: [{ lat: 34.81, lon: -84.13 }, { lat: 34.812, lon: -84.1 }, { lat: 34.808, lon: -84.07 }] }],
  },
  {
    name: "CONTROL MEASURES",
    routes: [],
    flots: [{ id: "f-2", flipped: true, points: [{ lat: 34.76, lon: -84.13 }, { lat: 34.765, lon: -84.12 }] }],
    phaseLines: [
      { id: "pl-1", name: "RED", points: [{ lat: 34.79, lon: -84.15 }, { lat: 34.795, lon: -84.1 }, { lat: 34.79, lon: -84.05 }] },
      { id: "pl-2", name: "", points: [{ lat: 34.74, lon: -84.15 }, { lat: 34.745, lon: -84.05 }] },
    ],
  },
];

const POINT_SETS = [
  {
    name: "LOCAL",
    points: [
      { id: "lp-1", name: "WATER TOWER", description: "Tall, \"white\", lit", group: "HAZARDS", lat: 34.79, lon: -84.12 },
      { id: "lp-2", name: "", description: "", group: "", lat: 34.791, lon: -84.121 },
      { id: "lp-3", name: "FARM\nHOUSE", group: "", lat: 34.792, lon: -84.122 },
    ],
  },
];

const MISSION = { name: "OP DK/2", lzs: [LZ, DRAWN], rotors: { uh60l: 16.357, ch47f: 18.288 }, routeSets: ROUTE_SETS, pointSets: POINT_SETS, grid: null };

const NOW = new Date("2026-12-24T15:30:45.678Z");

test("simple rings, as the server's check has them", () => {
  const cases = [
    ["a square", [[0, 0], [10, 0], [10, 10], [0, 10]]],
    ["a triangle", [[0, 0], [10, 0], [5, 8]]],
    ["three in a line", [[0, 0], [5, 0], [10, 0]]],
    ["two points", [[0, 0], [10, 0]]],
    ["a bow tie", [[0, 0], [10, 10], [10, 0], [0, 10]]],
    ["a corner touching", [[0, 0], [4, 0], [4, 4], [8, 4], [8, 8], [4, 8], [4, 4], [0, 4]]],
    ["a narrow neck, still simple", [[0, 0], [3, 0], [3, 1], [4, 1], [4, 0], [7, 0], [7, 3], [4, 3], [4, 2], [3, 2], [3, 3], [0, 3]]],
    ["a spike back along an edge", [[0, 0], [10, 0], [10, 10], [10, 5], [0, 10]]],
    ["a point on another edge", [[0, 0], [10, 0], [10, 10], [5, 0], [0, 10]]],
    ["a concave ring", [[0, 0], [10, 0], [10, 10], [5, 3], [0, 10]]],
    ["places", [[-84.0828, 34.7842], [-84.0815, 34.7842], [-84.0815, 34.7834], [-84.0828, 34.7834]]],
  ];
  check("foreflight/rings.json", {
    description:
      "Whether a ring is simple (feature/foreflight/simpleRing.js, the port of backend/mask_rings.py's is_simple, which backend/tests/test_foreflight_rings.py " +
      "holds to these cases): no point twice, no edge meeting another but its neighbours. `ring` is open, of [x, y].",
    generatedBy: GENERATED_BY,
    cases: cases.map(([name, ring]) => ({ name, ring, simple: isSimple(ring.map(([x, y]) => ({ x, y }))) })),
  });
});

test("waypoint names, colours and escapes", () => {
  const nameCases = [
    ["plain", ["LZ HAWK", ".SP", ".CP1", ".CP1", "", "objective &<>"], "EZ"],
    ["long and clashing", ["ABCDEFGHIJKL", "ABCDEFGHIJKM", "ABCDEFGHIJKN", "ABCDEFGH", "ABCDEFGH"], "EZ"],
    ["nothing left of a name", ["...", "😀", "straße", "123"], "EZ"],
    ["another prefix", ["hawk", "hawk"], "OPDK"],
  ];
  check("foreflight/names.json", {
    description:
      "Waypoint names (contentPack.js's waypointNames): the prefix and the name in capitals and digits, cut to ten, `<prefix>WP<n>` (n from 1, its place in the list) " +
      "for a name with too little left, numbered from 2 on a clash inside the ten. Colours are KML's aabbggrr (kmlColor: alpha cut, not rounded; red for what cannot be " +
      "read); escapes as the server's _xml_escape; file names as safeFileName.",
    generatedBy: GENERATED_BY,
    names: nameCases.map(([name, names, prefix]) => ({ name, names, prefix, expected: waypointNames(names, prefix) })),
    colors: [["#0A84FF", 1], ["#ef4444", 0.25], ["#ffffff", 0.2], ["#000000", 0.5], ["#00ff00", 1.5], ["#00ff00", -1], ["red", 1], [null, 1], ["#12345", 1]].map(
      ([hex, alpha]) => ({ hex, alpha, expected: kmlColor(hex, alpha) }),
    ),
    escapes: ["plain", "a & b < c > d \"e\" 'f'", "", "SÜD 😀"].map((text) => ({ text, expected: kmlEscape(text) })),
    fileNames: ["OP DK/2", "  ", 'a\\b:c*d?e"f<g>h|i', "x".repeat(70), "tab\there", "😀".repeat(61)].map((name) => ({ name, expected: safeFileName(name) })),
  });
});

test("the shapes the layers are drawn of", () => {
  const from = { lat: 34.78, lon: -84.08 };
  check("foreflight/shapes.json", {
    description:
      "The shapes in kml.js and missionKml.js, worked out on a flat frame of 111,320 m a degree (the server's figure): circlePoints (the server's _circle_coords), " +
      "arrowLines (shaft, then the head's two strokes), dashedLines (80 m dashes, 50 m gaps, along the line) and scallopLines (300 m half-circles, 13 points each, on " +
      "the right of the way drawn or the left when flipped).",
    generatedBy: GENERATED_BY,
    circles: [[from, 8.1785, 72], [{ lat: -45.5, lon: 170 }, 9260, 72], [from, 100, 8]].map(([at, radiusM, n]) => ({ at, radiusM, n, points: round(circlePoints(at, radiusM, n)) })),
    arrows: [
      [from, { lat: 34.79, lon: -84.08 }],
      [from, { lat: 34.7801, lon: -84.0801 }],
      [from, from],
    ].map(([tail, tip]) => ({ tail, tip, lines: arrowLines(tail, tip)?.map(round) ?? null })),
    dashes: [
      [from, { lat: 34.78, lon: -84.077 }],
      [from, { lat: 34.7805, lon: -84.0795 }, { lat: 34.7805, lon: -84.0795 }, { lat: 34.781, lon: -84.08 }],
      [from],
    ].map((points) => ({ points, lines: dashedLines(points).map(round) })),
    scallops: [
      [[from, { lat: 34.78, lon: -84.07 }], false],
      [[from, { lat: 34.781, lon: -84.08 }, { lat: 34.781, lon: -84.0795 }], true],
    ].map(([points, flipped]) => ({ points, flipped, lines: scallopLines(points, flipped).map(round) })),
  });
});

test("each layer and the whole pack", () => {
  const threats = JSON.parse(fs.readFileSync(fixturePath("threats/kmz.json"), "utf8")).cases.find((c) => c.name === "one set as KML").kml;
  const pack = (choices, extra = {}) => {
    const built = contentPackFiles(MISSION, { choices, now: NOW, version: 3, ...extra });
    return {
      root: built.root,
      files: built.files.map((f) => (f.text !== undefined ? { path: f.path, text: f.text } : { path: f.path, size: f.bytes.length })),
      skipped: built.skipped,
      waypoints: built.waypoints,
    };
  };
  const all = { routes: true, lzs: true, measures: true, grid: true, points: true };
  const grids = [
    ["about an LZ: 1 km", { south: 34.77, west: -84.1, north: 34.8, east: -84.06 }],
    ["across zones 16 and 17", { south: 34.7, west: -84.05, north: 34.74, east: -83.95 }],
    ["wide: 10 km", { south: 34.0, west: -85.0, north: 35.0, east: -84.0 }],
    ["south of the equator", { south: -0.05, west: 36.8, north: 0.05, east: 36.9 }],
    ["too wide: none", { south: 30, west: -95, north: 45, east: -80 }],
    ["upside down: none", { south: 35, west: -84, north: 34, east: -85 }],
  ];
  check("foreflight/pack.json", {
    description:
      "contentPack.js's contentPackFiles for `mission` (feature/foreflight): the files under a folder named for the mission, each KML's text whole, the manifest, " +
      "user_waypoints.csv, and attachments by size (`[{lz, title}]` of `size` bytes); `skipped` names what could not be written. Each of `layers` is one writer " +
      "alone. `grids` are gridKml over boxes (null: no grid). `threatsKml` is threats/kmz.json's KML, put in as it comes. `contents` is packContents (the sheet's counts).",
    generatedBy: GENERATED_BY,
    mission: MISSION,
    now: NOW.toISOString(),
    version: 3,
    contents: packContents(MISSION),
    extent: missionExtent(MISSION),
    layers: {
      routes: routesKml("OP DK Routes", ROUTE_SETS),
      lzs: lzsKml("OP DK LZs", [LZ, DRAWN], MISSION.rotors),
      measures: measuresKml("OP DK Control measures", ROUTE_SETS),
    },
    grids: grids.map(([name, box]) => ({ name, box, kml: gridKml(null, box) })),
    csv: waypointsCsv([{ name: "EZA", description: 'a, "b"\nc', lat: 1.5, lon: -2.25 }]),
    packs: [
      { name: "everything, with the threats and an LZ card", choices: all, threatsKml: threats, attachments: [{ lz: 0, title: "LZ card", size: 5 }, { lz: 7, title: "nowhere", size: 3 }], ...pack(all, { threatsKml: threats, attachments: [{ lz: 0, title: "LZ card", bytes: new Uint8Array(5) }, { lz: 7, title: "nowhere", bytes: new Uint8Array(3) }] }) },
      { name: "routes alone", choices: { routes: true }, threatsKml: null, attachments: [], ...pack({ routes: true }) },
      { name: "nothing chosen", choices: {}, threatsKml: null, attachments: [], ...pack({}) },
    ],
  });
});
