import JSZip from "jszip";
import { setNameFromFile } from "../threats/threatSets";
import { parseLpsFile } from "../localPoints/parseLps";
import { MISSION_PATHS, parseMsnxFile } from "../msnxImport/parseMsnx";
import { parseRouteFile } from "../msnxImport/parseRouteFile";
import { leftOutWords, mainKmlIn, parseKmz } from "../overlays/parseKmz";
import { parseThsFile } from "../threats/parseThs";
import { decodeXml } from "../../utils/xmlFiles";
import { MAP_LAYER_MAX_BYTES, hasGeoMarks, isTiff, namesTiles } from "../mapLayers/mapLayers";

/*
 * What a file someone dropped or picked is, worked out from its content rather than its name (an AMPS
 * file mailed around often loses its extension, or gains ".zip"): a zip holding AMPS's mission parts
 * is a mission (.msnx) and one holding a KML is a map overlay (.kmz), a SQLite database is local
 * points (.LPS) or threats (.ths) depending on which tables it holds, and an XML file is what its root
 * element says: a KML, a GPX or a Garmin flight plan. The name only decides which to try first. Each
 * is read once here so the review can say what is in it, and what was read goes on to the import.
 *
 * A document (docs/DOCUMENTS.md §9.1, §16.2) is a PDF, a JPEG or a PNG, or a file the server's converter turns into a PDF: Word,
 * Excel and PowerPoint, OpenDocument, RTF, text and CSV. A .docx, .xlsx or .pptx, and an OpenDocument file, are zips too, so a zip is
 * asked for Office's parts and OpenDocument's `mimetype` before it is taken for a mission, as the server reads it (documents/core.py);
 * one holding a macro project is its macro-enabled type, kept as a PDF only. A legacy .doc, .xls or .ppt is an OLE file, told apart by
 * its name; a text or CSV file has no mark, so it is taken by its name once its start reads as text. Nothing of it is read here but
 * enough to say what it is: the server checks it.
 *
 * A map layer (docs/MAP_LAYERS.md §7) is an MBTiles (a SQLite file whose schema names `tiles`, read before the AMPS files are tried: a
 * reader of those would read a file of gigabytes whole), a GeoTIFF (any TIFF: the server says whether it is georeferenced) or a
 * georeferenced PDF. A PDF can be a document or a map layer, and the review offers both where the account has both: the layer is
 * chosen first where the PDF's bytes hold a mark of georeferencing (`/GPTS`, `/LGIDict`, `/Subtype /GEO`). Nothing more of it is read
 * here: the server makes the layer.
 */

// A world file, beside a picture: not one of the layers the server makes (a TIFF is read by its content, above). A JPEG or a PNG is
// read by its content too, as a document.
const IMAGE_OVERLAY_EXTENSIONS = new Set(["pgw", "jgw", "tfw"]);
const TEXT_EXTENSIONS = new Set(["txt", "csv"]);
/** The most a text or CSV document can be (the server's `TEXT_MAX_BYTES`). */
export const TEXT_MAX_BYTES = 5 * 1024 * 1024;
const OVERLAY_EXTENSIONS = new Set(["kmz", "kml"]);
const ROUTE_EXTENSIONS = new Set(["gpx", "fpl"]);

export const KIND_LABELS = {
  lps: "Local points",
  msnx: "Mission file",
  ths: "Threats",
  routefile: "Route file",
  overlay: "Map overlay",
  document: "Document",
  maplayer: "Map layer",
};

/** The most a document upload can be (the server's `MAX_UPLOAD_BYTES`). */
export const DOCUMENT_MAX_BYTES = 25 * 1024 * 1024;

const DOCUMENT_LABELS = {
  pdf: "PDF",
  docx: "Word document · turned into a PDF",
  doc: "Word document · turned into a PDF",
  docm: "Word document with macros · turned into a PDF",
  xlsx: "Excel workbook · turned into a PDF, a page a sheet",
  xls: "Excel workbook · turned into a PDF, a page a sheet",
  xlsm: "Excel workbook with macros · turned into a PDF, a page a sheet",
  pptx: "PowerPoint presentation · turned into a PDF",
  ppt: "PowerPoint presentation · turned into a PDF",
  pptm: "PowerPoint presentation with macros · turned into a PDF",
  odt: "OpenDocument text · turned into a PDF",
  ods: "OpenDocument spreadsheet · turned into a PDF, a page a sheet",
  odp: "OpenDocument presentation · turned into a PDF",
  rtf: "Rich text · turned into a PDF",
  txt: "Text · turned into a PDF",
  csv: "CSV · turned into a PDF, a page a sheet",
  jpeg: "JPEG picture · laid on a page",
  png: "PNG picture · laid on a page",
  office: "Office file · turned into a PDF",
};
const OLE_EXTENSIONS = new Set(["doc", "xls", "ppt"]);

