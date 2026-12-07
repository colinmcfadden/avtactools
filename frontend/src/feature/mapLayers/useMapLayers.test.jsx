import { act, renderHook, waitFor } from "@testing-library/react";
import * as layersApi from "./mapLayersApi";
import { MAP_LAYERS_STORAGE_KEY } from "./mapLayers";
import { useMapLayerLibrary, useMapLayers } from "./useMapLayers";

/*
 * The imported map layers' state (docs/MAP_LAYERS.md §7): the Library's list once the feature is on, links for every layer listed,
 * which are drawn kept in this browser, and an upload that, once made, is switched on and gone to.
 */

vi.mock("./mapLayersApi", async (importOriginal) => ({
  ...(await importOriginal()),
  listMapLayers: vi.fn(),
  layerLinks: vi.fn(),
  startUpload: vi.fn(),
  sendPiece: vi.fn(),
  finishUpload: vi.fn(),
  uploadStatus: vi.fn(),
  cancelUpload: vi.fn(),
  deleteMapLayer: vi.fn(),
}));

const A = "a".repeat(64);
const B = "b".repeat(64);
const data = (sha256) => ({ tiles: { sha256, bytes: 1000, format: "png", minzoom: 8, maxzoom: 14, bounds: [-84.47, 34.62, -84.25, 34.81], count: 9 } });
const later = () => new Date(Date.now() + 8 * 3600 * 1000).toISOString();

const both = (options) => {
  const library = useMapLayerLibrary({ enabled: options.enabled });
  return { library, layers: useMapLayers({ ...options, library }) };
};

beforeEach(() => {
  window.localStorage.clear();
  vi.mocked(layersApi.listMapLayers).mockResolvedValue([{ id: 4, name: "ELLIJAY", data: data(A) }]);
  vi.mocked(layersApi.layerLinks).mockImplementation(async (files) => ({
    expires: later(),
    links: Object.fromEntries(files.map((sha) => [sha, { tiles: `/map-layer-tiles/${sha}/tok/{z}/{x}/{y}`, file: `/map-layer-files/${sha}/tok/layer.mbtiles` }])),
  }));
});

afterEach(() => vi.clearAllMocks());

