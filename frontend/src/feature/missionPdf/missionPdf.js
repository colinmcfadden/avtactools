import api from "../auth/api";
import { mgrsGrid, principalDigits } from "../mgrsGrid/mgrsGrid";
import { computeRoutePlan, defaultRoutePlan, formatClock, formatDuration, planPoints } from "../msnxImport/routeCalc";
import { lzMeasureFor } from "../lzMeasure/lzMeasure";
import { flightDataWithLegs, lzLegs } from "../routeDoghouses/lzLegs";
import { landingHeadingOf, slopeCallFor } from "../terrain/slopeCall";
import { RADAR_TYPES } from "../threats/threatModel";
import { slopeWindFor } from "../weather/useWeather";
import { getDistanceFeet, getPolygonArea } from "../../utils/Helpers";
import { toMgrs } from "../../utils/mgrs";

/*
 * The whole mission as a landscape PDF, from the top bar's Export menu, for a simulator or a crew's situational awareness: an
 * overview fitted to the mission with an index of the pages, pages at a set scale over the routes, then a nav log for each route
 * and tables of the threats and LZ/PZs (POST /api/mission/pdf, which draws and prints them: backend/brief/mission.py).
 *
 * Here: what is planned, gathered from what the map shows; the overview's scale; which pages cover the routes and what lies round
 * each; the MGRS grid over each page (mgrsGrid.js, the map's own); and the tables' words, from the planner the route panel shows
 * (computeRoutePlan). The server only draws. Nothing is kept.
 */

const RAD = Math.PI / 180;
const R = 6378137; // Web Mercator's sphere, which the server's pages are drawn in
const M_PER_IN = 0.0254;

/**
 * Each paper, landscape, in inches: its size, the map's box on a page, and the most pages at a set scale printed at once. The server
 * draws a page to the same box (brief/mission.py's PAPERS; both held to contracts/fixtures/brief/mission-layouts.json), so a page's
 * scale holds on paper. The box leaves the margins, a column of 1.95 in beside the map and a gap of 0.15 in. The pages are drawn while
 * the request waits, so a larger paper prints fewer at once.
 */
export const MISSION_PAPERS = {
  letter: { title: "Letter", width: 11, height: 8.5, mapWidth: 7.85, mapHeight: 7.14, maxPages: 24 },
  tabloid: { title: "Tabloid", width: 17, height: 11, mapWidth: 13.85, mapHeight: 9.64, maxPages: 12 },
  a4: { title: "A4", width: 11.69, height: 8.27, mapWidth: 8.54, mapHeight: 6.91, maxPages: 24 },
  a3: { title: "A3", width: 16.54, height: 11.69, mapWidth: 13.39, mapHeight: 10.33, maxPages: 12 },
};
export const MISSION_SCALES = [50000, 100000];
/** Pages overlap their neighbours by this on paper, each side, so what lies on an edge is on both. */
export const OVERLAP_CM = 1;
/** Grid lines at least this far apart on paper: 1 km lines at 1:50,000 and 1:100,000, 10 km lines on a smaller-scale overview. */
const GRID_GAP_CM = 0.8;
/** The overview's scale is the first of these (times a power of ten) that holds the whole mission, with a margin round it. */
const NICE = [1, 1.25, 1.5, 2, 2.5, 3, 4, 5, 6, 7.5];
const OVERVIEW_MARGIN = 1.1;
const OVERVIEW_MIN = 25000;
const OVERVIEW_MAX = 20000000;

const finite = (v) => typeof v === "number" && Number.isFinite(v);
const round6 = (v) => Math.round(v * 1e6) / 1e6;
const at = (lat, lon) => [round6(lat), round6(lon)];
const isPlace = (p) => finite(p?.lat) && finite(p?.lon) && Math.abs(p.lat) < 85;
const pairOf = (p) => (Array.isArray(p) && finite(p[0]) && finite(p[1]) && Math.abs(p[0]) < 85 ? at(p[0], p[1]) : null);
const clampLat = (lat) => Math.max(-85, Math.min(85, lat));
const mercX = (lon) => R * lon * RAD;
const mercY = (lat) => R * Math.log(Math.tan(Math.PI / 4 + (clampLat(lat) * RAD) / 2));
const latOf = (y) => (2 * Math.atan(Math.exp(y / R)) - Math.PI / 2) / RAD;
const lonOf = (x) => x / R / RAD;
const withCommas = (n) => Math.round(n).toLocaleString("en-US");
const pad3 = (deg) => String(((Math.round(deg) % 360) + 360) % 360).padStart(3, "0");
const words = (v) => (typeof v === "string" ? v.trim() : "");

