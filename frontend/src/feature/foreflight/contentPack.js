import JSZip from "jszip";
import { gridKml, lzBoundary, lzsKml, measuresKml, placeOf, routesKml } from "./missionKml";

/*
 * The EZ/PZ content pack for ForeFlight (docs/IOS_PLAN.md §3.3): the mission's layers as KML, its places as user waypoints and the
 * documents attached to them, with a manifest, in one zip. `contentPackFiles` is pure and held to contracts/fixtures/foreflight/pack.json
 * for the native apps; `contentPackZip` only zips what it gives.
 *
 * A mission is `{ name, lzs, rotors, routeSets, pointSets, grid }`: the LZ/PZs' saved documents, the rotor diameter in metres of each
 * airframe they name (by slug), the route sets as saved (their FLOTs and phase lines in them, or sets of their own), the sets of local
 * points, and the box the grid is drawn over (null for none).
 */

/** What a waypoint's name may be (ForeFlight's rule): capitals and digits, one word, three to ten characters with a letter. */
export const WAYPOINT_MAX = 10;

/**
 * Names for waypoints, in order: each the prefix and the name in capitals and digits, cut to ten, `<prefix>WP<n>` for a name with
 * nothing left, and numbered on a clash inside the ten (a waypoint of the same name overwrites one already in ForeFlight).
 */
export const waypointNames = (names, prefix = "EZ") => {
  const used = new Set();
  return names.map((name, i) => {
    let base = `${prefix}${String(name ?? "")}`
      .toUpperCase()
      .replace(/[^A-Z0-9]/g, "")
      .slice(0, WAYPOINT_MAX);
    if (base.length < 3 || !/[A-Z]/.test(base)) base = `${prefix}WP${i + 1}`.slice(0, WAYPOINT_MAX);
    let id = base;
    let n = 2;
    while (used.has(id)) {
      const suffix = String(n++);
      id = base.slice(0, WAYPOINT_MAX - suffix.length) + suffix;
    }
    used.add(id);
    return id;
  });
};

