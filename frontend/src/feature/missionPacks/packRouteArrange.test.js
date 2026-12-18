import { act, renderHook } from "@testing-library/react";
import { useFlots } from "../flot/useFlots";
import { restoreSketchRoute, useRouteSketch } from "../msnxImport/useRouteSketch";
import { useFakePack } from "./fakePack";
import { routeSetData } from "./packRoutes";
import { usePackRoutes } from "./usePackRoutes";

// Routes arranged in a Mission Pack: moved between two of its sets, joined, recoloured. Each reaches the
// pack as operations on the items it changed, in words, and an undo sends the change back.

const point = (id, lat, lon, name) => ({ id, lat, lon, kind: "amps", ptType: "turn", name, role: "waypoint", ele: null });
const RED = { id: "r-1", name: "RED 1", color: "#FF453A", points: [point("p-1", 34.5, -84.1, ".SP"), point("p-2", 34.6, -84.2, ".RP")] };
const BLUE = { id: "r-2", name: "BLUE 1", color: "#0A84FF", points: [point("q-1", 34.7, -84.3, ".CP1"), point("q-2", 34.8, -84.4, ".LZ")] };
const GREEN = { id: "r-3", name: "GREEN 1", color: "#32D74B", points: [point("g-1", 35, -85, ".A"), point("g-2", 35.1, -85.1, ".B")] };

const item = (uuid, name, routes) => ({ uuid, kind: "route", name, data: routeSetData(routes.map((route) => restoreSketchRoute(route, "x"))) });
const SERIAL_1 = item("rt-1", "SERIAL 1", [RED, BLUE]);
const SERIAL_2 = item("rt-2", "SERIAL 2", [GREEN]);
const ID_1 = "pack:p-1:rt-1";
const ID_2 = "pack:p-1:rt-2";

const useHarness = (initial, { readOnly = false } = {}) => {
  const sketch = useRouteSketch();
  const flotTools = useFlots();
  const pack = useFakePack(initial);
  const routes = usePackRoutes({
    packUuid: "p-1", items: pack.items, edit: pack.edit, actor: "Colin M.", readOnly,
    sketchedRoutes: sketch.sketchedRoutes, flots: flotTools.flots, setFlotsOf: flotTools.setFlotsOf, loadSketchRoutes: sketch.loadSketchRoutes,
    replaceRouteSet: sketch.replaceRouteSet, removeRouteSet: sketch.removeRouteSet, moveSketchRoute: sketch.moveSketchRoute, newId: () => "new",
  });
  return { sketch, pack, routes };
};

const settle = () => act(() => { vi.advanceTimersByTime(1000); });

const hadCrypto = "crypto" in global;
beforeAll(() => {
  if (!hadCrypto || !global.crypto?.randomUUID) global.crypto = { ...(global.crypto ?? {}), randomUUID: require("crypto").randomUUID };
});
afterAll(() => {
  if (!hadCrypto) delete global.crypto;
});
beforeEach(() => vi.useFakeTimers());
afterEach(() => vi.useRealTimers());

const opened = (initial = [SERIAL_1, SERIAL_2]) => {
  const view = renderHook(() => useHarness(initial));
  act(() => { view.result.current.routes.openItem("rt-1"); });
  act(() => { view.result.current.routes.openItem("rt-2"); });
  settle();
  expect(view.result.current.pack.sent.current).toEqual([]);
  return view;
};

const itemOf = (result, uuid) => result.current.pack.items.find((i) => i.uuid === uuid);
const routeNames = (result, uuid) => itemOf(result, uuid).data.routes.map((route) => route.name);
const sentences = (result) => [...new Set(result.current.pack.sent.current.flat().map((op) => op.summary))];
const sentTo = (result) => [...new Set(result.current.pack.sent.current.flat().map((op) => op.item))];