/** A route point's mark on the map, as the map draws it (MsnxRouteLayer's createIcon): null for a shaping point. */
export const pointShape = (point) => {
  if (point?.kind) {
    if (point.kind === "shaping") return null;
    if (point.ptType === "ip") return "square";
    if (point.ptType === "target") return "triangle";
    return "circle";
  }
  if (point?.role === "waypoint") return null;
  if (point?.role === "start") return "circle";
  if (point?.role === "release") return "triangle";
  return "diamond";
};

/** A route that can be drawn: shown on the map, two points at least, every point a place. */
const drawable = (route) => route && route.visible !== false && Array.isArray(route.points) && route.points.length >= 2
  && route.points.every(isPlace);

/**
 * What is planned and shown on the map, in the shapes the server draws: the routes and their named points, the control measures,
 * the threats and their rings, the LZ/PZs (target and boundary) and the local points of the sets shown.
 */
export const missionGeometry = ({ routes = [], flots = [], phaseLines = [], threats = [], lzs = [], pointSets = [] } = {}) => ({
  routes: routes.filter(drawable).map((route) => ({
    id: String(route.id ?? ""),
    name: words(route.name) || "ROUTE",
    color: route.color,
    line: route.points.map((p) => at(p.lat, p.lon)),
    points: route.points
      .filter((p) => pointShape(p) && words(p.name))
      .map((p) => ({ name: words(p.name), lat: round6(p.lat), lon: round6(p.lon), shape: pointShape(p) })),
  })),
  flots: flots
    .filter((f) => Array.isArray(f?.points) && f.points.filter(isPlace).length >= 2)
    .map((f) => ({ points: f.points.filter(isPlace).map((p) => at(p.lat, p.lon)), flipped: f.flipped === true })),
  phaseLines: phaseLines
    .filter((l) => Array.isArray(l?.points) && l.points.filter(isPlace).length >= 2)
    .map((l) => ({ name: words(l.name), points: l.points.filter(isPlace).map((p) => at(p.lat, p.lon)) })),
  threats: threats
    .filter((t) => t && t.visible !== false && isPlace(t))
    .map((t) => ({
      name: words(t.name) || "Threat",
      lat: round6(t.lat),
      lon: round6(t.lon),
      color: t.color,
      rings: (Array.isArray(t.radars) ? t.radars : [])
        .filter((r) => r && r.showRangeRings !== false && finite(r.rangeNmi) && r.rangeNmi > 0)
        .map((r) => ({ kind: r.type === RADAR_TYPES.engagement ? "engagement" : "detection", nm: r.rangeNmi })),
    })),
  lzs: lzs
    .filter((d) => isPlace(d?.target))
    .map((d) => {
      const boundary = [d.analysis?.detectedLZ, d.analysis?.customLZ].find((b) => Array.isArray(b) && b.filter(pairOf).length >= 3);
      return { name: words(d.name) || "LZ/PZ", lat: round6(d.target.lat), lon: round6(d.target.lon), boundary: boundary ? boundary.map(pairOf).filter(Boolean) : null };
    }),
  localPoints: pointSets
    .filter((set) => set && set.visible !== false && Array.isArray(set.points))
    .flatMap((set) => set.points.filter(isPlace).map((p) => ({ name: words(p.name), lat: round6(p.lat), lon: round6(p.lon), color: set.color }))),
});

/** Whether anything is planned to print. */
export const hasPlan = (geometry) =>
  ["routes", "flots", "phaseLines", "threats", "lzs", "localPoints"].some((key) => geometry?.[key]?.length > 0);

/**
 * The mission's extent, `{ south, west, north, east }`: its routes, control measures, threats (not their rings) and LZ/PZs; the local
 * points only where nothing else is planned (a set of them can be a whole region's). Null for nothing.
 */
