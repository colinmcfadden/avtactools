import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import fs from "fs";
import path from "path";
import React from "react";
import { TextDecoder as NodeTextDecoder, TextEncoder as NodeTextEncoder } from "util";
import { ToastProvider } from "../ui/Toast";
import { detectImport, formatSize } from "./detectImport";
import ImportReviewDialog, { defaultDestination } from "./ImportReviewDialog";
import { movePointsToPack, useImports } from "./useImports";

// jsdom has neither TextDecoder nor Blob.arrayBuffer; the browser has both.
beforeAll(() => {
  if (typeof global.TextDecoder === "undefined") global.TextDecoder = NodeTextDecoder;
  if (typeof global.TextEncoder === "undefined") global.TextEncoder = NodeTextEncoder;
});

const FIXTURES = path.join(__dirname, "../../../../contracts/fixtures");

/** A File as the parsers use one, over bytes read from disk, under any name. */
const fakeFile = (bytes, name) => {
  // Copied into this window's own ArrayBuffer: JSZip checks `instanceof ArrayBuffer`, and Node's is
  // another realm's.
  const buffer = new Uint8Array(bytes).buffer;
  return {
    name,
    size: bytes.byteLength,
    arrayBuffer: async () => buffer,
    slice: (start, end) => ({ arrayBuffer: async () => buffer.slice(start, end) }),
  };
};
const fixture = (relative, name = path.basename(relative)) => fakeFile(fs.readFileSync(path.join(FIXTURES, relative)), name);

describe("working out what a file is", () => {
  it("reads local points, threats and a mission by their content, whatever they are called", async () => {
    const points = await detectImport(fixture("sqlite/local-points.lps", "mailed-attachment.bin"));
    expect(points).toMatchObject({ kind: "lps", summary: expect.stringMatching(/^\d[\d,]* points?$/) });

    const threats = await detectImport(fixture("sqlite/threats.ths", "threats-from-s2.db"));
    expect(threats).toMatchObject({ kind: "ths", summary: expect.stringMatching(/^\d+ threats?$/) });

    const mission = await detectImport(fixture("msnx/sketch-export.msnx", "GOAT SUCKER.zip"));
    expect(mission).toMatchObject({ kind: "msnx", summary: expect.stringMatching(/route.*·.*point/) });
  });

  it("refuses what it cannot import, and says why", async () => {
    const text = await detectImport(fakeFile(Buffer.from("hello, this is a memo"), "notes.docx"));
    expect(text).toMatchObject({ kind: null, error: "Not supported. Nothing will be imported from this file." });

    const overlay = await detectImport(fakeFile(Buffer.from("not really a tiff"), "KJZP_CHART.tif"));
    expect(overlay.kind).toBeNull();
    expect(overlay.error).toMatch(/named as a TIFF but is not one/);

    const empty = await detectImport(fixture("sqlite/threats-empty.ths"));
    expect(empty.kind).toBeNull();
    expect(empty.error).toMatch(/could not be read/);
  });

  it("writes sizes as people read them", () => {
    expect(formatSize(512)).toBe("512 B");
    expect(formatSize(82 * 1024)).toBe("82 KB");
    expect(formatSize(1.5 * 1024 * 1024)).toBe("1.5 MB");
  });
});

