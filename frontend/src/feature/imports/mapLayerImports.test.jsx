import { fireEvent, render, screen, within } from "@testing-library/react";
import fs from "fs";
import path from "path";
import React from "react";
import { ToastProvider } from "../ui/Toast";
import { detectImport } from "./detectImport";
import ImportReviewDialog, { defaultDestination, settleDestination } from "./ImportReviewDialog";
import { importRules, mapLayerRules } from "./useImports";

/*
 * Map layers through the import review (docs/MAP_LAYERS.md §7): an MBTiles, a GeoTIFF and a georeferenced PDF are taken for map
 * layers, a PDF offers itself as a document or a map layer, and a layer goes to the Library or the open pack, never this session.
 */

const FIXTURES = path.join(__dirname, "../../../../contracts/fixtures");

const fileOf = (bytes, name, size = bytes.byteLength) => {
  const buffer = new Uint8Array(bytes).buffer;
  return { name, size, arrayBuffer: async () => buffer, slice: (start, end) => ({ arrayBuffer: async () => buffer.slice(start, end) }) };
};
const text = (value) => new TextEncoder().encode(value);
const sqlite = (schema) => {
  const head = new Uint8Array(100);
  head.set(text("SQLite format 3\u0000"));
  return new Uint8Array([...head, ...text(schema)]);
};

const on = { on: true, saved: true };
const docs = { on: true, saved: true, conversion: true };
const editing = { name: "OP DK", memberCount: 4, role: "editor", finished: false };

describe("what a map layer is taken for", () => {
  it("is an MBTiles where its schema names tiles, a GeoTIFF where it is a TIFF", async () => {
    const mbtiles = await detectImport(fileOf(sqlite("CREATE TABLE tiles (zoom_level integer, tile_column integer)"), "ellijay.mbtiles"));
    expect(mbtiles).toMatchObject({ kind: "maplayer", layerType: "mbtiles", name: "ELLIJAY" });
    const tiff = await detectImport(fileOf(new Uint8Array([0x49, 0x49, 0x2a, 0x00, 8, 0, 0, 0]), "Ellijay 1-50k.tif"));
    expect(tiff).toMatchObject({ kind: "maplayer", layerType: "geotiff", name: "ELLIJAY 1-50K" });
  });

  it("still reads an AMPS SQLite file as what it is", async () => {
    const lps = fs.readFileSync(path.join(FIXTURES, "sqlite/local-points.lps"));
    expect(await detectImport(fileOf(lps, "points.lps"))).toMatchObject({ kind: "lps" });
    // Named as an MBTiles, it is sent for the server to say what it is.
    expect(await detectImport(fileOf(lps, "points.mbtiles"))).toMatchObject({ kind: "maplayer", layerType: "mbtiles" });
  });

  it("is a PDF's to choose: a map layer first where it is georeferenced, else a document", async () => {
    const geo = await detectImport(fileOf(text("%PDF-1.7\n1 0 obj << /Type /Measure /Subtype /GEO /GPTS [ 34 -84 ] >>"), "ellijay.pdf"));
    expect(geo).toMatchObject({ kind: "maplayer", choices: ["document", "maplayer"], name: "ELLIJAY", layerType: "pdf", docType: "pdf" });
    const paper = await detectImport(fileOf(text("%PDF-1.7\n1 0 obj << /Type /Page >>"), "OPORD 24-03.pdf"));
    expect(paper).toMatchObject({ kind: "document", choices: ["document", "maplayer"], name: "OPORD 24-03" });
  });

  it("keeps a PDF's choices to what the account has", async () => {
    const geo = await detectImport(fileOf(text("%PDF-1.7\n/LGIDict"), "chart.pdf"));
    expect(importRules(geo, { documents: docs, mapLayers: on, pack: null })).toMatchObject({ kind: "maplayer", choices: ["document", "maplayer"] });
    expect(importRules(geo, { documents: docs, mapLayers: { on: false }, pack: null })).toMatchObject({ kind: "document", choices: ["document"], name: "chart" });
    expect(importRules(geo, { documents: { on: false }, mapLayers: on, pack: null })).toMatchObject({ kind: "maplayer", choices: ["maplayer"] });
    expect(importRules(geo, { documents: { on: false }, mapLayers: { on: false }, pack: null })).toMatchObject({ kind: null, error: /Not supported/ });
    // One upload identity whichever is chosen.
    const both = importRules(geo, { documents: docs, mapLayers: on, pack: null });
    expect(both.clientUuid).toEqual(expect.any(String));
  });
});