/** A file or folder name made of the mission's name: no characters a file system refuses, at most 60, EZPZ for nothing. */
export const safeFileName = (name) =>
  [...String(name ?? "").replace(/[\\/:*?"<>|\u0000-\u001f]/g, "_").trim()].slice(0, 60).join("").trim() || "EZPZ";

const csvField = (value) => {
  const flat = String(value ?? "").replace(/[\r\n]+/g, " ");
  return /[",]/.test(flat) ? `"${flat.replace(/"/g, '""')}"` : flat;
};

const text = (v) => (typeof v === "string" ? v.trim() : "");
const list = (v) => (Array.isArray(v) ? v : []);

/**
 * The mission's places as waypoints, in order: each LZ/PZ's target, the named points of each route of two places or more, and each
 * local point.
 * `[{ name, description, lat, lon, source }]`, `source` saying which LZ/PZ (`{ lz: i }`) a waypoint is, for documents attached to it.
 */
export const missionWaypoints = (mission, { lzs = true, routes = true, points = true } = {}) => {
  const found = [];
  if (lzs) {
    list(mission.lzs).forEach((diagram, i) => {
      const at = placeOf(diagram?.target);
      if (at) found.push({ label: text(diagram.name) || "LZ", description: ["LZ/PZ", text(diagram.target.mgrs)].filter(Boolean).join(" · "), ...at, source: { lz: i } });
    });
  }
  if (routes) {
    list(mission.routeSets).forEach((set) =>
      list(set?.routes).forEach((route, r) => {
        // A route of fewer than two places is no line, and gives no waypoints either.
        if (list(route?.points).filter(placeOf).length < 2) return;
        list(route.points).forEach((p, i) => {
          const at = placeOf(p);
          if (at && p.kind === "amps") {
            found.push({ label: text(p.name) || `WP${i + 1}`, description: [text(route.name) || `ROUTE ${r + 1}`, text(p.ptType)].filter(Boolean).join(" · "), ...at, source: null });
          }
        });
      }),
    );
  }
  if (points) {
    list(mission.pointSets).forEach((set) =>
      list(set?.points).forEach((p) => {
        const at = placeOf(p);
        if (at) found.push({ label: text(p.name), description: text(p.description) || text(p.group) || text(set.name), ...at, source: null });
      }),
    );
  }
  const names = waypointNames(found.map((w) => w.label));
  return found.map(({ label: _label, ...w }, i) => ({ name: names[i], ...w }));
};

/** ForeFlight's `user_waypoints.csv`: name, description, decimal degrees (west negative). */
export const waypointsCsv = (waypoints) =>
  "WAYPOINT_NAME,Description,Lat,Lon\n" +
  waypoints.map((w) => `${w.name},${csvField(w.description)},${w.lat.toFixed(6)},${w.lon.toFixed(6)}\n`).join("");

/** The manifest, as JSON written two spaces deep. `now` a Date; the date has no milliseconds. */
export const manifestJson = (missionName, version, now) =>
  `${JSON.stringify(
    {
      name: `EZ/PZ ${missionName}`,
      abbreviation: "EZPZ",
      version,
      organizationName: "EZ/PZ",
      effectiveDate: now.toISOString().replace(/\.\d{3}Z$/, "Z"),
    },
    null,
    2,
  )}\n`;

/** Every place the mission's layers draw, for the box its grid is drawn over. */
const missionPlaces = (mission) => {
  const out = [];
  list(mission.lzs).forEach((d) => {
    const at = placeOf(d?.target);
    if (at) out.push(at);
    out.push(...lzBoundary(d));
  });
  list(mission.routeSets).forEach((set) => {
    list(set?.routes).forEach((route) => list(route?.points).forEach((p) => placeOf(p) && out.push(placeOf(p))));
    [...list(set?.flots), ...list(set?.phaseLines)].forEach((line) => list(line?.points).forEach((p) => placeOf(p) && out.push(placeOf(p))));
  });
  list(mission.pointSets).forEach((set) => list(set?.points).forEach((p) => placeOf(p) && out.push(placeOf(p))));
  return out;
};

/** The box round everything the mission draws, `marginKm` wider every way; null for nothing. */
export const missionExtent = (mission, marginKm = 2) => {
  const all = missionPlaces(mission);
  if (!all.length) return null;
  const south = Math.min(...all.map((p) => p.lat));
  const north = Math.max(...all.map((p) => p.lat));
  const west = Math.min(...all.map((p) => p.lon));
  const east = Math.max(...all.map((p) => p.lon));
  const dLat = (marginKm * 1000) / 111320;
  const dLon = (marginKm * 1000) / (111320 * Math.cos((((south + north) / 2) * Math.PI) / 180));
  return { south: south - dLat, west: west - dLon, north: north + dLat, east: east + dLon };
};

/** What can be sent, and how much of each: for the sheet's choices. */
export const packContents = (mission) => {
  const routeSets = list(mission.routeSets);
  const routes = routeSets.flatMap((set) => list(set?.routes)).filter((route) => list(route?.points).filter(placeOf).length >= 2);
  return {
    routes: routes.length,
    routePoints: routes.flatMap((route) => list(route.points)).filter((p) => p?.kind === "amps" && placeOf(p)).length,
    lzs: list(mission.lzs).filter((d) => placeOf(d?.target)).length,
    lines: routeSets.reduce((sum, set) => sum + list(set?.flots).length + list(set?.phaseLines).length, 0),
    points: list(mission.pointSets).reduce((sum, set) => sum + list(set?.points).filter(placeOf).length, 0),
  };
};

/**
 * The pack's files, `{ root, files: [{ path, text } | { path, bytes }], skipped, waypoints }`, all under a folder named for the mission.
 * `choices`: `{ routes, lzs, measures, grid, points }` (true to send), `threatsKml` (the server's KML of the threats, or null),
 * `attachments` (`[{ lz, title, bytes }]`: a document for an LZ/PZ's waypoint, e.g. its LZ card), `version` and `now`.
 */
export const contentPackFiles = (mission, { choices, threatsKml = null, attachments = [], version = 1, now }) => {
  const name = text(mission.name) || "MISSION";
  const root = safeFileName(name);
  const layer = (kind) => `${root}/layers/${safeFileName(`${name} ${kind}`)}.kml`;
  const files = [{ path: `${root}/manifest.json`, text: manifestJson(name, version, now) }];
  const skipped = [];
  const add = (path, built) => {
    if (!built) return;
    files.push({ path, text: built.text });
    skipped.push(...built.skipped);
  };
  const routeSets = list(mission.routeSets);
  if (choices.routes && routeSets.some((set) => list(set?.routes).length)) add(layer("Routes"), routesKml(`${name} Routes`, routeSets));
  if (choices.lzs && list(mission.lzs).length) add(layer("LZs"), lzsKml(`${name} LZs`, mission.lzs, mission.rotors ?? {}));
  if (choices.measures && routeSets.some((set) => list(set?.flots).length || list(set?.phaseLines).length)) {
    add(layer("Control measures"), measuresKml(`${name} Control measures`, routeSets));
  }
  if (threatsKml) files.push({ path: layer("Threats"), text: threatsKml });
  if (choices.grid) {
    const grid = gridKml(null, mission.grid ?? missionExtent(mission));
    if (grid) add(`${root}/layers/${safeFileName(grid.name)}.kml`, grid);
    else skipped.push("The MGRS grid: the mission's area is too large for one");
  }
  const waypoints = missionWaypoints(mission, { lzs: choices.lzs === true, routes: choices.routes === true, points: choices.points === true });
  if (waypoints.length) files.push({ path: `${root}/navdata/user_waypoints.csv`, text: waypointsCsv(waypoints) });
  list(attachments).forEach((doc) => {
    const waypoint = waypoints.find((w) => w.source?.lz === doc.lz);
    if (waypoint) files.push({ path: `${root}/navdata/${waypoint.name}${safeFileName(doc.title)}.PDF`, bytes: doc.bytes });
  });
  return { root, files, skipped, waypoints };
};

/** The files zipped, each dated `now` so the same pack is the same bytes. */
export const contentPackZip = async ({ files }, now) => {
  const zip = new JSZip();
  files.forEach((file) => zip.file(file.path, file.text ?? file.bytes, { date: now }));
  return zip.generateAsync({ type: "uint8array", compression: "DEFLATE", mimeType: "application/zip" });
};