describe("telling route files and map overlays apart", () => {
  const encoded = (text) => new TextEncoder().encode(text);
  const textFile = (text, name) => fakeFile(encoded(text), name);
  const KML = '<kml xmlns="http://www.opengis.net/kml/2.2"><Document><name>obj peach</name><Placemark><Point><coordinates>-84,34</coordinates></Point></Placemark><NetworkLink/></Document></kml>';
  const GPX = '<gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1"><rte><name>ALPHA</name><rtept lat="34" lon="-84"><name>SP</name></rtept><rtept lat="34.1" lon="-84.1"><name>RP</name></rtept></rte></gpx>';
  const FPL = '<flight-plan xmlns="http://www8.garmin.com/xmlschemas/FlightPlan/v1"><waypoint-table><waypoint><identifier>SP</identifier><lat>34</lat><lon>-84</lon></waypoint><waypoint><identifier>RP</identifier><lat>34.1</lat><lon>-84.1</lon></waypoint></waypoint-table><route><route-name>ALPHA</route-name><route-point><waypoint-identifier>SP</waypoint-identifier></route-point><route-point><waypoint-identifier>RP</waypoint-identifier></route-point></route></flight-plan>';
  const zipOf = async (entries, name) => {
    const JSZip = (await import("jszip")).default;
    const zip = new JSZip();
    Object.entries(entries).forEach(([entry, content]) => zip.file(entry, content));
    return fakeFile(await zip.generateAsync({ type: "uint8array" }), name);
  };

  it("takes a zip holding a KML for an overlay, whatever it is called", async () => {
    const found = await detectImport(await zipOf({ "doc.kml": KML }, "overlay.zip"));
    expect(found).toMatchObject({ kind: "overlay", name: "OBJ PEACH", notes: ["1 network link"] });
  });

  it("takes an AMPS mission for a mission though it holds XML, and is called .kmz", async () => {
    const found = await detectImport(fixture("msnx/sketch-two-routes.msnx", "renamed.kmz"));
    expect(found.kind).toBe("msnx");
  });

  it("reads a zip that is neither as a mission, and says what is wrong", async () => {
    const found = await detectImport(await zipOf({ "a.txt": "hello" }, "a.kmz"));
    expect(found.kind).toBeNull();
    expect(found.error).toMatch(/could not be read/);
  });

  it("takes XML by its root element, whatever it is called", async () => {
    expect((await detectImport(textFile(KML, "a.xml"))).kind).toBe("overlay");
    expect((await detectImport(textFile(GPX, "a.xml"))).kind).toBe("routefile");
    expect((await detectImport(textFile(FPL, "a.txt"))).kind).toBe("routefile");
  });

  it("reads past an XML declaration and a comment to the root", async () => {
    expect((await detectImport(textFile(`<?xml version="1.0"?><!-- kml --> ${GPX}`, "a"))).kind).toBe("routefile");
  });

  it("takes a GPX of waypoints alone for local points", async () => {
    const found = await detectImport(textFile('<gpx version="1.1"><wpt lat="34" lon="-84"><name>HAWK</name></wpt></gpx>', "pts.gpx"));
    expect(found).toMatchObject({ kind: "lps", name: "PTS", count: 1 });
    expect(found.parsed.points[0].name).toBe("HAWK");
  });

  it("refuses a file named as one of these that is not", async () => {
    expect(await detectImport(textFile("just words", "a.gpx"))).toMatchObject({ kind: null, error: expect.stringMatching(/could not be read/) });
    expect(await detectImport(textFile("just words", "a.kml"))).toMatchObject({ kind: null, error: expect.stringMatching(/could not be read/) });
  });

  it("refuses a document type in any of them", async () => {
    const hostile = `<!DOCTYPE gpx [<!ENTITY a "a">]>${GPX}`;
    expect(await detectImport(textFile(hostile, "a.gpx"))).toMatchObject({ kind: null, error: expect.stringMatching(/document type/) });
  });

  it("says plainly that a picture with a world file is no layer yet", async () => {
    expect((await detectImport(textFile("x", "chart.pgw"))).error).toMatch(/world file is not supported yet/);
    // A file only named as a picture is nothing: a JPEG or a PNG is read by its content, as a document.
    expect((await detectImport(textFile("x", "chart.png"))).error).toMatch(/Not supported/);
  });

  it("saves an overlay to the Library where it can be, else keeps it for the session", () => {
    expect(defaultDestination("overlay", null, false, true)).toBe("library");
    expect(defaultDestination("overlay", null, false, false)).toBe("session");
  });
});