export const formatSize = (bytes) => {
  if (!Number.isFinite(bytes)) return "";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
};

const plural = (n, one, many = `${one}s`) => `${n.toLocaleString("en-US")} ${n === 1 ? one : many}`;

const extensionOf = (name) => {
  const at = (name ?? "").lastIndexOf(".");
  return at < 0 ? "" : name.slice(at + 1).toLowerCase();
};

// Enough to find a PDF's header, which readers allow a little way in (as the server does: within the first 1 KB).
const head = async (file) => {
  const buffer = await file.slice(0, 1024).arrayBuffer();
  return new Uint8Array(buffer);
};

const isZip = (bytes) => bytes[0] === 0x50 && bytes[1] === 0x4b && bytes[2] === 0x03 && bytes[3] === 0x04;
const isSqlite = (bytes) => String.fromCharCode(...bytes.slice(0, 15)) === "SQLite format 3";
const OLE_MAGIC = [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1];
const isOle = (bytes) => OLE_MAGIC.every((byte, i) => bytes[i] === byte);
const isPdf = (bytes) => {
  for (let i = 0; i + 5 <= bytes.length; i += 1) {
    if (bytes[i] === 0x25 && bytes[i + 1] === 0x50 && bytes[i + 2] === 0x44 && bytes[i + 3] === 0x46 && bytes[i + 4] === 0x2d) return true;
  }
  return false;
};

/**
 * An Office zip's type from its parts (`[Content_Types].xml` and Word's, Excel's or PowerPoint's main part), or null. One holding a
 * macro project is its macro-enabled type, whatever it is called, as the server reads it.
 */
export const officeKindOf = (zip) => {
  if (!zip?.file("[Content_Types].xml")) return null;
  const macros = Object.keys(zip.files).some((name) => name.toLowerCase().endsWith("vbaproject.bin"));
  const kind = zip.file("word/document.xml") ? "docx" : zip.file("xl/workbook.xml") ? "xlsx" : zip.file("ppt/presentation.xml") ? "pptx" : null;
  return kind && macros ? `${kind.slice(0, -1)}m` : kind;
};

const ODF_TYPES = {
  "application/vnd.oasis.opendocument.text": "odt",
  "application/vnd.oasis.opendocument.spreadsheet": "ods",
  "application/vnd.oasis.opendocument.presentation": "odp",
};

/** An OpenDocument zip's type from its `mimetype` entry, or null. */
export const odfKindOf = async (zip) => {
  const entry = zip?.file("mimetype");
  if (!entry) return null;
  try {
    return ODF_TYPES[(await entry.async("string")).trim()] ?? null;
  } catch {
    return null;
  }
};

const isJpeg = (bytes) => bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
const PNG_MAGIC = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const isPng = (bytes) => PNG_MAGIC.every((byte, i) => bytes[i] === byte);
const isRtf = (bytes) => String.fromCharCode(...bytes.slice(0, 5)) === "{\\rtf";
// The start of a text file holds no control character but a tab, a line's end and a form feed (the server reads the whole file);
// UTF-16, with its mark, is all zero bytes between letters, and is left to the server.
const isUtf16 = (bytes) => (bytes[0] === 0xff && bytes[1] === 0xfe) || (bytes[0] === 0xfe && bytes[1] === 0xff);
const readsAsText = (bytes) => isUtf16(bytes) || bytes.every((byte) => byte >= 0x20 || byte === 0x09 || byte === 0x0a || byte === 0x0d || byte === 0x0c || byte === 0x1a) && !bytes.includes(0x7f);

const withoutExtension = (name, fallback = "DOCUMENT") => {
  const base = (name ?? "").replace(/^.*[\\/]/, "");
  const at = base.lastIndexOf(".");
  return (at > 0 ? base.slice(0, at) : base).trim().slice(0, 100) || fallback;
};

const LAYER_LABELS = {
  mbtiles: "MBTiles · its tiles copied, and the levels below made",
  geotiff: "GeoTIFF · made into map tiles on the server",
  pdf: "Georeferenced PDF · made into map tiles on the server",
};

