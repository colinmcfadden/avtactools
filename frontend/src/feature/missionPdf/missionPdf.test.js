import api from "../auth/api";
import { computeRoutePlan, defaultRoutePlan } from "../msnxImport/routeCalc";
import { RADAR_TYPES, defaultRadar } from "../threats/threatModel";
import { toMgrs } from "../../utils/mgrs";
import {
  MISSION_PAPERS, describeMissionPdf, hasPlan, lzRows, missionExtent, missionGeometry, missionLayout, missionPdfBody,
  missionPdfFileName, navLog, niceScale, overviewOf, pageGrid, pagesOf, pointShape, printMissionPdf, threatRows,
} from "./missionPdf";

vi.mock("../auth/api", () => ({ default: { post: vi.fn() } }));

const RAD = Math.PI / 180;
const R = 6378137;
const mercX = (lon) => R * lon * RAD;
const mercY = (lat) => R * Math.log(Math.tan(Math.PI / 4 + (lat * RAD) / 2));

// A route in north Georgia, west to east about 30 km, with a dog-leg north: SP, a shaping point, two checkpoints and the target.
const point = (id, name, lat, lon, ptType = "turn") => ({ id, name, lat, lon, kind: "amps", ptType });
const ALPHA = {
  id: "r1",
  setId: "s1",
  name: "ALPHA",
  color: "#3b82f6",
  points: [
    point("p1", "SP", 34.62, -84.75, "ip"),
    { id: "p2", lat: 34.63, lon: -84.70, kind: "shaping" },
    point("p3", "CP1", 34.66, -84.62),
    point("p4", "CP2", 34.70, -84.52),
    point("p5", "TGT", 34.70, -84.43, "target"),
  ],
  plan: { ...defaultRoutePlan(), airspeed: { value: 100, type: "true" }, altitude: { value: 500, ref: "agl" } },
  elevations: { p1: 1200, p3: 1500, p4: 1800, p5: 1650 },
};
const HIDDEN = { ...ALPHA, id: "r2", name: "HIDDEN", visible: false };
const THREAT = {
  id: "t1", name: "SA-8", lat: 34.75, lon: -84.5, color: "#ef4444", visible: true, information: "Mobile", source: "SOF",
  radars: [defaultRadar(RADAR_TYPES.detection), { ...defaultRadar(RADAR_TYPES.engagement), showRangeRings: false }],
};
const LZ = {
  id: "d1",
  name: "LZ HAWK",
  target: { lat: 34.7002, lon: -84.4302, mgrs: "16S GD 44010 41880" },
  flightData: { landing_hdg: "090" },
  analysis: {
    detectedLZ: [[34.7005, -84.4306], [34.7005, -84.4298], [34.6999, -84.4298], [34.6999, -84.4306]],
    gridElevation: "1650",
    results: null,
  },
  graphics: { measurements: [] },
};
const FLOT = { id: "f1", points: [{ lat: 34.8, lon: -84.7 }, { lat: 34.82, lon: -84.4 }], flipped: true };
const PL = { id: "pl1", name: "RED", points: [{ lat: 34.6, lon: -84.55 }, { lat: 34.78, lon: -84.55 }] };
const POINTS = [
  { id: "ps1", color: "#22c55e", visible: true, points: [{ name: "WELL", lat: 34.68, lon: -84.6 }, { name: "BAD", lat: null, lon: 1 }] },
  { id: "ps2", color: "#eab308", visible: false, points: [{ name: "HIDDEN", lat: 34.69, lon: -84.6 }] },
];

const plan = () => missionGeometry({ routes: [ALPHA, HIDDEN], flots: [FLOT], phaseLines: [PL], threats: [THREAT], lzs: [LZ], pointSets: POINTS });
const letter = MISSION_PAPERS.letter;

/** A page's ground box in Web Mercator metres, as the server draws it: true to scale at its middle. */
const pageBox = (centre, scale, paper) => {
  const cos = Math.cos(centre[0] * RAD);
  const halfX = (paper.mapWidth * 0.0254 * scale) / 2 / cos;
  const halfY = (paper.mapHeight * 0.0254 * scale) / 2 / cos;
  return { x0: mercX(centre[1]) - halfX, x1: mercX(centre[1]) + halfX, y0: mercY(centre[0]) - halfY, y1: mercY(centre[0]) + halfY };
};
const inside = (box, [lat, lon]) => mercX(lon) >= box.x0 && mercX(lon) <= box.x1 && mercY(lat) >= box.y0 && mercY(lat) <= box.y1;

