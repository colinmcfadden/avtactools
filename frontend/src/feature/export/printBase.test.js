import L from "leaflet";
import { MAP_STYLES } from "../mapStyles/mapStyles";
import { SCREEN_ONLY_CLASS, keepInCapture } from "./captureFilter";
import {
  CARD_MAP_WORDS,
  NAIP_EXPORT,
  USGS_IMAGERY_TILES,
  USGS_TOPO_TILES,
  inLowerFortyEight,
  layPrintBase,
  naipUrl,
  printTwinOf,
} from "./printBase";

// An LZ card's capture area in north Georgia, and one in Alaska.
const GEORGIA = [
  [34.6875, -84.482],
  [34.6925, -84.474],
];
const ALASKA = [
  [61.1, -150.0],
  [61.11, -149.98],
];
const SIZE = { width: 1326, height: 1110 };
// No waiting in jsdom, where no tile or image ever loads.
const QUICK = { tilesMs: 0, overlayMs: 0, naipMs: 50 };

const style = (id) => MAP_STYLES.find((s) => s.id === id);

const image = () => ({ ok: true, headers: new Headers({ "content-type": "image/jpeg" }), blob: async () => new Blob(["jpeg"]) });

describe("the map an LZ card is printed on", () => {
  let element;
  let map;
  const created = [];
  const revoked = [];

  const mapOn = (styleId) => {
    element = document.createElement("div");
    document.body.appendChild(element);
    map = L.map(element, { zoomAnimation: false, fadeAnimation: false }).setView([34.69, -84.478], 17);
    const base = style(styleId);
    L.tileLayer(base.url, { ...base.options }).addTo(map);
    return map;
  };
  const tileUrls = () => {
    const urls = [];
    map.eachLayer((layer) => layer instanceof L.TileLayer && urls.push(layer._url));
    return urls;
  };

  beforeEach(() => {
    created.length = 0;
    revoked.length = 0;
    URL.createObjectURL = vi.fn(() => {
      created.push(`blob:naip-${created.length}`);
      return created[created.length - 1];
    });
    URL.revokeObjectURL = vi.fn((url) => revoked.push(url));
  });
  afterEach(() => {
    map?.remove();
    element?.remove();
    map = null;
  });

  it("leaves Mapbox's maps out of every capture and names each one's public-domain twin", () => {
    expect(style("satellite").options).toMatchObject({ className: SCREEN_ONLY_CLASS, printAs: "imagery" });
    expect(style("topo").options).toMatchObject({ className: SCREEN_ONLY_CLASS, printAs: "topo" });
    for (const id of ["usgs-topo", "vfr-sectional"]) {
      expect(style(id).options.printAs).toBeUndefined();
      expect(style(id).options.className).toBeUndefined();
    }
    mapOn("satellite");
    const container = element.querySelector(".leaflet-layer");
    expect(container.classList.contains(SCREEN_ONLY_CLASS)).toBe(true);
    expect(keepInCapture(container)).toBe(false);
    expect(printTwinOf(map)).toBe("imagery");
  });

  it("draws the screen's own map, laying nothing, where it is USGS's or the FAA's", async () => {
    mapOn("usgs-topo");
    const fetchImpl = vi.fn();
    const laid = await layPrintBase(map, GEORGIA, { size: SIZE, fetchImpl, ...QUICK });
    expect(laid.words).toBeNull();
    expect(fetchImpl).not.toHaveBeenCalled();
    expect(tileUrls()).toEqual([style("usgs-topo").url]);
  });

  it("lays NAIP's imagery over the capture area for Mapbox's satellite, fetched once, then takes it off", async () => {
    mapOn("satellite");
    const fetchImpl = vi.fn(async () => image());
    const laid = await layPrintBase(map, GEORGIA, { size: SIZE, fetchImpl, ...QUICK });
    expect(laid.words).toBe(CARD_MAP_WORDS.naip);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(fetchImpl.mock.calls[0][0]).toBe(naipUrl(GEORGIA, SIZE.width, SIZE.height));
    expect(fetchImpl.mock.calls[0][1]).toMatchObject({ mode: "cors", credentials: "omit" });
    // Under it, USGS's own imagery tiles where NAIP's picture ends; over them, the picture, in the tile pane under everything planned.
    expect(tileUrls()).toContain(USGS_IMAGERY_TILES);
    const overlay = map.getPane("tilePane").querySelector("img.leaflet-image-layer");
    expect(overlay.getAttribute("src")).toBe("blob:naip-0");
    expect(Number(overlay.style.zIndex)).toBeGreaterThan(1);
    laid.remove();
    expect(tileUrls()).toEqual([style("satellite").url]);
    expect(map.getPane("tilePane").querySelector("img.leaflet-image-layer")).toBeNull();
    expect(revoked).toEqual(["blob:naip-0"]);
  });

  it.each([
    ["it answers a gateway error", async () => ({ ok: false, headers: new Headers({ "content-type": "text/html" }) })],
    ["it answers a fault as JSON", async () => ({ ok: true, headers: new Headers({ "content-type": "application/json" }) })],
    ["it cannot be reached", async () => Promise.reject(new TypeError("Failed to fetch"))],
    ["it takes too long", (_url, { signal }) => new Promise((_resolve, reject) => signal.addEventListener("abort", () => reject(new Error("aborted"))))],
  ])("keeps USGS's 2 m imagery tiles, and says so, when NAIP's service fails: %s", async (_case, fetchImpl) => {
    mapOn("satellite");
    const laid = await layPrintBase(map, GEORGIA, { size: SIZE, fetchImpl, ...QUICK });
    expect(laid.words).toBe(CARD_MAP_WORDS.naipTiles);
    expect(tileUrls()).toContain(USGS_IMAGERY_TILES);
    expect(map.getPane("tilePane").querySelector("img.leaflet-image-layer")).toBeNull();
    laid.remove();
    expect(tileUrls()).toEqual([style("satellite").url]);
  });

  it("lays USGS's topographic map for Mapbox's, asking NAIP nothing", async () => {
    mapOn("topo");
    const fetchImpl = vi.fn();
    const laid = await layPrintBase(map, GEORGIA, { size: SIZE, fetchImpl, ...QUICK });
    expect(laid.words).toBe(CARD_MAP_WORDS.topo);
    expect(fetchImpl).not.toHaveBeenCalled();
    expect(tileUrls()).toContain(USGS_TOPO_TILES);
  });

  it("prints the topographic map where there is no public-domain imagery", async () => {
    mapOn("satellite");
    const fetchImpl = vi.fn();
    const laid = await layPrintBase(map, ALASKA, { size: SIZE, fetchImpl, ...QUICK });
    expect(laid.words).toBe(CARD_MAP_WORDS.noImagery);
    expect(fetchImpl).not.toHaveBeenCalled();
    expect(tileUrls()).toContain(USGS_TOPO_TILES);
    expect(tileUrls()).not.toContain(USGS_IMAGERY_TILES);
  });

  it("asks NAIP for the capture area in Web Mercator metres, within its 4,000 pixels a side", () => {
    const url = new URL(naipUrl(GEORGIA, SIZE.width, SIZE.height));
    expect(`${url.origin}${url.pathname}`).toBe(NAIP_EXPORT);
    const [west, south, east, north] = url.searchParams.get("bbox").split(",").map(Number);
    const sw = L.CRS.EPSG3857.project(L.latLng(GEORGIA[0]));
    const ne = L.CRS.EPSG3857.project(L.latLng(GEORGIA[1]));
    expect(west).toBeCloseTo(sw.x, 2);
    expect(south).toBeCloseTo(sw.y, 2);
    expect(east).toBeCloseTo(ne.x, 2);
    expect(north).toBeCloseTo(ne.y, 2);
    expect(url.searchParams.get("size")).toBe("1326,1110");
    expect(url.searchParams.get("bboxSR")).toBe("3857");
    expect(new URL(naipUrl(GEORGIA, 8000, 6000)).searchParams.get("size")).toBe("4000,3000");
    expect(inLowerFortyEight(GEORGIA)).toBe(true);
    expect(inLowerFortyEight(ALASKA)).toBe(false);
  });
});