const asMapLayer = (file, layerType) => {
  if (file.size > MAP_LAYER_MAX_BYTES) throw new Error("This file is larger than 2 GB, the most a map layer can be.");
  return { kind: "maplayer", layerType, summary: LAYER_LABELS[layerType], name: withoutExtension(file.name, "MAP LAYER").toUpperCase() };
};

// Enough of a PDF's start and end to find the marks of georeferencing, which writers put in its pages' dictionaries or near its end.
const PDF_LOOK = 2 * 1024 * 1024;
const pdfIsGeo = async (file) => {
  const start = new Uint8Array(await file.slice(0, PDF_LOOK).arrayBuffer());
  if (hasGeoMarks(start)) return true;
  if (file.size <= PDF_LOOK) return false;
  return hasGeoMarks(new Uint8Array(await file.slice(Math.max(PDF_LOOK, file.size - PDF_LOOK)).arrayBuffer()));
};

/**
 * A PDF, which can be read as a document or made into a map layer: `{ kind, docType: "pdf", layerType: "pdf", choices, summaries }`,
 * `kind` the one its bytes suggest. One over a document's 25 MB is a map layer only.
 */
const asPdf = async (file) => {
  const geo = await pdfIsGeo(file);
  const tooLarge = file.size > DOCUMENT_MAX_BYTES;
  if (file.size > MAP_LAYER_MAX_BYTES) throw new Error("This file is larger than 2 GB, the most a map layer can be.");
  const choices = tooLarge ? ["maplayer"] : ["document", "maplayer"];
  const kind = geo || tooLarge ? "maplayer" : "document";
  const summaries = { document: DOCUMENT_LABELS.pdf, maplayer: LAYER_LABELS.pdf };
  const names = { document: withoutExtension(file.name), maplayer: withoutExtension(file.name, "MAP LAYER").toUpperCase() };
  // Why it is no document, said if it cannot be a map layer either (an account without them).
  const refused = tooLarge ? "This file is larger than 25 MB, the most a document can be." : undefined;
  return { kind, docType: "pdf", layerType: "pdf", choices, summaries, names, refused, summary: summaries[kind], name: names[kind] };
};

// An MBTiles' schema, which sits on its first page: a page is at most 64 KB.
const isMbtiles = async (file, ext) => ext === "mbtiles" || namesTiles(new Uint8Array(await file.slice(0, 65536).arrayBuffer()));

const asDocument = (file, docType) => {
  if (file.size > DOCUMENT_MAX_BYTES) throw new Error("This file is larger than 25 MB, the most a document can be.");
  return { kind: "document", docType, summary: DOCUMENT_LABELS[docType], name: withoutExtension(file.name) };
};

const asMission = async (file) => {
  // The bytes, not the File: JSZip reads an ArrayBuffer the same way everywhere.
  const { routes } = await parseMsnxFile(await file.arrayBuffer());
  if (!routes?.length) throw new Error("This mission file has no routes.");
  const points = routes.reduce((sum, route) => sum + (route.points?.length ?? 0), 0);
  return { kind: "msnx", summary: `${plural(routes.length, "route")} · ${plural(points, "point")}`, name: file.name.replace(/\.msnx$/i, "") };
};

const asThreats = async (file) => {
  const threats = await parseThsFile(file);
  if (!threats?.length) throw new Error("No threats found in this file.");
  return { kind: "ths", summary: plural(threats.length, "threat"), count: threats.length, name: setNameFromFile(file.name) };
};

const asPoints = async (file) => {
  const { name, points } = await parseLpsFile(file);
  if (!points?.length) throw new Error("No points found in this file.");
  return { kind: "lps", summary: plural(points.length, "point"), count: points.length, name: (name || file.name.replace(/\.lps$/i, "")).toUpperCase() };
};

const asOverlay = async (file) => {
  const doc = await parseKmz(file);
  return { kind: "overlay", summary: doc.summary, name: doc.name.toUpperCase(), parsed: doc, notes: leftOutWords(doc.leftOut) };
};

const asRouteFile = async (file) => {
  const parsed = await parseRouteFile(file);
  // A GPX with nothing but waypoints is a set of local points.
  if (parsed.routes.length === 0) {
    const set = { name: file.name.replace(/\.(gpx|xml)$/i, ""), points: parsed.points };
    return { kind: "lps", summary: parsed.summary, count: parsed.points.length, name: set.name.toUpperCase(), parsed: set };
  }
  return { kind: "routefile", summary: parsed.summary, name: parsed.name, parsed };
};

