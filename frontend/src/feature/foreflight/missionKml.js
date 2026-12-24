import { backstopArrow, backstopPoints, backstopReading } from "../backstops/backstops";
import { phaseLineLabel } from "../phaseLines/phaseLines";
import { fromUtm, toUtmInZone, bandFor } from "../../utils/mgrs";
import {
  arrowLines,
  circlePoints,
  dashedLines,
  fromLocal,
  kmlColor,
  kmlDocument,
  kmlFolder,
  kmlLine,
  kmlPoint,
  kmlPolygon,
  M_PER_DEG,
  toLocal,
} from "./kml";
import { isSimpleRing } from "./simpleRing";

/*
 * The mission's layers for ForeFlight (docs/IOS_PLAN.md §3.2–3.4): its routes, its LZ/PZs with their graphics and backstops, its
 * control measures and an MGRS grid, each a KML file `{ text, skipped }`, `skipped` naming what could not be written (a ring that is
 * not simple). Pure, and held byte for byte to contracts/fixtures/foreflight/ for the native apps.
 */

const COLORS = {
  boundary: "#f97316",
  target: "#ef4444",
  rotor: "#64f338",
  pz: "#3b82f6",
  sector: "#ef4444",
  goAround: "#facc15",
  doghouse: "#ffffff",
  unit: "#2563eb",
  backstop: "#dc2626",
  casing: "#ffffff",
  flot: "#2563eb",
  phaseLine: "#0b0f14",
  grid: "#000000",
};

/** The UH-60L's rotor, when an aircraft names an airframe the mission does not know. */
export const DEFAULT_ROTOR_M = 16.357;

const num = (v) => (typeof v === "number" ? v : Number.NaN);

/** A place from `{lat, lon}`, `{lat, lng}` or `[lat, lon]`, or null. */
export const placeOf = (p) => {
  if (!p || typeof p !== "object") return null;
  const lat = Array.isArray(p) ? num(p[0]) : num(p.lat);
  const lon = Array.isArray(p) ? num(p[1]) : num(p.lon ?? p.lng);
  return Number.isFinite(lat) && Number.isFinite(lon) ? { lat, lon } : null;
};

const places = (list) => (Array.isArray(list) ? list.map(placeOf).filter(Boolean) : []);
const list = (v) => (Array.isArray(v) ? v : []);
const text = (v) => (typeof v === "string" ? v.trim() : "");

// --- Routes ---------------------------------------------------------------------------------------------------------------------

/** A route set's routes that can be drawn: two places or more, hidden ones too (as the GPX of a set takes them). */
const drawableRoutes = (set) => list(set?.routes).filter((route) => places(route?.points).length >= 2);

/** One Folder per route set, and in it one per route: its line through every point in its colour, its named points labelled. */
export const routesKml = (title, routeSets) => {
  const folders = [];
  list(routeSets).forEach((set) => {
    const routes = drawableRoutes(set);
    if (!routes.length) return;
    const inner = routes.map((route, r) => {
      const name = text(route.name) || `ROUTE ${r + 1}`;
      const points = list(route.points).filter(placeOf);
      const marks = [kmlLine(name, [points.map(placeOf)], { color: kmlColor(route.color, 1), width: 3, labelled: true })];
      points.forEach((p, i) => {
        if (p.kind !== "amps") return;
        marks.push(kmlPoint(text(p.name) || `WP${i + 1}`, placeOf(p), { color: kmlColor(route.color, 1), text: text(p.ptType) }));
      });
      return kmlFolder(name, marks);
    });
    folders.push(kmlFolder(text(set.name) || "ROUTES", inner));
  });
  return { text: kmlDocument(title, folders), skipped: [] };
};

// --- LZ/PZs ---------------------------------------------------------------------------------------------------------------------

/** The boundary an LZ/PZ was analysed for, else one drawn by hand. */
export const lzBoundary = (diagram) => {
  const analysed = places(diagram?.analysis?.detectedLZ);
  return analysed.length >= 3 ? analysed : places(diagram?.analysis?.customLZ);
};

const lzName = (diagram, i) => text(diagram?.name) || `LZ/PZ ${i + 1}`;

