import {
  LAYER_OPACITY,
  LINK_REFRESH_MS,
  MAP_LAYERS_STORAGE_KEY,
  drawnLayers,
  filesOf,
  hasGeoMarks,
  isTiff,
  layerDetail,
  layersOf,
  linksServe,
  missingOf,
  namesTiles,
  opacityOf,
  readPrefs,
  tilesOf,
  uploadFraction,
  uploadWords,
  writePrefs,
} from "./mapLayers";

/*
 * The imported map layers' pure part (docs/MAP_LAYERS.md §7): which layers there are, which this browser draws, when their links
 * are asked for again, what a file is before it is sent, and the words for an upload.
 */

const A = "a".repeat(64);
const B = "b".repeat(64);
const tiles = (sha256, extra = {}) => ({ sha256, bytes: 18342912, format: "jpg", minzoom: 8, maxzoom: 14, bounds: [-84.47, 34.62, -84.25, 34.81], count: 3120, ...extra });
const data = (sha256, extra) => ({ version: 1, tiles: tiles(sha256, extra), source: { type: "geotiff", name: "map.tif", bytes: 61210333 } });

const memory = (initial = {}) => {
  const kept = { ...initial };
  return { getItem: (key) => kept[key] ?? null, setItem: (key, value) => { kept[key] = value; }, kept };
};

const bytes = (text) => new TextEncoder().encode(text);

describe("an opacity", () => {
  it("is a whole percentage from 10 to 100, in steps of 5", () => {
    expect(opacityOf(55)).toBe(55);
    expect(opacityOf(57)).toBe(55);
    expect(opacityOf(58)).toBe(60);
    expect(opacityOf(0)).toBe(LAYER_OPACITY.MIN);
    expect(opacityOf(140)).toBe(100);
    expect(opacityOf("x")).toBe(LAYER_OPACITY.DEFAULT);
  });
});

describe("what the browser keeps", () => {
  it("comes back as it was written", () => {
    const storage = memory();
    writePrefs(storage, { [A]: { on: true, opacity: 65 } });
    expect(readPrefs(storage)).toEqual({ [A]: { on: true, opacity: 65 } });
  });

  it("passes over what it cannot read", () => {
    expect(readPrefs(memory({ [MAP_LAYERS_STORAGE_KEY]: "not json" }))).toEqual({});
    expect(readPrefs(memory({ [MAP_LAYERS_STORAGE_KEY]: "[1,2]" }))).toEqual({});
    const kept = JSON.stringify({ [A]: { on: "yes", opacity: 7 }, nothash: { on: true }, [B]: null });
    expect(readPrefs(memory({ [MAP_LAYERS_STORAGE_KEY]: kept }))).toEqual({ [A]: { on: false, opacity: 10 } });
  });

  it("is no failure where nothing can be kept", () => {
    const refusing = { getItem: () => null, setItem: () => { throw new Error("full"); } };
    expect(() => writePrefs(refusing, { [A]: { on: true, opacity: 50 } })).not.toThrow();
    expect(readPrefs(null)).toEqual({});
  });
});

describe("a layer's tiles", () => {
  it("are drawn only when they say where and at which levels", () => {
    expect(tilesOf(data(A))).toMatchObject({ sha256: A, minzoom: 8, maxzoom: 14 });
    expect(tilesOf({})).toBeNull();
    expect(tilesOf(data("A".repeat(64)))).toBeNull();
    expect(tilesOf(data(A, { minzoom: 15 }))).toBeNull();
    expect(tilesOf(data(A, { maxzoom: 14.5 }))).toBeNull();
    expect(tilesOf(data(A, { bounds: [-84.25, 34.62, -84.47, 34.81] }))).toBeNull();
    expect(tilesOf(data(A, { bounds: [0, 0, 1] }))).toBeNull();
    expect(tilesOf(data(A, { bounds: [0, 0, 1, NaN] }))).toBeNull();
  });

  it("are said in a line: what they were made from, their levels, their size", () => {
    expect(layerDetail(data(A))).toBe("GeoTIFF · levels 8–14 · 17.5 MB");
    expect(layerDetail({ ...data(A, { minzoom: 12, maxzoom: 12, bytes: 900 * 1024 }), source: { type: "mbtiles" } })).toBe("MBTiles · level 12 · 900 KB");
    expect(layerDetail({})).toBe("");
  });
});

describe("the layers there are", () => {
  const library = [{ id: 4, name: "ELLIJAY 1-50K", data: data(A) }, { id: 5, name: "BROKEN", data: {} }];
  const packItems = [
    { uuid: "layer-1", kind: "maplayer", name: "SECTIONAL", data: data(B) },
    { uuid: "layer-2", kind: "maplayer", name: "GONE", data: data(B), deleted: true },
    { uuid: "lz-1", kind: "lz", name: "LZ HAWK", data: {} },
    { uuid: "layer-3", kind: "maplayer", name: "THE SAME FILE", data: data(A) },
  ];

  it("are the Library's, then the open pack's layers", () => {
    const layers = layersOf({ library, packItems, pack: "p-1" });
    expect(layers.map((layer) => layer.key)).toEqual(["library:4", "pack:p-1:layer-1", "pack:p-1:layer-3"]);
    expect(layers[1]).toMatchObject({ where: "pack", item: "layer-1", name: "SECTIONAL" });
    expect(layersOf({ library, packItems, pack: null }).map((layer) => layer.key)).toEqual(["library:4"]);
  });

  it("draw each file switched on once, at its opacity, the first listed lowest", () => {
    const layers = layersOf({ library, packItems, pack: "p-1" });
    expect(drawnLayers(layers, {})).toEqual([]);
    const drawn = drawnLayers(layers, { [A]: { on: true, opacity: 60 }, [B]: { on: true, opacity: 100 } });
    expect(drawn.map((layer) => [layer.sha256, layer.name, layer.opacity])).toEqual([
      [A, "ELLIJAY 1-50K", 60],
      [B, "SECTIONAL", 100],
    ]);
    expect(drawn[0]).toMatchObject({ bounds: [[34.62, -84.47], [34.81, -84.25]], minzoom: 8, maxzoom: 14 });
    expect(filesOf(layers)).toEqual([A, B]);
  });
});

