import { act, render } from "@testing-library/react";
import React from "react";
import { MapContainer } from "react-leaflet";
import L from "leaflet";
import { isScreenOnly, keepInOverlay } from "../missionOverlay/captureOverlay";
import RouteTickLayer from "./RouteTickLayer";
import { routeTicks, tickSteps } from "./routeTicks";

// Due north from the SP to the target, 6 nm at 100 kt with the clock at the SP: a tick every 30 s, 0.83 nm apart.
const ROUTE = {
  id: "r1",
  name: "ROUTE 1",
  color: "#ff0000",
  points: [
    { id: "sp", lat: 34.5, lon: -84.4, kind: "amps", ptType: "ip", name: ".SP" },
    { id: "tgt", lat: 34.6, lon: -84.4, kind: "amps", ptType: "target", name: ".TGT" },
  ],
  plan: { airspeed: { value: 100, type: "true" }, wind: { dirTrue: 0, speedKts: 0 }, perPoint: { sp: { clock: "14:31:47" } } },
};
const TICKS = routeTicks([ROUTE], 30);

const mount = (zoom, props = {}) => {
  let map = null;
  const view = render(
    <MapContainer center={[34.55, -84.4]} zoom={zoom} zoomAnimation={false} fadeAnimation={false} ref={(m) => { map = m; }}>
      <RouteTickLayer routes={[ROUTE]} interval={30} {...props} />
    </MapContainer>,
  );
  return { ...view, map: () => map };
};
const turns = (container) => [...container.querySelectorAll(".leaflet-marker-pane .route-tick__turn")];
const labels = (container) => [...container.querySelectorAll(".leaflet-marker-pane .route-tick__label")].map((l) => l.textContent);

describe("RouteTickLayer", () => {
  it("draws every tick with its time where there is room, turned to the line", () => {
    const { container } = mount(14);
    expect(turns(container)).toHaveLength(TICKS.length);
    expect(labels(container)).toEqual(TICKS.map((t) => t.label));
    expect(labels(container).slice(0, 2)).toEqual(["14:32:00", "14:32:30"]);
    expect(turns(container)[0].style.transform).toBe(`rotate(${TICKS[0].bearing}deg)`);
    expect(turns(container)[0].querySelector(".route-tick__bar")).not.toBeNull();
  });

  it("takes no click, and lies under the route's points", () => {
    const { container } = mount(14);
    const icon = turns(container)[0].closest(".leaflet-marker-icon");
    expect(icon).not.toHaveClass("leaflet-interactive");
    expect(Number(icon.style.zIndex)).toBeLessThan(0);
  });

  it("labels fewer, then draws fewer, on round steps as the map zooms out, and all again zoomed in", () => {
    const { container, map } = mount(10);
    const at10 = tickSteps(TICKS, 10, 30).get("r1");
    expect(at10.label).toBeGreaterThan(30);
    expect(turns(container)).toHaveLength(TICKS.length);
    expect(labels(container)).toEqual(TICKS.filter((t) => t.count % at10.label === 0).map((t) => t.label));
    act(() => map().setZoom(8, { animate: false }));
    const at8 = tickSteps(TICKS, 8, 30).get("r1");
    expect(turns(container)).toHaveLength(TICKS.filter((t) => t.count % at8.tick === 0).length);
    expect(turns(container).length).toBeLessThan(TICKS.length);
    act(() => map().setZoom(14, { animate: false }));
    expect(turns(container)).toHaveLength(TICKS.length);
  });

  it("is as the zoom has it the moment a view is set afresh, as a mission overlay sets each piece's", () => {
    const { container, map } = mount(8);
    act(() => map().setView(map().getCenter(), 14, { animate: false, reset: true }));
    expect(labels(container)).toHaveLength(TICKS.length);
  });

  it("goes into a mission overlay: nothing of it is the screen's alone", () => {
    const { container, map } = mount(14);
    const markers = [];
    map().eachLayer((layer) => {
      if (layer instanceof L.Marker) markers.push(layer);
    });
    expect(markers).toHaveLength(TICKS.length);
    markers.forEach((marker) => expect(isScreenOnly(map(), marker)).toBe(false));
    const root = map().getContainer();
    for (let node = container.querySelector(".route-tick__label"); node && node !== root; node = node.parentElement) {
      expect(keepInOverlay(node)).toBe(true);
    }
  });

  it("follows the interval chosen", () => {
    const { container, rerender } = mount(14);
    rerender(
      <MapContainer center={[34.55, -84.4]} zoom={14} zoomAnimation={false} fadeAnimation={false}>
        <RouteTickLayer routes={[ROUTE]} interval={60} />
      </MapContainer>,
    );
    expect(labels(container)).toEqual(routeTicks([ROUTE], 60).map((t) => t.label));
  });

  it("draws none when they are turned off, or for a route hidden on the map", () => {
    expect(turns(mount(14, { shown: false }).container)).toHaveLength(0);
    expect(turns(mount(14, { routes: [{ ...ROUTE, visible: false }] }).container)).toHaveLength(0);
  });
});
