import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import StripChartsDialog from "./StripChartsDialog";

const point = (id, lat, lon, extra = {}) => ({ id, lat, lon, kind: "amps", ptType: "turn", name: `.${id}`, ...extra });

const ROUTE = {
  id: "r1",
  setId: "set-1",
  name: "ROUTE 1",
  points: [point("SP", 34.5, -84.3, { ptType: "ip" }), point("CP1", 34.7, -84.3), point("TGT", 34.7, -84.2, { ptType: "target" })],
  plan: { airspeed: { value: 120, type: "true" }, wind: { dirTrue: 0, speedKts: 0 } },
};
const SKETCH = { id: "r2", setId: "set-1", name: "ROUTE 2", points: [point("A", 34.5, -84.3)] };
// A 1:50,000 sheet under the route, at 70%, and one far off.
const SHEET = { sha256: "a".repeat(64), name: "1:50K ELLIJAY", bounds: [[34.4, -84.5], [34.8, -84.1]], opacity: 70 };
const FAR = { sha256: "b".repeat(64), name: "FAR SHEET", bounds: [[40, -100], [41, -99]], opacity: 100 };

const open = (props = {}) => {
  const print = vi.fn().mockResolvedValue(new Blob(["%PDF"]));
  const download = vi.fn();
  const onClose = vi.fn();
  const notify = vi.fn();
  render(
    <StripChartsDialog
      routes={[ROUTE, SKETCH]}
      layers={[SHEET, FAR]}
      tickInterval={30}
      defaultName="OP DK"
      print={print}
      download={download}
      onClose={onClose}
      notify={notify}
      {...props}
    />,
  );
  return { print, download, onClose, notify };
};

const download = () => fireEvent.click(screen.getByRole("button", { name: /download pdf/i }));

describe("the strip charts dialog", () => {
  it("prints the routes that can be cut, with the map layers switched on that lie under them", async () => {
    const { print, download: saved, onClose, notify } = open();
    expect(screen.getByRole("checkbox", { name: /ROUTE 1/ })).toBeChecked();
    expect(screen.getByRole("checkbox", { name: /ROUTE 2/ })).toBeDisabled();
    expect(screen.getByRole("checkbox", { name: /1:50K ELLIJAY/ })).toBeChecked();
    expect(screen.getByRole("checkbox", { name: /FAR SHEET/ })).not.toBeChecked();
    expect(screen.getByRole("checkbox", { name: /FAR SHEET/ })).toBeDisabled();
    download();
    await waitFor(() => expect(saved).toHaveBeenCalled());
    const body = print.mock.calls[0][0];
    expect(body).toEqual(expect.objectContaining({ name: "OP DK", map: "topo", paper: "letter", perPage: 2, scale: 100000 }));
    // Two kneeboard cards a page by default, 12 by 16 cm on Letter.
    expect(body.strips.every((s) => Math.abs(s.width - 12000) < 1 && Math.abs(s.length - 16000) < 1)).toBe(true);
    expect(body.layers).toEqual([{ sha256: SHEET.sha256, opacity: 70, name: "1:50K ELLIJAY" }]);
    expect(body.strips.length).toBeGreaterThan(0);
    expect(body.strips.every((s) => s.ref === "route:set-1/r1" && s.grid)).toBe(true);
    expect(saved).toHaveBeenCalledWith(expect.any(Blob), "OP DK strips.pdf");
    expect(notify).toHaveBeenCalledWith(expect.stringContaining("Strip charts downloaded"));
    expect(onClose).toHaveBeenCalled();
  });

  it("puts doghouses and tick marks on the strips as the Layers control has them, and lets them be changed", async () => {
    const { print } = open({ showDoghouses: true, showTicks: false });
    expect(screen.getByRole("checkbox", { name: /Doghouses/ })).toBeChecked();
    expect(screen.getByRole("checkbox", { name: /Tick marks/ })).not.toBeChecked();
    fireEvent.click(screen.getByRole("checkbox", { name: /Tick marks/ }));
    download();
    await waitFor(() => expect(print).toHaveBeenCalled());
    const { strips } = print.mock.calls[0][0];
    expect(strips.some((s) => s.doghouses.length > 0)).toBe(true);
    expect(strips.every((s) => Array.isArray(s.ticks))).toBe(true);
    expect(strips.flatMap((s) => s.ticks).length).toBeGreaterThan(0);
  });

  it("leaves off a layer unticked, and prints at the scale, map and paper chosen", async () => {
    const { print } = open();
    fireEvent.click(screen.getByRole("checkbox", { name: /1:50K ELLIJAY/ }));
    fireEvent.click(screen.getByRole("radio", { name: /1:50,000/ }));
    fireEvent.click(screen.getByRole("radio", { name: /Sectional/ }));
    fireEvent.click(screen.getByRole("radio", { name: /A4/ }));
    download();
    await waitFor(() => expect(print).toHaveBeenCalled());
    const body = print.mock.calls[0][0];
    expect(body).toEqual(expect.objectContaining({ scale: 50000, map: "sectional", paper: "a4", layers: [] }));
    expect(body.strips.every((s) => s.scale === 50000)).toBe(true);
  });

  it("cuts the strips to the size of the page chosen, at 1:25,000 too", async () => {
    const { print } = open();
    expect(screen.getByRole("radio", { name: /Two a page/ })).toBeChecked();
    fireEvent.click(screen.getByRole("radio", { name: /A4/ }));
    fireEvent.click(screen.getByRole("radio", { name: /One a page/ }));
    expect(screen.getByRole("radio", { name: /One a page/ })).toHaveAccessibleName(/18 by 24 cm/);
    fireEvent.click(screen.getByRole("radio", { name: /1:25,000/ }));
    expect(screen.getByRole("radio", { name: /1:25,000/ })).toHaveAccessibleName(/6 km along the route by 4.5 km across/);
    download();
    await waitFor(() => expect(print).toHaveBeenCalled());
    const body = print.mock.calls[0][0];
    expect(body).toEqual(expect.objectContaining({ paper: "a4", perPage: 1, scale: 25000 }));
    expect(body.strips.every((s) => Math.abs(s.width - 4500) < 1 && Math.abs(s.length - 6000) < 1)).toBe(true);
  });

  it("says why it could not print, and stays open", async () => {
    const { onClose } = open({ print: vi.fn().mockRejectedValue(new Error("Strip charts are printed on the server, which cannot make a PDF yet.")) });
    download();
    expect(await screen.findByRole("alert")).toHaveTextContent("cannot make a PDF yet");
    expect(onClose).not.toHaveBeenCalled();
  });

  it("offers nothing to print without a route that can be cut", () => {
    open({ routes: [SKETCH], layers: [] });
    expect(screen.getByRole("button", { name: /download pdf/i })).toBeDisabled();
    expect(screen.getByText(/No strips/)).toBeInTheDocument();
    expect(screen.getByText(/None switched on/)).toBeInTheDocument();
  });
});
