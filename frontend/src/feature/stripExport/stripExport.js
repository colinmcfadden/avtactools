import api from "../auth/api";
import { stripChartsOfRoutes } from "../brief/compile";
import { stripGrid } from "../brief/stripGrid";
import { planPoints } from "../msnxImport/routeCalc";
import { routeDoghouses } from "../routeDoghouses/routeDoghouses";
import { routeTicks } from "../routeTicks/routeTicks";

/*
 * Strip charts on their own, from the top bar's Export menu (docs/STRIP_CHARTS.md): the routes on the map cut into strips as
 * the brief cuts its own (compile.js's stripChartsOfRoutes), each with its MGRS grid and, as the person has them on in the
 * Layers control, each leg's doghouse and the tick marks; the server draws them on a public-domain base map with the
 * person's own map layers over it and prints them (POST /api/strips/pdf). Nothing here is kept: the strips are worked out
 * as the PDF is asked for.
 */

const R_METRES = 3440.065 * 1852; // the planner's sphere, as compile.js measures a strip
const RAD = Math.PI / 180;

/** A leg's doghouse goes on a strip that holds at least this share of the strip's length of it, or nearly all of the leg. */
const MIN_RUN = 0.1;
/**
 * How near, in metres, a place must be to the strip's own piece of the route to be drawn on it: a tick is placed along the line
 * as the map draws it (Mercator), a few tens of metres off the strip's straight line on a long leg; a doghouse's run is measured
 * on the route's own points, which the strip's piece is made of, so it lies on it.
 */
const TICK_NEAR_M = 60;
const LEG_NEAR_M = 5;

/**
 * How many strips a page, the size each is cut and printed to (cm), and the most printed at once, by paper: the server lays them
 * out to the same table (brief/pages.py's STRIP_LAYOUTS; both held to contracts/fixtures/brief/strip-layouts.json). Three are the
 * brief's strip, to cut out; one fills a portrait page; two are kneeboard cards side by side on a landscape page, each with its own
 * heading and markings, to cut in half (the owner, 2026-12-07: the brief's strips are too narrow to see what is round the route).
 * A larger strip is more map tiles to fetch, and the PDF is made while the request waits (Cloudflare gives it 100 s), so fewer of
 * them are printed at once: measured cold on USGS topo, a page's strip took 6 to 7 s to draw, a card 0.5 to 3, the brief's 1.5 to 3.
 */
export const STRIP_LAYOUTS = {
  letter: {
    1: { width: 18.5, length: 22, landscape: false, max: 20 },
    2: { width: 12, length: 16, landscape: true, max: 40 },
    3: { width: 5.5, length: 21.5, landscape: false, max: 60 },
  },
  a4: {
    1: { width: 18, length: 24, landscape: false, max: 20 },
    2: { width: 13, length: 15, landscape: true, max: 40 },
    3: { width: 5.5, length: 21.5, landscape: false, max: 60 },
  },
};

/** The layout for a paper and a count a page, the brief's three to a Letter page where either is not one. */
export const stripLayout = (paper, perPage) => (STRIP_LAYOUTS[paper] ?? STRIP_LAYOUTS.letter)[perPage] ?? STRIP_LAYOUTS.letter[3];

/** The brief's ref for a route (compile.js's readRoutes), which each of its strips carries. */
export const routeRef = (route) => `route:${route?.setId ?? "routes"}/${route?.id}`;

/** Whether a route can be cut into strips: two named points, every point a place. */
export const routeReady = (route) =>
  Array.isArray(route?.points)
  && route.points.every((p) => Number.isFinite(p?.lat) && Number.isFinite(p?.lon))
  && planPoints(route).length >= 2;

/** A place as metres along a strip's course and across it (right of the way up positive), from its centre. */
const stripLocal = (strip, lat, lon) => {
  const [lat0, lon0] = strip.centre;
  const dLon = ((((lon - lon0) % 360) + 540) % 360) - 180;
  const x = dLon * RAD * R_METRES * Math.cos(lat0 * RAD);
  const y = (lat - lat0) * RAD * R_METRES;
  const c = strip.course * RAD;
  return { along: x * Math.sin(c) + y * Math.cos(c), cross: x * Math.cos(c) - y * Math.sin(c) };
};

/** The place at metres along and across a strip from its centre: stripLocal's inverse. */
const stripPlace = (strip, along, cross) => {
  const [lat0, lon0] = strip.centre;
  const c = strip.course * RAD;
  const x = along * Math.sin(c) + cross * Math.cos(c);
  const y = along * Math.cos(c) - cross * Math.sin(c);
  return { lat: lat0 + y / R_METRES / RAD, lon: lon0 + x / (R_METRES * Math.cos(lat0 * RAD)) / RAD };
};