describe("what is planned", () => {
  it("is what the map shows: hidden routes, threats and point sets are left out", () => {
    const geometry = plan();
    expect(geometry.routes.map((r) => r.name)).toEqual(["ALPHA"]);
    expect(geometry.routes[0].line).toHaveLength(5);
    expect(geometry.localPoints).toEqual([{ name: "WELL", lat: 34.68, lon: -84.6, color: "#22c55e" }]);
    expect(missionGeometry({ threats: [{ ...THREAT, visible: false }] }).threats).toEqual([]);
  });

  it("marks a route's named points as the map does, and never a shaping point", () => {
    const [route] = plan().routes;
    expect(route.points.map((p) => [p.name, p.shape])).toEqual([["SP", "square"], ["CP1", "circle"], ["CP2", "circle"], ["TGT", "triangle"]]);
    expect(pointShape({ kind: "shaping" })).toBeNull();
    expect(pointShape({ role: "release" })).toBe("triangle");
    expect(pointShape({ role: "waypoint" })).toBeNull();
  });

  it("gives a threat the rings the map draws, each by its kind", () => {
    expect(plan().threats).toEqual([{ name: "SA-8", lat: 34.75, lon: -84.5, color: "#ef4444", rings: [{ kind: "detection", nm: 25 }] }]);
  });

  it("gives an LZ/PZ its analysed boundary, else the one drawn, else none", () => {
    const [lz] = plan().lzs;
    expect(lz.boundary).toEqual(LZ.analysis.detectedLZ);
    const drawn = { ...LZ, analysis: { customLZ: LZ.analysis.detectedLZ } };
    expect(missionGeometry({ lzs: [drawn] }).lzs[0].boundary).toEqual(LZ.analysis.detectedLZ);
    expect(missionGeometry({ lzs: [{ ...LZ, analysis: {} }] }).lzs[0].boundary).toBeNull();
    expect(missionGeometry({ lzs: [{ ...LZ, target: null }] }).lzs).toEqual([]);
  });

  it("keeps the control measures and says when nothing is planned", () => {
    const geometry = plan();
    expect(geometry.flots).toEqual([{ points: [[34.8, -84.7], [34.82, -84.4]], flipped: true }]);
    expect(geometry.phaseLines).toEqual([{ name: "RED", points: [[34.6, -84.55], [34.78, -84.55]] }]);
    expect(hasPlan(geometry)).toBe(true);
    expect(hasPlan(missionGeometry({ routes: [HIDDEN] }))).toBe(false);
  });

  it("reaches the routes, lines, threats and LZ/PZs, but not the local points while anything else is planned", () => {
    const far = [{ id: "x", color: "#ffffff", points: [{ name: "FAR", lat: 40, lon: -100 }] }];
    expect(missionExtent(missionGeometry({ routes: [ALPHA], pointSets: far }))).toEqual({ south: 34.62, north: 34.7, west: -84.75, east: -84.43 });
    expect(missionExtent(missionGeometry({ pointSets: far }))).toEqual({ south: 40, north: 40, west: -100, east: -100 });
    expect(missionExtent(missionGeometry({}))).toBeNull();
  });
});

describe("the overview", () => {
  it("is at the first nice scale that holds the whole mission", () => {
    expect([12000, 25000, 26000, 31000, 160000, 900000].map(niceScale)).toEqual([12500, 25000, 30000, 40000, 200000, 1000000]);
    const geometry = plan();
    const overview = overviewOf(geometry, letter);
    expect(overview.scale).toBe(200000);
    const box = pageBox(overview.centre, overview.scale, letter);
    const extent = missionExtent(geometry);
    [[extent.south, extent.west], [extent.north, extent.east]].forEach((corner) => expect(inside(box, corner)).toBe(true));
    // At the next nice scale down it would not.
    const tight = pageBox(overview.centre, 150000, letter);
    expect([[extent.south, extent.west], [extent.north, extent.east]].every((corner) => inside(tight, corner))).toBe(false);
  });

  it("is never larger than 1:25,000, however small the mission", () => {
    expect(overviewOf(missionGeometry({ lzs: [LZ] }), letter).scale).toBe(25000);
  });
});