// A zip is told apart by what it holds: an .msnx also holds XML, and may be called anything.
const asZip = async (file) => {
  let zip = null;
  try {
    zip = await JSZip.loadAsync(await file.arrayBuffer());
  } catch {
    // The mission reader says it in its own words below.
  }
  // A Word, Excel, PowerPoint or OpenDocument file first: otherwise it would be refused as a broken mission.
  const office = officeKindOf(zip) ?? (await odfKindOf(zip));
  if (office) return asDocument(file, office);
  if (zip && !zip.file(MISSION_PATHS.points) && mainKmlIn(zip)) return asOverlay(file);
  return asMission(file);
};

/** The name of an XML file's root element, from its first few KB, or null if it does not look like XML. */
const rootElementOf = async (file) => {
  const bytes = new Uint8Array(await file.slice(0, 4096).arrayBuffer());
  const text = decodeXml(bytes).replace(/<\?[\s\S]*?\?>/g, "").replace(/<!--[\s\S]*?-->/g, "");
  const match = /^\s*<\s*(?:[A-Za-z_][\w.-]*:)?([A-Za-z_][\w.-]*)/.exec(text);
  return match ? match[1] : null;
};

/**
 * { kind: "lps" | "msnx" | "ths" | "routefile" | "overlay" | "document" | "maplayer" | null, label, summary, name, error, parsed?,
 * docType?, layerType? }
 * for one file. `kind` null means nothing will be imported from it, and `error` says why in words.
 * `parsed` is what was read, where the import can use it rather than read the file again; `docType` is a document's type (the
 * server's, documents/core.py `KINDS`, or office for a legacy file its name does not settle).
 */
export const detectImport = async (file) => {
  const ext = extensionOf(file.name);
  const base = { file, size: formatSize(file.size) };
  let bytes;
  try {
    bytes = await head(file);
  } catch {
    return { ...base, kind: null, error: "This file could not be read." };
  }
  try {
    if (isOle(bytes)) return { ...base, ...asDocument(file, OLE_EXTENSIONS.has(ext) ? ext : "office") };
    if (isZip(bytes)) return { ...base, ...(await asZip(file)) };
    if (isTiff(bytes)) return { ...base, ...asMapLayer(file, "geotiff") };
    if (isJpeg(bytes)) return { ...base, ...asDocument(file, "jpeg") };
    if (isPng(bytes)) return { ...base, ...asDocument(file, "png") };
    if (isRtf(bytes)) return { ...base, ...asDocument(file, "rtf") };
    if (isSqlite(bytes) && (await isMbtiles(file, ext))) return { ...base, ...asMapLayer(file, "mbtiles") };
    if (isSqlite(bytes)) {
      const order = ext === "ths" ? [asThreats, asPoints] : [asPoints, asThreats];
      try {
        return { ...base, ...(await order[0](file)) };
      } catch (first) {
        try {
          return { ...base, ...(await order[1](file)) };
        } catch {
          throw first;
        }
      }
    }
    // After the formats whose mark is at the very start: a PDF's may be a little way in.
    if (isPdf(bytes)) return { ...base, ...(await asPdf(file)) };
    const root = await rootElementOf(file);
    if (root === "kml") return { ...base, ...(await asOverlay(file)) };
    if (root === "gpx" || root === "flight-plan") return { ...base, ...(await asRouteFile(file)) };
    // Named as one but not one: the reader for what it claims to be says what is wrong with it.
    if (OVERLAY_EXTENSIONS.has(ext)) return { ...base, ...(await asOverlay(file)) };
    if (ROUTE_EXTENSIONS.has(ext)) return { ...base, ...(await asRouteFile(file)) };
    if (TEXT_EXTENSIONS.has(ext)) {
      if (!readsAsText(bytes)) return { ...base, kind: null, error: "This file is named as text but is not text. Nothing will be imported from it." };
      if (file.size > TEXT_MAX_BYTES) throw new Error("This file is larger than 5 MB, the most a text or CSV document can be.");
      return { ...base, ...asDocument(file, ext) };
    }
  } catch (err) {
    // Some readers already say so in a whole sentence.
    return { ...base, kind: null, error: /^This file /.test(err.message) ? err.message : `This file could not be read: ${err.message}` };
  }
  if (ext === "tif" || ext === "tiff") {
    return { ...base, kind: null, error: "This file is named as a TIFF but is not one. Nothing will be imported from it." };
  }
  if (IMAGE_OVERLAY_EXTENSIONS.has(ext)) {
    return { ...base, kind: null, error: "A world file is not supported yet: import its picture as a GeoTIFF, an MBTiles or a georeferenced PDF." };
  }
  return { ...base, kind: null, error: "Not supported. Nothing will be imported from this file." };
};
