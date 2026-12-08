/*
 * Imported map layers on the web (docs/MAP_LAYERS.md §7), the pure part: which layers there are (the Library's and the open pack's),
 * which this browser has switched on and at what opacity, what the map draws of them, what a file is before it is sent, and the words
 * for an upload as it goes. Nothing here touches the network or React.
 */

/** Which layers are on and their opacity: this browser's, never saved with a plan (as `ezpz.mgrsGrid`). */
export const MAP_LAYERS_STORAGE_KEY = "ezpz.mapLayers";

/** An opacity is a whole percentage, 10 to 100, in steps of 5 (the slope map's: slopeOpacity.js). */
export const LAYER_OPACITY = { MIN: 10, MAX: 100, STEP: 5, DEFAULT: 100 };

/** The most a layer's upload can be (the server's `MAX_UPLOAD_BYTES`). */
export const MAP_LAYER_MAX_BYTES = 2 * 1024 * 1024 * 1024;

/** How often a layer's links are asked for again (they last six to twelve hours), and the least time between two asks after a tile failed. */
export const LINK_REFRESH_MS = 60 * 60 * 1000;
export const LINK_RETRY_MS = 60 * 1000;

const MAX_REMEMBERED = 200;
const SHA256 = /^[0-9a-f]{64}$/;

export const opacityOf = (value) => {
  const n = Number(value);
  if (!Number.isFinite(n)) return LAYER_OPACITY.DEFAULT;
  const stepped = Math.round(n / LAYER_OPACITY.STEP) * LAYER_OPACITY.STEP;
  return Math.min(LAYER_OPACITY.MAX, Math.max(LAYER_OPACITY.MIN, stepped));
};