describe("the pages at a set scale", () => {
  it("cover every place along the routes, each within one page's cell and wholly on that page", () => {
    const geometry = plan();
    const { pages, wanted } = pagesOf(geometry, letter, 50000);
    expect(pages.length).toBe(wanted);
    expect(pages.length).toBeGreaterThan(2);
    const route = ALPHA.points;
    for (let i = 1; i < route.length; i += 1) {
      for (let k = 0; k <= 20; k += 1) {
        const lat = route[i - 1].lat + (route[i].lat - route[i - 1].lat) * (k / 20);
        const lon = route[i - 1].lon + (route[i].lon - route[i - 1].lon) * (k / 20);
        const on = pages.filter((page) => inside(pageBox(page.centre, 50000, letter), [lat, lon]));
        expect(on.length).toBeGreaterThan(0);
      }
    }
    pages.forEach((page) => {
      const box = pageBox(page.centre, 50000, letter);
      page.cell.forEach((corner) => expect(inside(box, corner)).toBe(true));
    });
  });

  it("are numbered from 2, a row at a time from the north-west, and know their neighbours", () => {
    const { pages } = pagesOf(plan(), letter, 50000);
    expect(pages.map((p) => p.n)).toEqual(pages.map((_, i) => i + 2));
    const order = pages.map((p) => [p.row, p.col]);
    expect(order).toEqual([...order].sort((a, b) => a[0] - b[0] || a[1] - b[1]));
    const byPlace = new Map(pages.map((p) => [`${p.row},${p.col}`, p.n]));
    pages.forEach((p) => {
      Object.entries(p.neighbours).forEach(([dir, n]) => {
        const [dr, dc] = { nw: [-1, -1], n: [-1, 0], ne: [-1, 1], w: [0, -1], e: [0, 1], sw: [1, -1], s: [1, 0], se: [1, 1] }[dir];
        expect(byPlace.get(`${p.row + dr},${p.col + dc}`)).toBe(n);
      });
    });
    expect(pages.some((p) => Object.keys(p.neighbours).length > 0)).toBe(true);
  });

  it("say what is on each page: a route's points, or which points it runs between, and the LZ/PZs", () => {
    const { pages } = pagesOf(plan(), letter, 50000);
    const all = pages.flatMap((p) => p.covers);
    expect(all.some((line) => /^ALPHA: .*SP/.test(line))).toBe(true);
    expect(all.some((line) => /ALPHA: .*TGT/.test(line))).toBe(true);
    expect(all).toContain("LZ HAWK");
    pages.forEach((p) => expect(p.covers.length).toBeGreaterThan(0));
    // A page the route only passes through names the points either side.
    const long = { ...ALPHA, points: [point("a", "START", 34.6, -85.2), point("b", "END", 34.6, -84.4)] };
    const through = pagesOf(missionGeometry({ routes: [long] }), letter, 50000).pages;
    expect(through.some((p) => p.covers.includes("ALPHA, between START and END"))).toBe(true);
  });

  it("are fewer at 1:100,000, and none past what the paper prints at once", () => {
    const geometry = plan();
    expect(pagesOf(geometry, letter, 100000).pages.length).toBeLessThan(pagesOf(geometry, letter, 50000).pages.length);
    const long = { ...ALPHA, points: [point("a", "START", 34.0, -86.5), point("b", "END", 35.5, -83.0)] };
    const { pages, wanted } = pagesOf(missionGeometry({ routes: [long] }), letter, 50000);
    expect(pages).toEqual([]);
    expect(wanted).toBeGreaterThan(letter.maxPages);
    expect(missionLayout(missionGeometry({ routes: [long] }), "letter", 50000).tooMany).toBe(true);
  });

  it("are none with no route or LZ/PZ, the overview alone", () => {
    const geometry = missionGeometry({ threats: [THREAT] });
    expect(pagesOf(geometry, letter, 50000)).toEqual({ pages: [], wanted: 0 });
    const layout = missionLayout(geometry, "letter", 50000);
    expect(layout.overview).not.toBeNull();
    expect(layout.pages).toEqual([]);
  });
});