const lzFolder = (diagram, i, rotors, skipped) => {
  const name = lzName(diagram, i);
  const graphics = diagram?.graphics ?? {};
  const marks = [];
  const target = placeOf(diagram?.target);

  const boundary = lzBoundary(diagram);
  if (boundary.length >= 3) {
    if (isSimpleRing(boundary)) {
      marks.push(kmlPolygon(`${name} boundary`, boundary, { line: kmlColor(COLORS.boundary, 1), fill: kmlColor(COLORS.boundary, 0.2) }));
    } else {
      skipped.push(`${name}: its boundary crosses itself`);
    }
  }
  if (target) marks.push(kmlPoint(name, target, { color: kmlColor(COLORS.target, 1), scale: 1.2, text: text(diagram.target.mgrs) }));

  list(graphics.helicopters).forEach((helo, n) => {
    const at = placeOf(helo);
    if (!at) return;
    const diameter = num(rotors?.[helo.profileId]);
    const radius = (Number.isFinite(diameter) && diameter > 0 ? diameter : DEFAULT_ROTOR_M) / 2;
    marks.push(
      kmlLine(text(helo.label) || `Aircraft ${n + 1}`, [circlePoints(at, radius)], {
        color: kmlColor(COLORS.rotor, 1),
        text: text(helo.profileId),
      }),
    );
  });
  list(graphics.pzMarkers).forEach((pz) => {
    const at = placeOf(pz);
    const tip = placeOf({ lat: pz?.tipLat, lon: pz?.tipLon });
    const lines = at && tip ? arrowLines(at, tip) : null;
    if (lines) marks.push(kmlLine("PZ marker", lines, { color: kmlColor(COLORS.pz, 1), width: 3 }));
  });
  list(graphics.sectorsOfFire).forEach((sector, n) => {
    const ring = places(sector?.points);
    if (ring.length < 3) return;
    const label = `Sector of fire ${n + 1}`;
    if (!isSimpleRing(ring)) {
      skipped.push(`${name}: ${label} crosses itself`);
      return;
    }
    const color = sector.color || COLORS.sector;
    marks.push(kmlPolygon(label, ring, { line: kmlColor(color, 1), fill: kmlColor(color, 0.25) }));
  });
  list(graphics.goArounds).forEach((ga) => {
    const at = placeOf(ga);
    if (at) marks.push(kmlPoint(`Go-around ${ga.direction === "right" ? "right" : "left"}`, at, { color: kmlColor(COLORS.goAround, 1) }));
  });
  list(graphics.doghouses).forEach((dh) => {
    const at = placeOf(dh);
    if (!at) return;
    const words = [text(dh.id_val), text(dh.heading)].filter(Boolean).join(" ") || "Doghouse";
    const facts = [text(dh.time), text(dh.dist), text(dh.airspeed)].filter(Boolean).join(" · ");
    marks.push(kmlPoint(words, at, { color: kmlColor(COLORS.doghouse, 1), text: facts }));
  });
  list(graphics.units).forEach((unit) => {
    const at = placeOf(unit);
    if (at) marks.push(kmlPoint(text(unit.uniqueDesignation) || "Unit", at, { color: kmlColor(COLORS.unit, 1), text: text(unit.sidc) }));
  });
  list(graphics.backstops).forEach((backstop, n) => {
    const label = `Backstop ${n + 1}`;
    const line = backstopPoints(backstop);
    if (line.length >= 2) {
      const dashes = dashedLines(line);
      if (dashes.length) {
        marks.push(kmlLine(label, dashes, { color: kmlColor(COLORS.casing, 1), width: 5 }));
        marks.push(kmlLine(label, dashes, { color: kmlColor(COLORS.backstop, 1), width: 3 }));
      }
    }
    const arrow = backstopArrow(backstop, target ? [target.lat, target.lon] : null);
    const lines = arrow ? arrowLines(arrow.tail, arrow.tip) : null;
    if (lines) {
      const reading = backstopReading(arrow).text;
      marks.push(kmlLine(reading, lines, { color: kmlColor(COLORS.casing, 1), width: 5 }));
      marks.push(kmlLine(reading, lines, { color: kmlColor(COLORS.backstop, 1), width: 3, labelled: true }));
    }
  });
  return kmlFolder(name, marks);
};

/** One Folder per LZ/PZ: its boundary, target, aircraft rotor discs, PZ arrows, sectors, go-arounds, doghouses, units and backstops. */
export const lzsKml = (title, diagrams, rotors = {}) => {
  const skipped = [];
  const folders = list(diagrams).map((diagram, i) => lzFolder(diagram, i, rotors, skipped));
  return { text: kmlDocument(title, folders), skipped };
};

// --- Control measures -----------------------------------------------------------------------------------------------------------

/** A FLOT's scallops: half-circles a fixed size on the ground, on the right of the way it was drawn, or the left when flipped. */
export const SCALLOP_M = 300;

