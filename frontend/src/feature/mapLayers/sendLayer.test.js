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

  describe("straight to a bucket", () => {
    const directApi = (overrides = {}) => {
      const made = fakeApi();
      const asked = [];
      const put = [];
      made.api.startUpload = async (fields) => {
        made.calls.started.push(fields);
        return { id: "u-1", size: fields.size, chunk_bytes: 10, chunks: 3, received: [], state: "receiving", direct: true };
      };
      let polled = 0;
      const status = made.api.uploadStatus;
      made.api.uploadStatus = async (id) => {
        polled += 1;
        if (polled === 1) return { id, size: 25, chunk_bytes: 10, chunks: 3, received: [1], state: "receiving", direct: true };
        return status(id);
      };
      made.api.partLinks = async (id, parts) => {
        asked.push(parts);
        return { id, parts: Object.fromEntries(parts.map((index) => [String(index), `https://bucket.example/part-${index}?try=${asked.length}`])) };
      };
      made.api.sendPieceDirect = async (url, blob) => {
        put.push({ url, start: blob.start, end: blob.end });
      };
      made.api.sendPiece = async () => {
        throw new Error("a direct upload's pieces never go through the server");
      };
      Object.assign(made.api, overrides);
      return { ...made, asked, put };
    };

    it("asks the server where each missing piece goes and sends it there", async () => {
      const { api, calls, asked, put } = directApi();
      const final = await sendLayer({ file: fileOf(25), fields: {}, api, sleep: noWait });
      expect(final.state).toBe("done");
      expect(asked).toEqual([[0, 2]]);                                  // what the bucket held was read first: piece 1 is not sent
      expect(put).toEqual([
        { url: "https://bucket.example/part-0?try=1", start: 0, end: 10 },
        { url: "https://bucket.example/part-2?try=1", start: 20, end: 25 },
      ]);
      expect(calls.finished).toBe(1);
    });

    it("a piece the bucket refused goes again at a new address", async () => {
      let tries = 0;
      const { api, asked, put } = directApi({});
      const send = api.sendPieceDirect;
      api.sendPieceDirect = async (url, blob) => {
        tries += 1;
        if (tries === 1) throw Object.assign(new Error("expired"), { response: { status: 403 }, direct: true });
        return send(url, blob);
      };
      await expect(sendLayer({ file: fileOf(25), fields: {}, api, sleep: noWait })).resolves.toMatchObject({ state: "done" });
      expect(asked).toEqual([[0, 2], [0, 2]]);
      expect(put.map((p) => p.url)).toEqual(["https://bucket.example/part-0?try=2", "https://bucket.example/part-2?try=2"]);
    });

    it("gives up after trying again, and on the server refusing its addresses", async () => {
      const { api } = directApi({
        sendPieceDirect: async () => { throw Object.assign(new Error("cors"), { direct: true }); },
      });
      await expect(sendLayer({ file: fileOf(25), fields: {}, api, sleep: noWait })).rejects.toThrow("cors");
      const refused = directApi({
        partLinks: async () => { throw Object.assign(new Error("not now"), { response: { status: 409 } }); },
      });
      await expect(sendLayer({ file: fileOf(25), fields: {}, api: refused.api, sleep: noWait })).rejects.toThrow("not now");
    });
  });
});
