import { act, fireEvent, render, screen, within } from "@testing-library/react";
import React from "react";
import * as packApi from "../packApi";
import { useInviteLink } from "../useInviteLink";
import { useMissionPack } from "../useMissionPack";
import { usePackLz } from "../usePackLz";
import { usePackPoints } from "../usePackPoints";
import { usePackRoutes } from "../usePackRoutes";
import { usePackSeen } from "../usePackSeen";
import { usePackWorkspace } from "./usePackWorkspace";

// A Library route set added to a pack goes into a set of its own, or into a route set the pack has already (the owner's request of
// 2026-12-06), from both Add dialogs. The live pack and the editors are stood in for; every request is a mock.
vi.mock("../packApi", async (importOriginal) => {
  const actual = await importOriginal();
  const mocked = {};
  Object.keys(actual).forEach((key) => {
    mocked[key] = typeof actual[key] === "function" && !["packErrorMessage", "failureOf"].includes(key) ? vi.fn() : actual[key];
  });
  return mocked;
});
vi.mock("../useMissionPack", () => ({ useMissionPack: vi.fn() }));
vi.mock("../usePackLz", () => ({ usePackLz: vi.fn() }));
vi.mock("../usePackRoutes", () => ({ usePackRoutes: vi.fn() }));
vi.mock("../usePackPoints", () => ({ usePackPoints: vi.fn() }));
vi.mock("../useInviteLink", () => ({ useInviteLink: vi.fn() }));
vi.mock("../usePackSeen", async (importOriginal) => ({ ...(await importOriginal()), usePackSeen: vi.fn() }));

const settle = () => act(async () => {});
// The workspace the last setup rendered.
let current = null;
const setupPacks = () => current;
const point = (id, lat, lon, name) => ({ id, lat, lon, kind: "amps", ptType: "turn", name, role: "waypoint", ele: null });
const COMIT = { id: "r-comit", name: "COMIT", color: "#FF453A", points: [point("c-1", 34.5, -84.1, ".SP"), point("c-2", 34.6, -84.2, ".RP")] };
const MOON = { id: "r-moon", name: "MOON", color: "#0A84FF", points: [point("m-1", 34.7, -84.3, ".SP"), point("m-2", 34.8, -84.4, ".RP")] };
const EXFILL = { uuid: "rt-exfill", kind: "route", name: "DEC DRILL EXFILL", data: { version: 1, routes: [COMIT] } };
const MEASURES = { uuid: "rt-cm", kind: "route", name: "CONTROL MEASURES", data: { version: 1, flots: [{ id: "f-1", points: [] }], routes: [] } };
const CHALK4 = { id: 41, name: "CHALK 4", kind: "sketch", updated_at: "2026-12-05T10:00:00" };
const MISSION = { id: 42, name: "DEC DRILL.MSNX", kind: "mission", updated_at: "2026-12-05T10:00:00" };
const OP_DK = { uuid: "p1", name: "OP DK", status: "active", role: "owner", member_count: 2, audience_count: 2 };
const OP_EAGLE = { uuid: "p2", name: "OP EAGLE", status: "active", role: "editor", member_count: 3, audience_count: 3 };

const setup = ({ inPack = true, items = [EXFILL, MEASURES], edit = vi.fn(() => null) } = {}) => {
  const live = inPack
    ? {
        status: "live",
        session: { pack: OP_DK, members: [], readOnly: false, pending: [], dropped: [], seq: 5 },
        items,
        people: [],
        error: null,
        edit,
        setFocus: vi.fn(),
        refresh: vi.fn(),
      }
    : { status: "idle", session: null, items: [], people: [], error: null, edit, setFocus: vi.fn(), refresh: vi.fn() };
  useMissionPack.mockReturnValue(live);
  usePackLz.mockReturnValue({ flush: vi.fn(), openItem: vi.fn() });
  const packRoutes = { flush: vi.fn(), open: [], openItem: vi.fn(), closeItem: vi.fn() };
  usePackRoutes.mockReturnValue(packRoutes);
  usePackPoints.mockReturnValue({ flush: vi.fn(), openItem: vi.fn(), closeItem: vi.fn() });
  useInviteLink.mockReturnValue({ status: "none" });
  usePackSeen.mockReturnValue({ seenSeq: 0, newSince: 0 });
  packApi.listPacks.mockResolvedValue({ packs: [OP_DK, OP_EAGLE] });
  packApi.listMyInvites.mockResolvedValue({ invites: [] });
  packApi.listTeams.mockResolvedValue({ teams: [] });
  packApi.copyIntoPack.mockResolvedValue({ item: {}, event: {} });

  const toast = vi.fn();
  const library = {
    history: [],
    savedRoutes: [CHALK4, MISSION],
    savedPointSets: [],
    refreshAll: vi.fn(),
    loadRoute: vi.fn().mockResolvedValue({ id: 41, name: "CHALK 4", route_data: { version: 1, routes: [MOON] } }),
  };
  let packs;
  const Harness = () => {
    packs = usePackWorkspace({
      enabled: true,
      user: { id: 1, name: "Colin McFadden" },
      toast,
      dock: { show: vi.fn(), panel: "pack", collapsed: false },
      lz: { workspace: { diagramOrder: [], diagramsById: {}, activeDiagramId: null }, hydrateWorkspace: vi.fn(), importDiagram: vi.fn(), applyRemoteDiagram: vi.fn(), removeDiagram: vi.fn(), setActiveDiagram: vi.fn() },
      sketch: { sketchedRoutes: [], loadSketchRoutes: vi.fn(), replaceRouteSet: vi.fn(), removeRouteSet: vi.fn() },
      points: { pointSets: [], setPointSets: vi.fn() },
      library,
      onOpenLibrary: () => {},
    });
    return packs.dialogs;
  };
  if (inPack) window.localStorage.setItem("ezpz.openPack", "p1");
  render(<Harness />);
  current = { get actions() { return packs.actions; }, copyIn: (...a) => packs.copyIn(...a), addToPack: (...a) => packs.addToPack(...a) };
  return { toast, live, library, packRoutes };
};