describe("a route moved between two sets of a pack", () => {
  it("leaves the one item and is in the other, whole and with its id, each change in words", () => {
    const { result } = opened();
    act(() => result.current.sketch.moveSketchRoute("r-2", ID_2, ID_1));
    settle();
    expect(routeNames(result, "rt-1")).toEqual(["RED 1"]);
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1", "BLUE 1"]);
    expect(itemOf(result, "rt-2").data.routes[1]).toEqual(SERIAL_1.data.routes[1]);
    expect(sentTo(result).sort()).toEqual(["rt-1", "rt-2"]);
    expect(sentences(result).sort()).toEqual(["Colin M. added the route BLUE 1 to SERIAL 2.", "Colin M. removed the route BLUE 1 from SERIAL 1."]);
    // Where a route is filed here is never sent.
    expect(JSON.stringify(result.current.pack.sent.current)).not.toContain("setId");
  });

  it("one Undo sends it back to where it was, in both items", () => {
    const { result } = opened();
    act(() => result.current.sketch.moveSketchRoute("r-2", ID_2, ID_1));
    settle();
    act(() => result.current.sketch.undoSketch(ID_1));
    settle();
    expect(routeNames(result, "rt-1")).toEqual(["RED 1", "BLUE 1"]);
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1"]);
    expect(itemOf(result, "rt-1").data).toEqual(SERIAL_1.data);
    expect(itemOf(result, "rt-2").data).toEqual(SERIAL_2.data);
  });

  it("into a set made for it: the new item, then the route in it", () => {
    const { result } = opened([SERIAL_1]);
    let uuid;
    act(() => { uuid = result.current.routes.createItem("SERIAL 9"); });
    act(() => result.current.sketch.moveSketchRoute("r-1", result.current.routes.setIdOf(uuid), ID_1));
    settle();
    expect(itemOf(result, uuid).name).toBe("SERIAL 9");
    expect(routeNames(result, uuid)).toEqual(["RED 1"]);
    expect(routeNames(result, "rt-1")).toEqual(["BLUE 1"]);
  });

  it("the last route out takes the set out of the pack, once the route is where it went, and says so", () => {
    const { result } = opened();
    let moved;
    act(() => { moved = result.current.routes.moveRoute("r-3", "rt-2", "rt-1"); });
    settle();
    expect(moved).toEqual({ emptied: true });
    expect(itemOf(result, "rt-2")).toBeUndefined();
    expect(routeNames(result, "rt-1")).toEqual(["RED 1", "BLUE 1", "GREEN 1"]);
    expect(result.current.routes.open).toEqual(["rt-1"]);
    const ops = result.current.pack.sent.current.flat();
    // The route arrives in its new set before the set it left goes.
    expect(ops.findIndex((op) => op.type === "insert" && op.item === "rt-1")).toBeLessThan(ops.findIndex((op) => op.type === "item.delete"));
    expect(ops.filter((op) => op.type === "item.delete")).toEqual([
      { type: "item.delete", item: "rt-2", summary: 'Colin M. removed the empty route set "SERIAL 2".' },
    ]);
    // Nothing of it is left here.
    expect(result.current.sketch.sketchedRoutes.map((route) => route.setId)).toEqual([ID_1, ID_1, ID_1]);
  });

  it("a set left with FLOTs or phase lines in it stays", () => {
    const flot = { id: "f-1", points: [{ lat: 34, lon: -84 }, { lat: 34.1, lon: -84.1 }] };
    const lined = { ...SERIAL_2, data: { ...SERIAL_2.data, flots: [flot] } };
    const { result } = opened([SERIAL_1, lined]);
    let moved;
    act(() => { moved = result.current.routes.moveRoute("r-3", "rt-2", "rt-1"); });
    settle();
    expect(moved).toEqual({ emptied: false });
    expect(routeNames(result, "rt-2")).toEqual([]);
    expect(itemOf(result, "rt-2").data.flots).toHaveLength(1);
    expect(result.current.pack.sent.current.flat().some((op) => op.type === "item.delete")).toBe(false);
  });

  it("a set emptied by deleting its last route stays, so Undo can bring the route back", () => {
    const { result } = opened();
    act(() => result.current.sketch.removeSketchRoute("r-3", ID_2));
    settle();
    expect(routeNames(result, "rt-2")).toEqual([]);
    act(() => result.current.sketch.undoSketch(ID_2));
    settle();
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1"]);
  });

  it("someone else's change to the route since stands when the move is undone", () => {
    const { result } = opened();
    act(() => result.current.sketch.moveSketchRoute("r-2", ID_2, ID_1));
    settle();
    // Sam renames it where it now is.
    act(() => result.current.pack.remote([{ type: "patch", item: "rt-2", path: ["routes", { id: "r-2" }], value: { name: "BLUE 2" } }]));
    settle();
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1", "BLUE 2"]);
    act(() => result.current.sketch.undoSketch(ID_2));
    settle();
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1"]);
    // Back where it was, under the name Sam gave it: only the move is taken back.
    expect(routeNames(result, "rt-1")).toEqual(["RED 1", "BLUE 2"]);
    act(() => result.current.sketch.redoSketch(ID_2));
    settle();
    expect(routeNames(result, "rt-1")).toEqual(["RED 1"]);
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1", "BLUE 2"]);
  });
});

