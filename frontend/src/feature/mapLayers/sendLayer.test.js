import { sendLayer } from "./sendLayer";

/*
 * Sending a file to be made into a map layer (docs/MAP_LAYERS.md §6.1): only the pieces the server has not got are sent, each piece is
 * the file's own bytes at its place, a piece that met no connection is sent again, a refusal is not, and how the upload stands is asked
 * until it has ended.
 */

const fileOf = (size) => {
  const all = new Uint8Array(size).map((_, i) => i % 251);
  return { name: "map.tif", size, slice: (start, end) => ({ start, end, bytes: all.slice(start, end) }) };
};

const noWait = () => Promise.resolve();

const fakeApi = (overrides = {}) => {
  const calls = { started: [], pieces: [], finished: 0, polled: 0 };
  const states = [
    { state: "queued", ahead: 1 },
    { state: "converting", stage: "tiling", done: 3, total: 10 },
    { state: "done", result: { kind: "library", id: 7 } },
  ];
  const api = {
    startUpload: async (fields) => {
      calls.started.push(fields);
      return { id: "u-1", name: "MAP", size: fields.size, chunk_bytes: 10, chunks: 3, received: [1], state: "receiving" };
    },
    sendPiece: async (id, index, blob) => {
      calls.pieces.push({ id, index, start: blob.start, end: blob.end });
      return { id, state: "receiving" };
    },
    finishUpload: async () => {
      calls.finished += 1;
      return { id: "u-1", state: "queued", ahead: 2 };
    },
    uploadStatus: async () => ({ id: "u-1", ...states[Math.min(calls.polled++, states.length - 1)] }),
    ...overrides,
  };
  return { api, calls };
};

describe("sending a map layer", () => {
  it("sends only what the server has not got, finishes, and asks until it is made", async () => {
    const { api, calls } = fakeApi();
    const heard = [];
    const final = await sendLayer({ file: fileOf(25), fields: { name: "MAP", client_uuid: "c-1" }, api, sleep: noWait, onStatus: (status, sent) => heard.push([status.state, sent]) });
    expect(calls.started).toEqual([{ name: "MAP", client_uuid: "c-1", file_name: "map.tif", size: 25 }]);
    expect(calls.pieces).toEqual([
      { id: "u-1", index: 0, start: 0, end: 10 },
      { id: "u-1", index: 2, start: 20, end: 25 },
    ]);
    expect(calls.finished).toBe(1);
    expect(final).toMatchObject({ state: "done", result: { kind: "library", id: 7 } });
    expect(heard[0]).toEqual(["receiving", 10]);
    expect(heard.map(([state]) => state)).toEqual(["receiving", "receiving", "receiving", "queued", "queued", "converting", "done"]);
    expect(heard[heard.length - 1][1]).toBe(25);
  });

  it("answers at once with one made already (the same file sent again)", async () => {
    const { api, calls } = fakeApi({ startUpload: async () => ({ state: "done", result: { kind: "pack", pack: "p", item: "layer-1" } }) });
    const final = await sendLayer({ file: fileOf(25), fields: {}, api, sleep: noWait });
    expect(final.result).toEqual({ kind: "pack", pack: "p", item: "layer-1" });
    expect(calls.pieces).toEqual([]);
  });

  it("goes on with one the server is already making", async () => {
    const { api, calls } = fakeApi({ startUpload: async () => ({ id: "u-1", state: "converting", chunks: 3, received: [0, 1, 2] }) });
    const final = await sendLayer({ file: fileOf(25), fields: {}, api, sleep: noWait });
    expect(final.state).toBe("done");
    expect(calls.pieces).toEqual([]);
    expect(calls.finished).toBe(0);
  });

  it("sends a piece again after no connection or a busy server, never after a refusal", async () => {
    let tries = 0;
    const flaky = fakeApi({
      sendPiece: async (id, index) => {
        tries += 1;
        if (tries === 1) throw new Error("Network Error");
        if (tries === 2) throw Object.assign(new Error("busy"), { response: { status: 503 } });
        return { id, index };
      },
    });
    await expect(sendLayer({ file: fileOf(25), fields: {}, api: flaky.api, sleep: noWait })).resolves.toMatchObject({ state: "done" });
    expect(tries).toBe(4);

    const refused = fakeApi({ sendPiece: async () => { throw Object.assign(new Error("no"), { response: { status: 409, data: { code: "not_receiving" } } }); } });
    await expect(sendLayer({ file: fileOf(25), fields: {}, api: refused.api, sleep: noWait })).rejects.toThrow("no");
  });

  it("stops when asked, the pieces with it", async () => {
    const controller = new AbortController();
    const { api, calls } = fakeApi({
      sendPiece: async (id, index, blob, { signal }) => {
        controller.abort();
        expect(signal.aborted).toBe(true);
        throw Object.assign(new Error("canceled"), { code: "ERR_CANCELED" });
      },
    });
    await expect(sendLayer({ file: fileOf(25), fields: {}, api, signal: controller.signal, sleep: noWait })).rejects.toThrow("canceled");
    expect(calls.finished).toBe(0);
  });

  it("says a layer the server would not make as it said it", async () => {
    const { api } = fakeApi({ uploadStatus: async () => ({ id: "u-1", state: "failed", code: "not_georeferenced", error: "This PDF is not georeferenced." }) });
    await expect(sendLayer({ file: fileOf(25), fields: {}, api, sleep: noWait })).resolves.toMatchObject({ state: "failed", code: "not_georeferenced" });
  });
});
