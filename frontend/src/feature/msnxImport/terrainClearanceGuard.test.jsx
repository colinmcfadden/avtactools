import React from "react";
import { act, fireEvent, render, renderHook, screen } from "@testing-library/react";
import RoutePlanSection from "./RoutePlanSection";
import { defaultRoutePlan, fetchPointElevationsFt } from "./routeCalc";
import { exportRouteSetFiles } from "./exportRouteSet";
import { useMsnxImport } from "./useMsnxImport";
import { useRouteSketch } from "./useRouteSketch";
import { SKETCHES } from "./routeSketchReducer";
import { beginFieldVisit } from "../undo/fieldVisit";

// Where the web checks an MSL altitude against the ground (terrainClearance.js holds what is checked and the words; its
// fixture, contracts/fixtures/routes/clearance.json, holds them for every client): an altitude set at a point, ground
// fetched, a mission opened, and an export.

let ground = {};
vi.mock("./routeCalc", async (importOriginal) => ({
  ...(await importOriginal()),
  // The ground at each named point, by its place in the route (the ids of a drawn route are made as it is drawn).
  fetchPointElevationsFt: vi.fn(async (route) =>
    Object.fromEntries(route.points.filter((p) => p.kind !== "shaping" && p.id).flatMap((p, i) => (ground[i] == null ? [] : [[p.id, ground[i]]])))),
}));

const MISSION_ROUTES = [
  {
    name: "A",
    segmentId: "s1",
    plan: { ...defaultRoutePlan(), altitude: { value: 1200, ref: "msl" }, perPoint: { a1: { altitude: { value: 1200, ref: "msl" } } } },
    elevations: { a1: 1234, a2: 900 },
    points: [{ id: "a1", name: ".SP", lat: 1, lon: 2 }, { id: "a2", name: ".RP", lat: 3, lon: 4 }],
  },
  {
    name: "B",
    segmentId: "s2",
    plan: { ...defaultRoutePlan(), altitude: { value: 1500, ref: "msl" }, perPoint: {} },
    elevations: { b1: 1700, b2: 1000 },
    points: [{ id: "b1", name: ".SP", lat: 3, lon: 4 }, { id: "b2", name: ".TGT", lat: 5, lon: 6 }],
  },
];
vi.mock("./parseMsnx", async (importOriginal) => ({
  ...(await importOriginal()),
  parseMsnxFile: vi.fn(async () => ({ zip: {}, docs: {}, aircraft: null, routes: JSON.parse(JSON.stringify(MISSION_ROUTES)) })),
}));

beforeEach(() => {
  ground = {};
  fetchPointElevationsFt.mockClear();
});

const drawRoute = (result) => {
  act(() => result.current.startSketch());
  act(() => result.current.addDraftPoint(34, -84));
  act(() => result.current.addDraftPoint(34.1, -84.1));
  act(() => result.current.addDraftPoint(34.2, -84.2));
  act(() => result.current.finishSketch("ROUTE 1"));
  return result.current.sketchedRoutes[0];
};
const named = (route) => route.points.filter((p) => p.kind !== "shaping");
const altitudeOf = (result, pointId) => result.current.sketchedRoutes[0].plan.perPoint[pointId]?.altitude;

