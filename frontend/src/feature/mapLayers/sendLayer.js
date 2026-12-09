import * as layersApi from "./mapLayersApi";

/*
 * Sends a file to be made into a map layer (docs/MAP_LAYERS.md §6.1): the upload is started (or found again by its `client_uuid` or
 * pack `item`, so a try after a lost answer, or after the tab was closed part way, goes on where it was), each piece the server has
 * not got is sent, the upload is finished, and how it stands is asked every two seconds until it is made or refused.
 *
 * With a bucket the upload says `direct`: each piece goes straight to the bucket at an address the server signs for it (asked for a few
 * pieces at a time, as each lasts an hour), and the server checks them there when it is finished (docs/STORAGE.md §2.3). A piece the
 * bucket refused is sent again at a new address, since the refusal may be an address that ran out.
 *
 * `onStatus(status, sent)` hears the server's answer each time, and how many bytes it holds. Resolves to the last status: `done`
 * (with `result`), `failed` (with `code` and `error`) or `cancelled`. Throws when the server could not be reached, or refused a piece,
 * after trying again; a refusal to start throws the server's answer. `signal` stops it, the pieces in flight with it.
 */

const RETRY_AFTER_MS = [1000, 3000, 10000];
const LINKS_AT_ONCE = 8;
const ENDED = new Set(["done", "failed", "cancelled"]);

const wait = (ms, signal) =>
  new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(new DOMException("Stopped", "AbortError"));
      return;
    }
    const timer = setTimeout(resolve, ms);
    signal?.addEventListener("abort", () => {
      clearTimeout(timer);
      reject(new DOMException("Stopped", "AbortError"));
    }, { once: true });
  });

// A piece that met no connection, a busy server or one restarting is sent again; any other refusal is final.
const worthRetrying = (error) => {
  if (error?.direct) return true;
  const status = error?.response?.status;
  return !status || status === 429 || status >= 500;
};

const withRetries = async (work, { signal, sleep }) => {
  for (let attempt = 0; ; attempt += 1) {
    try {
      return await work();
    } catch (error) {
      if (signal?.aborted || attempt >= RETRY_AFTER_MS.length || !worthRetrying(error)) throw error;
      await sleep(RETRY_AFTER_MS[attempt], signal);
    }
  }
};

const held = (status) => Math.min(status.size ?? 0, (status.received?.length ?? 0) * (status.chunk_bytes ?? 0));

export const sendLayer = async ({ file, fields, onStatus = () => {}, signal, api = layersApi, sleep = wait, pollMs = 2000 }) => {
  let status = await withRetries(() => api.startUpload({ ...fields, file_name: file.name, size: file.size }), { signal, sleep });
  onStatus(status, held(status));
  if (ENDED.has(status.state)) return status;

  if (status.state === "receiving" && status.direct) {
    // What the bucket holds already (a reload part way): the server reads it from the bucket's own list.
    status = await withRetries(() => api.uploadStatus(status.id), { signal, sleep });
    onStatus(status, held(status));
  }
  if (status.state === "receiving") {
    const received = new Set(status.received ?? []);
    const size = status.chunk_bytes;
    const missing = [];
    for (let index = 0; index < status.chunks; index += 1) if (!received.has(index)) missing.push(index);
    let links = new Map();
    const linkFor = async (index) => {
      if (!links.has(index)) {
        const next = missing.filter((other) => other >= index && !received.has(other)).slice(0, LINKS_AT_ONCE);
        const answer = await api.partLinks(status.id, next);
        links = new Map(Object.entries(answer?.parts ?? {}).map(([at, url]) => [Number(at), url]));
        if (!links.has(index)) throw Object.assign(new Error("No address was given for a piece."), { direct: true });
      }
      return links.get(index);
    };
    for (const index of missing) {
      const piece = file.slice(index * size, Math.min(file.size, (index + 1) * size));
      const answer = await withRetries(async () => {
        if (!status.direct) return api.sendPiece(status.id, index, piece, { signal });
        try {
          return await api.sendPieceDirect(await linkFor(index), piece, { signal });
        } catch (error) {
          links = new Map();
          throw error;
        }
      }, { signal, sleep });
      received.add(index);
      status = { ...status, ...(answer && typeof answer === "object" ? answer : {}), received: [...received] };
      onStatus(status, held(status));
    }
    status = await withRetries(() => api.finishUpload(status.id), { signal, sleep });
    onStatus(status, file.size);
  }

  while (!ENDED.has(status.state)) {
    await sleep(pollMs, signal);
    status = await withRetries(() => api.uploadStatus(status.id), { signal, sleep });
    onStatus(status, file.size);
  }
  return status;
};

export default sendLayer;