describe("a page's grid", () => {
  it("is 1 km lines at 1:50,000 and 1:100,000, each with its principal digits, over the page", () => {
    const centre = [34.66, -84.6];
    [50000, 100000].forEach((scale) => {
      const grid = pageGrid(centre, scale, letter);
      expect(grid.spacing).toBe(1000);
      const minor = grid.lines.filter((l) => l.kind === "minor");
      expect(minor.length).toBeGreaterThan(10);
      minor.forEach((line) => expect(line.text).toMatch(/^\d\d$/));
      expect(new Set(minor.map((l) => l.axis))).toEqual(new Set(["easting", "northing"]));
    });
    expect(pageGrid(centre, 50000, letter).squares).toContain(toMgrs(...centre).split(" ").slice(0, 2).join(" "));
  });

  it("is 10 km lines on a smaller-scale overview, and the 100 km squares alone smaller still", () => {
    const ten = pageGrid([34.66, -84.6], 500000, letter);
    expect(ten.spacing).toBe(10000);
    ten.lines.filter((l) => l.kind === "minor").forEach((line) => expect(line.text).toMatch(/^\d0$/));
    const squares = pageGrid([34.66, -84.6], 5000000, letter);
    expect(squares.spacing).toBe(100000);
    squares.lines.forEach((line) => expect(line.text).toBeNull());
  });

  it("names its zone boundaries with no digits", () => {
    const grid = pageGrid([34.66, -84.0], 250000, letter);       // 16S/17S at 84° W
    const zones = grid.lines.filter((l) => l.kind === "zone");
    expect(zones.length).toBeGreaterThan(0);
    zones.forEach((line) => expect(line.text).toBeNull());
  });
});

describe("the tables", () => {
  it("give a route's nav log as the route panel plans it", () => {
    const log = navLog(ALPHA);
    const planned = computeRoutePlan(ALPHA, { ...defaultRoutePlan(), ...ALPHA.plan }, ALPHA.elevations);
    expect(log.name).toBe("ALPHA");
    expect(log.rows.map((r) => r[1])).toEqual(["SP", "CP1", "CP2", "TGT"]);
    expect(log.rows[0].slice(4, 7)).toEqual(["", "", ""]);
    const second = planned.points[1];
    expect(log.rows[1][4]).toBe(`${String(Math.round(second.legCourseTrueDeg)).padStart(3, "0")}°T`);
    expect(log.rows[1][5]).toBe(`${second.legDistNm.toFixed(1)} nm`);
    expect(log.rows[1][9]).toBe(`500' AGL · ${Math.round(500 + 1500).toLocaleString("en-US")}' MSL`);
    expect(log.rows[1][10]).toBe("100 KTAS");
    expect(log.rows[0][2]).toBe("IP");
    expect(log.rows[3][2]).toBe("Target");
    expect(log.rows[1][3]).toBe(toMgrs(34.66, -84.62));
    expect(log.totals).toMatch(new RegExp(`^Total ${planned.totals.distNm.toFixed(1)} nm`));
    expect(log.rows.every((row) => row.length === 12)).toBe(true);
  });

  it("give no nav log for a route without two route points", () => {
    expect(navLog({ ...ALPHA, points: [ALPHA.points[0], ALPHA.points[1]] })).toBeNull();
  });

  it("give each threat's ranges whether its rings are shown or not", () => {
    expect(threatRows([THREAT, { ...THREAT, visible: false }])).toEqual([
      ["SA-8", toMgrs(34.75, -84.5), "25 nm", "15 nm", "Mobile · SOF"],
    ]);
  });

  it("give an LZ/PZ's grid, elevation, size and landing heading, and say its slope was not measured without the analysis's slope", () => {
    const [row] = lzRows([LZ]);
    expect(row[0]).toBe("LZ HAWK");
    expect(row[1]).toBe("16S GD 44010 41880");
    expect(row[2]).toBe("1,650' MSL");
    expect(row[3]).toMatch(/^\d+ × \d+ ft · [\d,]+ ft²$/);
    expect(row[4]).toBe("090°");
    expect(row[5]).toBe("Not measured: analyse the LZ/PZ");
    expect(lzRows([{ ...LZ, analysis: {} }])[0][3]).toBe("Not analysed");
  });

  it("judge an LZ/PZ's slope as the panel does, at the leg arriving there", () => {
    const byHeading = Array.from({ length: 360 }, (_, heading) => ({ heading, noseHighMaxDeg: 2, noseLowMaxDeg: heading === 99 ? 8 : 2, crossSlopeMaxDeg: 2 }));
    const terrainData = { stats: { maxDeg: 4 }, byHeading };
    const [row] = lzRows([{ ...LZ, analysis: { ...LZ.analysis, terrainData } }]);
    expect(row[5]).toMatch(/^LANDING · max 4\.0° · Landing 090°/);
    // ALPHA's last leg arrives at the target from CP2, due east: it stands in for the landing doghouse, which says 180.
    const southward = { ...LZ, flightData: { landing_hdg: "180" }, analysis: { ...LZ.analysis, terrainData } };
    expect(lzRows([southward])[0][4]).toBe("180°");
    expect(lzRows([southward], [ALPHA])[0][4]).toMatch(/^0(89|90)°$/);
  });
});