describe("an MSL altitude set below the ground on a sketched route", () => {
  const setAltitude = (result, routeId, pointId, value) => {
    act(() => beginFieldVisit());
    act(() => result.current.updatePointPlanOverride(routeId, pointId, { altitude: { value, ref: "msl" } }));
  };

  it("fetches the ground it needs, raises it to 100 ft above, says so, and is a step of its own to undo", async () => {
    const notify = vi.fn();
    const { result } = renderHook(() => useRouteSketch({ notify }));
    const route = drawRoute(result);
    const [, cp] = named(route);
    ground = { 0: 500, 1: 1234, 2: 800 };
    setAltitude(result, route.id, cp.id, 1200);
    await act(async () => { await result.current.settlePointAltitude(route.id, cp.id); });

    expect(fetchPointElevationsFt).toHaveBeenCalledTimes(1);
    expect(altitudeOf(result, cp.id)).toEqual({ value: 1340, ref: "msl" });
    expect(notify).toHaveBeenCalledWith(expect.objectContaining({ tone: "warn", message: expect.stringMatching(/was 1,200 ft MSL, below the ground there \(1,234 ft\)\. Raised to 1,340 ft MSL\./) }));
    const steps = result.current.sketchHistory[SKETCHES].undo.map((step) => step.label);
    expect(steps.slice(-2)).toEqual(["Edit point plan", "Raise altitude above the ground"]);

    act(() => result.current.undoSketch(SKETCHES));
    expect(altitudeOf(result, cp.id)).toEqual({ value: 1200, ref: "msl" });       // what was typed, under the ground
    expect(result.current.sketchedRoutes[0].elevations[cp.id]).toBe(1234);         // the ground fetched stays
  });

  it("with the ground known, checks only the point set, and fetches nothing", async () => {
    const notify = vi.fn();
    const { result } = renderHook(() => useRouteSketch({ notify }));
    const route = drawRoute(result);
    const [sp, cp, last] = named(route);
    ground = { 0: 500, 1: 1234, 2: 800 };
    await act(async () => { await result.current.refreshRouteElevations(route.id); });
    expect(notify).not.toHaveBeenCalled();                                          // every altitude is AGL
    act(() => result.current.updatePointPlanOverride(route.id, sp.id, { altitude: { value: 100, ref: "msl" } }));
    fetchPointElevationsFt.mockClear();
    setAltitude(result, route.id, last.id, 700);
    await act(async () => { await result.current.settlePointAltitude(route.id, last.id); });
    expect(fetchPointElevationsFt).not.toHaveBeenCalled();
    expect(altitudeOf(result, last.id)).toEqual({ value: 900, ref: "msl" });
    expect(altitudeOf(result, sp.id)).toEqual({ value: 100, ref: "msl" });         // below its ground, but not the point set
    expect(altitudeOf(result, cp.id)).toBeUndefined();
  });

  it("raises every point below the ground once the ground is fetched", async () => {
    const notify = vi.fn();
    const { result } = renderHook(() => useRouteSketch({ notify }));
    const route = drawRoute(result);
    const [sp, cp, last] = named(route);
    act(() => result.current.updatePointPlanOverride(route.id, sp.id, { altitude: { value: 400, ref: "msl" } }));
    act(() => result.current.updatePointPlanOverride(route.id, last.id, { altitude: { value: 400, ref: "msl" } }));
    ground = { 0: 455, 1: 1234, 2: 380 };
    await act(async () => { await result.current.refreshRouteElevations(route.id); });
    expect(altitudeOf(result, sp.id)).toEqual({ value: 560, ref: "msl" });
    expect(altitudeOf(result, last.id)).toEqual({ value: 400, ref: "msl" });       // above its ground
    expect(altitudeOf(result, cp.id)).toBeUndefined();                             // AGL
    expect(notify).toHaveBeenCalledTimes(1);
  });

  it("says when the ground could not be fetched, and changes nothing", async () => {
    const notify = vi.fn();
    const { result } = renderHook(() => useRouteSketch({ notify }));
    const route = drawRoute(result);
    const [, cp] = named(route);
    setAltitude(result, route.id, cp.id, 1200);
    await act(async () => { await result.current.settlePointAltitude(route.id, cp.id); });
    expect(altitudeOf(result, cp.id)).toEqual({ value: 1200, ref: "msl" });
    expect(notify).toHaveBeenCalledWith(expect.objectContaining({ message: expect.stringMatching(/altitude was not checked against the ground/) }));
  });

  it("leaves an AGL altitude alone, and asks for no ground for it", async () => {
    const notify = vi.fn();
    const { result } = renderHook(() => useRouteSketch({ notify }));
    const route = drawRoute(result);
    const [, cp] = named(route);
    act(() => result.current.updatePointPlanOverride(route.id, cp.id, { altitude: { value: 100, ref: "agl" } }));
    await act(async () => { await result.current.settlePointAltitude(route.id, cp.id); });
    expect(fetchPointElevationsFt).not.toHaveBeenCalled();
    expect(notify).not.toHaveBeenCalled();
  });
});

