import { fireEvent, render, screen } from "@testing-library/react";
import fs from "fs";
import path from "path";
import React from "react";
import MapStyleSwitcher from "./MapStyleSwitcher";
import { MAP_STYLES } from "./mapStyles";
import useMgrsGrid, { MGRS_GRID_STORAGE_KEY } from "../mgrsGrid/useMgrsGrid";
import useRouteDoghouses, { ROUTE_DOGHOUSES_STORAGE_KEY } from "../routeDoghouses/useRouteDoghouses";
import useRouteTicks, { ROUTE_TICK_INTERVAL_STORAGE_KEY, ROUTE_TICKS_STORAGE_KEY } from "../routeTicks/useRouteTicks";

// The switcher as App composes it: the base map in state, the grid from its hook.
const Harness = ({ initialStyle = "satellite" }) => {
  const [mapStyle, setMapStyle] = React.useState(initialStyle);
  const { showMgrsGrid, setShowMgrsGrid } = useMgrsGrid();
  return (
    <>
      <MapStyleSwitcher
        mapStyle={mapStyle}
        setMapStyle={setMapStyle}
        showMgrsGrid={showMgrsGrid}
        setShowMgrsGrid={setShowMgrsGrid}
      />
      <output data-testid="map">{`${mapStyle} grid:${showMgrsGrid ? "on" : "off"}`}</output>
    </>
  );
};

const layersButton = () => screen.getByRole("button", { name: /^Layers/ });
const gridSwitch = () => screen.getByRole("switch", { name: "MGRS grid" });
const openLayers = () => fireEvent.click(layersButton());

afterEach(() => {
  vi.restoreAllMocks();
  window.localStorage.clear();
});

describe("the Layers control's MGRS grid switch", () => {
  it("is offered with whichever base map is chosen, and starts off", () => {
    MAP_STYLES.forEach(({ id }) => {
      const { unmount } = render(<Harness initialStyle={id} />);
      openLayers();
      expect(gridSwitch()).toHaveAttribute("aria-checked", "false");
      expect(gridSwitch()).toHaveTextContent("Off");
      unmount();
    });
  });

  it("turns the grid on and off, staying open, without changing the base map", () => {
    render(<Harness initialStyle="topo" />);
    openLayers();
    fireEvent.click(gridSwitch());
    expect(gridSwitch()).toHaveAttribute("aria-checked", "true");
    expect(gridSwitch()).toHaveTextContent("On");
    expect(screen.getByTestId("map")).toHaveTextContent("topo grid:on");
    fireEvent.click(gridSwitch());
    expect(gridSwitch()).toHaveAttribute("aria-checked", "false");
    expect(screen.getByTestId("map")).toHaveTextContent("topo grid:off");
  });

  it("keeps the grid when the base map changes", () => {
    render(<Harness />);
    openLayers();
    fireEvent.click(gridSwitch());
    fireEvent.click(screen.getByRole("button", { name: "VFR" }));
    expect(screen.queryByRole("switch")).toBeNull(); // picking a map closes the control
    expect(screen.getByTestId("map")).toHaveTextContent("vfr-sectional grid:on");
    openLayers();
    expect(gridSwitch()).toHaveAttribute("aria-checked", "true");
  });

  it("says on the closed Layers button that the grid is on", () => {
    const { container } = render(<Harness />);
    expect(layersButton()).toHaveAccessibleName("Layers");
    expect(container.querySelector(".map-style-toggle__badge")).toBeNull();
    openLayers();
    fireEvent.click(gridSwitch());
    fireEvent.click(layersButton());
    expect(screen.queryByRole("switch")).toBeNull();
    expect(layersButton()).toHaveAccessibleName("Layers, MGRS grid on");
    expect(layersButton()).toHaveAttribute("aria-expanded", "false");
    expect(container.querySelector(".map-style-toggle__badge")).toHaveTextContent("MGRS");
  });

  it("is remembered across a reload of the page", () => {
    const first = render(<Harness />);
    openLayers();
    fireEvent.click(gridSwitch());
    expect(window.localStorage.getItem(MGRS_GRID_STORAGE_KEY)).toBe("on");
    first.unmount();

    render(<Harness />);
    expect(layersButton()).toHaveAccessibleName("Layers, MGRS grid on");
  });

  it("still works when the browser refuses storage", () => {
    vi.spyOn(Storage.prototype, "getItem").mockImplementation(() => {
      throw new Error("SecurityError");
    });
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new Error("QuotaExceededError");
    });
    render(<Harness />);
    openLayers();
    expect(gridSwitch()).toHaveAttribute("aria-checked", "false");
    fireEvent.click(gridSwitch());
    expect(gridSwitch()).toHaveAttribute("aria-checked", "true");
  });

  it("is not offered where no one can turn it on", () => {
    render(<MapStyleSwitcher mapStyle="satellite" setMapStyle={() => {}} />);
    openLayers();
    expect(screen.queryByRole("switch")).toBeNull();
    expect(layersButton()).toHaveAccessibleName("Layers");
  });

  it("sets its own text at 11 px or more (docs/MENU_REDESIGN.md §3)", () => {
    // The control's older labels predate the rule; what was added for the grid is held to it.
    const css = fs.readFileSync(path.join(__dirname, "MapStyleSwitcher.css"), "utf8")
      .replace(/\/\*[\s\S]*?\*\//g, "");
    const sizes = [...css.matchAll(/([^{}]+)\{([^{}]*)\}/g)]
      .filter(([, selector]) => /map-layer-switch|map-style-toggle__badge/.test(selector))
      .flatMap(([, selector, body]) => [...body.matchAll(/font-size:\s*([^;]+)/g)]
        .map(([, value]) => ({ selector: selector.trim(), value: value.trim() })));
    expect(sizes.length).toBeGreaterThan(0);
    sizes.forEach(({ selector, value }) => {
      const px = value.match(/^(\d+(?:\.\d+)?)px$/);
      expect({ selector, ok: Boolean(px) && Number(px[1]) >= 11 }).toEqual({ selector, ok: true });
    });
  });
});