export const missionExtent = (geometry) => {
  const places = [
    ...geometry.routes.flatMap((r) => r.line),
    ...geometry.flots.flatMap((f) => f.points),
    ...geometry.phaseLines.flatMap((l) => l.points),
    ...geometry.threats.map((t) => [t.lat, t.lon]),
    ...geometry.lzs.flatMap((l) => [[l.lat, l.lon], ...(l.boundary ?? [])]),
  ];
  const all = places.length > 0 ? places : geometry.localPoints.map((p) => [p.lat, p.lon]);
  if (all.length === 0) return null;
  const lats = all.map((p) => p[0]);
  const lons = all.map((p) => p[1]);
  return { south: Math.min(...lats), north: Math.max(...lats), west: Math.min(...lons), east: Math.max(...lons) };
};

/** The first nice scale (NICE times a power of ten) at least `scale`. */
export const niceScale = (scale) => {
  const power = 10 ** Math.floor(Math.log10(scale));
  const step = NICE.find((n) => n * power >= scale - 1e-6);
  return step ? step * power : 10 * power;
};

/** A page's ground box in Web Mercator metres round `[lat, lon]`: the server's page is true to its scale at its middle. */
const pageBox = (centre, scale, paper) => {
  const cos = Math.cos(centre[0] * RAD);
  const halfX = (paper.mapWidth * M_PER_IN * scale) / 2 / cos;
  const halfY = (paper.mapHeight * M_PER_IN * scale) / 2 / cos;
  const x = mercX(centre[1]);
  const y = mercY(centre[0]);
  return { x0: x - halfX, x1: x + halfX, y0: y - halfY, y1: y + halfY };
};

/** The box as `{ south, west, north, east }`, `grow` of its size added round it. */
const boundsOf = (box, grow = 0) => {
  const dx = (box.x1 - box.x0) * grow;
  const dy = (box.y1 - box.y0) * grow;
  return { south: latOf(box.y0 - dy), north: latOf(box.y1 + dy), west: lonOf(box.x0 - dx), east: lonOf(box.x1 + dx) };
};

/** Page 1: its middle and its scale, the first nice scale at which the whole mission fits the map's box with a margin. */
export const overviewOf = (geometry, paper) => {
  const extent = missionExtent(geometry);
  if (!extent) return null;
  const x0 = mercX(extent.west);
  const x1 = mercX(extent.east);
  const y0 = mercY(extent.south);
  const y1 = mercY(extent.north);
  const centre = at(latOf((y0 + y1) / 2), lonOf((x0 + x1) / 2));
  const cos = Math.cos(centre[0] * RAD);
  const fit = Math.max(((x1 - x0) * cos) / (paper.mapWidth * M_PER_IN), ((y1 - y0) * cos) / (paper.mapHeight * M_PER_IN)) * OVERVIEW_MARGIN;
  return { centre, scale: Math.min(OVERVIEW_MAX, Math.max(OVERVIEW_MIN, niceScale(fit))) };
};

const DIRECTIONS = { nw: [-1, -1], n: [-1, 0], ne: [-1, 1], w: [0, -1], e: [0, 1], sw: [1, -1], s: [1, 0], se: [1, 1] };

/**
 * The pages at `scale` that cover the routes and the LZ/PZs, as a map book's: a grid of cells over them, each page centred on its cell
 * and overlapping its neighbours by OVERLAP_CM each side, only the cells a route or an LZ/PZ reaches kept, numbered from 2 (the
 * overview is page 1) a row at a time from the north-west. The cells are laid out in Web Mercator at the latitude nearest the equator,
 * where a page covers the least of it, so a page further from the equator always covers its whole cell.
 *
 * Returns `{ pages, wanted }`: each page `{ n, row, col, centre, cell, neighbours, covers }` (its cell's corners from its north-west
 * corner round to the east; its neighbours' numbers by direction; what is on it, in words), and how many pages the mission needs.
 * With more than `paper.maxPages` none are returned.
 */