describe("a mission opened with MSL altitudes below the ground", () => {
  const opened = async () => {
    const notify = vi.fn();
    const view = renderHook(() => useMsnxImport({ notify }));
    let fileId;
    await act(async () => { ({ fileId } = await view.result.current.importMsnxFile({ name: "m.msnx" })); });
    return { ...view, fileId, notify };
  };
  const altitude = (result, route, id) => {
    const r = result.current.importedRoutes[route];
    return r.plan.perPoint[id]?.altitude ?? r.plan.altitude;
  };

  it("names them and changes nothing until asked", async () => {
    const { result, notify } = await opened();
    expect(notify).toHaveBeenCalledTimes(1);
    const toast = notify.mock.calls[0][0];
    expect(toast.message).toBe("2 points are planned below the ground: A .SP at 1,200 ft MSL (ground 1,234 ft), B .SP at 1,500 ft MSL (ground 1,700 ft).");
    expect(toast.action.label).toBe("Raise them");
    expect(altitude(result, 0, "a1")).toEqual({ value: 1200, ref: "msl" });
  });

  it("raises them all in one step when asked, and gives them back on undo", async () => {
    const { result, fileId, notify } = await opened();
    act(() => notify.mock.calls[0][0].action.onClick());
    expect(altitude(result, 0, "a1")).toEqual({ value: 1340, ref: "msl" });
    expect(altitude(result, 1, "b1")).toEqual({ value: 1800, ref: "msl" });
    expect(result.current.importedRoutes[1].plan.altitude).toEqual({ value: 1500, ref: "msl" });   // the route-wide altitude stays
    expect(altitude(result, 1, "b2")).toEqual({ value: 1500, ref: "msl" });                         // .TGT clears its ground with it
    expect(result.current.missionHistory[fileId].undo.map((s) => s.label)).toEqual(["Raise altitudes above the ground"]);
    expect(notify.mock.calls[1][0].message).toMatch(/^2 points were below the ground\. Raised A \.SP to 1,340 ft MSL/);
    act(() => result.current.undoMission(fileId));
    expect(altitude(result, 0, "a1")).toEqual({ value: 1200, ref: "msl" });
    expect(altitude(result, 1, "b1")).toEqual({ value: 1500, ref: "msl" });
  });

  it("raises a mission's point set below the ground as a sketch's", async () => {
    const { result, fileId, notify } = await opened();
    const id = result.current.importedRoutes[0].id;
    act(() => beginFieldVisit());
    act(() => result.current.updatePointPlanOverride(id, "a2", { altitude: { value: 800, ref: "msl" } }));
    await act(async () => { await result.current.settlePointAltitude(id, "a2"); });
    expect(altitude(result, 0, "a2")).toEqual({ value: 1000, ref: "msl" });
    expect(altitude(result, 0, "a1")).toEqual({ value: 1200, ref: "msl" });       // only the point set
    expect(result.current.missionHistory[fileId].undo.map((s) => s.label)).toEqual(["Edit point plan", "Raise altitude above the ground"]);
    expect(notify).toHaveBeenLastCalledWith(expect.objectContaining({ message: ".RP was 800 ft MSL, below the ground there (900 ft). Raised to 1,000 ft MSL." }));
  });
});

