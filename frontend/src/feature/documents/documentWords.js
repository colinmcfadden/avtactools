/*
 * How a document is described in a list (docs/DOCUMENTS.md §9.1): its pages and what it was made from, from a Library summary
 * (`pages`, `source_type`) or a pack item's data (`pdf.pages`, `source.type`) alike; and the original it was made from, kept beside
 * its PDF for download (§16.3).
 */

// What each type is called: as a document's source, and as the file its original downloads as.
const NAMES = {
  doc: "Word", docx: "Word", docm: "Word",
  xls: "Excel", xlsx: "Excel", xlsm: "Excel",
  ppt: "PowerPoint", pptx: "PowerPoint", pptm: "PowerPoint",
  odt: "OpenDocument", ods: "OpenDocument", odp: "OpenDocument",
  rtf: "RTF", txt: "text", csv: "CSV",
  jpeg: "JPEG", png: "PNG",
};
const SOURCES = { pdf: "PDF", jpeg: "from a picture", png: "from a picture", ...Object.fromEntries(Object.entries(NAMES).filter(([type]) => type !== "jpeg" && type !== "png").map(([type, name]) => [type, `from ${name}`])) };

export const pageWords = (pages) => (Number.isFinite(pages) && pages > 0 ? `${pages.toLocaleString("en-US")} ${pages === 1 ? "page" : "pages"}` : null);

export const sourceWords = (type) => SOURCES[type] ?? null;

/** "14 pages · from Word" for a Library entry or a pack item's data; whatever of it is known. */
export const documentDetail = (document) => {
  const pages = document?.pages ?? document?.pdf?.pages;
  const type = document?.source_type ?? document?.source?.type;
  return [pageWords(pages), sourceWords(type)].filter(Boolean).join(" · ");
};

/** Whether a type is made into a PDF by the server's converter (LibreOffice in Gotenberg): all but a PDF and a picture. */
export const needsConversion = (type) => type !== "pdf" && type !== "jpeg" && type !== "png";

/**
 * Whether a document keeps the file it was made from (`has_original` of a Library summary, `original` of a pack item's data), and
 * so offers it for download beside the PDF.
 */
export const hasOriginal = (document) => Boolean(document?.has_original ?? document?.original?.sha256);

/** What the original of a document of `type` is offered as: "Download original (Word)". */
export const originalTitle = (type) => `Download original${NAMES[type] ? ` (${NAMES[type]})` : ""}`;

/** The extension an original of `type` is saved under. */
export const originalExtension = (type) => (type === "jpeg" ? "jpg" : NAMES[type] ? type : "bin");

/** A document's type, from a Library summary or a pack item's data. */
export const typeOf = (document) => document?.source_type ?? document?.source?.type;

/**
 * The file types offered for upload: PDFs and pictures always (the server lays a picture on a page itself), and everything its
 * converter reads only where the server converts (docs/DOCUMENTS.md §16.2).
 */
export const DOCUMENT_ACCEPT = ".pdf,application/pdf,.jpg,.jpeg,image/jpeg,.png,image/png";
export const OFFICE_ACCEPT =
  ".doc,.docx,.docm,.xls,.xlsx,.xlsm,.ppt,.pptx,.pptm,.odt,.ods,.odp,.rtf,.txt,.csv," +
  "application/msword,application/vnd.ms-excel,application/vnd.ms-powerpoint," +
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document," +
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet," +
  "application/vnd.openxmlformats-officedocument.presentationml.presentation," +
  "application/vnd.oasis.opendocument.text,application/vnd.oasis.opendocument.spreadsheet," +
  "application/vnd.oasis.opendocument.presentation,application/rtf,text/plain,text/csv";
export const acceptFor = (conversion) => (conversion ? `${DOCUMENT_ACCEPT},${OFFICE_ACCEPT}` : DOCUMENT_ACCEPT);