const dialog = () => screen.getByRole("dialog");
const choices = () => within(screen.getByRole("radiogroup", { name: /Where the route/ })).getAllByRole("radio");
const choiceNames = () => choices().map((radio) => radio.closest("label").querySelector(".ui-choice__title").textContent);

afterEach(() => window.localStorage.clear());

describe("Add from Library, in a pack with route sets", () => {
  it("asks where a route set goes, offering the pack's route sets and never its control measures", async () => {
    setup();
    await settle();
    act(() => setupPacks().actions.addFromLibrary());
    fireEvent.click(within(dialog()).getByRole("tab", { name: /Routes/ }));
    expect(screen.queryByRole("radiogroup", { name: /Where the route/ })).toBeNull();
    fireEvent.click(within(dialog()).getByRole("checkbox", { name: /CHALK 4/ }));
    expect(choiceNames()).toEqual(["Into a route set of its own", "Into DEC DRILL EXFILL"]);
    expect(choices()[0]).toBeChecked();
    expect(screen.getByText("Beside its 1 route")).toBeInTheDocument();
  });

  it("puts its routes after the chosen set's own, as one edit of the pack, with the editors' changes sent first", async () => {
    const { live, library, packRoutes, toast } = setup();
    await settle();
    act(() => setupPacks().actions.addFromLibrary());
    fireEvent.click(within(dialog()).getByRole("tab", { name: /Routes/ }));
    fireEvent.click(within(dialog()).getByRole("checkbox", { name: /CHALK 4/ }));
    fireEvent.click(choices()[1]);
    fireEvent.click(within(dialog()).getByRole("button", { name: "Add routes" }));
    await settle();
    expect(library.loadRoute).toHaveBeenCalledWith(41);
    expect(packRoutes.flush).toHaveBeenCalled();
    expect(packRoutes.flush.mock.invocationCallOrder[0]).toBeLessThan(live.edit.mock.invocationCallOrder[0]);
    const [ops] = live.edit.mock.calls[0];
    expect(ops).toEqual([
      expect.objectContaining({ type: "insert", item: "rt-exfill", path: ["routes"], after: "r-comit", summary: 'Colin McFadden added the routes of "CHALK 4" to "DEC DRILL EXFILL" (a copy from their library).' }),
    ]);
    expect(ops[0].value).toEqual({ ...MOON, id: expect.stringMatching(/^sketch-/) });
    expect(packApi.copyIntoPack).not.toHaveBeenCalled();
    expect(toast).toHaveBeenCalledWith(expect.objectContaining({ message: "Added the routes of one route set to DEC DRILL EXFILL" }));
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("copies it in as a set of its own when that is the choice, as before", async () => {
    const { live } = setup();
    await settle();
    act(() => setupPacks().actions.addFromLibrary());
    fireEvent.click(within(dialog()).getByRole("tab", { name: /Routes/ }));
    fireEvent.click(within(dialog()).getByRole("checkbox", { name: /CHALK 4/ }));
    fireEvent.click(within(dialog()).getByRole("button", { name: "Add copy" }));
    await settle();
    expect(packApi.copyIntoPack).toHaveBeenCalledWith("p1", expect.objectContaining({ source: { kind: "route", id: 41 } }));
    expect(live.edit).not.toHaveBeenCalled();
  });

  it("asks nothing in a pack with no route sets but its control measures", async () => {
    setup({ items: [MEASURES] });
    await settle();
    act(() => setupPacks().actions.addFromLibrary());
    fireEvent.click(within(dialog()).getByRole("tab", { name: /Routes/ }));
    fireEvent.click(within(dialog()).getByRole("checkbox", { name: /CHALK 4/ }));
    expect(screen.queryByRole("radiogroup", { name: /Where the route/ })).toBeNull();
  });
});

describe("the Library's Add to pack, while a pack is open", () => {
  it("asks where a route set goes, for the open pack alone", async () => {
    setup();
    await settle();
    await act(() => setupPacks().copyIn("route", CHALK4));
    expect(packApi.copyIntoPack).not.toHaveBeenCalled();
    expect(within(dialog()).getByText("OP DK")).toBeInTheDocument();
    expect(within(dialog()).queryByText("OP EAGLE")).toBeNull();
    await settle();
    expect(choiceNames()).toEqual(["Into a route set of its own", "Into DEC DRILL EXFILL"]);
  });

  it("copies a mission file, or into a pack with no route sets, at once as before", async () => {
    setup({ items: [] });
    await settle();
    await act(() => setupPacks().copyIn("route", CHALK4));
    expect(packApi.copyIntoPack).toHaveBeenCalledWith("p1", expect.objectContaining({ source: { kind: "route", id: 41 } }));
    expect(screen.queryByRole("dialog")).toBeNull();
  });
});

describe("Add to a Mission Pack, from the Library", () => {
  const eagle = { ...OP_EAGLE, items: [{ uuid: "rt-serial", kind: "route", name: "SERIAL 2", data: { version: 1, routes: [{ ...COMIT, id: "r-serial" }] } }] };

  const choose = async () => {
    act(() => setupPacks().addToPack("route", CHALK4));
    await settle();
    fireEvent.click(within(dialog()).getByText("OP EAGLE"));
    await settle();
  };

  it("looks up the chosen pack's route sets and sends the routes there, each operation once however often it is tried", async () => {
    const { toast } = setup({ inPack: false });
    packApi.getPack.mockResolvedValue(eagle);
    await settle();
    await choose();
    expect(packApi.getPack).toHaveBeenCalledWith("p2");
    expect(choiceNames()).toEqual(["Into a route set of its own", "Into SERIAL 2"]);
    fireEvent.click(choices()[1]);
    // The first answer is lost: trying again sends the same operations, which the pack answers from its log.
    packApi.sendOps.mockRejectedValueOnce(Object.assign(new Error("Network Error"), { isAxiosError: true, request: {} }));
    fireEvent.click(within(dialog()).getByRole("button", { name: "Add routes" }));
    await settle();
    expect(within(dialog()).getByText("There is no connection to the server. Try again when you are back online.")).toBeInTheDocument();
    const first = packApi.sendOps.mock.calls[0][1].ops;
    expect(first).toEqual([expect.objectContaining({ type: "insert", item: "rt-serial", after: "r-serial", client_op_id: expect.any(String) })]);
    packApi.sendOps.mockResolvedValueOnce({ results: first.map((op) => ({ client_op_id: op.client_op_id, status: "applied" })) });
    fireEvent.click(within(dialog()).getByRole("button", { name: "Add routes" }));
    await settle();
    expect(packApi.sendOps).toHaveBeenCalledTimes(2);
    expect(packApi.sendOps.mock.calls[1]).toEqual(["p2", { ops: first }]);
    expect(packApi.copyIntoPack).not.toHaveBeenCalled();
    expect(toast).toHaveBeenCalledWith(expect.objectContaining({ message: "Added the routes of “CHALK 4” to SERIAL 2 in OP EAGLE", action: expect.objectContaining({ label: "Open pack" }) }));
  });

  it("says so when the set went from the pack meanwhile", async () => {
    setup({ inPack: false });
    packApi.getPack.mockResolvedValue(eagle);
    packApi.sendOps.mockImplementation(async (uuid, { ops }) => ({ results: ops.map((op) => ({ client_op_id: op.client_op_id, status: "skipped", reason: "no_item" })) }));
    await settle();
    await choose();
    fireEvent.click(choices()[1]);
    fireEvent.click(within(dialog()).getByRole("button", { name: "Add routes" }));
    await settle();
    expect(within(dialog()).getByText("SERIAL 2 is no longer in that pack. Choose again.")).toBeInTheDocument();
  });

  it("offers no choice for anything but a route set", async () => {
    setup({ inPack: false });
    await settle();
    act(() => setupPacks().addToPack("lz", { id: 3, name: "LZ HAWK" }));
    await settle();
    expect(screen.queryByRole("radiogroup", { name: /Where the route/ })).toBeNull();
    expect(packApi.getPack).not.toHaveBeenCalled();
  });
});