/** `{ [sha256]: { on, opacity } }` from what the browser kept: anything else in it is passed over. */
export const readPrefs = (storage) => {
  let parsed = null;
  try {
    parsed = JSON.parse(storage?.getItem(MAP_LAYERS_STORAGE_KEY) ?? "null");
  } catch {
    parsed = null;
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return {};
  const prefs = {};
  Object.entries(parsed)
    .filter(([sha, value]) => SHA256.test(sha) && value && typeof value === "object")
    .slice(0, MAX_REMEMBERED)
    .forEach(([sha, value]) => {
      prefs[sha] = { on: value.on === true, opacity: opacityOf(value.opacity) };
    });
  return prefs;
};

export const writePrefs = (storage, prefs) => {
  try {
    const kept = Object.entries(prefs).slice(-MAX_REMEMBERED);
    storage?.setItem(MAP_LAYERS_STORAGE_KEY, JSON.stringify(Object.fromEntries(kept)));
  } catch {
    // A browser that keeps nothing (private mode, storage full) still draws the layers for this visit.
  }
};

const isZoom = (value) => Number.isInteger(value) && value >= 0 && value <= 24;

/** A layer's tiles as a record or an item describes them, checked, or null when they cannot be drawn. */
export const tilesOf = (data) => {
  const tiles = data?.tiles;
  if (!tiles || typeof tiles !== "object") return null;
  const { sha256, bounds, minzoom, maxzoom } = tiles;
  if (!SHA256.test(sha256 ?? "") || !isZoom(minzoom) || !isZoom(maxzoom) || minzoom > maxzoom) return null;
  if (!Array.isArray(bounds) || bounds.length !== 4 || !bounds.every(Number.isFinite)) return null;
  const [west, south, east, north] = bounds;
  if (!(west < east && south < north)) return null;
  return { sha256, bounds: [west, south, east, north], minzoom, maxzoom, format: tiles.format, bytes: tiles.bytes, count: tiles.count };
};

/** Leaflet's `[[south, west], [north, east]]` for a layer's tiles. */
export const latLngBoundsOf = (tiles) => [
  [tiles.bounds[1], tiles.bounds[0]],
  [tiles.bounds[3], tiles.bounds[2]],
];

export const libraryLayerKey = (id) => `library:${id}`;
export const packLayerKey = (pack, item) => `pack:${pack}:${item}`;

/**
 * Every layer there is to draw: the Library's records, then the open pack's items of kind `maplayer`, each as `{ key, where, name,
 * tiles, id?, item?, entry }`. One whose tiles cannot be drawn is left out.
 */
export const layersOf = ({ library = [], packItems = [], pack = null }) => {
  const layers = [];
  library.forEach((entry) => {
    const tiles = tilesOf(entry.data);
    if (tiles) layers.push({ key: libraryLayerKey(entry.id), where: "library", name: entry.name, tiles, id: entry.id, entry });
  });
  if (pack) {
    packItems
      .filter((item) => item.kind === "maplayer" && !item.deleted)
      .forEach((item) => {
        const tiles = tilesOf(item.data);
        if (tiles) layers.push({ key: packLayerKey(pack, item.uuid), where: "pack", name: item.name, tiles, item: item.uuid, entry: item });
      });
  }
  return layers;
};

export const prefOf = (prefs, sha) => prefs[sha] ?? { on: false, opacity: LAYER_OPACITY.DEFAULT };

/**
 * What the map draws: each file switched on once (a Library layer and its copy in a pack are one file, one switch), with its bounds,
 * levels and opacity, in the order the layers are listed (the first drawn lowest).
 */
export const drawnLayers = (layers, prefs) => {
  const seen = new Set();
  const drawn = [];
  layers.forEach((layer) => {
    const { sha256 } = layer.tiles;
    const pref = prefOf(prefs, sha256);
    if (!pref.on || seen.has(sha256)) return;
    seen.add(sha256);
    drawn.push({ sha256, name: layer.name, bounds: latLngBoundsOf(layer.tiles), minzoom: layer.tiles.minzoom, maxzoom: layer.tiles.maxzoom, opacity: pref.opacity });
  });
  return drawn;
};

/** The files whose links are wanted: every layer listed, each once, at most the server's 200. */
export const filesOf = (layers) => [...new Set(layers.map((layer) => layer.tiles.sha256))].slice(0, 200);

/**
 * Whether links in hand serve `files` at `now`: an hour short of when they end, and each file linked or already asked about
 * (`links.asked`, the files the answer was for). A file the server left out (not the caller's to see, or not on the server: its
 * `missing`) is answered all the same, so it is not asked for again until the links are due, which a page once did without pause.
 */
export const linksServe = (links, files, now) => {
  if (!links?.expires) return files.length === 0;
  const ends = Date.parse(links.expires);
  if (!Number.isFinite(ends) || ends - now < LINK_REFRESH_MS) return false;
  const asked = new Set(links.asked ?? []);
  return files.every((sha) => links.links?.[sha] || asked.has(sha));
};

/** What a layer whose file is gone says: the record stands, so it is listed, but nothing of it can be drawn or downloaded. */
export const missingWords = (name) => `“${name}” cannot be drawn: its file is not on the server any more. Remove it and import it again.`;

/** The files the caller may see whose file the server has not got (kept outside a lasting mount, and lost with a redeploy). */
export const missingOf = (links) => new Set(Array.isArray(links?.missing) ? links.missing : []);

/** The API's base, which a link's path is under: VITE_API_URL, ending in /api. */
export const apiBase = (env = import.meta.env) => String(env?.VITE_API_URL ?? "").replace(/\/+$/, "");

// -- What a file is ----------------------------------------------------------------------------------------------------------

const ascii = (bytes) => String.fromCharCode(...bytes);

/** A TIFF or BigTIFF, by its first four bytes. */
export const isTiff = (bytes) => {
  const head = ascii(bytes.slice(0, 4));
  return head === "II*\u0000" || head === "MM\u0000*" || head === "II+\u0000" || head === "MM\u0000+";
};

/**
 * Whether a SQLite file's first page names a table or view called `tiles`, as an MBTiles' schema does. The schema of a file this
 * small sits on its first page; a file whose does not, or that is called .mbtiles, is sent for the server to say.
 */
export const namesTiles = (bytes) => {
  let text = "";
  for (let i = 0; i < bytes.length; i += 1) text += bytes[i] < 128 ? String.fromCharCode(bytes[i]) : " ";
  return /CREATE\s+(?:TABLE|VIEW)\s+(?:IF\s+NOT\s+EXISTS\s+)?["'`[]?tiles["'`\]]?\s*(?:\(|AS\b)/i.test(text);
};

/** Words in a PDF that only a georeferenced one holds: ISO 32000's measure and its points, and the OGC's dictionary. */
const GEO_MARKS = /\/(?:GPTS|LGIDict)\b|\/Subtype\s*\/GEO\b/;

/** Whether some bytes of a PDF hold a mark of georeferencing. One that keeps it compressed says nothing: the person chooses. */
export const hasGeoMarks = (bytes) => {
  let text = "";
  for (let i = 0; i < bytes.length; i += 1) text += String.fromCharCode(bytes[i]);
  return GEO_MARKS.test(text);
};

// -- Words -------------------------------------------------------------------------------------------------------------------

const STAGE_WORDS = {
  starting: "Starting",
  rendering: "Drawing the PDF",
  tiling: "Making tiles",
  copying: "Reading the tiles",
  overviews: "Making the levels below",
};

const percent = (done, total) => (total > 0 ? `${Math.min(100, Math.floor((100 * done) / total))}%` : "");

/** What an upload is doing now, in a few words: `Sending · 42%`, `Waiting for 2 ahead`, `Making tiles · 61%`. */
export const uploadWords = (upload) => {
  const status = upload.status ?? {};
  if (upload.phase === "failed") return upload.error || "Not made";
  if (upload.phase === "cancelled") return "Stopped";
  if (upload.phase === "done") return "Ready";
  if (upload.phase === "sending") return ["Sending", percent(upload.sent ?? 0, upload.size ?? 0)].filter(Boolean).join(" · ");
  if (status.state === "queued") return status.ahead ? `Waiting for ${status.ahead} ahead` : "Waiting to start";
  if (status.state === "converting") return [STAGE_WORDS[status.stage] ?? "Working", percent(status.done ?? 0, status.total ?? 0)].filter(Boolean).join(" · ");
  return "Starting";
};

/** How far an upload is, 0 to 1, for a progress bar: sending is the first half, making tiles the second. */
export const uploadFraction = (upload) => {
  const status = upload.status ?? {};
  if (upload.phase === "done") return 1;
  if (upload.phase === "sending") return upload.size > 0 ? 0.5 * Math.min(1, (upload.sent ?? 0) / upload.size) : 0;
  if (status.state === "converting" && status.total > 0) return 0.5 + 0.5 * Math.min(1, status.done / status.total);
  return 0.5;
};

export const SOURCE_WORDS = { mbtiles: "MBTiles", geotiff: "GeoTIFF", pdf: "Georeferenced PDF" };

const size = (bytes) => {
  if (!Number.isFinite(bytes)) return "";
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
};

/** A layer's line in a list: what it was made from, its levels and its size, e.g. `GeoTIFF · levels 8–14 · 18.3 MB`. */
export const layerDetail = (data) => {
  const tiles = tilesOf(data);
  if (!tiles) return "";
  const from = SOURCE_WORDS[data?.source?.type];
  const levels = tiles.minzoom === tiles.maxzoom ? `level ${tiles.maxzoom}` : `levels ${tiles.minzoom}–${tiles.maxzoom}`;
  return [from, levels, size(tiles.bytes)].filter(Boolean).join(" · ");
};