export const scallopLines = (points, flipped = false, diameterM = SCALLOP_M) => {
  if (points.length < 2) return [];
  const origin = points[0];
  const local = points.map((p) => toLocal(origin, p));
  const lines = [];
  for (let i = 1; i < local.length; i += 1) {
    const a = local[i - 1];
    const b = local[i];
    const leg = Math.hypot(b.x - a.x, b.y - a.y);
    if (!(leg > 0)) continue;
    const ux = (b.x - a.x) / leg;
    const uy = (b.y - a.y) / leg;
    const nx = flipped ? -uy : uy;
    const ny = flipped ? ux : -ux;
    const count = Math.max(1, Math.round(leg / diameterM));
    const step = leg / count;
    const r = step / 2;
    for (let k = 0; k < count; k += 1) {
      const cx = a.x + ux * (k + 0.5) * step;
      const cy = a.y + uy * (k + 0.5) * step;
      const arc = [];
      for (let s = 0; s <= 12; s += 1) {
        const t = Math.PI - (Math.PI * s) / 12;
        arc.push(fromLocal(origin, { x: cx + ux * r * Math.cos(t) + nx * r * Math.sin(t), y: cy + uy * r * Math.cos(t) + ny * r * Math.sin(t) }));
      }
      lines.push(arc);
    }
  }
  return lines;
};

/** Where a phase line's name goes beyond an end: `beyondM` on from `end`, the way the line leaves it from `before`. */
const beyond = (end, before, beyondM = 200) => {
  const d = toLocal(end, before);
  const length = Math.hypot(d.x, d.y);
  if (!(length > 0)) return end;
  return fromLocal(end, { x: (-d.x / length) * beyondM, y: (-d.y / length) * beyondM });
};

/** One Folder per set of lines: each FLOT blue with its scallops, each phase line black on white with `PL <NAME>` beyond its ends. */
export const measuresKml = (title, sets) => {
  const folders = [];
  list(sets).forEach((set) => {
    const marks = [];
    list(set?.flots).forEach((flot) => {
      const line = places(flot?.points);
      if (line.length < 2) return;
      marks.push(kmlLine("FLOT", [line, ...scallopLines(line, flot.flipped === true)], { color: kmlColor(COLORS.flot, 1), width: 3, labelled: true }));
    });
    list(set?.phaseLines).forEach((pl) => {
      const line = places(pl?.points);
      if (line.length < 2) return;
      const label = phaseLineLabel(pl);
      marks.push(kmlLine(label, [line], { color: kmlColor(COLORS.casing, 1), width: 8 }));
      marks.push(kmlLine(label, [line], { color: kmlColor(COLORS.phaseLine, 1), width: 4 }));
      const last = line.length - 1;
      marks.push(kmlPoint(label, beyond(line[0], line[1]), { color: kmlColor(COLORS.phaseLine, 1), scale: 0.6 }));
      marks.push(kmlPoint(label, beyond(line[last], line[last - 1]), { color: kmlColor(COLORS.phaseLine, 1), scale: 0.6 }));
    });
    if (marks.length) folders.push(kmlFolder(text(set.name) || "CONTROL MEASURES", marks));
  });
  return { text: kmlDocument(title, folders), skipped: [] };
};

// --- MGRS grid ------------------------------------------------------------------------------------------------------------------

/** Past this either way the grid's lines are 10 km apart, and past GRID_MAX_KM there is no grid. */
export const GRID_FINE_MAX_KM = 100;
export const GRID_MAX_KM = 1000;

const SAMPLE_M = 10000;

/** A line cut to a box of latitude and longitude (the parts inside it), by its segments. */
const clipToBox = (points, box) => {
  const inside = (p) => p.lat >= box.south && p.lat <= box.north && p.lon >= box.west && p.lon <= box.east;
  const runs = [];
  let run = [];
  for (let i = 1; i < points.length; i += 1) {
    const a = points[i - 1];
    const b = points[i];
    // Liang–Barsky on the segment a→b.
    let t0 = 0;
    let t1 = 1;
    const dLat = b.lat - a.lat;
    const dLon = b.lon - a.lon;
    const edges = [
      [-dLon, a.lon - box.west],
      [dLon, box.east - a.lon],
      [-dLat, a.lat - box.south],
      [dLat, box.north - a.lat],
    ];
    let out = false;
    for (const [p, q] of edges) {
      if (p === 0) {
        if (q < 0) out = true;
      } else {
        const r = q / p;
        if (p < 0) t0 = Math.max(t0, r);
        else t1 = Math.min(t1, r);
      }
    }
    if (out || t0 > t1) {
      if (run.length >= 2) runs.push(run);
      run = [];
      continue;
    }
    const start = t0 === 0 ? a : { lat: a.lat + dLat * t0, lon: a.lon + dLon * t0 };
    const end = t1 === 1 ? b : { lat: a.lat + dLat * t1, lon: a.lon + dLon * t1 };
    if (!run.length) run.push(start);
    run.push(end);
    if (t1 < 1 || !inside(b)) {
      if (run.length >= 2) runs.push(run);
      run = [];
    }
  }
  if (run.length >= 2) runs.push(run);
  return runs;
};

const range = (from, to, step) => {
  const out = [];
  for (let v = Math.ceil(from / step) * step; v <= to; v += step) out.push(v);
  return out;
};

