/**
 * Hands a file's bytes to the browser to save, named for the document under `extension` (what a file system or a chat app trips over
 * made a space): a PDF, or the original it was made from (docs/DOCUMENTS.md §16.3).
 */
export const saveFile = (bytes, title, extension = "pdf", type = "application/pdf") => {
  // eslint-disable-next-line no-control-regex
  const safe = (title || "").replace(/[\u0000-\u001f\u007f\\/:*?"<>|]+/g, " ").replace(/\s+/g, " ").trim();
  const url = URL.createObjectURL(new Blob([bytes], { type }));
  const link = document.createElement("a");
  link.href = url;
  link.download = `${safe || "document"}.${extension}`;
  document.body.appendChild(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

/** Hands a PDF's bytes to the browser to save, named for the document. */
export const savePdf = (bytes, title) => saveFile(bytes, title);

export default savePdf;