describe("the import review", () => {
  const pack = { name: "OP DK", memberCount: 4 };
  const items = (inPack) => [
    { file: { name: "NORTH_GA.LPS" }, kind: "lps", summary: "1,234 points", size: "82 KB", name: "NORTH GA POINTS", destination: defaultDestination("lps", inPack) },
    { file: { name: "THREATS.ths" }, kind: "ths", summary: "7 threats", size: "12 KB", destination: defaultDestination("ths", inPack) },
    { file: { name: "GOAT.msnx" }, kind: "msnx", summary: "2 routes · 91 points", size: "1.5 MB", destination: defaultDestination("msnx", inPack) },
    { file: { name: "notes.docx" }, kind: null, error: "Not supported. Nothing will be imported from this file." },
  ];

  it("sends points and threats to the open pack by default, never a mission", async () => {
    const onImport = vi.fn().mockResolvedValue();
    render(<ToastProvider><ImportReviewDialog items={items(pack)} pack={pack} onCancel={() => {}} onImport={onImport} /></ToastProvider>);

    expect(screen.getByText("Everyone in OP DK (4 members) will see these points.")).toBeInTheDocument();
    expect(screen.getByText("Everyone in OP DK (4 members) will see these threats and can change them.")).toBeInTheDocument();
    const threatsWhere = within(screen.getByRole("radiogroup", { name: "Where THREATS.ths goes" }));
    expect(threatsWhere.getByRole("radio", { name: "OP DK" })).toBeChecked();
    expect(threatsWhere.getByRole("radio", { name: "Session" })).not.toBeChecked();
    expect(threatsWhere.queryByRole("radio", { name: "Library" })).toBeNull();
    const missionWhere = within(screen.getByRole("radiogroup", { name: "Where GOAT.msnx goes" }));
    expect(missionWhere.getByRole("radio", { name: "Session" })).toBeChecked();
    expect(missionWhere.getByRole("radio", { name: "OP DK" })).toBeDisabled();
    expect(screen.getByText("2 to OP DK · 1 stays in this session")).toBeInTheDocument();

    // The unsupported file is left out, and can be taken off the list.
    fireEvent.click(screen.getByLabelText("Remove notes.docx from the list"));
    expect(screen.queryByText("notes.docx")).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: /Import 3 files/ }));
    await waitFor(() => expect(onImport).toHaveBeenCalledTimes(1));
    expect(onImport.mock.calls[0][0].map((item) => [item.kind, item.destination])).toEqual([
      ["lps", "pack"],
      ["ths", "pack"],
      ["msnx", "session"],
    ]);
  });

  it("offers threats the Library beside the pack for an account that saves them, and says where they will be", () => {
    render(<ToastProvider><ImportReviewDialog items={items(pack)} pack={pack} threatsSaved onCancel={() => {}} onImport={() => {}} /></ToastProvider>);
    const threatsWhere = within(screen.getByRole("radiogroup", { name: "Where THREATS.ths goes" }));
    fireEvent.click(threatsWhere.getByRole("radio", { name: "Library" }));
    expect(threatsWhere.getByRole("radio", { name: "Library" })).toBeChecked();
    expect(screen.getAllByText("Saved to your Library. Shown when you switch back to Library.").length).toBeGreaterThan(0);
  });

  it("outside a pack, offers the Library or this session", () => {
    render(<ToastProvider><ImportReviewDialog items={items(null)} pack={null} onCancel={() => {}} onImport={() => {}} /></ToastProvider>);
    expect(screen.queryByRole("radio", { name: "OP DK" })).toBeNull();
    const pointsWhere = within(screen.getByRole("radiogroup", { name: "Where NORTH_GA.LPS goes" }));
    expect(pointsWhere.getByRole("radio", { name: "Library" })).toBeChecked();
    expect(screen.getByText("Saved to your Library and shown on the map.")).toBeInTheDocument();
    fireEvent.click(screen.getAllByRole("radio", { name: "Session" })[0]);
    expect(screen.getByText("3 stay in this session")).toBeInTheDocument();
  });

  it("never offers the pack to someone who may only view it, and sends the points to the Library", () => {
    const viewing = { ...pack, role: "viewer", finished: false };
    expect(defaultDestination("lps", viewing)).toBe("library");
    render(<ToastProvider><ImportReviewDialog items={items(viewing)} pack={viewing} onCancel={() => {}} onImport={() => {}} /></ToastProvider>);
    const pointsWhere = within(screen.getByRole("radiogroup", { name: "Where NORTH_GA.LPS goes" }));
    expect(pointsWhere.getByRole("radio", { name: "OP DK" })).toBeDisabled();
    expect(pointsWhere.getByRole("radio", { name: "OP DK" })).toHaveAttribute("title", "You can only view this pack.");
    expect(pointsWhere.getByRole("radio", { name: "Library" })).toBeChecked();
  });

  it("in a pack, says that what goes to the Library or this session is shown back in the Library", () => {
    render(<ToastProvider><ImportReviewDialog items={items(pack)} pack={pack} onCancel={() => {}} onImport={() => {}} /></ToastProvider>);
    const pointsWhere = within(screen.getByRole("radiogroup", { name: "Where NORTH_GA.LPS goes" }));
    fireEvent.click(pointsWhere.getByRole("radio", { name: "Library" }));
    expect(screen.getByText("Saved to your Library. Shown when you switch back to Library.")).toBeInTheDocument();
    fireEvent.click(pointsWhere.getByRole("radio", { name: "Session" }));
    expect(screen.getByText("Kept until you close this tab. Shown when you switch back to Library.")).toBeInTheDocument();
    expect(screen.queryByText(/shown on the map/)).toBeNull();
  });
});