const samples = (from, to) => {
  const inner = range(from, to, SAMPLE_M).filter((v) => v > from && v < to);
  return [from, ...inner, to];
};

/** The box's size in km, east to west at its middle and south to north. */
const boxKm = (box) => {
  const mid = (box.south + box.north) / 2;
  return {
    wide: ((box.east - box.west) * M_PER_DEG * Math.cos((mid * Math.PI) / 180)) / 1000,
    high: ((box.north - box.south) * M_PER_DEG) / 1000,
  };
};

/** The grid's lines in one zone and one hemisphere's part of the box: `{ lines: [{points, label, major}], zone }`. */
const zoneGrid = (zone, part, spacing) => {
  const hemisphere = part.south >= 0 ? "N" : "S";
  const corners = [
    [part.south, part.west],
    [part.south, part.east],
    [part.north, part.west],
    [part.north, part.east],
    [part.south, (part.west + part.east) / 2],
    [part.north, (part.west + part.east) / 2],
    [(part.south + part.north) / 2, part.west],
    [(part.south + part.north) / 2, part.east],
  ].map(([lat, lon]) => toUtmInZone(lat, lon, zone));
  if (corners.some((c) => !c)) return [];
  const eMin = Math.min(...corners.map((c) => c.easting));
  const eMax = Math.max(...corners.map((c) => c.easting));
  const nMin = Math.min(...corners.map((c) => c.northing));
  const nMax = Math.max(...corners.map((c) => c.northing));
  const at = (e, n) => fromUtm(zone, hemisphere, e, n);
  const lines = [];
  const digits = (v) => {
    const km = Math.floor(v / 1000);
    return spacing === 10000 ? String(Math.floor(km / 10) % 10) : String(km % 100).padStart(2, "0");
  };
  range(eMin, eMax, spacing).forEach((e) => {
    clipToBox(samples(nMin, nMax).map((n) => at(e, n)), part).forEach((run) => lines.push({ points: run, label: digits(e), major: e % 10000 === 0 }));
  });
  range(nMin, nMax, spacing).forEach((n) => {
    clipToBox(samples(eMin, eMax).map((e) => at(e, n)), part).forEach((run) => lines.push({ points: run, label: digits(n), major: n % 10000 === 0 }));
  });
  return lines;
};

/**
 * MGRS grid lines over a box `{south, west, north, east}`: 1 km apart over a box up to GRID_FINE_MAX_KM either way, else 10 km, and
 * none past GRID_MAX_KM. In each standard zone (Norway's and Svalbard's exceptions are not drawn), each line labelled with its
 * principal digits at its first end. `{ text, skipped, name }`, `name` naming the zones; null for no grid.
 */
export const gridKml = (title, box) => {
  if (!box || ![box.south, box.west, box.north, box.east].every(Number.isFinite)) return null;
  if (box.south >= box.north || box.west >= box.east || box.south < -80 || box.north > 84) return null;
  const { wide, high } = boxKm(box);
  if (wide > GRID_MAX_KM || high > GRID_MAX_KM) return null;
  const spacing = wide <= GRID_FINE_MAX_KM && high <= GRID_FINE_MAX_KM ? 1000 : 10000;
  const mid = (box.south + box.north) / 2;
  const folders = [];
  const names = [];
  const firstZone = Math.floor((box.west + 180) / 6) + 1;
  const lastZone = Math.min(60, Math.floor((box.east + 180) / 6) + 1);
  for (let zone = Math.max(1, firstZone); zone <= lastZone; zone += 1) {
    const zoneWest = (zone - 1) * 6 - 180;
    const west = Math.max(box.west, zoneWest);
    const east = Math.min(box.east, zoneWest + 6);
    if (!(west < east)) continue;
    const parts = [
      { south: box.south, north: Math.min(box.north, 0) },
      { south: Math.max(box.south, 0), north: box.north },
    ].filter((p) => p.south < p.north);
    const marks = [];
    parts.forEach((p) => {
      zoneGrid(zone, { ...p, west, east }, spacing).forEach((line) => {
        const color = kmlColor(COLORS.grid, line.major ? 0.8 : 0.5);
        marks.push(kmlLine(line.label, [line.points], { color, width: line.major ? 2 : 1 }));
        marks.push(kmlPoint(line.label, line.points[0], { color, scale: 0.5 }));
      });
    });
    if (!marks.length) continue;
    const zoneName = `${zone}${bandFor(mid)}`;
    names.push(zoneName);
    folders.push(kmlFolder(`Zone ${zoneName}`, marks));
  }
  if (!folders.length) return null;
  const name = `MGRS ${names.join(" ")}`;
  return { text: kmlDocument(title || name, folders), skipped: [], name };
};