export const pagesOf = (geometry, paper, scale) => {
  const routes = geometry.routes;
  const places = [...routes.flatMap((r) => r.line), ...geometry.lzs.map((l) => [l.lat, l.lon])];
  if (places.length === 0) return { pages: [], wanted: 0 };
  const lats = places.map((p) => p[0]);
  const lons = places.map((p) => p[1]);
  const south = Math.min(...lats);
  const north = Math.max(...lats);
  const nearest = south <= 0 && north >= 0 ? 0 : Math.min(Math.abs(south), Math.abs(north));
  const cos = Math.cos(nearest * RAD);
  const overlap = (2 * OVERLAP_CM) / 100;
  const stepX = ((paper.mapWidth * M_PER_IN - overlap) * scale) / cos;
  const stepY = ((paper.mapHeight * M_PER_IN - overlap) * scale) / cos;
  const x0 = mercX(Math.min(...lons));
  const x1 = mercX(Math.max(...lons));
  const y0 = mercY(south);
  const y1 = mercY(north);
  const cols = Math.max(1, Math.ceil((x1 - x0) / stepX));
  const rows = Math.max(1, Math.ceil((y1 - y0) / stepY));
  const left = (x0 + x1) / 2 - (cols * stepX) / 2;
  const top = (y0 + y1) / 2 + (rows * stepY) / 2;
  const cellOf = (lat, lon) => {
    const col = Math.floor((mercX(lon) - left) / stepX);
    const row = Math.floor((top - mercY(lat)) / stepY);
    return col >= 0 && col < cols && row >= 0 && row < rows ? row * cols + col : null;
  };

  // What each cell holds: for each route, the named points in it, or the named points either side of where it passes through.
  const cells = new Map();
  const cellAt = (key) => {
    if (!cells.has(key)) cells.set(key, { routes: new Map(), lzs: [] });
    return cells.get(key);
  };
  const step = Math.min(stepX, stepY) / 8;
  const betweens = routes.map((route, r) => {
    const names = new Map(route.points.map((q) => [`${q.lat},${q.lon}`, q.name]));
    const nameAt = (i) => names.get(`${route.line[i][0]},${route.line[i][1]}`);
    const named = route.line.map((_, i) => (nameAt(i) ? i : -1)).filter((i) => i >= 0);
    const note = (key, segment) => {
      const cell = cellAt(key);
      if (!cell.routes.has(r)) cell.routes.set(r, { names: new Set(), first: segment });
    };
    route.line.forEach((p, i) => {
      const key = cellOf(p[0], p[1]);
      if (key !== null) {
        note(key, i);
        if (nameAt(i)) cellAt(key).routes.get(r).names.add(nameAt(i));
      }
      if (i === 0) return;
      const [lat0, lon0] = route.line[i - 1];
      const length = Math.hypot(mercX(p[1]) - mercX(lon0), mercY(p[0]) - mercY(lat0));
      const n = Math.ceil(length / step);
      for (let k = 1; k < n; k += 1) {
        const t = k / n;
        const inner = cellOf(latOf(mercY(lat0) + (mercY(p[0]) - mercY(lat0)) * t), lon0 + (p[1] - lon0) * t);
        if (inner !== null) note(inner, i - 1);
      }
    });
    // The named points either side of a segment (from point `segment` to the next).
    return (segment) => {
      const before = [...named].reverse().find((i) => i <= segment);
      const after = named.find((i) => i > segment);
      return [before, after].map((i) => (i === undefined ? null : nameAt(i)));
    };
  });
  geometry.lzs.forEach((lz) => {
    const key = cellOf(lz.lat, lz.lon);
    if (key !== null) cellAt(key).lzs.push(lz.name);
  });

  const wanted = cells.size;
  if (wanted > paper.maxPages) return { pages: [], wanted };
  const keys = [...cells.keys()].sort((a, b) => a - b);
  const numbers = new Map(keys.map((key, i) => [key, i + 2]));
  const pages = keys.map((key) => {
    const row = Math.floor(key / cols);
    const col = key % cols;
    const cx = left + (col + 0.5) * stepX;
    const cy = top - (row + 0.5) * stepY;
    const corner = (dx, dy) => at(latOf(cy + dy * stepY / 2), lonOf(cx + dx * stepX / 2));
    const neighbours = {};
    Object.entries(DIRECTIONS).forEach(([dir, [dr, dc]]) => {
      const r = row + dr;
      const c = col + dc;
      const n = r >= 0 && r < rows && c >= 0 && c < cols ? numbers.get(r * cols + c) : undefined;
      if (n) neighbours[dir] = n;
    });
    const held = cells.get(key);
    const covers = [...held.routes.entries()].map(([r, { names, first }]) => {
      const route = routes[r];
      if (names.size > 0) return `${route.name}: ${[...names].join(", ")}`;
      const [before, after] = betweens[r](first);
      return before && after ? `${route.name}, between ${before} and ${after}` : route.name;
    });
    held.lzs.forEach((name) => covers.push(name));
    return {
      n: numbers.get(key),
      row,
      col,
      centre: at(latOf(cy), lonOf(cx)),
      cell: [corner(-1, 1), corner(1, 1), corner(1, -1), corner(-1, -1)],
      neighbours,
      covers,
    };
  });
  return { pages, wanted };
};