/** Whether a place lies on a strip: its rectangle, `length` along its course and `width` across, about its centre. */
export const onStrip = (strip, lat, lon) => {
  const { along, cross } = stripLocal(strip, lat, lon);
  return Math.abs(along) <= strip.length / 2 && Math.abs(cross) <= strip.width / 2;
};

/** The strip's own piece of the route (`path`, as compile.js cut it), in the strip's metres. */
const pathOf = (strip) => (Array.isArray(strip.path) ? strip.path : []).map(([lat, lon]) => stripLocal(strip, lat, lon));

/** How far a place (in a strip's metres) is from a line through `path`. */
const distanceTo = (path, q) => {
  let best = Infinity;
  for (let i = 1; i < path.length; i += 1) {
    const a = path[i - 1];
    const b = path[i];
    const da = b.along - a.along;
    const dc = b.cross - a.cross;
    const span = da * da + dc * dc;
    const t = span > 0 ? Math.max(0, Math.min(1, ((q.along - a.along) * da + (q.cross - a.cross) * dc) / span)) : 0;
    best = Math.min(best, Math.hypot(q.along - (a.along + da * t), q.cross - (a.cross + dc * t)));
  }
  return best;
};

/**
 * Whether a place is on the strip's own piece of the route: on its rectangle and on its line. Where a route turns back across
 * the strip, or its next piece crosses the strip's ground, what is drawn there belongs to the strip that draws that piece.
 */
export const onStripLine = (strip, lat, lon, near = TICK_NEAR_M, path = pathOf(strip)) =>
  onStrip(strip, lat, lon) && distanceTo(path, stripLocal(strip, lat, lon)) <= near;

/** Where a segment (in a strip's own metres) is inside the strip: its parameters from and to, or null (Liang-Barsky). */
const clip = (a, b, halfL, halfW) => {
  let t0 = 0;
  let t1 = 1;
  const d = { along: b.along - a.along, cross: b.cross - a.cross };
  for (const [p, q] of [[-d.along, a.along + halfL], [d.along, halfL - a.along], [-d.cross, a.cross + halfW], [d.cross, halfW - a.cross]]) {
    if (p === 0) {
      if (q < 0) return null;
    } else {
      const r = q / p;
      if (p < 0) t0 = Math.max(t0, r);
      else t1 = Math.min(t1, r);
    }
  }
  return t0 < t1 ? [t0, t1] : null;
};

/** The part of a segment (in a strip's metres) that lies along the strip's piece of the route: its parameters, or null. */
const alongPath = (a, b, path) => {
  const steps = 64;
  let from = null;
  let to = null;
  for (let k = 0; k <= steps; k += 1) {
    const t = k / steps;
    const q = { along: a.along + (b.along - a.along) * t, cross: a.cross + (b.cross - a.cross) * t };
    if (distanceTo(path, q) <= LEG_NEAR_M) {
      if (from === null) from = t;
      to = t;
    }
  }
  return from !== null && to > from ? [from, to] : null;
};

/**
 * Where a leg's doghouse stands on a strip: the middle of the leg's run on it (as the brief puts a leg's note), on the strip's
 * own piece of the route; null where the strip holds too little of it (a corner of its margin) or none (the leg crosses its
 * ground on a piece another strip draws).
 */
export const legOnStrip = (strip, points) => {
  const local = points.map((p) => stripLocal(strip, p.lat, p.lon));
  const path = pathOf(strip);
  const runs = [];
  let whole = 0;
  for (let i = 1; i < local.length; i += 1) {
    const a = local[i - 1];
    const b = local[i];
    const length = Math.hypot(b.along - a.along, b.cross - a.cross);
    whole += length;
    const box = length > 0 ? clip(a, b, strip.length / 2, strip.width / 2) : null;
    const line = box ? alongPath(a, b, path) : null;
    const inside = line && [Math.max(box[0], line[0]), Math.min(box[1], line[1])];
    if (inside && inside[1] > inside[0]) runs.push({ a, b, from: inside[0], to: inside[1], length: length * (inside[1] - inside[0]) });
  }
  const run = runs.reduce((sum, r) => sum + r.length, 0);
  if (!(run > 0) || (run < strip.length * MIN_RUN && run < whole * 0.9)) return null;
  let left = run / 2;
  for (const r of runs) {
    if (left <= r.length || r === runs[runs.length - 1]) {
      const t = r.from + (r.to - r.from) * Math.min(1, left / r.length);
      return stripPlace(strip, r.a.along + (r.b.along - r.a.along) * t, r.a.cross + (r.b.cross - r.a.cross) * t);
    }
    left -= r.length;
  }
  return null;
};

