import { SCREEN_ONLY_CLASS } from "../export/captureFilter";

const MAPBOX_TOKEN =
  "pk.eyJ1IjoiY21jZmFkZGVuOSIsImEiOiJjbWxvNGhhYWIwNmpmM2VvbTJ5YjJ3MmZxIn0.zxZ__KSBdP8KuLN0rzULlw";

const MAPBOX_ATTRIBUTION =
  '&copy; <a href="https://www.mapbox.com/about/maps/">Mapbox</a>';

const mapboxTiles = (styleId) =>
  `https://api.mapbox.com/styles/v1/mapbox/${styleId}/tiles/512/{z}/{x}/{y}@2x?access_token=${MAPBOX_TOKEN}`;

// Mapbox serves 512px tiles, which Leaflet renders at the right scale with
// this pair; standard 256px OSM-style servers need neither.
//
// Mapbox's maps are for the screen only: its Product Terms (§1.7) allow no
// printed or static digital copy, so its layers are left out of every capture
// (SCREEN_ONLY_CLASS), and an LZ card is drawn on the public-domain map
// `printAs` names in their place (feature/export/printBase.js).
const MAPBOX_TILE_OPTIONS = {
  attribution: MAPBOX_ATTRIBUTION,
  tileSize: 512,
  zoomOffset: -1,
  maxZoom: 20,
  className: SCREEN_ONLY_CLASS,
};

/**
 * Registry of available base maps. To add a map, append an entry here — the
 * switcher control and the map's TileLayer both render from this list.
 *
 * - `url`: Leaflet tile URL template ({z}/{x}/{y} tokens in any order).
 * - `options`: spread directly onto the <TileLayer>, so any Leaflet
 *   TileLayer option works (attribution, tileSize, native zoom range, ...).
 *   The tile server must allow CORS — tiles are drawn with
 *   crossOrigin="anonymous" so the LZ-card canvas export can read them.
 * - `preview` (optional): {z,x,y} of the switcher-thumbnail tile, for
 *   servers whose zoom range doesn't include the default preview tile.
 */
/**
 * Raw XYZ template for one style, for consumers that are not Leaflet.
 *
 * The 3D view drapes the same imagery over terrain, and Cesium wants a plain
 * URL template rather than a TileLayer. Exported here so both views read from
 * one definition — a base map that only exists in 2D is a base map that will
 * drift out of step with the one crews actually navigate against.
 */
export const imageryTemplate = (styleId = "satellite-v9") => mapboxTiles(styleId);

export const MAPBOX_IMAGERY = {
  template: mapboxTiles("satellite-v9"),
  attribution: MAPBOX_ATTRIBUTION,
  // 1024, not 512. The URL asks for 512 tiles with the @2x suffix, and Mapbox
  // answers that with a 1024px retina tile. Declaring 512 hands Cesium images
  // twice the size it budgeted for, and the ground never draws.
  //
  // Leaflet does not hit this because tileSize there is a layout measurement
  // rather than a claim about the image; Cesium takes it literally.
  tileWidth: 1024,
  tileHeight: 1024,
  maximumLevel: 20,
};

export const MAP_STYLES = [
  {
    id: "satellite",
    label: "Satellite",
    url: mapboxTiles("satellite-v9"),
    options: { ...MAPBOX_TILE_OPTIONS, printAs: "imagery" },
  },
  {
    // USGS The National Map's topo base map, the one the admin's Data tab
    // draws over: contours, hydrography, roads and names from USGS's own
    // data, keyless and CORS-open. ArcGIS orders a tile's path z/y/x.
    id: "usgs-topo",
    label: "USGS",
    url: "https://basemap.nationalmap.gov/arcgis/rest/services/USGSTopo/MapServer/tile/{z}/{y}/{x}",
    options: {
      attribution:
        '<a href="https://www.usgs.gov/programs/national-geospatial-program/national-map">USGS The National Map</a>',
      // The service has tiles to level 16 (17 and beyond answer 404);
      // Leaflet stretches 16 past that rather than going blank.
      maxNativeZoom: 16,
      maxZoom: 20,
    },
  },
  {
    id: "topo",
    label: "Topo",
    url: mapboxTiles("outdoors-v12"),
    options: { ...MAPBOX_TILE_OPTIONS, printAs: "topo" },
  },
  {
    id: "vfr-sectional",
    label: "VFR",
    url: "https://tiles.arcgis.com/tiles/ssFJjBXIUyZDrSYZ/arcgis/rest/services/VFR_Sectional/MapServer/tile/{z}/{y}/{x}",
    // ArcGIS's service, which draws this map where the server has no charts of the FAA's own: feature/vfrCharts decides that from
    // /api/config, and says whose charts are in view.
    options: {
      // FAA only publishes levels 8-12; Leaflet stretches those tiles when
      // the map is zoomed outside that range instead of going blank.
      minNativeZoom: 8,
      maxNativeZoom: 12,
      maxZoom: 20,
    },
    // Default preview tile is z6, below this service's range; z8 over Denver.
    preview: { z: 8, x: 53, y: 97 },
  },
];

/** Falls back to the first style so stale saved ids can't blank the map. */
export const getMapStyle = (id) =>
  MAP_STYLES.find((style) => style.id === id) || MAP_STYLES[0];

/**
 * The switcher-thumbnail tile. Default is a fixed tile over the Colorado
 * Rockies — mountainous terrain makes the styles visually distinct at a
 * glance; per-style `preview` overrides it.
 */
export const previewTileUrl = (style) => {
  const { z, x, y } = style.preview || { z: 6, x: 13, y: 24 };
  return style.url.replace("{z}", z).replace("{x}", x).replace("{y}", y);
};