/** The 100 km squares ("16S GD") over a box, from points across it. */
const squaresOver = (box) => {
  const found = [];
  for (let i = 0; i <= 4; i += 1) {
    for (let j = 0; j <= 4; j += 1) {
      const grid = toMgrs(latOf(box.y0 + ((box.y1 - box.y0) * i) / 4), lonOf(box.x0 + ((box.x1 - box.x0) * j) / 4));
      const square = grid ? grid.split(" ").slice(0, 2).join(" ") : null;
      if (square && !found.includes(square)) found.push(square);
    }
  }
  return found;
};

/**
 * The MGRS grid over a page at `scale`, worked out with the map's own grid (mgrsGrid.js): 1 km lines where they print at least
 * GRID_GAP_CM apart, else 10 km, else the 100 km squares; each line with its principal digits in kilometres ("66" for 766 000, "60"
 * for a 10 km line at 760 000), and the squares the page is on. The server draws the lines and puts the digits at the page's edges.
 */
export const pageGrid = (centre, scale, paper) => {
  const box = pageBox(centre, scale, paper);
  const unit = (scale * GRID_GAP_CM) / 100 / 70; // mgrsGrid draws lines at least 70 of its pixels apart
  const grid = mgrsGrid(boundsOf(box, 0.02), unit, { maxLines: 3000, maxPoints: 120000, maxLabels: 0, tolerancePx: 0.25 });
  const digits = grid.spacing === 1000 || grid.spacing === 10000;
  return {
    spacing: grid.spacing,
    lines: grid.lines.map((line) => ({
      kind: line.kind,
      axis: line.axis ?? null,
      text: line.kind !== "zone" && digits ? principalDigits(line.value, 1000) : null,
      points: line.points.map(([lat, lon]) => at(lat, lon)),
    })),
    squares: squaresOver(box),
  };
};

// -- The tables ----------------------------------------------------------------------------------------------------------------

const TYPE_WORDS = { ip: "IP", target: "Target", turn: "Checkpoint" };
const SPEED_WORDS = { indicated: "KIAS", true: "KTAS", ground: "kt GS" };

const altitudeWords = (p) => {
  if (!finite(p.value)) return "";
  const ref = p.ref === "msl" ? "MSL" : "AGL";
  const other = p.ref === "msl" ? (finite(p.aglFt) ? ` · ${withCommas(p.aglFt)}' AGL` : "") : finite(p.mslFt) ? ` · ${withCommas(p.mslFt)}' MSL` : "";
  return `${withCommas(p.value)}' ${ref}${other}`;
};

const airspeedWords = (airspeed) => (finite(airspeed?.value) ? `${withCommas(airspeed.value)} ${SPEED_WORDS[airspeed.type] ?? "kt"}` : "");

/**
 * A route's nav log, as the route panel plans it (computeRoutePlan with the route's plan and ground elevations): a row for each route
 * point, the leg arriving at it and the time since the start, and the totals. Null for a route with fewer than two route points.
 */