describe("the VFR thumbnail", () => {
  const LIVE = {
    tiles: "https://api.test/charts/vfr/2026-10-29.1/{z}/{x}/{y}.webp",
    minZoom: 5,
    maxZoom: 14,
    bounds: [-125, 24, -66, 50],
  };
  const vfrImage = () =>
    screen.getByText("VFR").closest("button").querySelector("img");
  const opened = (vfrCharts) => {
    render(<MapStyleSwitcher mapStyle="satellite" setMapStyle={() => {}} vfrCharts={vfrCharts} />);
    openLayers();
  };

  it("is a tile of the live build", () => {
    opened({ known: true, live: LIVE });
    expect(vfrImage()).toHaveAttribute("src", "https://api.test/charts/vfr/2026-10-29.1/8/53/97.webp");
  });

  it("is ArcGIS's where there is no live build", () => {
    opened({ known: true, live: null });
    expect(vfrImage().getAttribute("src")).toMatch(/tiles\.arcgis\.com.*\/8\/97\/53$/);
  });

  it("asks nobody until the server has said", () => {
    opened({ known: false, live: null });
    expect(vfrImage()).not.toHaveAttribute("src");
  });

  it("leaves the other maps' thumbnails as they are", () => {
    opened({ known: true, live: LIVE });
    expect(screen.getByText("Topo").closest("button").querySelector("img").getAttribute("src")).toMatch(/api\.mapbox\.com/);
  });
});

describe("the Layers control's route doghouses switch", () => {
  const RouteHarness = () => {
    const { showRouteDoghouses, setShowRouteDoghouses } = useRouteDoghouses();
    return (
      <MapStyleSwitcher
        mapStyle="satellite"
        setMapStyle={() => {}}
        showRouteDoghouses={showRouteDoghouses}
        setShowRouteDoghouses={setShowRouteDoghouses}
      />
    );
  };
  const doghouseSwitch = () => screen.getByRole("switch", { name: "Route doghouses" });

  it("starts on, turns them off and on, and remembers off across a reload", () => {
    const first = render(<RouteHarness />);
    openLayers();
    expect(doghouseSwitch()).toHaveAttribute("aria-checked", "true");
    fireEvent.click(doghouseSwitch());
    expect(doghouseSwitch()).toHaveAttribute("aria-checked", "false");
    expect(window.localStorage.getItem(ROUTE_DOGHOUSES_STORAGE_KEY)).toBe("off");
    first.unmount();

    render(<RouteHarness />);
    openLayers();
    expect(doghouseSwitch()).toHaveAttribute("aria-checked", "false");
    fireEvent.click(doghouseSwitch());
    expect(window.localStorage.getItem(ROUTE_DOGHOUSES_STORAGE_KEY)).toBeNull();
  });

  it("is not offered without a way to change it (an account without routes)", () => {
    render(<MapStyleSwitcher mapStyle="satellite" setMapStyle={() => {}} />);
    openLayers();
    expect(screen.queryByRole("switch", { name: "Route doghouses" })).toBeNull();
  });
});

