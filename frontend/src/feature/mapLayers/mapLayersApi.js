import api from "../auth/api";

/*
 * The imported map layers' calls (docs/MAP_LAYERS.md §6). A layer is made by the server from a file sent in pieces: the client never
 * sends a layer's content, only a file, a name, a rename or a deletion. Its tiles are read from signed links (`layerLinks`), which
 * need no bearer token, so Leaflet can ask for them as images. Paths are relative to VITE_API_URL, which already ends in /api.
 */

const body = (response) => response.data;
const one = (id) => `/map-layers/${encodeURIComponent(id)}`;
const upload = (id) => `/map-layers/uploads/${encodeURIComponent(id)}`;

/** The caller's Library layers, newest change first: `{ id, name, bytes, source_type, data: { tiles, source }, updated_at, ... }`. */
export const listMapLayers = () => api.get("/map-layers").then(body);

export const renameMapLayer = (id, name) => api.put(one(id), { name }).then(body);

export const deleteMapLayer = (id) => api.delete(one(id)).then(body);

/**
 * Starts an upload, or finds the one already made for the same `client_uuid` (Library) or `item` (pack): `{ name?, file_name, size,
 * client_uuid }` or `{ name?, file_name, size, pack, item }`. Answers how it stands; `state: "done"` with `result` when it was made
 * already.
 */
export const startUpload = (fields) => api.post("/map-layers/uploads", fields).then(body);

/** One piece of the file, as the request's body. */
export const sendPiece = (id, index, blob, { signal } = {}) =>
  api.put(`${upload(id)}/chunks/${index}`, blob, { headers: { "Content-Type": "application/octet-stream" }, signal }).then(body);

export const finishUpload = (id) => api.post(`${upload(id)}/finish`).then(body);

/** For an upload with `direct` (a bucket): `{ id, parts: { [index]: url } }`, where each piece goes, good for an hour. */
export const partLinks = (id, parts) => api.post(`${upload(id)}/parts`, { parts }).then(body);

/**
 * One piece sent straight to the bucket at its signed address (docs/STORAGE.md §2.3): no bearer token and no cookie, since the address
 * is its own permission, and the bucket holds the piece to the length its address was signed for. A refusal throws with its status,
 * as axios does, so the sender can tell it apart.
 */
export const sendPieceDirect = async (url, blob, { signal } = {}) => {
  const response = await fetch(url, { method: "PUT", body: blob, signal, credentials: "omit", mode: "cors" });
  await response.text().catch(() => "");                 // read to its end, so the answer is not cut off once the upload ends
  if (!response.ok) {
    const error = new Error(`The file store answered ${response.status}.`);
    error.response = { status: response.status };
    error.direct = true;
    throw error;
  }
};

export const uploadStatus = (id) => api.get(upload(id)).then(body);

export const cancelUpload = (id) => api.delete(upload(id)).then(body);

/**
 * `{ links: { [sha256]: { tiles, file, pmtiles? } }, expires }`: `tiles` and `file` are paths under the API's base; `pmtiles`, where the
 * layer has one, is the bucket's own address, or a path under the API's base on a server that keeps files itself. Good until `expires`.
 */
export const layerLinks = (files) => api.post("/map-layers/links", { files }).then(body);

/** What a refused upload or call says, in words for the person: the server's sentence where it gave one. */
export const mapLayerErrorMessage = (error) => {
  const data = error?.response?.data;
  if (data?.error && data?.code) return data.error;
  if (!error?.response) return "It did not reach the server. Check the connection and try again.";
  return "The map layer could not be uploaded. Try again.";
};