describe("two routes of a pack's set made one", () => {
  it("is one change to the one item, said as a combine", () => {
    const { result } = opened();
    act(() => { result.current.sketch.combineSketchRoutes("r-1", "r-2"); });
    settle();
    const routes = itemOf(result, "rt-1").data.routes;
    expect(routes.map((route) => route.name)).toEqual(["RED 1"]);
    expect(routes[0].points.map((p) => p.id)).toEqual(["p-1", "p-2", "q-1", "q-2"]);
    expect(routes[0].color).toBe("#FF453A");
    expect(sentTo(result)).toEqual(["rt-1"]);
    expect(sentences(result)).toEqual(["Colin M. combined the route BLUE 1 into RED 1."]);
  });

  it("Undo sends both routes back as they were", () => {
    const { result } = opened();
    act(() => { result.current.sketch.combineSketchRoutes("r-1", "r-2"); });
    settle();
    act(() => result.current.sketch.undoSketch(ID_1));
    settle();
    expect(itemOf(result, "rt-1").data).toEqual(SERIAL_1.data);
  });
});

describe("a route's name in a pack", () => {
  it("is everyone's: one change, said as a rename, and Undo sends the old name back", () => {
    const { result } = opened();
    act(() => result.current.sketch.renameSketchRoute("r-2", "chalk 1", ID_1));
    settle();
    expect(routeNames(result, "rt-1")).toEqual(["RED 1", "CHALK 1"]);
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1"]);
    expect(result.current.pack.sent.current.flat()).toHaveLength(1);
    expect(sentences(result)).toEqual(["Colin M. renamed the route BLUE 1 to CHALK 1."]);
    act(() => result.current.sketch.undoSketch(ID_1));
    settle();
    expect(routeNames(result, "rt-1")).toEqual(["RED 1", "BLUE 1"]);
  });
});

describe("a route's colour in a pack", () => {
  it("is everyone's: one change, said as a colour", () => {
    const { result } = opened();
    act(() => result.current.sketch.setSketchRouteColor("r-2", "#FFFFFF"));
    settle();
    expect(itemOf(result, "rt-1").data.routes[1].color).toBe("#FFFFFF");
    expect(result.current.pack.sent.current.flat()).toHaveLength(1);
    expect(sentences(result)).toEqual(["Colin M. changed the colour of BLUE 1."]);
  });
});