describe("the Layers control's route ticks switch and interval", () => {
  const TickHarness = () => {
    const { showRouteTicks, setShowRouteTicks, routeTickInterval, setRouteTickInterval } = useRouteTicks();
    return (
      <>
        <MapStyleSwitcher
          mapStyle="satellite"
          setMapStyle={() => {}}
          showRouteTicks={showRouteTicks}
          setShowRouteTicks={setShowRouteTicks}
          routeTickInterval={routeTickInterval}
          setRouteTickInterval={setRouteTickInterval}
        />
        <output data-testid="ticks">{`${showRouteTicks ? "on" : "off"} ${routeTickInterval}`}</output>
      </>
    );
  };
  const tickSwitch = () => screen.getByRole("switch", { name: "Route ticks" });
  const intervals = () => screen.queryByRole("group", { name: "Route tick interval" });
  const choice = (name) => screen.getByRole("button", { name });

  it("starts on at 30 s, offers the five intervals while on, and stays open as one is chosen", () => {
    render(<TickHarness />);
    openLayers();
    expect(tickSwitch()).toHaveAttribute("aria-checked", "true");
    expect([...intervals().querySelectorAll("button")].map((b) => b.textContent)).toEqual(["15 s", "30 s", "1 min", "2 min", "5 min"]);
    expect(choice("30 s")).toHaveAttribute("aria-pressed", "true");
    fireEvent.click(choice("2 min"));
    expect(choice("2 min")).toHaveAttribute("aria-pressed", "true");
    expect(choice("30 s")).toHaveAttribute("aria-pressed", "false");
    expect(screen.getByTestId("ticks")).toHaveTextContent("on 120");
    fireEvent.click(tickSwitch());
    expect(tickSwitch()).toHaveAttribute("aria-checked", "false");
    expect(intervals()).toBeNull();
  });

  it("remembers off and the interval across a reload, and forgets the defaults", () => {
    const first = render(<TickHarness />);
    openLayers();
    fireEvent.click(choice("5 min"));
    fireEvent.click(tickSwitch());
    expect(window.localStorage.getItem(ROUTE_TICKS_STORAGE_KEY)).toBe("off");
    expect(window.localStorage.getItem(ROUTE_TICK_INTERVAL_STORAGE_KEY)).toBe("300");
    first.unmount();

    render(<TickHarness />);
    expect(screen.getByTestId("ticks")).toHaveTextContent("off 300");
    openLayers();
    fireEvent.click(tickSwitch());
    fireEvent.click(choice("30 s"));
    expect(window.localStorage.getItem(ROUTE_TICKS_STORAGE_KEY)).toBeNull();
    expect(window.localStorage.getItem(ROUTE_TICK_INTERVAL_STORAGE_KEY)).toBeNull();
  });

  it("takes no interval it does not offer, from storage or anywhere", () => {
    window.localStorage.setItem(ROUTE_TICK_INTERVAL_STORAGE_KEY, "45");
    render(<TickHarness />);
    expect(screen.getByTestId("ticks")).toHaveTextContent("on 30");
  });

  it("is not offered without a way to change it (an account without routes)", () => {
    render(<MapStyleSwitcher mapStyle="satellite" setMapStyle={() => {}} />);
    openLayers();
    expect(screen.queryByRole("switch", { name: "Route ticks" })).toBeNull();
    expect(intervals()).toBeNull();
  });
});