describe("the links", () => {
  const now = Date.parse("2026-12-06T12:00:00Z");
  const links = (expires, files = [A]) => ({ expires, links: Object.fromEntries(files.map((sha) => [sha, { tiles: `/map-layer-tiles/${sha}/t/{z}/{x}/{y}` }])) });

  it("serve until an hour before they end, and only the files they name", () => {
    expect(linksServe(links("2026-12-06T18:00:00Z"), [A], now)).toBe(true);
    expect(linksServe(links(new Date(now + LINK_REFRESH_MS - 1000).toISOString()), [A], now)).toBe(false);
    expect(linksServe(links("2026-12-06T18:00:00Z"), [A, B], now)).toBe(false);
    expect(linksServe(null, [], now)).toBe(true);
    expect(linksServe(null, [A], now)).toBe(false);
    expect(linksServe({ expires: "whenever", links: {} }, [A], now)).toBe(false);
  });

  it("serve a file they were asked about and left out, until they are due", () => {
    const answered = { ...links("2026-12-06T18:00:00Z"), links: {}, missing: [B], asked: [A, B] };
    expect(linksServe(answered, [B], now)).toBe(true);
    expect(linksServe(answered, [A, B], now)).toBe(true);
    expect(linksServe({ ...answered, expires: new Date(now + LINK_REFRESH_MS - 1000).toISOString() }, [B], now)).toBe(false);
    expect(linksServe(answered, ["c".repeat(64)], now)).toBe(false);
    expect([...missingOf(answered)]).toEqual([B]);
    expect(missingOf(null).size).toBe(0);
    expect(missingOf({ missing: "nope" }).size).toBe(0);
  });
});

describe("what a file is", () => {
  it("is a TIFF or a BigTIFF by its first bytes", () => {
    expect(isTiff(new Uint8Array([0x49, 0x49, 0x2a, 0x00]))).toBe(true);
    expect(isTiff(new Uint8Array([0x4d, 0x4d, 0x00, 0x2a]))).toBe(true);
    expect(isTiff(new Uint8Array([0x49, 0x49, 0x2b, 0x00]))).toBe(true);
    expect(isTiff(bytes("%PDF"))).toBe(false);
  });

  it("is an MBTiles where its schema names tiles", () => {
    expect(namesTiles(bytes("SQLite format 3\u0000 ... CREATE TABLE tiles (zoom_level integer, tile_column integer)"))).toBe(true);
    expect(namesTiles(bytes('SQLite format 3\u0000 ... CREATE VIEW "tiles" AS SELECT map.zoom_level'))).toBe(true);
    expect(namesTiles(bytes("SQLite format 3\u0000 ... CREATE TABLE Points (ID INTEGER)"))).toBe(false);
    expect(namesTiles(bytes("SQLite format 3\u0000 ... CREATE TABLE tiles_old (x)"))).toBe(false);
  });

  it("is a georeferenced PDF where it says so in either encoding", () => {
    expect(hasGeoMarks(bytes("<< /Type /Measure /Subtype /GEO /GPTS [ 34.7 -84.4 ] >>"))).toBe(true);
    expect(hasGeoMarks(bytes("<< /LGIDict << /CTM [ 1 0 0 1 0 0 ] >> >>"))).toBe(true);
    expect(hasGeoMarks(bytes("<< /Type /Page /Contents 4 0 R >> OPORD 24-03"))).toBe(false);
  });
});

describe("an upload's words", () => {
  it("say what it is doing and how far it is", () => {
    expect(uploadWords({ phase: "sending", sent: 32 * 1024 * 1024, size: 128 * 1024 * 1024 })).toBe("Sending · 25%");
    expect(uploadWords({ phase: "working", status: { state: "queued", ahead: 2 } })).toBe("Waiting for 2 ahead");
    expect(uploadWords({ phase: "working", status: { state: "queued", ahead: 0 } })).toBe("Waiting to start");
    expect(uploadWords({ phase: "working", status: { state: "converting", stage: "tiling", done: 61, total: 100 } })).toBe("Making tiles · 61%");
    expect(uploadWords({ phase: "working", status: { state: "converting", stage: "rendering", done: 0, total: 1 } })).toBe("Drawing the PDF · 0%");
    expect(uploadWords({ phase: "failed", error: "This PDF is not georeferenced." })).toBe("This PDF is not georeferenced.");
    expect(uploadWords({ phase: "done" })).toBe("Ready");
  });

  it("put sending in the first half of the bar and making tiles in the second", () => {
    expect(uploadFraction({ phase: "sending", sent: 50, size: 100 })).toBe(0.25);
    expect(uploadFraction({ phase: "working", status: { state: "converting", done: 1, total: 2 } })).toBe(0.75);
    expect(uploadFraction({ phase: "done" })).toBe(1);
  });
});
