import { act, renderHook } from "@testing-library/react";
import { useFlots } from "../flot/useFlots";
import { usePhaseLines } from "../phaseLines/usePhaseLines";
import { restoreSketchRoute, useRouteSketch } from "../msnxImport/useRouteSketch";
import { beginFieldVisit } from "../undo/fieldVisit";
import { useFakePack } from "./fakePack";
import { routeSetData } from "./packRoutes";
import { usePackRoutes } from "./usePackRoutes";

// An MSL altitude raised above the ground (terrainClearance.js) in a mission pack's route set is an ordinary change:
// sent as the person's own, and taken back by undo as any other.

vi.mock("../msnxImport/routeCalc", async (importOriginal) => ({
  ...(await importOriginal()),
  fetchPointElevationsFt: vi.fn(async () => ({ "p-1": 1234, "p-2": 500 })),
}));

const RAW_ROUTE = {
  id: "r-1", name: "RED 1", color: "#0A84FF",
  points: [
    { id: "p-1", lat: 34.5, lon: -84.1, kind: "amps", ptType: "ip", name: ".SP", role: "start", ele: null },
    { id: "p-2", lat: 34.6, lon: -84.2, kind: "amps", ptType: "target", name: ".TGT", role: "waypoint", ele: null },
  ],
};
const SET = { uuid: "rt-1", kind: "route", name: "OP DK INGRESS", data: routeSetData([restoreSketchRoute(RAW_ROUTE, "x")]) };
const SET_ID = "pack:p-1:rt-1";

const useHarness = (notify) => {
  const sketch = useRouteSketch({ notify });
  const flotTools = useFlots();
  const phaseLineTools = usePhaseLines();
  const pack = useFakePack([SET]);
  const routes = usePackRoutes({
    packUuid: "p-1", items: pack.items, edit: pack.edit, actor: "Colin M.",
    sketchedRoutes: sketch.sketchedRoutes, flots: flotTools.flots, setFlotsOf: flotTools.setFlotsOf,
    phaseLines: phaseLineTools.phaseLines, setPhaseLinesOf: phaseLineTools.setPhaseLinesOf, loadSketchRoutes: sketch.loadSketchRoutes,
    replaceRouteSet: sketch.replaceRouteSet, removeRouteSet: sketch.removeRouteSet,
    onGone: () => {}, newId: () => "new",
  });
  return { sketch, pack, routes };
};

const settleTimers = () => act(() => { vi.advanceTimersByTime(1000); });
const inPack = (result) => result.current.pack.items.find((item) => item.uuid === "rt-1").data.routes[0];

beforeEach(() => vi.useFakeTimers());
afterEach(() => vi.useRealTimers());

it("an altitude raised above the ground in a pack is sent as a change of its own, and undone as one", async () => {
  const notify = vi.fn();
  const { result } = renderHook(() => useHarness(notify));
  act(() => { result.current.routes.openItem("rt-1"); });
  settleTimers();
  const routeId = result.current.sketch.sketchedRoutes.find((r) => r.setId === SET_ID).id;

  act(() => beginFieldVisit());
  act(() => result.current.sketch.updatePointPlanOverride(routeId, "p-1", { altitude: { value: 1200, ref: "msl" } }));
  settleTimers();
  const typed = result.current.pack.sent.current.length;
  expect(inPack(result).plan.perPoint["p-1"].altitude).toEqual({ value: 1200, ref: "msl" });

  await act(async () => { await result.current.sketch.settlePointAltitude(routeId, "p-1"); });
  settleTimers();
  expect(result.current.pack.sent.current.length).toBeGreaterThan(typed);
  expect(inPack(result).plan.perPoint["p-1"].altitude).toEqual({ value: 1340, ref: "msl" });
  expect(inPack(result).elevations).toEqual({ "p-1": 1234, "p-2": 500 });
  expect(notify).toHaveBeenCalledWith(expect.objectContaining({ message: ".SP was 1,200 ft MSL, below the ground there (1,234 ft). Raised to 1,340 ft MSL." }));

  act(() => result.current.sketch.undoSketch(SET_ID));
  settleTimers();
  expect(inPack(result).plan.perPoint["p-1"].altitude).toEqual({ value: 1200, ref: "msl" });
  expect(inPack(result).elevations).toEqual({ "p-1": 1234, "p-2": 500 });     // fetched ground is not undone
  // In the pack's history it is what any change to the plan is.
  expect(new Set(result.current.pack.sent.current.flat().map((op) => op.summary))).toEqual(new Set(["Colin M. changed the plan of RED 1."]));
});