// DEC DRILL (2026-12-04): a Library set copied in beside the records its routes came from, so two of the pack's sets held a
// route of one id. Deleting the copy's routes deleted them from the working set too, and moving one into a set that held it
// already wrote that set with the route twice.
describe("a route of one id in two of a pack's sets", () => {
  const MOON = { id: "r-moon", name: "MOON", color: "#BF5AF2", points: [point("m-1", 35.5, -85.5, ".SP"), point("m-2", 35.6, -85.6, ".RP")] };
  const CHALK_4 = item("rt-chalk", "CHALK 4", [BLUE]);
  const EXFILL = item("rt-exfill", "DEC DRILL EXFILL", [BLUE, MOON]);
  const CHALK = "pack:p-1:rt-chalk";
  const EXFILL_ID = "pack:p-1:rt-exfill";
  const both = () => {
    const view = renderHook(() => useHarness([CHALK_4, EXFILL]));
    act(() => { view.result.current.routes.openItem("rt-chalk"); });
    act(() => { view.result.current.routes.openItem("rt-exfill"); });
    settle();
    return view;
  };

  it("deleted from one set, stays in the other", () => {
    const { result } = both();
    act(() => result.current.sketch.removeSketchRoute("r-2", EXFILL_ID));
    settle();
    expect(routeNames(result, "rt-exfill")).toEqual(["MOON"]);
    expect(routeNames(result, "rt-chalk")).toEqual(["BLUE 1"]);
    expect(sentTo(result)).toEqual(["rt-exfill"]);
  });

  it("moved into the set that holds it already, goes in as a route of its own, and either can then be deleted alone", () => {
    const { result } = both();
    act(() => { result.current.routes.moveRoute("r-2", "rt-chalk", "rt-exfill"); });
    settle();
    const routes = itemOf(result, "rt-exfill").data.routes;
    expect(routes.map((route) => route.name)).toEqual(["BLUE 1", "MOON", "BLUE 1"]);
    expect(new Set(routes.map((route) => route.id)).size).toBe(3);
    // The set it left had nothing else in it.
    expect(itemOf(result, "rt-chalk")).toBeUndefined();
    act(() => result.current.sketch.removeSketchRoute(routes[2].id, EXFILL_ID));
    settle();
    expect(itemOf(result, "rt-exfill").data.routes.map((route) => route.id)).toEqual(["r-2", "r-moon"]);
  });
});

describe("Close here on a pack's route set with nothing in it", () => {
  it("takes it out of the pack, in words", () => {
    const { result } = opened();
    let uuid;
    act(() => { uuid = result.current.routes.createItem("SERIAL 9"); });
    settle();
    expect(result.current.routes.isEmpty(uuid)).toBe(true);
    let removed;
    act(() => { removed = result.current.routes.removeEmpty(uuid); });
    settle();
    expect(removed).toBe(true);
    expect(itemOf(result, uuid)).toBeUndefined();
    expect(result.current.routes.open).toEqual(["rt-1", "rt-2"]);
    expect(result.current.pack.sent.current.flat().pop()).toEqual({ type: "item.delete", item: uuid, summary: 'Colin M. removed the empty route set "SERIAL 9".' });
  });

  it("leaves a set with a route in it, which Close here only closes", () => {
    const { result } = opened();
    expect(result.current.routes.isEmpty("rt-2")).toBe(false);
    let removed;
    act(() => { removed = result.current.routes.removeEmpty("rt-2"); });
    expect(removed).toBe(false);
    expect(itemOf(result, "rt-2")).toBeDefined();
  });

  it("counts a route still on its way out: the set is empty here, and the removal goes after it", () => {
    const { result } = opened();
    act(() => result.current.sketch.removeSketchRoute("r-3", ID_2));
    // Not yet sent (the change waits until it has been still): the pack still has it.
    expect(routeNames(result, "rt-2")).toEqual(["GREEN 1"]);
    expect(result.current.routes.isEmpty("rt-2")).toBe(true);
    act(() => { result.current.routes.removeEmpty("rt-2"); });
    settle();
    expect(itemOf(result, "rt-2")).toBeUndefined();
    expect(result.current.pack.sent.current.flat().map((op) => op.type)).toEqual(["remove", "item.delete"]);
  });
});

describe("a read-only pack", () => {
  it("takes nothing out when an empty set is closed", () => {
    const empty = item("rt-3", "SERIAL 3", []);
    const view = renderHook(() => useHarness([SERIAL_1, empty], { readOnly: true }));
    act(() => { view.result.current.routes.openItem("rt-3"); });
    settle();
    let removed;
    act(() => { removed = view.result.current.routes.removeEmpty("rt-3"); });
    expect(removed).toBe(false);
    expect(view.result.current.pack.sent.current).toEqual([]);
  });
});
