import L from "leaflet";
import { pmtilesLayer, tileTypeOf } from "./pmtilesLayer";
import { sourceOf } from "./MapLayerTiles";

/*
 * An imported map layer read from its PMTiles (docs/STORAGE.md §2.2): each tile a range of the archive drawn from a blob URL, a tile the
 * archive does not hold drawn empty and never an error, a read that fails a tileerror so new links are asked for, and new links taken
 * without a new layer.
 */

const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2]);

const archiveOf = (tiles, fail = null) => ({
  asked: [],
  async getZxy(z, x, y, signal) {
    this.asked.push([z, x, y, signal]);
    if (fail) throw fail;
    const bytes = tiles[`${z}/${x}/${y}`];
    return bytes ? { data: bytes.buffer } : undefined;
  },
});

// jsdom loads no image, so a tile given its blob URL is told it loaded, as a browser would tell it.
const draw = async (layer, coords) => {
  let finished;
  const drawn = new Promise((resolve) => { finished = resolve; });
  const tile = layer.createTile(coords, (error) => finished({ error, tile }));
  for (let turn = 0; turn < 10 && !tile.src; turn += 1) await new Promise((resolve) => setTimeout(resolve, 0));
  if (tile.src) tile.onload();
  return drawn;
};

describe("an imported map layer read from its PMTiles", () => {
  let made;
  beforeEach(() => {
    made = [];
    globalThis.URL.createObjectURL = vi.fn((blob) => {
      made.push(blob);
      return `blob:tile-${made.length}`;
    });
    globalThis.URL.revokeObjectURL = vi.fn();
  });

  it("draws a tile from its bytes, told apart by them", async () => {
    const archive = archiveOf({ "14/4357/6517": PNG, "14/4358/6517": JPEG });
    const layer = pmtilesLayer("https://bucket.example/a.pmtiles", {}, () => archive);
    const drawn = await draw(layer, { z: 14, x: 4357, y: 6517 });
    expect(drawn.error).toBeNull();
    expect(drawn.tile.src).toBe("blob:tile-1");
    expect(made[0].type).toBe("image/png");
    expect(URL.revokeObjectURL).toHaveBeenCalledWith("blob:tile-1");
    await draw(layer, { z: 14, x: 4358, y: 6517 });
    expect(made[1].type).toBe("image/jpeg");
    expect(archive.asked.map(([z, x, y]) => [z, x, y])).toEqual([[14, 4357, 6517], [14, 4358, 6517]]);
  });

  it("a tile the archive does not hold is empty, not an error", async () => {
    const layer = pmtilesLayer("https://bucket.example/a.pmtiles", {}, () => archiveOf({}));
    const { error, tile } = await draw(layer, { z: 3, x: 1, y: 2 });
    expect(error).toBeNull();
    expect(tile.style.visibility).toBe("hidden");
    expect(made).toEqual([]);
  });

  it("a read that fails is the tile's error, so new links are asked for", async () => {
    const layer = pmtilesLayer("https://bucket.example/a.pmtiles", {}, () => archiveOf({}, new Error("Bad response code: 403")));
    const { error } = await draw(layer, { z: 3, x: 1, y: 2 });
    expect(error.message).toBe("Bad response code: 403");
  });

  it("takes new links without a new layer", () => {
    const opened = [];
    const layer = pmtilesLayer("https://bucket.example/a.pmtiles?sig=1", {}, (url) => {
      opened.push(url);
      return archiveOf({});
    });
    layer.setUrl("https://bucket.example/a.pmtiles?sig=1");
    layer.setUrl("https://bucket.example/a.pmtiles?sig=2");
    expect(opened).toEqual(["https://bucket.example/a.pmtiles?sig=1", "https://bucket.example/a.pmtiles?sig=2"]);
    expect(layer).toBeInstanceOf(L.GridLayer);
  });

  it("tells tile types by their first bytes", () => {
    expect(tileTypeOf(PNG)).toBe("image/png");
    expect(tileTypeOf(JPEG)).toBe("image/jpeg");
    expect(tileTypeOf(new Uint8Array([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]))).toBe("image/webp");
    expect(tileTypeOf(new Uint8Array([1, 2]))).toBe("application/octet-stream");
  });
});

describe("where a layer is read from", () => {
  it("its PMTiles where the link names one, from the bucket or under the API", () => {
    expect(sourceOf({ tiles: "/map-layer-tiles/a/t/{z}/{x}/{y}", pmtiles: "https://acct.r2.cloudflarestorage.com/ezpz-prod/maplayers/a.pmtiles?X-Amz-Signature=s" }, "https://api.example/api"))
      .toEqual({ kind: "pmtiles", url: "https://acct.r2.cloudflarestorage.com/ezpz-prod/maplayers/a.pmtiles?X-Amz-Signature=s" });
    expect(sourceOf({ tiles: "/t", pmtiles: "/storage-files/maplayers/a.pmtiles/tok" }, "http://127.0.0.1:5000/api"))
      .toEqual({ kind: "pmtiles", url: "http://127.0.0.1:5000/api/storage-files/maplayers/a.pmtiles/tok" });
  });

  it("its tiles from the API where there is no PMTiles (a server from before them, a layer not moved yet)", () => {
    expect(sourceOf({ tiles: "/map-layer-tiles/a/t/{z}/{x}/{y}" }, "https://api.example/api"))
      .toEqual({ kind: "tiles", url: "https://api.example/api/map-layer-tiles/a/t/{z}/{x}/{y}" });
  });
});
