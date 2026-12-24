import { act, renderHook } from "@testing-library/react";
import { useRouteSketch } from "./useRouteSketch";

// Two route sets holding a route of one id, as a mission pack can (the same Library record copied into it twice, or
// two records that share a route: DEC DRILL, 2026-12-04). What is done to the route in one set is done there alone.

const point = (id, lat, lon, name) => ({ id, lat, lon, kind: "amps", ptType: "turn", name, role: "waypoint", ele: null });
const COMIT = { id: "r-comit", name: "COMIT", color: "#FF453A", points: [point("c-1", 34.5, -84.1, ".SP"), point("c-2", 34.6, -84.2, ".RP")] };
const MOON = { id: "r-moon", name: "MOON", color: "#0A84FF", points: [point("m-1", 34.7, -84.3, ".SP"), point("m-2", 34.8, -84.4, ".RP")] };
const A = "pack:p-1:chalk-4";
const B = "pack:p-1:exfill";

const opened = () => {
  const view = renderHook(() => useRouteSketch());
  act(() => view.result.current.loadSketchRoutes([COMIT], { setId: A }));
  act(() => view.result.current.loadSketchRoutes([COMIT, MOON], { setId: B }));
  return view;
};

const inSet = (result, setId) => result.current.sketchedRoutes.filter((route) => route.setId === setId);
const idsIn = (result, setId) => inSet(result, setId).map((route) => route.id);

describe("a route of one id in two sets", () => {
  it("is deleted from the set it is deleted in, and stays in the other", () => {
    const { result } = opened();
    act(() => result.current.removeSketchRoute("r-comit", B));
    expect(idsIn(result, B)).toEqual(["r-moon"]);
    expect(idsIn(result, A)).toEqual(["r-comit"]);
    // Undo brings it back where it was deleted, and the other set never changed.
    act(() => result.current.undoSketch(B));
    expect(idsIn(result, B)).toEqual(["r-comit", "r-moon"]);
    expect(idsIn(result, A)).toEqual(["r-comit"]);
  });

  it("is changed in the set it is changed in alone", () => {
    const { result } = opened();
    act(() => result.current.updateSketchPointPosition("r-comit", "c-1", 35, -85, undefined, B));
    expect(inSet(result, B)[0].points[0]).toMatchObject({ lat: 35, lon: -85 });
    expect(inSet(result, A)[0].points[0]).toMatchObject({ lat: 34.5, lon: -84.1 });
    act(() => result.current.setSketchRouteColor("r-comit", "#FFFFFF", A));
    expect(inSet(result, A)[0].color).toBe("#FFFFFF");
    expect(inSet(result, B)[0].color).toBe("#FF453A");
  });

  it("is hidden in the set it is hidden in alone", () => {
    const { result } = opened();
    act(() => result.current.toggleSketchVisibility("r-comit", A));
    expect(inSet(result, A)[0].visible).toBe(false);
    expect(inSet(result, B)[0].visible).toBe(true);
  });

  it("moved into a set that already holds its id, comes in as a route of its own", () => {
    const { result } = opened();
    act(() => result.current.moveSketchRoute("r-comit", B, A));
    expect(idsIn(result, A)).toEqual([]);
    const moved = inSet(result, B);
    expect(moved).toHaveLength(3);
    expect(new Set(moved.map((route) => route.id)).size).toBe(3);
    const arrived = moved.find((route) => route.id !== "r-comit" && route.id !== "r-moon");
    expect(arrived).toMatchObject({ name: "COMIT", points: COMIT.points });
    // Deleting either leaves the other.
    act(() => result.current.removeSketchRoute(arrived.id, B));
    expect(idsIn(result, B)).toEqual(["r-comit", "r-moon"]);
    // And the move is still taken back whole: undo twice puts it back in A under its own id.
    act(() => result.current.undoSketch(B));
    act(() => result.current.undoSketch(B));
    expect(idsIn(result, A)).toEqual(["r-comit"]);
    expect(idsIn(result, B)).toEqual(["r-comit", "r-moon"]);
  });
});
