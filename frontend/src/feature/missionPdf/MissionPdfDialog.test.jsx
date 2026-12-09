import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import MissionPdfDialog from "./MissionPdfDialog";
import { RADAR_TYPES, defaultRadar } from "../threats/threatModel";

const point = (id, name, lat, lon, ptType = "turn") => ({ id, name, lat, lon, kind: "amps", ptType });
const ROUTE = {
  id: "r1",
  setId: "s1",
  name: "ALPHA",
  color: "#3b82f6",
  points: [point("p1", "SP", 34.62, -84.75, "ip"), point("p2", "CP1", 34.66, -84.62), point("p3", "TGT", 34.7, -84.43, "target")],
  plan: { airspeed: { value: 100, type: "true" }, wind: { dirTrue: 0, speedKts: 0 } },
};
const HIDDEN = { ...ROUTE, id: "r2", name: "HIDDEN", visible: false };
const THREAT = { id: "t1", name: "SA-8", lat: 34.75, lon: -84.5, visible: true, radars: [defaultRadar(RADAR_TYPES.detection)] };
const LZ = { id: "d1", name: "LZ HAWK", target: { lat: 34.7, lon: -84.43 }, analysis: {}, graphics: {} };
// A route 180 km across north Georgia: 28 pages at 1:50,000, more than Letter prints at once, and 14 at 1:100,000.
const LONG = { ...ROUTE, id: "r3", name: "LONG", points: [point("a", "START", 34.2, -85.8), point("b", "END", 34.9, -84.0)] };

const open = (props = {}) => {
  const print = vi.fn().mockResolvedValue(new Blob(["%PDF"]));
  const download = vi.fn();
  const onClose = vi.fn();
  const notify = vi.fn();
  render(
    <MissionPdfDialog
      routes={[ROUTE, HIDDEN]}
      threats={[THREAT]}
      lzs={[LZ]}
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

const downloadButton = () => screen.getByRole("button", { name: /download pdf/i });

describe("the mission PDF dialog", () => {
  it("offers the four papers, the two scales and the three public-domain base maps, Letter, 1:50,000 and topo first", () => {
    open();
    ["Letter", "Tabloid", "A4", "A3"].forEach((title) => expect(screen.getByRole("radio", { name: new RegExp(`^${title}`) })).toBeInTheDocument());
    expect(screen.getByRole("radio", { name: /^Letter/ })).toBeChecked();
    expect(screen.getByRole("radio", { name: /^1:50,000/ })).toBeChecked();
    expect(screen.getByRole("radio", { name: /^1:100,000/ })).not.toBeChecked();
    expect(screen.getByRole("radio", { name: /^Topo/ })).toBeChecked();
    expect(screen.getByRole("radio", { name: /^Imagery/ })).toBeInTheDocument();
    expect(screen.getByRole("radio", { name: /^Sectional/ })).toBeInTheDocument();
    expect(screen.queryByText(/mapbox/i)).toBeNull();
  });

  it("says what will be printed, and how much ground a page covers", () => {
    open();
    expect(screen.getByText(/^Overview and \d+ pages? at 1:50,000 · 1 nav log · 1 threat · 1 LZ\/PZ$/)).toBeInTheDocument();
    expect(screen.getByRole("radio", { name: /1:50,000.*10 by 9.1 km a page/ })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("radio", { name: /^Tabloid/ }));
    expect(screen.getByRole("radio", { name: /1:50,000.*17.6 by 12.2 km a page/ })).toBeInTheDocument();
  });

  it("sends the choices, the mission and its tables, and downloads the PDF", async () => {
    const { print, download, onClose, notify } = open();
    fireEvent.click(screen.getByRole("radio", { name: /^A3/ }));
    fireEvent.click(screen.getByRole("radio", { name: /^1:100,000/ }));
    fireEvent.click(screen.getByRole("radio", { name: /^Imagery/ }));
    fireEvent.change(screen.getByLabelText("Name"), { target: { value: "OP NIGHT" } });
    fireEvent.click(downloadButton());
    await waitFor(() => expect(download).toHaveBeenCalled());
    const body = print.mock.calls[0][0];
    expect(body).toEqual(expect.objectContaining({ name: "OP NIGHT", paper: "a3", scale: 100000, map: "satellite" }));
    expect(body.geometry.routes.map((r) => r.name)).toEqual(["ALPHA"]);
    expect(body.geometry.threats.map((t) => t.name)).toEqual(["SA-8"]);
    expect(body.geometry.lzs.map((l) => l.name)).toEqual(["LZ HAWK"]);
    expect(body.pages.length).toBeGreaterThan(0);
    body.pages.forEach((page) => expect(page.grid.spacing).toBe(1000));
    expect(body.overview.index).toHaveLength(body.pages.length);
    expect(body.tables.navLogs.map((log) => log.name)).toEqual(["ALPHA"]);
    expect(download).toHaveBeenCalledWith(expect.any(Blob), "OP NIGHT map.pdf");
    expect(notify).toHaveBeenCalledWith(expect.stringContaining("Mission PDF downloaded"));
    expect(onClose).toHaveBeenCalled();
  });

  it("will not print more pages than the paper prints at once, and says what to do", () => {
    open({ routes: [LONG] });
    expect(screen.getByText(/The routes need 28 pages at 1:50,000; Letter prints 24 at once/)).toBeInTheDocument();
    expect(downloadButton()).toBeDisabled();
    fireEvent.click(screen.getByRole("radio", { name: /^1:100,000/ }));
    expect(downloadButton()).not.toBeDisabled();
  });

  it("has nothing to print with nothing planned", () => {
    open({ routes: [HIDDEN], threats: [], lzs: [] });
    expect(screen.getByText(/Nothing is planned to print/)).toBeInTheDocument();
    expect(downloadButton()).toBeDisabled();
  });

  it("prints an overview and tables where there is no route", async () => {
    const { print } = open({ routes: [] });
    expect(screen.getByText(/^Overview and 1 page at 1:50,000 · 1 threat · 1 LZ\/PZ$/)).toBeInTheDocument();
    fireEvent.click(downloadButton());
    await waitFor(() => expect(print).toHaveBeenCalled());
    expect(print.mock.calls[0][0].tables.navLogs).toEqual([]);
  });

  it("says why the PDF could not be made and stays open", async () => {
    const print = vi.fn().mockRejectedValue(new Error("The mission PDF is printed on the server, which cannot make a PDF yet."));
    const { onClose, download } = open({ print });
    fireEvent.click(downloadButton());
    expect(await screen.findByRole("alert")).toHaveTextContent("cannot make a PDF yet");
    expect(onClose).not.toHaveBeenCalled();
    expect(download).not.toHaveBeenCalled();
    expect(downloadButton()).not.toBeDisabled();
  });
});
