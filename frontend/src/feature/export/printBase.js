import L from "leaflet";

/*
 * What an LZ card is drawn on when the screen shows one of Mapbox's maps. Mapbox's Product Terms (§1.7) allow no printed or static
 * digital copy of its maps, and the card is a JPEG that goes into a spreadsheet, so its tile layers are left off every capture (they
 * carry SCREEN_ONLY_CLASS, mapStyles.js) and, for the capture alone, a public-domain twin is laid under everything: USDA's NAIP
 * imagery for Mapbox's satellite, USGS's topographic map for its Outdoors (the owner, 2026-12-06). USGS's and the FAA's maps are
 * drawn as the screen shows them. The server's figures follow the same rules (backend/brief/figures.py).
 */

const USGS = "https://basemap.nationalmap.gov/arcgis/rest/services";
export const USGS_IMAGERY_TILES = `${USGS}/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}`;
export const USGS_TOPO_TILES = `${USGS}/USGSTopo/MapServer/tile/{z}/{y}/{x}`;
// USGS's tiles stop at level 16, about 2 m a pixel in the lower 48; NAIP's own image service gives any box at its 0.6 m, up to
// 4,000 pixels a side, but is slow at times and answered nothing but 504s on 2026-12-06: the card waits for it a while, then
// keeps the tiles.
export const NAIP_EXPORT = "https://imagery.nationalmap.gov/arcgis/rest/services/USGSNAIPImagery/ImageServer/exportImage";
const NAIP_MAX_PX = 4000;
const USGS_NATIVE_ZOOM = 16;
// NAIP is flown over the lower 48 alone, and USGS's imagery elsewhere is not all public domain (its Alaska is SPOT's, under licence).
const LOWER_48 = { west: -125, south: 24, east: -66.5, north: 49.6 };

export const CARD_MAP_WORDS = {
  naip: "USDA NAIP imagery, from USGS The National Map",
  naipTiles: "USDA NAIP imagery at 2 m, from USGS The National Map (NAIP's sharper image service did not answer)",
  topo: "USGS topographic map, from The National Map",
  noImagery: "USGS topographic map: there is no public-domain imagery here",
};

/** The twin of the Mapbox base on the map ("imagery" or "topo"), or null when the base is not one of Mapbox's. */
export const printTwinOf = (map) => {
  let twin = null;
  map.eachLayer((layer) => {
    if (layer instanceof L.TileLayer && layer.options.printAs) twin = layer.options.printAs;
  });
  return twin;
};

/** Whether the box ([[south, west], [north, east]]) lies wholly in the lower 48. */
export const inLowerFortyEight = (box) => {
  const bounds = L.latLngBounds(box);
  return (
    bounds.getWest() >= LOWER_48.west &&
    bounds.getEast() <= LOWER_48.east &&
    bounds.getSouth() >= LOWER_48.south &&
    bounds.getNorth() <= LOWER_48.north
  );
};

/** NAIP's image service asked for the box at `width` × `height` pixels (brought within its 4,000 a side, the shape kept). */
export const naipUrl = (box, width, height) => {
  const bounds = L.latLngBounds(box);
  const sw = L.CRS.EPSG3857.project(bounds.getSouthWest());
  const ne = L.CRS.EPSG3857.project(bounds.getNorthEast());
  const fit = Math.min(1, NAIP_MAX_PX / Math.max(width, height));
  const w = Math.max(1, Math.round(width * fit));
  const h = Math.max(1, Math.round(height * fit));
  const bbox = [sw.x, sw.y, ne.x, ne.y].map((v) => v.toFixed(2)).join(",");
  return `${NAIP_EXPORT}?bbox=${bbox}&bboxSR=3857&imageSR=3857&size=${w},${h}&format=jpg&f=image`;
};

/**
 * NAIP from `url` as an object URL, or null when the service sends no image within `waitMs`. Fetched once here: html-to-image would
 * otherwise ask the slow service again for an image already shown.
 */
export const fetchNaip = async (url, { waitMs, fetchImpl = globalThis.fetch }) => {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), waitMs);
  try {
    const response = await fetchImpl(url, { signal: controller.signal, mode: "cors", credentials: "omit" });
    // A fault comes back as a 200 with JSON in it.
    if (!response.ok || !(response.headers.get("content-type") || "").startsWith("image/")) return null;
    return URL.createObjectURL(await response.blob());
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
};

const loaded = (layer, waitMs) =>
  new Promise((resolve) => {
    const timer = setTimeout(resolve, waitMs);
    layer.once("load error", () => {
      clearTimeout(timer);
      resolve();
    });
  });

/**
 * Lays the public-domain twin of a Mapbox base under the card's map for the capture, once the map is at the card's size and place.
 * Resolves to `{ words, remove }`: `words` the map the card is drawn on (null where the base is not Mapbox's and nothing was laid),
 * `remove` taking what was laid off again. `size` is the capture area in the image's pixels.
 */
export const layPrintBase = async (map, box, { size, naipMs = 20000, tilesMs = 15000, overlayMs = 5000, fetchImpl } = {}) => {
  const twin = printTwinOf(map);
  if (!twin) return { words: null, remove: () => {} };
  const imagery = twin === "imagery" && inLowerFortyEight(box);
  const tiles = L.tileLayer(imagery ? USGS_IMAGERY_TILES : USGS_TOPO_TILES, {
    crossOrigin: "anonymous",
    maxNativeZoom: USGS_NATIVE_ZOOM,
    maxZoom: 22,
  });
  const tilesDone = loaded(tiles, tilesMs);
  tiles.addTo(map);
  const laid = [tiles];
  let objectUrl = null;
  let words = imagery ? CARD_MAP_WORDS.naipTiles : twin === "imagery" ? CARD_MAP_WORDS.noImagery : CARD_MAP_WORDS.topo;
  const remove = () => {
    laid.forEach((layer) => map.removeLayer(layer));
    if (objectUrl) URL.revokeObjectURL(objectUrl);
  };
  try {
    if (imagery) {
      objectUrl = await fetchNaip(naipUrl(box, size.width, size.height), { waitMs: naipMs, fetchImpl });
      if (objectUrl) {
        // In the tile pane, over the tiles (whose layers stand at z-index 1) and under everything planned.
        const overlay = L.imageOverlay(objectUrl, box, { pane: "tilePane", zIndex: 10 });
        const shown = loaded(overlay, overlayMs);
        overlay.addTo(map);
        laid.push(overlay);
        await shown;
        words = CARD_MAP_WORDS.naip;
      }
    }
    await tilesDone;
  } catch (err) {
    remove();
    throw err;
  }
  return { words, remove };
};
