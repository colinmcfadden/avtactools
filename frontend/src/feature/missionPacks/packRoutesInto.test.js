import { applyOps } from "./fakePack";
import { packRouteSetsOf, routesIntoSetOps } from "./packRoutes";

// A Library route set added into a route set the pack has already (the owner's request of 2026-12-06), in place of a set of its
// own: its routes join that set under ids of their own, its FLOTs and phase lines go to the pack's control measures.

const point = (id, lat, lon, name) => ({ id, lat, lon, kind: "amps", ptType: "turn", name, role: "waypoint", ele: null });
const COMIT = { id: "r-comit", name: "COMIT", color: "#FF453A", points: [point("c-1", 34.5, -84.1, ".SP"), point("c-2", 34.6, -84.2, ".RP")], plan: { tas: 100 } };
const MOON = { id: "r-moon", name: "MOON", color: "#0A84FF", points: [point("m-1", 34.7, -84.3, ".SP"), point("m-2", 34.8, -84.4, ".RP")] };
const FLOT = { id: "f-1", points: [{ lat: 34, lon: -84 }, { lat: 34.1, lon: -84.1 }] };
const PL = { id: "pl-1", name: "RED", points: [{ lat: 35, lon: -85 }, { lat: 35.1, lon: -85.1 }] };

const EXFILL = { uuid: "rt-exfill", kind: "route", name: "DEC DRILL EXFILL", data: { version: 1, routes: [COMIT] } };
const EMPTY = { uuid: "rt-empty", kind: "route", name: "SERIAL 9", data: { version: 1, routes: [] } };
const MEASURES = { uuid: "rt-cm", kind: "route", name: "CONTROL MEASURES", data: { version: 1, phaseLines: [{ ...PL, id: "pl-0", name: "BLUE" }], routes: [] } };
const LZ = { uuid: "lz-1", kind: "lz", name: "LZ HAWK", data: {} };

let n = 0;
const newId = (prefix) => {
  n += 1;
  return `${prefix}-new-${n}`;
};
beforeEach(() => {
  n = 0;
});

const routesOf = (items, uuid) => items.find((i) => i.uuid === uuid).data.routes;

describe("the route sets a Library set can go into", () => {
  it("are the pack's route sets, in its order, an empty one too, never its control measures or another kind", () => {
    expect(packRouteSetsOf([LZ, EXFILL, MEASURES, EMPTY])).toEqual([
      { uuid: "rt-exfill", name: "DEC DRILL EXFILL", routeCount: 1 },
      { uuid: "rt-empty", name: "SERIAL 9", routeCount: 0 },
    ]);
  });

  it("leave out a set made for control measures whose last line has gone", () => {
    const emptied = { ...MEASURES, data: { version: 1, routes: [] } };
    expect(packRouteSetsOf([emptied, EXFILL])).toEqual([{ uuid: "rt-exfill", name: "DEC DRILL EXFILL", routeCount: 1 }]);
  });
});

describe("a Library set's routes added into a set the pack has", () => {
  const data = { version: 1, routes: [{ ...COMIT, visible: false, setId: "opened-1" }, MOON] };

  it("join it after its own, in their order, each under a new id and otherwise as saved, in one sentence", () => {
    const ops = routesIntoSetOps({ data, recordName: "CHALK 4", into: EXFILL, items: [EXFILL, MEASURES], actor: "Colin M.", newId });
    expect(ops).toEqual([
      { type: "insert", item: "rt-exfill", path: ["routes"], after: "r-comit", value: { ...COMIT, id: "sketch-new-1" }, summary: 'Colin M. added the routes of "CHALK 4" to "DEC DRILL EXFILL" (a copy from their library).' },
      { type: "insert", item: "rt-exfill", path: ["routes"], after: "sketch-new-1", value: { ...MOON, id: "sketch-new-2" }, summary: 'Colin M. added the routes of "CHALK 4" to "DEC DRILL EXFILL" (a copy from their library).' },
    ]);
    const after = applyOps([EXFILL, MEASURES], ops);
    expect(routesOf(after, "rt-exfill").map((route) => [route.id, route.name])).toEqual([
      ["r-comit", "COMIT"], ["sketch-new-1", "COMIT"], ["sketch-new-2", "MOON"],
    ]);
  });

  it("go into an empty set first", () => {
    const ops = routesIntoSetOps({ data, recordName: "CHALK 4", into: EMPTY, items: [EMPTY], actor: "Colin M.", newId });
    expect(ops.map((op) => op.after)).toEqual([null, "sketch-new-1"]);
    expect(routesOf(applyOps([EMPTY], ops), "rt-empty").map((route) => route.name)).toEqual(["COMIT", "MOON"]);
  });

  it("bring their lines to the pack's control measures", () => {
    const lined = { version: 1, flots: [FLOT], phaseLines: [PL], routes: [MOON] };
    const ops = routesIntoSetOps({ data: lined, recordName: "SERIAL 2", into: EXFILL, items: [EXFILL, MEASURES], actor: "Colin M.", newId });
    const after = applyOps([EXFILL, MEASURES], ops);
    expect(routesOf(after, "rt-exfill").map((route) => route.name)).toEqual(["COMIT", "MOON"]);
    const measures = after.find((i) => i.uuid === "rt-cm").data;
    expect(measures.flots).toEqual([FLOT]);
    expect(measures.phaseLines.map((line) => line.name)).toEqual(["BLUE", "RED"]);
    expect(measures.routes).toEqual([]);
    expect(ops.filter((op) => op.item === "rt-cm").map((op) => op.summary)).toEqual([
      'Colin M. added the lines of "SERIAL 2" to "CONTROL MEASURES" (a copy from their library).',
      'Colin M. added the lines of "SERIAL 2" to "CONTROL MEASURES" (a copy from their library).',
    ]);
  });

  it("start the pack's control measures for their lines where it has none", () => {
    const lined = { version: 1, flots: [FLOT], routes: [MOON] };
    const ops = routesIntoSetOps({ data: lined, recordName: "SERIAL 2", into: EXFILL, items: [EXFILL], actor: "Colin M.", newId });
    const made = ops.find((op) => op.type === "item.create");
    expect(made).toEqual({
      type: "item.create", item: "rt-new-2", kind: "route", name: "CONTROL MEASURES", data: { version: 1, flots: [FLOT], routes: [] },
      summary: 'Colin M. started the pack\'s control measures ("CONTROL MEASURES").',
    });
    expect(applyOps([EXFILL], ops).map((i) => i.uuid)).toEqual(["rt-exfill", "rt-new-2"]);
  });

  it("are nothing when the set holds nothing", () => {
    expect(routesIntoSetOps({ data: { version: 1, routes: [] }, recordName: "X", into: EXFILL, items: [EXFILL], actor: "C", newId })).toEqual([]);
    expect(routesIntoSetOps({ data: null, recordName: "X", into: EXFILL, items: [EXFILL], actor: "C", newId })).toEqual([]);
  });
});