describe("importing into an open pack", () => {
  it("drops the session's copy of the points only once the pack has taken them", () => {
    const set = { id: "lps-1", name: "NORTH GA POINTS", points: [{ lat: 34, lon: -84 }] };
    const order = [];
    const removePointSet = vi.fn(() => order.push("remove"));
    movePointsToPack(set, { createItem: vi.fn(() => order.push("create") && "ps-1"), removePointSet });
    expect(order).toEqual(["create", "remove"]);

    const refusing = vi.fn(() => null);
    removePointSet.mockClear();
    expect(() => movePointsToPack(set, { createItem: refusing, removePointSet })).toThrow(/did not take them\. They stay in this session/);
    expect(refusing).toHaveBeenCalledWith("NORTH GA POINTS", set.points);
    expect(removePointSet).not.toHaveBeenCalled();
  });

  it("tells the app where each imported file went, leaving out the ones that failed", async () => {
    const onDone = vi.fn();
    const sets = { "NORTH_GA.LPS": { id: "lps-1", name: "NORTH GA" }, "SOUTH.LPS": { id: "lps-2", name: "SOUTH" } };
    const removePointSet = vi.fn();
    let imports;
    const Harness = () => {
      imports = useImports({
        pack: { name: "OP DK", memberCount: 4, role: "editor", finished: false },
        importers: { lps: async (file) => sets[file.name] },
        destinations: {
          library: { lps: async () => {} },
          pack: { lps: async (set) => movePointsToPack(set, { createItem: () => null, removePointSet }) },
        },
        onDone,
      });
      return imports.dialog;
    };
    render(<ToastProvider><Harness /></ToastProvider>);
    await act(() => imports.begin([fixture("sqlite/local-points.lps", "NORTH_GA.LPS"), fixture("sqlite/local-points.lps", "SOUTH.LPS")]));

    fireEvent.click(within(screen.getByRole("radiogroup", { name: "Where SOUTH.LPS goes" })).getByRole("radio", { name: "Library" }));
    fireEvent.click(screen.getByRole("button", { name: /Import 2 files/ }));
    await waitFor(() => expect(onDone).toHaveBeenCalledTimes(1));

    expect(onDone).toHaveBeenCalledWith(["lps"], [{ kind: "lps", destination: "library", fileName: "SOUTH.LPS" }]);
    expect(removePointSet).not.toHaveBeenCalled();
    expect(screen.getByText(/Not imported\. NORTH_GA\.LPS: the pack did not take them\. They stay in this session/)).toBeInTheDocument();
  });
});