describe("the route's plan", () => {
  const ROUTE = {
    id: "sketch-1",
    name: "RED 1",
    color: "#FF453A",
    plan: { ...defaultRoutePlan(), perPoint: { p2: { altitude: { value: 300, ref: "msl" } } } },
    elevations: {},
    points: [
      { id: "p1", lat: 34.5, lon: -84.1, kind: "amps", ptType: "ip", name: ".SP" },
      { id: "p2", lat: 34.52, lon: -84.12, kind: "amps", ptType: "turn", name: ".CP1" },
      { id: "p3", lat: 34.55, lon: -84.15, kind: "amps", ptType: "target", name: ".TGT" },
    ],
  };
  const noop = () => {};

  // The plan as the app holds it: what is typed reaches the route, and the route comes back to the plan.
  const Plan = ({ settle, readOnly = false }) => {
    const [route, setRoute] = React.useState(ROUTE);
    const update = (_id, pointId, patch) =>
      setRoute((r) => ({ ...r, plan: { ...r.plan, perPoint: { ...r.plan.perPoint, [pointId]: { ...r.plan.perPoint[pointId], ...patch } } } }));
    return (
      <RoutePlanSection
        route={route}
        readOnly={readOnly}
        updateRoutePlan={noop}
        updatePointPlanOverride={update}
        setPointClock={noop}
        updatePointName={noop}
        refreshRouteElevations={noop}
        settlePointAltitude={(routeId, pointId) => settle(routeId, pointId, route.plan.perPoint[pointId]?.altitude ?? route.plan.altitude)}
        applyForecastWinds={noop}
      />
    );
  };
  const altitudeField = () => screen.getByDisplayValue("300");

  it("checks an altitude once its field is left with a new value, never as it is typed", () => {
    const settle = vi.fn();
    render(<Plan settle={settle} />);
    const field = altitudeField();
    fireEvent.focus(field);
    fireEvent.change(field, { target: { value: "1" } });
    fireEvent.change(field, { target: { value: "1500" } });
    expect(settle).not.toHaveBeenCalled();
    fireEvent.blur(field);
    expect(settle).toHaveBeenCalledTimes(1);
    expect(settle).toHaveBeenCalledWith("sketch-1", "p2", { value: 1500, ref: "msl" });
  });

  it("does not check a field only passed through", () => {
    const settle = vi.fn();
    render(<Plan settle={settle} />);
    fireEvent.focus(altitudeField());
    fireEvent.blur(altitudeField());
    expect(settle).not.toHaveBeenCalled();
  });

  it("checks once a reference is chosen, with the reference in the route", () => {
    const settle = vi.fn();
    render(<Plan settle={settle} />);
    fireEvent.change(screen.getByRole("combobox", { name: "Altitude reference at .SP" }), { target: { value: "msl" } });
    expect(settle).toHaveBeenCalledWith("sketch-1", "p1", { value: 50, ref: "msl" });
  });

  it("checks nothing in a read-only plan", () => {
    const settle = vi.fn();
    render(<Plan settle={settle} readOnly />);
    fireEvent.change(screen.getByRole("combobox", { name: "Altitude reference at .SP" }), { target: { value: "msl" } });
    expect(settle).not.toHaveBeenCalled();
  });
});

describe("an export with a point still below the ground", () => {
  const route = (name, perPoint, elevations) => ({
    id: name,
    name,
    plan: { ...defaultRoutePlan(), perPoint },
    elevations,
    points: [{ id: `${name}-1`, lat: 1, lon: 2, kind: "amps", name: ".SP" }, { id: `${name}-2`, lat: 3, lon: 4, kind: "amps", name: ".RP" }],
  });

  it("goes ahead, and names the point with its route", async () => {
    const toast = vi.fn();
    const set = { kind: "sketch", routes: [route("RED", { "RED-2": { altitude: { value: 900, ref: "msl" } } }, { "RED-2": 950 }), route("BLUE", {}, {})] };
    const made = await exportRouteSetFiles(set, { exportSketches: async () => ({}), toast });
    expect(made).toBe(true);
    expect(toast).toHaveBeenCalledWith(expect.objectContaining({ tone: "warn", message: "Exported with RED .RP below the ground: 900 ft MSL, ground 950 ft." }));
  });

  it("says nothing when every point clears the ground", async () => {
    const toast = vi.fn();
    const set = { kind: "sketch", routes: [route("RED", { "RED-2": { altitude: { value: 1900, ref: "msl" } } }, { "RED-2": 950 })] };
    await exportRouteSetFiles(set, { exportSketches: async () => ({}), toast });
    expect(toast).not.toHaveBeenCalled();
  });
});