describe("the imported map layers' state", () => {
  it("lists the Library's and the open pack's, and asks for links for all of them", async () => {
    const packItems = [{ uuid: "layer-1", kind: "maplayer", name: "SECTIONAL", data: data(B) }];
    const { result } = renderHook(() => both({ enabled: true, pack: "p-1", packItems }));
    await waitFor(() => expect(result.current.layers.layers).toHaveLength(2));
    await waitFor(() => expect(result.current.layers.links?.links?.[B]).toBeTruthy());
    expect(layersApi.layerLinks).toHaveBeenCalledWith([A, B]);
    expect(result.current.layers.drawn).toEqual([]);
  });

  it("draws what is switched on, keeps it in this browser, and goes to a layer shown", async () => {
    const { result } = renderHook(() => both({ enabled: true }));
    await waitFor(() => expect(result.current.layers.layers).toHaveLength(1));
    act(() => result.current.layers.show(result.current.layers.layerOf("library:4")));
    expect(result.current.layers.drawn.map((layer) => [layer.sha256, layer.opacity])).toEqual([[A, 100]]);
    expect(result.current.layers.fit).toMatchObject({ bounds: [[34.62, -84.47], [34.81, -84.25]], key: 1 });
    expect(result.current.layers.openIds.has(4)).toBe(true);
    act(() => result.current.layers.setOpacity(A, 42));
    expect(JSON.parse(window.localStorage.getItem(MAP_LAYERS_STORAGE_KEY))).toEqual({ [A]: { on: true, opacity: 40 } });
  });

  it("asks once for a file the server has not got, says so, and does not ask again and again", async () => {
    vi.mocked(layersApi.layerLinks).mockImplementation(async () => ({ expires: later(), links: {}, missing: [A] }));
    const toast = vi.fn();
    const { result } = renderHook(() => both({ enabled: true, toast }));
    await waitFor(() => expect(result.current.layers.missing.has(A)).toBe(true));
    // A page once asked again the moment each answer came, for as long as it was open.
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(layersApi.layerLinks).toHaveBeenCalledTimes(1);
    act(() => result.current.layers.show(result.current.layers.layerOf("library:4")));
    expect(toast).toHaveBeenCalledWith({ tone: "error", message: "“ELLIJAY” cannot be drawn: its file is not on the server any more. Remove it and import it again." });
    expect(layersApi.layerLinks).toHaveBeenCalledTimes(1);
  });

  it("asks once too for a file left out with no word why (a server from before missing)", async () => {
    vi.mocked(layersApi.layerLinks).mockImplementation(async () => ({ expires: later(), links: {} }));
    const { result } = renderHook(() => both({ enabled: true }));
    await waitFor(() => expect(result.current.layers.links?.asked).toEqual([A]));
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(layersApi.layerLinks).toHaveBeenCalledTimes(1);
    expect(result.current.layers.missing.size).toBe(0);
  });

  it("asks for nothing, and draws nothing, without the feature", async () => {
    window.localStorage.setItem(MAP_LAYERS_STORAGE_KEY, JSON.stringify({ [A]: { on: true, opacity: 100 } }));
    const { result } = renderHook(() => both({ enabled: false }));
    expect(result.current.layers.layers).toEqual([]);
    expect(result.current.layers.drawn).toEqual([]);
    expect(layersApi.listMapLayers).not.toHaveBeenCalled();
    expect(layersApi.layerLinks).not.toHaveBeenCalled();
  });

  it("switches on and goes to a layer once its upload is made", async () => {
    vi.mocked(layersApi.listMapLayers).mockResolvedValueOnce([]);
    vi.mocked(layersApi.startUpload).mockResolvedValue({ id: "u-1", name: "ELLIJAY", state: "done", result: { kind: "library", id: 4 } });
    const toast = vi.fn();
    const { result } = renderHook(() => both({ enabled: true, toast }));
    await waitFor(() => expect(layersApi.listMapLayers).toHaveBeenCalledTimes(1));
    act(() => {
      result.current.layers.upload({ name: "ellijay.tif", size: 10, slice: () => new Blob() }, { name: "ELLIJAY", clientUuid: "c-1" });
    });
    await waitFor(() => expect(result.current.layers.drawn.map((layer) => layer.sha256)).toEqual([A]));
    expect(layersApi.startUpload).toHaveBeenCalledWith({ name: "ELLIJAY", client_uuid: "c-1", file_name: "ellijay.tif", size: 10 });
    expect(result.current.layers.fit?.key).toBe(1);
    expect(result.current.layers.uploads[0]).toMatchObject({ phase: "done", where: "library" });
    expect(toast).toHaveBeenCalledWith({ message: "“ELLIJAY” is ready, switched on in Layers." });
  });

  it("says an upload the server would not make, in its words, and lets it be tried again", async () => {
    vi.mocked(layersApi.startUpload).mockRejectedValue({ response: { status: 413, data: { code: "library_full", error: "Your Library has 50 map layers, the most it can hold." } } });
    const toast = vi.fn();
    const { result } = renderHook(() => both({ enabled: true, toast }));
    act(() => {
      result.current.layers.upload({ name: "ellijay.tif", size: 10, slice: () => new Blob() }, { name: "ELLIJAY", clientUuid: "c-1" });
    });
    await waitFor(() => expect(result.current.layers.uploads[0]?.phase).toBe("failed"));
    expect(result.current.layers.uploads[0].error).toBe("Your Library has 50 map layers, the most it can hold.");
    vi.mocked(layersApi.startUpload).mockResolvedValue({ id: "u-1", name: "ELLIJAY", state: "done", result: { kind: "library", id: 4 } });
    act(() => result.current.layers.retryUpload(result.current.layers.uploads[0].key));
    await waitFor(() => expect(result.current.layers.uploads[0]?.phase).toBe("done"));
    expect(vi.mocked(layersApi.startUpload).mock.calls.map(([fields]) => fields.client_uuid)).toEqual(["c-1", "c-1"]);
  });
});
