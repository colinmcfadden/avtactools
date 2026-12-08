import React, { useEffect } from "react";
import { render } from "@testing-library/react";
import MsnxRouteLayer from "./MsnxRouteLayer";

// What the map draws of routes in sets: a line is drawn for as long as its route is there, and goes with it. A layer added
// to the map stays until its component is unmounted, so a route whose component React lost track of stays drawn for good:
// the stray route of DEC DRILL (2026-12-04), which was in no set and could not be clicked away.

const drawn = new Map();

vi.mock("react-leaflet", () => ({
  Polyline: ({ pathOptions, positions, interactive }) => {
    // One line per route, its halo and wide unseen line aside.
    const tag = interactive === false && pathOptions?.opacity !== 0 ? `${positions[0][0]}` : null;
    useEffect(() => {
      if (!tag) return undefined;
      drawn.set(tag, (drawn.get(tag) ?? 0) + 1);
      return () => drawn.set(tag, drawn.get(tag) - 1);
    }, [tag]);
    return null;
  },
  Marker: () => null,
  Popup: () => null,
  Tooltip: () => null,
  useMap: () => null,
}));

const route = (setId, id, lat) => ({
  id,
  setId,
  name: id,
  color: "#ff0000",
  visible: true,
  points: [
    { id: `${id}-1`, lat, lon: -84, name: ".SP", kind: "amps" },
    { id: `${id}-2`, lat: lat + 0.1, lon: -84.1, name: ".RP", kind: "amps" },
  ],
});

const lines = () => [...drawn.entries()].filter(([, count]) => count > 0).map(([tag, count]) => `${tag}×${count}`).sort();

beforeEach(() => drawn.clear());

describe("routes of one id in two sets, on the map", () => {
  it("draws each, and takes the first away when it goes", () => {
    // EXFILL (34) and CHALK 3 (35) both hold ALDERAAN, GREEN (36) is between them.
    const exfill = route("pack:p:exfill", "alderaan", 34);
    const green = route("pack:p:green", "green", 36);
    const chalk = route("pack:p:chalk-3", "alderaan", 35);
    const view = render(<MsnxRouteLayer routes={[exfill, green, chalk]} />);
    expect(lines()).toEqual(["34×1", "35×1", "36×1"]);
    view.rerender(<MsnxRouteLayer routes={[green, chalk]} />);
    expect(lines()).toEqual(["35×1", "36×1"]);
    view.rerender(<MsnxRouteLayer routes={[green]} />);
    expect(lines()).toEqual(["36×1"]);
  });

  it("takes a route moved between sets off where it was, whichever half comes first", () => {
    const red = route("pack:p:a", "red", 33);
    const moon = route("pack:p:a", "moon", 34);
    const green = route("pack:p:b", "green", 36);
    const view = render(<MsnxRouteLayer routes={[red, moon, green]} />);
    // Someone else's move of MOON from A to B: "added to B" arrives before "removed from A".
    view.rerender(<MsnxRouteLayer routes={[red, moon, green, { ...moon, setId: "pack:p:b", points: moon.points.map((p) => ({ ...p, lat: p.lat + 3 })) }]} />);
    view.rerender(<MsnxRouteLayer routes={[red, green, { ...moon, setId: "pack:p:b", points: moon.points.map((p) => ({ ...p, lat: p.lat + 3 })) }]} />);
    expect(lines()).toEqual(["33×1", "36×1", "37×1"]);
  });
});
