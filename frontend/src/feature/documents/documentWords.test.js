import { acceptFor, documentDetail, hasOriginal, needsConversion, originalExtension, originalTitle, sourceWords, typeOf } from "./documentWords";

describe("how a document is described", () => {
  it("says what it was made from, a picture as a picture", () => {
    expect(sourceWords("pdf")).toBe("PDF");
    expect(sourceWords("docm")).toBe("from Word");
    expect(sourceWords("ods")).toBe("from OpenDocument");
    expect(sourceWords("csv")).toBe("from CSV");
    expect(sourceWords("jpeg")).toBe("from a picture");
    expect(sourceWords("png")).toBe("from a picture");
    expect(sourceWords("gif")).toBeNull();
    expect(documentDetail({ pages: 1, source_type: "png" })).toBe("1 page · from a picture");
    expect(documentDetail({ pdf: { pages: 3 }, source: { type: "txt" } })).toBe("3 pages · from text");
  });

  it("sends only what is not a PDF or a picture to the converter", () => {
    for (const type of ["pdf", "jpeg", "png"]) expect(needsConversion(type)).toBe(false);
    for (const type of ["docx", "xlsm", "ppt", "odp", "rtf", "txt", "csv"]) expect(needsConversion(type)).toBe(true);
    expect(acceptFor(false)).not.toMatch(/\.docx/);
    expect(acceptFor(false)).toMatch(/\.png/);
    expect(acceptFor(true)).toMatch(/\.odt.*\.csv/);
  });

  it("knows a kept original from a Library summary or a pack item's data", () => {
    expect(hasOriginal({ has_original: true })).toBe(true);
    expect(hasOriginal({ has_original: false, original: { sha256: "a" } })).toBe(false);
    expect(hasOriginal({ original: { sha256: "a".repeat(64), bytes: 12 } })).toBe(true);
    expect(hasOriginal({ source: { type: "docm", pdf_only: "macros" } })).toBe(false);
    expect(hasOriginal(null)).toBe(false);
    expect(typeOf({ source_type: "xlsx" })).toBe("xlsx");
    expect(typeOf({ source: { type: "odt" } })).toBe("odt");
  });

  it("names the original and the file it is saved as", () => {
    expect(originalTitle("pptx")).toBe("Download original (PowerPoint)");
    expect(originalTitle("txt")).toBe("Download original (text)");
    expect(originalTitle("pdf")).toBe("Download original");
    expect(originalExtension("jpeg")).toBe("jpg");
    expect(originalExtension("xlsm")).toBe("xlsm");
    expect(originalExtension("pdf")).toBe("bin");
    expect(originalExtension(undefined)).toBe("bin");
  });
});