describe("the request", () => {
  it("carries the choices, what is planned, the overview with its index, each page's grid and the tables", () => {
    const geometry = plan();
    const body = missionPdfBody({ name: "OP DK", paper: "letter", scale: 50000, map: "topo", geometry, routes: [ALPHA, HIDDEN], threats: [THREAT], lzs: [LZ] });
    expect(body).toMatchObject({ name: "OP DK", paper: "letter", scale: 50000, map: "topo", geometry });
    expect(body.overview.scale).toBe(200000);
    expect(body.overview.index.map((e) => e.n)).toEqual(body.pages.map((p) => p.n));
    expect(body.overview.grid.spacing).toBe(10000);
    body.pages.forEach((page) => expect(page.grid.spacing).toBe(1000));
    expect(body.tables.navLogs.map((l) => l.name)).toEqual(["ALPHA"]);
    expect(body.tables.threats).toHaveLength(1);
    expect(body.tables.lzs).toHaveLength(1);
    // A megabyte or two at most, under the server's limit.
    expect(JSON.stringify(body).length).toBeLessThan(2 * 1024 * 1024);
  });

  it("is nothing where nothing is planned", () => {
    expect(missionPdfBody({ name: "X", paper: "letter", scale: 50000, map: "topo", geometry: missionGeometry({}) })).toBeNull();
  });

  it("is described and named for the person", () => {
    expect(describeMissionPdf({ pages: 6, scale: 50000, navLogs: 2, threats: 3, lzs: 1 })).toBe("Overview and 6 pages at 1:50,000 · 2 nav logs · 3 threats · 1 LZ/PZ");
    expect(describeMissionPdf({ pages: 0, scale: 100000 })).toBe("Overview");
    expect(missionPdfFileName("OP <DK>/1")).toBe("OP DK1 map.pdf");
    expect(missionPdfFileName("  ")).toBe("mission map.pdf");
  });

  it("is printed by the server, and a refusal is said in the app's words", async () => {
    const blob = new Blob(["%PDF"]);
    api.post.mockResolvedValueOnce({ data: blob });
    await expect(printMissionPdf({ name: "X" })).resolves.toBe(blob);
    expect(api.post).toHaveBeenCalledWith("/mission/pdf", { name: "X" }, { responseType: "blob" });
    const refuse = (code, error) => ({ response: { data: new Blob([JSON.stringify({ code, error })]) } });
    api.post.mockRejectedValueOnce(refuse("pdf_unavailable"));
    await expect(printMissionPdf({})).rejects.toThrow("cannot make a PDF yet");
    api.post.mockRejectedValueOnce(refuse("invalid_mission", "At most 24 pages can be printed at once on this paper."));
    await expect(printMissionPdf({})).rejects.toThrow("At most 24 pages");
    api.post.mockRejectedValueOnce(new Error("Network Error"));
    await expect(printMissionPdf({})).rejects.toThrow("No connection to the server");
  });
});
