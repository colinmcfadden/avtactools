import { act, render, screen } from "@testing-library/react";
import React from "react";
import { listDocuments, randomId } from "./documentsApi";
import { saveFile } from "./savePdf";
import { useDocuments } from "./useDocuments";

vi.mock("./documentsApi", async (importOriginal) => ({
  ...(await importOriginal()),
  listDocuments: vi.fn(async () => []),
}));
vi.mock("./savePdf", async (importOriginal) => ({ ...(await importOriginal()), saveFile: vi.fn() }));
vi.mock("./DocumentViewer", () => ({ default: ({ title, detail }) => <div role="dialog" aria-label={`Document: ${title}`}>{detail}</div> }));

/*
 * The documents' state on the web (docs/DOCUMENTS.md §9.1): who may read, what a window says as its document changes, and Back.
 */

let docs;
const Harness = (props) => {
  docs = useDocuments(props);
  return docs.dialogs;
};
const target = (patch = {}) => ({ key: "pack:p-1:doc-1", title: "OPORD", detail: "3 pages · PDF", loadPdf: vi.fn(), loadText: vi.fn(), ...patch });

describe("documents on the web", () => {
  const originalMatch = window.matchMedia;
  afterEach(() => {
    window.matchMedia = originalMatch;
  });

  it("reads a pack's document for a member without the feature, and lets it go at sign-out", () => {
    const { rerender } = render(<Harness enabled={false} signedIn />);
    act(() => docs.open(target()));
    expect(screen.getByRole("dialog", { name: "Document: OPORD" })).toBeInTheDocument();
    rerender(<Harness enabled={false} signedIn={false} />);
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("follows a rename in the window's title without reading the document again", () => {
    render(<Harness enabled={false} signedIn />);
    act(() => docs.open(target()));
    const before = docs.viewing.n;
    act(() => docs.retitle("pack:p-1:doc-1", { title: "OPORD (CHANGE 1)", detail: "4 pages · PDF" }));
    expect(screen.getByRole("dialog", { name: "Document: OPORD (CHANGE 1)" })).toHaveTextContent("4 pages · PDF");
    expect(docs.viewing.n).toBe(before);
    act(() => docs.retitle("library:9", { title: "OTHER", detail: "" }));
    expect(screen.getByRole("dialog", { name: "Document: OPORD (CHANGE 1)" })).toBeInTheDocument();
  });

  it("on a small screen is a step of the history: Back closes it, and closing it takes the step off", () => {
    window.matchMedia = vi.fn(() => ({ matches: true, addEventListener() {}, removeEventListener() {} }));
    const back = vi.spyOn(window.history, "back").mockImplementation(() => {});
    try {
      render(<Harness enabled signedIn />);
      act(() => docs.open(target()));
      expect(window.history.state?.ezpzDocument).toEqual(expect.any(String));
      act(() => window.dispatchEvent(new PopStateEvent("popstate")));
      expect(screen.queryByRole("dialog")).toBeNull();
      expect(back).not.toHaveBeenCalled();

      act(() => docs.open(target()));
      act(() => docs.close());
      expect(back).toHaveBeenCalledTimes(1);
    } finally {
      back.mockRestore();
    }
  });

  it("offers a document's original only where it keeps one, and saves it under its own type", async () => {
    render(<Harness enabled signedIn />);
    expect(docs.originalFor({ pages: 2, source_type: "pdf", has_original: false }, "OPORD", vi.fn())).toBeNull();
    const bytes = new Uint8Array([80, 75]).buffer;
    const load = vi.fn(async () => bytes);
    const original = docs.originalFor({ source: { type: "xlsm" }, original: { sha256: "a".repeat(64), bytes: 2 } }, "SYNC MATRIX", load);
    expect(original.title).toBe("Download original (Excel)");
    await act(async () => original.download());
    expect(load).toHaveBeenCalledTimes(1);
    expect(saveFile).toHaveBeenCalledWith(bytes, "SYNC MATRIX", "xlsm", "application/octet-stream");
  });

  it("follows a Library document's original through a new version", async () => {
    const entry = (patch) => ({ id: 7, name: "OPORD", pages: 3, bytes: 900, revision: 1, ...patch });
    listDocuments.mockResolvedValue([entry({ source_type: "docx", has_original: true })]);
    render(<Harness enabled signedIn />);
    await act(async () => docs.refresh());
    act(() => docs.openLibrary(entry({ source_type: "docx", has_original: true })));
    expect(docs.viewing.original.title).toBe("Download original (Word)");
    const first = docs.viewing.original;
    await act(async () => docs.refresh());
    expect(docs.viewing.original).toBe(first);                      // the same original: nothing made anew

    // Its own PDF as the new version: no original to offer, where the old one would now be a 404.
    listDocuments.mockResolvedValue([entry({ source_type: "pdf", has_original: false, revision: 2 })]);
    await act(async () => docs.refresh());
    expect(docs.viewing.original).toBeNull();

    // A picture in its place: offered, and saved as a picture.
    listDocuments.mockResolvedValue([entry({ source_type: "jpeg", has_original: true, revision: 3 })]);
    await act(async () => docs.refresh());
    expect(docs.viewing.original.title).toBe("Download original (JPEG)");
    listDocuments.mockResolvedValue([]);
  });

  it("makes an upload's identity a UUID the server takes, even where crypto.randomUUID is missing", () => {
    const shape = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
    expect(randomId()).toMatch(shape);
    const original = crypto.randomUUID;
    Object.defineProperty(crypto, "randomUUID", { value: undefined, configurable: true });
    try {
      expect(randomId()).toMatch(shape);
      expect(randomId()).not.toBe(randomId());
    } finally {
      Object.defineProperty(crypto, "randomUUID", { value: original, configurable: true });
    }
  });
});
