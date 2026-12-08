import L from "leaflet";
import { FetchSource, PMTiles } from "pmtiles";

/*
 * An imported map layer read from its PMTiles by ranges (docs/STORAGE.md §2.2), in place of a tile layer asking the API for every
 * tile: with a bucket, the signed link is the bucket's own address, so the VM is not on the path of a single tile. The archive's
 * directories are read once and kept; each tile is a range of the file, drawn from a blob URL let go of once the image has it.
 *
 * A tile the archive does not hold (outside what the layer covers, or nothing to draw there) is an empty tile, never an error. A read
 * that fails is a `tileerror`, as a tile layer's is, so the caller can ask for new links (they last 6 to 12 hours). `setUrl` takes new
 * links without redrawing: only tiles asked for from then come from the new archive.
 *
 * Tiles are told apart by their bytes, not the archive's header: a layer whose tiles are partly opaque is JPEG where they are and PNG
 * where they are not (backend/maplayers/convert.py), and its header says PNG.
 */

const typeOf = (bytes) => {
  if (bytes.length > 3 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) return "image/png";
  if (bytes.length > 2 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
  if (bytes.length > 11 && bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50) return "image/webp";
  return "application/octet-stream";
};

export const openArchive = (url) => new PMTiles(new FetchSource(url));

const PmtilesLayer = L.GridLayer.extend({
  initialize(url, options = {}, open = openArchive) {
    L.GridLayer.prototype.initialize.call(this, options);
    this._open = open;
    this._url = url;
    this._archive = open(url);
    this._reads = new Map();
    this.on("tileunload", ({ coords }) => this._stop(coords));
  },

  setUrl(url) {
    if (url === this._url) return this;
    this._url = url;
    this._archive = this._open(url);
    return this;
  },

  _stop(coords) {
    const key = this._tileCoordsToKey(coords);
    this._reads.get(key)?.abort();
    this._reads.delete(key);
  },

  createTile(coords, done) {
    const tile = document.createElement("img");
    tile.alt = "";
    tile.setAttribute("role", "presentation");
    const key = this._tileCoordsToKey(coords);
    const reading = new AbortController();
    this._reads.set(key, reading);
    const finished = (error) => {
      if (this._reads.get(key) === reading) this._reads.delete(key);
      done(error, tile);
    };
    this._archive
      .getZxy(coords.z, coords.x, coords.y, reading.signal)
      .then((found) => {
        if (reading.signal.aborted) return;
        if (!found?.data) {
          tile.style.visibility = "hidden";
          finished(null);
          return;
        }
        const bytes = new Uint8Array(found.data);
        const url = URL.createObjectURL(new Blob([bytes], { type: typeOf(bytes) }));
        tile.onload = () => {
          URL.revokeObjectURL(url);
          finished(null);
        };
        tile.onerror = () => {
          URL.revokeObjectURL(url);
          finished(new Error("This tile could not be drawn."));
        };
        tile.src = url;
      })
      .catch((error) => {
        if (!reading.signal.aborted) finished(error);
      });
    return tile;
  },
});

/** A Leaflet layer over the PMTiles at `url`; `options` are a GridLayer's (pane, bounds, native levels, opacity). */
export const pmtilesLayer = (url, options, open) => new PmtilesLayer(url, options, open);

export { typeOf as tileTypeOf };

export default pmtilesLayer;