describe("where a map layer may go", () => {
  const layer = { kind: "maplayer", layerType: "geotiff", name: "MAP" };

  it("is not offered to an account without map layers", () => {
    expect(mapLayerRules(layer, { mapLayers: { on: false }, pack: null })).toMatchObject({ kind: null, error: /Not supported/ });
  });

  it("without cloud save goes only into a pack this person may change", () => {
    const off = { on: true, saved: false };
    expect(mapLayerRules(layer, { mapLayers: off, pack: null })).toMatchObject({ kind: null, error: /Open a Mission Pack/ });
    expect(mapLayerRules(layer, { mapLayers: off, pack: { ...editing, role: "viewer" } })).toMatchObject({ kind: null, error: /only view this pack/ });
    expect(mapLayerRules(layer, { mapLayers: off, pack: editing })).toMatchObject({ kind: "maplayer", clientUuid: expect.any(String) });
  });

  it("goes to the open pack where it can, else the Library, never this session", () => {
    expect(defaultDestination("maplayer", editing)).toBe("pack");
    expect(defaultDestination("maplayer", { ...editing, finished: true })).toBe("library");
    expect(defaultDestination("maplayer", null)).toBe("library");
    const meant = { ...layer, destination: "pack" };
    expect(settleDestination(meant, { pack: null, mapLayersSaved: true })).toMatchObject({ destination: "library" });
    expect(settleDestination(meant, { pack: null, mapLayersSaved: false })).toMatchObject({ kind: null, error: /map layer has nowhere to go/ });
  });
});

describe("a map layer in the review", () => {
  const item = (extra = {}) => ({
    file: { name: "ellijay.pdf" },
    kind: "maplayer",
    layerType: "pdf",
    docType: "pdf",
    choices: ["document", "maplayer"],
    summaries: { document: "PDF", maplayer: "Georeferenced PDF · made into map tiles on the server" },
    names: { document: "ellijay", maplayer: "ELLIJAY" },
    summary: "Georeferenced PDF · made into map tiles on the server",
    name: "ELLIJAY",
    clientUuid: "u-1",
    destination: "pack",
    size: "3.1 MB",
    ...extra,
  });

  it("offers a PDF as a map layer or a document, and the pack or the Library", () => {
    const onImport = vi.fn();
    render(
      <ToastProvider>
        <ImportReviewDialog items={[item()]} pack={editing} documentsSaved mapLayersSaved onCancel={() => {}} onImport={onImport} />
      </ToastProvider>,
    );
    const readAs = within(screen.getByRole("radiogroup", { name: "What ellijay.pdf is" }));
    expect(readAs.getByRole("radio", { name: "Map layer" })).toBeChecked();
    const where = within(screen.getByRole("radiogroup", { name: "Where ellijay.pdf goes" }));
    expect(where.getByRole("radio", { name: "OP DK" })).toBeChecked();
    expect(where.queryByRole("radio", { name: "Session" })).toBeNull();
    expect(screen.getByText(/Everyone in OP DK can draw it, from Layers\./)).toBeInTheDocument();
    expect(screen.getByRole("textbox", { name: "Name for the map layer in ellijay.pdf" })).toHaveValue("ELLIJAY");

    fireEvent.click(readAs.getByRole("radio", { name: "Document" }));
    expect(screen.getByRole("textbox", { name: "Name for the document in ellijay.pdf" })).toHaveValue("ellijay");
    fireEvent.click(screen.getByRole("radio", { name: "Map layer" }));
    fireEvent.click(screen.getByRole("radio", { name: "Library" }));
    fireEvent.click(screen.getByRole("button", { name: "Import 1 file" }));
    expect(onImport).toHaveBeenCalledWith([expect.objectContaining({ kind: "maplayer", destination: "library", name: "ELLIJAY", clientUuid: "u-1" })]);
  });

  it("outside a pack goes to the Library, said rather than offered", () => {
    render(
      <ToastProvider>
        <ImportReviewDialog items={[item({ choices: ["maplayer"], destination: "library" })]} pack={null} mapLayersSaved onCancel={() => {}} onImport={() => {}} />
      </ToastProvider>,
    );
    expect(screen.queryByRole("radiogroup")).toBeNull();
    expect(screen.getByText(/Kept in your Library and switched on in Layers once it is made\./)).toBeInTheDocument();
  });
});