export const navLog = (route) => {
  if (!Array.isArray(route?.points) || !route.points.every(isPlace)) return null;
  const plan = { ...defaultRoutePlan(), ...route.plan };
  const result = computeRoutePlan(route, plan, route.elevations || {});
  if (result.points.length < 2) return null;
  const rows = result.points.map((p, i) => {
    const first = i === 0;
    return [
      String(i + 1),
      words(p.name) || `PT${i + 1}`,
      TYPE_WORDS[p.ptType] ?? "",
      toMgrs(p.lat, p.lon) ?? "",
      first || !finite(p.legCourseTrueDeg) ? "" : `${pad3(p.legCourseTrueDeg)}°T`,
      first || !finite(p.legDistNm) ? "" : `${p.legDistNm.toFixed(1)} nm`,
      first ? "" : formatDuration(p.legTimeSec),
      formatDuration(p.elapsedSec),
      p.clockTime ? formatClock(p.clockTime) : "",
      altitudeWords(p),
      first ? "" : airspeedWords(p.airspeed),
      first ? "" : finite(p.legGsKts) ? `${Math.round(p.legGsKts)} kt` : "--",
    ];
  });
  const { totals } = result;
  const fuel = finite(totals.fuelLb) ? ` · ${withCommas(totals.fuelLb)} lb` : "";
  return {
    name: words(route.name) || "ROUTE",
    summary: [plan.aircraft, plan.date || null, `${rows.length} route points`].filter(Boolean).join(" · "),
    totals: `Total ${totals.distNm.toFixed(1)} nm · ${formatDuration(totals.timeSec)}${fuel}`,
    rows,
    notes: result.warnings,
  };
};

const rangeOf = (threat, type) => {
  const radar = (Array.isArray(threat.radars) ? threat.radars : []).find((r) => r?.type === type);
  return radar && finite(radar.rangeNmi) ? `${radar.rangeNmi} nm` : "";
};

/** The threats shown: name, grid, detection and engagement ranges, and what is noted of each. */
export const threatRows = (threats) =>
  threats
    .filter((t) => t && t.visible !== false && isPlace(t))
    .map((t) => [
      words(t.name) || "Threat",
      toMgrs(t.lat, t.lon) ?? "",
      rangeOf(t, RADAR_TYPES.detection),
      rangeOf(t, RADAR_TYPES.engagement),
      [words(t.information), words(t.source)].filter(Boolean).join(" · "),
    ]);

const nonBlank = (v) => v !== null && v !== undefined && String(v).trim() !== "";

/**
 * The LZ/PZs: grid, elevation, size (the LZ's measured length and width and its area, as the map's orange line and the LZ/PZ panel
 * say them) and the slope call the panel makes, at the landing heading (a route's leg into it where one arrives, lzLegs.js) and with
 * the wind of the weather report its tiles show, where it is this one's.
 */
export const lzRows = (lzs, routes = [], winds = null) =>
  lzs
    .filter((d) => isPlace(d?.target))
    .map((d) => {
      const analysis = d.analysis ?? {};
      const grid = nonBlank(d.target.mgrs) ? d.target.mgrs.trim() : toMgrs(d.target.lat, d.target.lon) ?? "";
      const raw = nonBlank(analysis.gridElevation) ? analysis.gridElevation : analysis.results?.elevation;
      const elevation = nonBlank(raw) && Number.isFinite(Number(raw)) ? `${withCommas(Number(raw))}' MSL` : "";
      let size = "Not analysed";
      if (Array.isArray(analysis.detectedLZ) && analysis.detectedLZ.length >= 3) {
        const line = lzMeasureFor(d.graphics?.measurements, analysis.detectedLZ);
        const feet = (a, b) => withCommas(getDistanceFeet(a.lat, a.lon, b.lat, b.lon));
        size = `${line ? `${feet(line.corner, line.lengthTip)} × ${feet(line.corner, line.widthTip)} ft · ` : ""}${withCommas(getPolygonArea(analysis.detectedLZ))} ft²`;
      }
      const flight = flightDataWithLegs(d.flightData, lzLegs(d.target, routes));
      const heading = landingHeadingOf(flight?.landing_hdg);
      let slope = "Not measured: analyse the LZ/PZ";
      if (analysis.terrainData?.stats) {
        const call = slopeCallFor(analysis.terrainData, { landingHdg: flight?.landing_hdg, wind: slopeWindFor(winds, d.target) });
        slope = [`${call.label} · max ${call.max.toFixed(1)}°`, ...call.lines].filter(Boolean).join(" · ");
      }
      return [words(d.name) || "LZ/PZ", grid, elevation, size, heading === null ? "" : `${pad3(heading)}°`, slope];
    });

