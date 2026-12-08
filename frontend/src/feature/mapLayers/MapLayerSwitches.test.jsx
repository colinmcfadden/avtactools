import { fireEvent, render, screen, within } from "@testing-library/react";
import React from "react";
import MapStyleSwitcher from "../mapStyles/MapStyleSwitcher";
import MapLayerSwitches from "./MapLayerSwitches";
import { layersOf } from "./mapLayers";

/*
 * The Layers control's imported map layers (docs/MAP_LAYERS.md §7): a switch for each file of the Library and the open pack, and its
 * opacity while it is on.
 */

const A = "a".repeat(64);
const B = "b".repeat(64);
const data = (sha256) => ({ tiles: { sha256, bytes: 1000, format: "png", minzoom: 8, maxzoom: 14, bounds: [-84.47, 34.62, -84.25, 34.81], count: 9 } });

const Harness = ({ withPack = true, missing = new Set() }) => {
  const [prefs, setPrefs] = React.useState({ [B]: { on: true, opacity: 70 } });
  const layers = layersOf({
    library: [{ id: 1, name: "ELLIJAY 1-50K", data: data(A) }],
    packItems: withPack ? [{ uuid: "layer-1", kind: "maplayer", name: "SECTIONAL", data: data(B) }, { uuid: "layer-2", kind: "maplayer", name: "COPY", data: data(A) }] : [],
    pack: "p-1",
  });
  const mapLayers = {
    layers,
    prefs,
    missing,
    setOn: (sha, on) => setPrefs((before) => ({ ...before, [sha]: { opacity: 100, ...before[sha], on } })),
    setOpacity: (sha, opacity) => setPrefs((before) => ({ ...before, [sha]: { ...before[sha], opacity } })),
  };
  return (
    <>
      <MapLayerSwitches mapLayers={mapLayers} />
      <output data-testid="prefs">{JSON.stringify(prefs)}</output>
    </>
  );
};

const prefs = () => JSON.parse(screen.getByTestId("prefs").textContent);

describe("the imported layers in Layers", () => {
  it("are a switch for each file, its copy in a pack the same switch", () => {
    render(<Harness />);
    const group = within(screen.getByRole("group", { name: "Imported map layers" }));
    expect(group.getAllByRole("switch").map((s) => s.textContent)).toEqual(["ELLIJAY 1-50KOff", "SECTIONALPackOn"]);
  });

  it("are switched on and off, and given an opacity while on", () => {
    render(<Harness />);
    const ellijay = screen.getByRole("switch", { name: /ELLIJAY 1-50K/ });
    expect(ellijay).toHaveAttribute("aria-checked", "false");
    expect(screen.queryByRole("slider", { name: "ELLIJAY 1-50K opacity" })).toBeNull();
    fireEvent.click(ellijay);
    expect(prefs()[A].on).toBe(true);
    const slider = screen.getByRole("slider", { name: "ELLIJAY 1-50K opacity" });
    expect(slider).toHaveAttribute("aria-valuetext", "100 percent");
    fireEvent.change(slider, { target: { value: "45" } });
    expect(prefs()[A].opacity).toBe(45);
    expect(screen.getByRole("slider", { name: "SECTIONAL opacity" })).toHaveValue("70");
  });

  it("are nothing while there is no layer", () => {
    const { container } = render(<MapLayerSwitches mapLayers={{ layers: [], prefs: {} }} />);
    expect(container).toBeEmptyDOMElement();
    render(<MapLayerSwitches />);
  });

  it("are under the Layers control's own switches", () => {
    const mapLayers = { layers: layersOf({ library: [{ id: 1, name: "ELLIJAY 1-50K", data: data(A) }] }), prefs: {}, setOn: vi.fn(), setOpacity: vi.fn() };
    render(<MapStyleSwitcher mapStyle="satellite" setMapStyle={() => {}} mapLayers={mapLayers} />);
    fireEvent.click(screen.getByRole("button", { name: /^Layers/ }));
    fireEvent.click(screen.getByRole("switch", { name: /ELLIJAY 1-50K/ }));
    expect(mapLayers.setOn).toHaveBeenCalledWith(A, true);
  });

  it("says of a layer whose file is gone that it cannot be drawn, with no opacity to set", () => {
    render(<Harness missing={new Set([B])} />);
    const gone = screen.getByRole("switch", { name: /SECTIONAL/ });
    expect(gone).toHaveAccessibleDescription(/“SECTIONAL” cannot be drawn: its file is not on the server any more/);
    expect(screen.queryByRole("slider", { name: "SECTIONAL opacity" })).toBeNull();
    expect(screen.getByRole("switch", { name: /ELLIJAY/ })).not.toHaveAccessibleDescription(/cannot be drawn/);
  });
});