/** A route's legs with their doghouses (routeDoghouses.js: what the box says, the leg's course) and the points each is drawn through. */
const legsOf = (route) => {
  const named = planPoints(route);
  const prefix = `${route.id}:`;
  return routeDoghouses([{ ...route, visible: true }]).flatMap((house) => {
    const i = Number.parseInt(house.key.slice(prefix.length), 10);
    const from = route.points.indexOf(named[i]);
    const to = route.points.indexOf(named[i + 1]);
    if (!Number.isInteger(i) || from < 0 || to <= from) return [];
    return [{ course: house.rotation, box: house.box, points: route.points.slice(from, to + 1) }];
  });
};

/**
 * The strips to print for `routes` (those shown on the map, each `{ id, setId, points, plan, … }`): cut at `scale` to the printed
 * `size` (a layout's `{ width, length }` in cm; the brief's strip without one), at most `max` of them, with the LZ/PZs and threats on them, each with its
 * MGRS grid; with `doghouses`, each leg's doghouse on every strip that holds a run of it, at the middle of that run, in place of
 * the brief's note on the leg; with `ticks`, the tick marks every `tickInterval` seconds (routeTicks.js) that lie on its piece of
 * the route. Returns the strips and what could not be cut.
 */
export const exportStrips = (routes, { scale, size, max, stops = [], threats = [], doghouses = false, ticks = false, tickInterval } = {}) => {
  const ready = (Array.isArray(routes) ? routes : []).filter(routeReady);
  const { strips, problems } = stripChartsOfRoutes(ready, { scale, size, max, stops, threats });
  const byRef = new Map(ready.map((route) => [routeRef(route), route]));
  const extras = new Map();
  const extrasOf = (ref) => {
    if (!extras.has(ref)) {
      const route = byRef.get(ref);
      extras.set(ref, {
        legs: route && doghouses ? legsOf(route) : [],
        ticks: route && ticks
          ? routeTicks([{ ...route, visible: true }], tickInterval).map((t) => ({ lat: t.lat, lon: t.lon, bearing: t.bearing, label: t.label }))
          : [],
      });
    }
    return extras.get(ref);
  };
  return {
    strips: strips.map((strip) => {
      const extra = extrasOf(strip.ref);
      const out = { ...strip, grid: stripGrid(strip) };
      if (doghouses) {
        out.legs = [];
        out.doghouses = extra.legs.flatMap((leg) => {
          const at = legOnStrip(strip, leg.points);
          return at ? [{ lat: at.lat, lon: at.lon, course: leg.course, box: leg.box }] : [];
        });
      }
      if (ticks) {
        const path = pathOf(strip);
        out.ticks = extra.ticks.filter((t) => onStripLine(strip, t.lat, t.lon, TICK_NEAR_M, path));
      }
      return out;
    }),
    problems,
  };
};

/** Whether a map layer's bounds (`[[south, west], [north, east]]`) reach any of the strips. */
export const layerUnder = (layer, strips) => {
  const [[south, west], [north, east]] = layer?.bounds ?? [[0, 0], [0, 0]];
  return strips.some((strip) => {
    const [lat, lon] = strip.centre;
    const reach = Math.hypot(strip.length, strip.width) / 2 / (R_METRES * RAD);
    const lonReach = reach / Math.max(0.01, Math.cos(lat * RAD));
    return lat + reach >= south && lat - reach <= north && lon + lonReach >= west && lon - lonReach <= east;
  });
};

/** "2 routes · 7 strips on 3 pages": a route's strips `perPage` to a page, the next route on a page of its own. */
export const describeStrips = (strips, perPage = 3) => {
  const routes = new Map();
  strips.forEach((strip) => routes.set(strip.ref, (routes.get(strip.ref) ?? 0) + 1));
  const pages = [...routes.values()].reduce((sum, n) => sum + Math.ceil(n / perPage), 0);
  const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;
  return `${plural(routes.size, "route")} · ${plural(strips.length, "strip")} on ${plural(pages, "page")}`;
};

/** The file's name: what the person called it, or the routes'. */
export const stripsFileName = (name) => `${String(name ?? "").replace(/[^A-Za-z0-9 _-]+/g, "").trim() || "routes"} strips.pdf`;

const PDF_WORDS = {
  pdf_unavailable: "Strip charts are printed on the server, which cannot make a PDF yet.",
  pdf_failed: "The PDF could not be made. Try again in a moment.",
  invalid_strips: "None of the strips could be drawn.",
  too_large: "Too many strips to print at once. Print fewer routes.",
  feature_disabled: "Exports are not turned on for your account.",
};

/** The strips printed (POST /api/strips/pdf): a Blob of the PDF, or an Error in the app's words. */
export const printStrips = async (body) => {
  try {
    const response = await api.post("/strips/pdf", body, { responseType: "blob" });
    return response.data;
  } catch (error) {
    let code = null;
    try {
      code = JSON.parse(await error.response?.data?.text?.())?.code ?? null;
    } catch {
      code = null;
    }
    throw new Error(PDF_WORDS[code] ?? (error.response ? "The PDF could not be made." : "No connection to the server: the PDF needs one."));
  }
};