// -- The request ---------------------------------------------------------------------------------------------------------------

/**
 * What the dialog shows before anything is printed: the overview and the pages for a paper and scale. `pages` is empty, and `wanted`
 * says how many there would be, where they are more than the paper prints at once.
 */
export const missionLayout = (geometry, paperId, scale) => {
  const paper = MISSION_PAPERS[paperId] ?? MISSION_PAPERS.letter;
  const overview = hasPlan(geometry) ? overviewOf(geometry, paper) : null;
  const { pages, wanted } = overview ? pagesOf(geometry, paper, scale) : { pages: [], wanted: 0 };
  return { paper, overview, pages, wanted, tooMany: wanted > paper.maxPages };
};

/**
 * The body of POST /api/mission/pdf: the dialog's choices, what is planned, the overview with its index of the pages, each page with
 * its grid, and the tables. `routes`, `threats` and `lzs` are the app's own, for the tables; `geometry` is missionGeometry's.
 */
export const missionPdfBody = ({ name, paper: paperId, scale, map, geometry, routes = [], threats = [], lzs = [], winds = null }) => {
  const { paper, overview, pages } = missionLayout(geometry, paperId, scale);
  if (!overview) return null;
  const shownRoutes = routes.filter((route) => route && route.visible !== false);
  return {
    name,
    paper: paperId,
    scale,
    map,
    geometry,
    overview: {
      ...overview,
      grid: pageGrid(overview.centre, overview.scale, paper),
      index: pages.map((page) => ({ n: page.n, corners: page.cell })),
    },
    pages: pages.map((page) => ({ ...page, grid: pageGrid(page.centre, scale, paper) })),
    tables: {
      navLogs: shownRoutes.map(navLog).filter(Boolean),
      threats: threatRows(threats),
      lzs: lzRows(lzs, shownRoutes, winds),
    },
  };
};

const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;

/** "Overview and 6 pages at 1:50,000 · 2 nav logs · 3 threats · 2 LZ/PZs" */
export const describeMissionPdf = ({ pages, scale, navLogs = 0, threats = 0, lzs = 0 }) => {
  const maps = pages > 0 ? `Overview and ${plural(pages, "page")} at 1:${scale.toLocaleString("en-US")}` : "Overview";
  const tables = [navLogs && plural(navLogs, "nav log"), threats && plural(threats, "threat"), lzs && `${lzs} LZ/PZ${lzs === 1 ? "" : "s"}`].filter(Boolean);
  return [maps, ...tables].join(" · ");
};

/** The file's name: what the person called it, or the mission's. */
export const missionPdfFileName = (name) => `${String(name ?? "").replace(/[^A-Za-z0-9 _-]+/g, "").trim() || "mission"} map.pdf`;

const PDF_WORDS = {
  pdf_unavailable: "The mission PDF is printed on the server, which cannot make a PDF yet.",
  pdf_failed: "The PDF could not be made. Try again in a moment.",
  invalid_mission: "The mission could not be printed.",
  too_large: "The mission is too large to print at once. Choose a smaller scale or larger paper.",
  feature_disabled: "Exports are not turned on for your account.",
};

/** The mission printed (POST /api/mission/pdf): a Blob of the PDF, or an Error in the app's words. */
export const printMissionPdf = async (body) => {
  try {
    const response = await api.post("/mission/pdf", body, { responseType: "blob" });
    return response.data;
  } catch (error) {
    let answer = null;
    try {
      answer = JSON.parse(await error.response?.data?.text?.());
    } catch {
      answer = null;
    }
    const code = answer?.code ?? null;
    const words_ = code === "invalid_mission" && answer?.error ? answer.error : PDF_WORDS[code];
    throw new Error(words_ ?? (error.response ? "The PDF could not be made." : "No connection to the server: the PDF needs one."));
  }
};
