import React from "react";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import JSZip from "jszip";
import ForeFlightPackDialog from "./ForeFlightPackDialog";

vi.mock("../auth/api", () => ({ default: { post: vi.fn() } }));
vi.mock("../../utils/fileDownload", async (importOriginal) => ({ ...(await importOriginal()), downloadBlob: vi.fn() }));

const api = (await import("../auth/api")).default;
const { downloadBlob } = await import("../../utils/fileDownload");

const MISSION = {
  name: "OP DK",
  lzs: [{ name: "LZ HAWK", target: { lat: 34.78, lon: -84.08, mgrs: "16S GD 66993 52949" }, analysis: {}, graphics: {} }],
  rotors: {},
  routeSets: [{ name: "A", routes: [{ name: "BLUE", color: "#0A84FF", points: [{ lat: 34.7, lon: -84.1, kind: "amps", name: ".SP" }, { lat: 34.78, lon: -84.08, kind: "amps", name: ".LZ" }] }] }],
  pointSets: [],
  grid: null,
};
const SETS = [{ id: "s", name: "THREATS", threats: [{ id: "t", name: "SA-6", lat: 34.5, lon: -84.2, radars: [] }] }];

beforeEach(() => {
  window.localStorage.clear();
  api.post.mockReset();
  downloadBlob.mockReset();
});

const filesOf = async () => {
  const blob = downloadBlob.mock.calls[0][0];
  const zip = await JSZip.loadAsync(await blob.arrayBuffer());
  return Object.keys(zip.files).filter((path) => !zip.files[path].dir).sort();
};

test("says what each choice carries, and sends only what is ticked, the threats' masks from the server", async () => {
  api.post.mockResolvedValue({ data: "<kml>threats</kml>" });
  const onClose = vi.fn();
  const notify = vi.fn();
  render(<ForeFlightPackDialog mission={MISSION} threatSets={SETS} notify={notify} onClose={onClose} />);
  expect(screen.getByText("1 route, 2 waypoints")).toBeInTheDocument();
  expect(screen.getByText("No local points")).toBeInTheDocument();
  expect(screen.getByRole("checkbox", { name: /Local points/ })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Download content pack" }));
  await waitFor(() => expect(onClose).toHaveBeenCalled());
  expect(api.post).toHaveBeenCalledWith("/threats-kmz", expect.objectContaining({ format: "kml" }), { responseType: "text" });
  expect(await filesOf()).toEqual([
    "OP DK/layers/OP DK LZs.kml",
    "OP DK/layers/OP DK Routes.kml",
    "OP DK/layers/OP DK Threats.kml",
    "OP DK/manifest.json",
    "OP DK/navdata/user_waypoints.csv",
  ]);
  expect(downloadBlob.mock.calls[0][1]).toBe("OP DK.zip");
  expect(window.localStorage.getItem("ezpz.foreflightPack.version.OP DK")).toBe("1");
});

test("a choice left out is remembered, and the threats then go nowhere", async () => {
  const { unmount } = render(<ForeFlightPackDialog mission={MISSION} threatSets={SETS} onClose={vi.fn()} />);
  fireEvent.click(screen.getByRole("checkbox", { name: /Threats/ }));
  unmount();
  const onClose = vi.fn();
  render(<ForeFlightPackDialog mission={MISSION} threatSets={SETS} onClose={onClose} />);
  expect(screen.getByRole("checkbox", { name: /Threats/ })).not.toBeChecked();
  fireEvent.click(screen.getByRole("button", { name: "Download content pack" }));
  await waitFor(() => expect(onClose).toHaveBeenCalled());
  expect(api.post).not.toHaveBeenCalled();
  expect(await filesOf()).not.toContain("OP DK/layers/OP DK Threats.kml");
});

test("a refusal from the server is said, and nothing is downloaded", async () => {
  api.post.mockRejectedValue(Object.assign(new Error("bad gateway"), { response: { status: 502, data: "" } }));
  const onClose = vi.fn();
  render(<ForeFlightPackDialog mission={MISSION} threatSets={SETS} onClose={onClose} />);
  fireEvent.click(screen.getByRole("button", { name: "Download content pack" }));
  expect(await screen.findByRole("alert")).toHaveTextContent("could not be made");
  expect(downloadBlob).not.toHaveBeenCalled();
  expect(onClose).not.toHaveBeenCalled();
});
