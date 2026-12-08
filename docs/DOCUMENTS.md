# Documents — plan

Status: **decided** (2026-11-22; the owner's answers are §13). D1 to D3 (the server, the web, Android) are built and D4 (iOS) is planned. **Two follow-ups are decided (the owner, 2026-12-02)**: D5, more formats with the original kept for download (§16), **its server and web built** (D5a, D5b: §16.8) and Android and iOS next, and D6, a Google Drive folder in a pack, as a link and then as files picked from Drive (§17), not built; the questions are §18 and the answers §19. The owner asked for a place to keep the OPORD and the other papers of a mission
beside its plan, to look through quickly while planning: a document is uploaded to a person's **Library** or into a **Mission Pack**,
where it sits in the Pack panel's **Items** beside the LZ/PZs, route sets and point sets. Word, Excel, PowerPoint and PDF are taken, and
every one is **shown as a PDF**, on the web, Android and later iOS. It is **not an editor**: a document is read, never changed, with a
basic search. **§13 holds the owner's answers** (2026-11-22): nothing more is asked or checked at upload than today (§3), only the PDF is
kept, the web shows it with pdf.js, and the server reads each page's text with pypdf for search. Where this plan and the code disagree once it is built, the code wins (AGENTS.md §16).

---

## 1. What it is

A document is **a PDF and the words on its pages**, kept by the server and read on every device:

- **Upload** a PDF, or a Word, Excel or PowerPoint file, which the server turns into a PDF (§4). What is kept is the PDF (§4.3).
- **Read** it: pages, zoom, *page n of N*, and **find in the document** (§8). Links in it are not followed and nothing in it runs.
- **Find it** by name in the Library and in a pack, as every item is found.
- **Keep it** in the Library (synced to every device of the person's, §6) or in a pack (shared with everyone in it, §7), and copy it
  between them as LZ/PZs are copied. A newer version of the paper replaces the old one under the same name (§5.4).
- **Share or save the PDF** out of the app, as the brief's PDF is (the share sheet, *Save to device*, a download on the web).

What it is not, on purpose: an editor, a converter people download Office files from, a place for imagery or overlays (those are the
Library's *Overlays*), or a store for anything but unclassified papers (§3).

---

## 2. The shape of it

```
 Upload (web, Android, iOS)                          Read (every client)
   │ PDF / DOCX / XLSX / PPTX (+ legacy .doc/.xls/.ppt)  ▲  the PDF, by the record or item it belongs to
   ▼                                                   │  the page text, for find in the document
 POST /api/documents  or  POST /api/packs/<uuid>/documents
   ├─ type read from the content, never the name alone
   ├─ Office → Gotenberg's LibreOffice route → PDF      (§4)
   ├─ the PDF checked: opens, no password, ≤ 500 pages (pypdf, §8.3)
   ├─ its text read page by page                         (§8)
   ├─ PDF and text written to the asset store by SHA-256 (§5)
   └─ a SavedDocument (Library) or a `document` pack item, whose JSON names the two files
```

The JSON a Library record and a pack item both hold is small; the bytes never go in the database:

```json
{
  "version": 1,
  "pdf":    { "sha256": "<64 hex>", "bytes": 913442, "pages": 14 },
  "text":   { "sha256": "<64 hex>", "chars": 48210 },
  "source": { "type": "docx", "name": "OPORD 24-03.docx", "bytes": 482113 },
  "added_at": "2026-11-22T15:04:05Z"
}
```

`text` is null for a PDF with no text in it (a scan). `source` says what was uploaded, so a row can say *from DOCX*; it names no stored
file: the original is not kept (§4.3). The record's or item's `name` is the document's title: the file's name
less its extension, as offered at upload, and changed by rename as any item's is.

---

## 3. Classification

AGENTS.md §2: **unclassified only, no CUI.** An OPORD, its annexes and a sync matrix are often marked CUI, and nothing hosting EZ/PZ
(Vercel, a home server, Supabase) is an authorised boundary, so a CUI document uploaded would be a spill. How far the app should go at
upload was the owner's call, from nothing, through a notice or a box ticked at every upload, to the server refusing a file whose own pages
are marked CUI or classified.

**Decided (the owner, 2026-11-22): nothing.** The upload asks for no acknowledgement and reads no markings; the rule stands as it does for
every other thing a person puts in EZ/PZ, and `docs/USER_GUIDE.md`'s section on documents says it. Should that change, the server already
reads each page's text (§8.2), so a check of banner lines (`CUI`, `FOUO`, `SECRET//…` alone on a page's first or last lines, or a CUI
designation block on the first page) is a small addition to the upload, with no change to any client but the words of its refusal.

### 3.1 Deleting one

A document deleted from a Library, or removed from a pack, is gone from there at once (a tombstone, its content blanked), and its files are
deleted once nothing else names them (§5.3): a copy someone made into a pack, or from a pack into their own Library, is theirs and keeps
them. Devices drop their kept copy when the deletion reaches them (§9.2). **Not in v1:** removing every copy everywhere at once (an
administrator's *purge*, for a document that should never have been uploaded), and the record of who uploaded which file that it would
work from. Both are a later step if the owner wants them; the store keeps files by hash, which makes finding every copy straightforward.

---

## 4. Conversion

### 4.1 Office files through Gotenberg's LibreOffice route

Gotenberg already prints the brief and the LZ survey pages (`backend/brief/gotenberg.py`, `GOTENBERG_URL`, AGENTS.md §9), and the same
image carries LibreOffice: `POST /forms/libreoffice/convert`, one file in, one PDF out. No new service. `gotenberg.convert_office(data,
kind)` beside `print_pdf`, sending:

- `singlePageSheets=true` for a spreadsheet, so a sync matrix is one page per sheet to zoom into, not forty pages cut at the print area;
- `exportNotes=false`, `exportHiddenSlides=false` (the defaults, sent anyway): speaker notes, comments and hidden slides are not in the PDF;
- `updateIndexes=true` (the default): a table of contents is brought up to date;
- no `password`: a file that needs one is answered 400 by Gotenberg, and refused here as *That file has a password: save it without one
  and upload it again.*

**What LibreOffice does with a hostile file** (Gotenberg 8.x's own documentation): macros never run (`.docm`, `.xlsm`, `.pptm` convert
without them); **from 8.34.0** linked content (a `file://` path, an external image or object) is dropped, never fetched; any fetch it still
makes goes through the filtering proxy, which **`--libreoffice-deny-private-ips=true`** keeps off the VM's own network. So the Gotenberg
the brief waits on is deployed at **one exact 8.x version, 8.34.0 or later** (the brief was tried with 8.21.1, and is tried again with it),
with these flags added to the brief's: `--libreoffice-deny-private-ips=true --libreoffice-max-queue-size=8
--libreoffice-restart-after=10`. LibreOffice converts one file at a time (a lock inside Gotenberg); a full queue answers 503, refused here as
*The converter is busy: try again in a minute.* Running Gotenberg on a Docker network with no route out at all is stronger still (the
owner's, at deploy).

**The API asks Gotenberg its version, and converts nothing below 8.34.0** (`brief/gotenberg.converts_office`, from its own `GET /version`,
kept ten minutes, a minute after no answer): `GOTENBERG_URL` alone is not enough, since the brief prints through older ones, and a
deployment that sets it for the brief while Gotenberg is still 8.21.1 would otherwise hand hostile Office files to a LibreOffice that
fetches what they link to. Below it (or with no answer, or no version in one) an Office file is refused as if there were no Gotenberg
(§4.4). What it makes is read only as far as a PDF may be (50 MB), never whole into memory first.

**What it looks like.** LibreOffice is not Word: a document laid out with fonts the image lacks reflows, and an elaborate PowerPoint can
shift. Whether the image's fonts cover Army templates (Calibri and Cambria need their metric-compatible Carlito and Caladea, Arial and Times
New Roman Liberation's) is checked with the unit's own files before launch (§14); the plan does not promise a page-perfect copy, and the
upload review says so. **A tracked change the file
shows is in the PDF**: accept or reject changes before uploading. The upload screen says both in one line.

### 4.2 A PDF is kept as sent

A PDF is not converted. It is checked (§8.3: it opens, needs no password, has at most 500 pages) and kept byte for byte, so what was signed
is what is shown. A PDF that only restricts printing or copying (an owner password, no user password) opens without one and is taken. Its
JavaScript, forms and attachments are never run or shown: every viewer here is static (§8.1).

### 4.3 The original is not kept

**Decided: the PDF only** (the owner, 2026-11-22). The original Office file is sent to Gotenberg and forgotten; the record names no copy
of it. Why:

- What is kept is exactly what is shown. A Word file's tracked changes and comments, an
  Excel file's hidden sheets, a PowerPoint's speaker notes are **not** in the PDF, and could hold what no reader of the PDF would ever see.
- It is the owner's "not an editor": the Word file lives where it is written; EZ/PZ holds the copy to read.
- Half the storage.

Keeping it would have added `source.sha256`, a *Download original* on each client, and the original's hidden content to every copy.

### 4.4 Where there is no Gotenberg

Without `GOTENBERG_URL` (a bare local run, Fly), or with a Gotenberg older than 8.34.0 (§4.1), **a PDF is still taken**; an Office file is
refused with 503 `conversion_unavailable`: *This server cannot turn Office files into PDFs. Save it as a PDF and upload that.*
`/api/config` says so ahead of time (`services.documentConversion`, a new optional boolean, from the same version check), so a client offers
*PDF* alone in its picker there and says why.

---

## 5. Storage

*With `STORAGE_BACKEND=s3` the asset store is the bucket (`documents/<sha>`), read through the VM's cache: `docs/STORAGE.md`. What follows
holds for either, but for where the bytes are.*

### 5.1 The asset store

The bytes go in an asset store by SHA-256, as an LZ survey keeps its photos (`survey/assets.py`: `AssetStore`, `LocalAssetStore`, each file
written whole and renamed into place, never changed). The class is reused with a root of its own, **`DOCUMENTS_DIR`**: a persistent mount,
one per deployment (`/data/documents/prod`, `/data/documents/staging`, since their databases are separate), unset meaning the system's temp
directory, lost on redeploy, with a warning at startup in production as `SURVEY_ASSETS_DIR` has. Two kinds of file, both by their own hash:
the PDF (`application/pdf`) and its text (`application/json`, §8.2). One PDF uploaded twice, or copied into three packs, is one file.

The database never holds the bytes (the `.msnx` is a `LargeBinary` column; documents can be fifty times larger and many).

### 5.2 Tables

- **`saved_document`** (`SyncMixin`, synced, §6): `user_id`, `name`, `doc_data` (the JSON of §2), and, for listing and for finding what
  names a file without reading JSON: `pdf_sha256`, `text_sha256`, `page_count`, `pdf_bytes`, `created_at`, `updated_at`.
- A pack's document is an ordinary `mission_pack_item` of kind `document` whose `data` is the JSON of §2 (§7).

`schema_sync` has nothing to add: the table is new, made by `create_all`.

### 5.3 When a file is deleted

A file is deleted once no **live** Library record or pack item names it: after a delete, a new version or an account's deletion
commits, each hash the old content named is looked for in `saved_document`'s two columns and in the live `document` items of every pack
(`kind = 'document' AND deleted_at IS NULL`: a small set), and deleted if nothing names it. A sweep ten minutes after startup and then every day (where `DOCUMENTS_DIR` is set: `documents.files.start_sweeping`) does the same
for every file older than an hour (an upload writes its files just before its row commits), so a crash between the two leaves nothing for
long. A tombstone blanks its content at once, as every saved record's does (`doc_data` to `{}`, the hash columns null, the name empty).

**A copy holds the files lock from reading what it copies to committing** (`files.held()`): a Library document copied into a pack, a pack's
copy updated from its original, a pack's document saved to a Library, a pack duplicated. The delete it races releases its files only after
its own commit and under the same lock, so it either finds the copy naming them or the copy finds the original gone; without the lock a
copy could commit naming a file already deleted (the D1 review proved it). A copy also checks the files are on disk. A new version, which
converts for minutes before it writes, reads its record or item again once it holds the lock and decides again by it: a document deleted
meanwhile stays deleted, one renamed meanwhile is a 409 for the revision sent, and two versions at once are two revisions, the later on
top. A rename and a delete of a Library document lock its row (`FOR UPDATE` in Postgres) as they read it.

### 5.4 Limits

| | Limit | Why |
|---|---|---|
| A file uploaded | 25 MB | An OPORD with annexes as a PDF is a few MB; a heavy PowerPoint 10–20 MB. Under Cloudflare's 100 MB body limit and the 180 s request |
| A PDF kept | 50 MB, 500 pages | A conversion can grow a file; reading the text of 500 pages with pypdf can take tens of seconds |
| Its text | 2,000,000 characters, and 60 s of reading (cut, with a note: `truncated`) | Find in the document is a few hundred KB for a real OPORD |
| A person's Library | 200 documents, 1 GB | Counted from `saved_document`; past it *Your Library is full: delete a document first* (413 `library_full`) |
| A pack | 100 documents, 1 GB | Counted from its live items (413 `pack_full`) |

All five are constants in one module, the owner's to change. **Two uploads are read at once** (`core.READING_AT_ONCE`; a PDF's streams
inflate as pypdf reads them, a few hundred MB for a hostile one, in the worker that also holds SAM); more wait their turn, and after a
minute are told *The server is busy reading other documents* (503 `converter_busy`). A zip's entries are counted from its end record before
anything else reads it (at most 20,000 entries and a 2 MB directory), since Python's reader makes an object for every entry first.
The Library's count and size are checked again under the files lock, so uploads side by side cannot pass the limit together.

### 5.5 A new version

A paper changes (an OPORD's change 1, a revised annex). **A new version** replaces a document's PDF and text under the same name and
identity: `POST /api/documents/<id>/version` in the Library, `POST /api/packs/<uuid>/items/<item>/version` in a pack (an `item.replace` the
server makes, as *Update from original* does, logged *Sam B. replaced "OPORD 24-03" with a new version*). It goes through every check of
an upload. A pack's copy of a Library document then reads *Original changed*, and *Update from original*
takes the new version, with nothing new to build: it is the pack machinery already there (`update_from_original`).

---

## 6. The Library

`SavedDocument` is a new saved-record kind, `document`, synced like the others (`sync_support._KINDS`), with the same four rules
(AGENTS.md §7): a tombstone, never a `DELETE`; every query filters `deleted_at IS NULL`; the cursor is the counter; additive for the web.

| Route | Does |
|---|---|
| `GET /api/documents` | The caller's, newest first: summaries (`id`, `name`, `pages`, `bytes`, `source_type`, `has_text`, times, `client_uuid`, `revision`) |
| `POST /api/documents` | Multipart: `file`, `name` (optional), `client_uuid` (optional; the same twice returns the first, as every create). A heavy request (§9.1). 201 with the summary |
| `GET /api/documents/<id>` | The summary and `data` (the JSON of §2) |
| `PUT /api/documents/<id>` | JSON `{name}`: a rename, with `If-Match` and `Idempotency-Key` as every saved record |
| `POST /api/documents/<id>/version` | Multipart as the create: a new version (§5.5), with `If-Match` |
| `DELETE /api/documents/<id>` | A tombstone; the files go once nothing names them (§5.3) |
| `GET /api/documents/<id>/pdf` | The PDF, `Content-Type: application/pdf`, `Content-Disposition: inline` (`?download=1`: an attachment), `Cache-Control: private, no-cache` with an `ETag` (a new version is a new file at the same address, so a kept copy is asked about with `If-None-Match` and a 304 costs nothing), range requests honoured (pdf.js reads a large file a part at a time), `X-Content-Type-Options: nosniff` and `Content-Security-Policy: sandbox`, so the PDF opened at its own address in a browser runs nothing |
| `GET /api/documents/<id>/text` | The page text (§8.2), with the same headers but `application/json` |
| `GET /api/sync/changes` | Gains `type: document`, `data` the JSON of §2 |

Every route needs the `documents` entitlement (§9.3), and a write also `cloud_save`, as the Library's other writes do. All are described in
`contracts/openapi.yaml` and recorded in `contracts/fixtures/network/responses.json` (`backend/tests/test_network_fixtures.py`), Gotenberg
stood in for as the terrain routes' model is.

**The API version.** The feed's `type` and a pack item's `kind` are enums in responses, and widening one is breaking (AGENTS.md §6), as
`threatset` was: **API 3.0.0**, `API_MAJORS_SERVED = (1, 2, 3)` (Android passes over a feed type it does not know, so the older majors stay
served), and each client lists 3 (`frontend/src/apiSupport.json`, `ezpz.apiMajors`) once it reads documents. An installed Android app from
before then refuses a pack's `document` item as malformed (`bad_kind`), as one from before B7 refuses a brief: its copy of the pack lacks
the document and skips its rename and removal. The owner may hold major 2's apps back once enough have updated.

**Changes are made online only, on every client.** The server makes the PDF, so an upload cannot be queued for later with any honesty
about what will be kept, and a document's name is the only thing a person changes. So a device never sends a document through the sync
engine's outbox: upload, rename, new version and delete are calls made while connected (each says *Needs a connection* when it is not), and
the feed brings their result to every device. **Reading works offline** once a document has been opened (§9.2). This keeps the sync engine's
conflict rules (a copy kept beside the server's) out of documents, where a "conflict copy" would be a second record naming the same file.

---

## 7. Mission packs

A `document` item kind (`pack_ops.ITEM_KINDS`, `packOps.js`), whose `data` is the JSON of §2, listed in the Pack panel's Items in a
*Documents* group after the point sets (and the threats), each row with its name, *14 pages · from DOCX*, who added it and when, and the
dot when it changed since the person looked.

**How one gets in.** Never by a client's `item.create`: the server makes it, so the JSON always names files the server checked.

| Route | Does |
|---|---|
| `POST /api/packs/<uuid>/documents` | Multipart, as `POST /api/documents`, plus `item` (the client's id for the new item, so a retry after a lost answer is the same item, as copy-in's is). An editor, the pack not finished. Logs `item.create` with the JSON: *Sam B. added the document "OPORD 24-03".* |
| `POST /api/packs/<uuid>/items` | Copy in from the Library, as today, with `source.kind: document`: the same files, no bytes copied, the source remembered |
| `POST …/items/<item>/version` | A new version (§5.5), an editor; `item.replace` |
| `POST …/items/<item>/update-from-original` | As today, for the member who copied it in |
| `POST …/items/<item>/library` | Save a copy to the caller's Library, as today: a new `SavedDocument` naming the same files (needs `documents` and `cloud_save`) |
| `GET …/items/<item>/pdf`, `…/text` | The files, to **any member, in any state of the pack**, finished included |

**What a client may send** in `POST …/ops` for a document: `item.rename` and `item.delete` only. A batch with an `item.create` of kind
`document`, or a `set`, `patch`, `upsert`, `insert` or `remove` on a document item, is refused whole (400 `invalid_op`, reason `bad_kind`),
a check in `apply_ops` as `_only_briefs` is. `pack_ops` itself only learns the kind, so the server's own `item.create` and `item.replace`
events apply on every client; `contracts/fixtures/packs/ops-document.json` (written by the web, as `ops-threatset.json` was) holds those.

**Who may do what** follows every other item: an editor or the owner adds, renames, replaces and removes; a viewer reads, downloads and
saves a copy to their Library; a finished pack is read only for everyone, but its documents still open, download and copy out. Removing a
document from a pack deletes the pack's item; the files go once nothing names them (another pack's copy, a Library record, keep them).
`item_counts` gains `document`. The history's sentences (`packSentences.js`, `contracts/fixtures/packs/describe.json`): added, renamed,
replaced with a new version, removed, copied from the Library.

`docs/MISSION_PACKS.md` §2's item table, §3's `item.create` line and §7 gain the kind in the same PR.

---

## 8. Viewing and search

### 8.1 The viewers

Every viewer is static: pages drawn, zoom, *page n of N*, find in the document. No link is followed, no form filled, no script run, no
attachment shown.

| | Viewer | Notes |
|---|---|---|
| Web | **pdf.js** (`pdfjs-dist`, Mozilla, Apache-2.0), one exact version (the owner's choice, 2026-11-22) | Loaded only when a document opens (a dynamic import, as Cesium stays out of the main bundle), its worker served from the site's own origin, XFA off and no scripting, annotation layer or links. pdf.js 6 has no eval path at all (CVE-2024-4367 ran script through a font's, behind the `isEvalSupported` option that version removed). **Its legacy build** (`legacy/build/pdf.mjs` and its worker): the modern one calls `Promise.try` and `Map.prototype.getOrInsertComputed` with no fallback, which a browser a year or two old lacks. Pages drawn on canvases as they scroll into sight, a few either side kept |
| Android | The platform's **`PdfRenderer`**, as the brief's review draws its PDF (`RendererBriefPdfs`) | No dependency. Pages drawn as bitmaps as they scroll into sight; pinch and double tap to zoom |
| iOS | **PDFKit**'s `PDFView` (`docs/IOS_PLAN.md` §1.5) | A full viewer; its own search is not used, so results match the others (§8.2) |

**The browser's own viewer** in an `<iframe>` was the alternative: no dependency and a good viewer on a desktop, but Chrome on Android
does not show a PDF inline at all (it downloads it), iOS Safari's is limited, and its look and its search are each browser's.

**Where it opens.** On the web, a window over the map that can be moved by its bar and resized (`react-draggable` is already a dependency),
so the OPORD stays open beside the plan; its size and place are remembered per browser. At 850 px and below it is the whole screen, Back
closing it. On Android a page over the frame (the map and panels stay composed under it, as the route's plan page and the 3D view keep
them), on a phone and a tablet alike for now. Pages stay white in every theme (they are paper); the chrome follows the theme, and the night
palette dims the page under a red-shifted veil, so a white page is never the brightest thing on a night screen (as the grid's QR code is
kept behind a button at night).

### 8.2 Search

Two kinds, both in v1:

- **By name**, in the Library's Documents tab and among a pack's items, as every item is found today.
- **Find in the document**: a box in the viewer; the pages it is found on listed with a few words round each hit (*p. 4 … LZ HAWK at
  grid …*), the count, and a tap goes to that page; ↑ ↓ step through.

**Decided source: the server reads each page's text once, at upload** (the owner, 2026-11-22), into a file of its own, `{version: 1, pages: ["…", "…"]}`,
kept by its hash beside the PDF and fetched with it, so every client searches **the same text the same way**, offline too. The matching
rule is one pure function, ported to each client and held to `contracts/fixtures/documents/search.json`: the query and the text each
folded (Unicode NFKD with combining marks taken out, lower case by the simple mapping, every run of white space one space), a hit counted
where the folded query occurs, the snippet 40 characters either side in code points. Highlighting the hit on the page needs where each
word is drawn, which only pdf.js and PDFKit give; v1 goes to the page, and drawing the highlight is a later step.

The alternative was each platform's own text: pdf.js's text layer, PDFKit's search, and on Android `PdfRenderer`'s text only from Android
15 (API 35), so no find in the document on most of the devices in use today, and three implementations to keep apart.

### 8.3 Reading a PDF on the server: pypdf

Checking a PDF (it opens, it needs no password, how many pages) and reading its text need a PDF library in the API: **pypdf** (BSD, pure
Python, no system packages), a new dependency the owner approved (2026-11-22). It is pinned, goes in
`backend/requirements.txt`, and on `backend.yaml`'s list if its tests import it (AGENTS.md §11). A file is read with a time limit and its
pages counted before their text, so a hostile PDF costs at most the limits of §5.4. PyMuPDF was weighed and left: AGPL. Gotenberg's
`/forms/pdfengines/metadata/read` gives a page count with no new dependency but no text.

---

## 9. Clients

### 9.1 The web (the reference)

- **The Library** gains a **Documents** tab (icon `file`): each row its name, *14 pages · from DOCX · Updated …*, *Open*, and under ⋯
  *Rename*, *New version…*, *Download PDF*, *Add to Mission Pack…*, *Delete* (asked first). *Upload document* in the tab's header.
- **The Import menu** gains *Document (PDF, Word, Excel, PowerPoint)*, and a document dropped on the map goes to the same review: where it
  goes (the Library, or the open pack for an editor), its name, and *Upload*, which waits with a `BusyButton`
  while the server converts. **A `.docx`, `.xlsx` or `.pptx` is a zip**, and the import's reader takes a zip for an AMPS mission unless it
  holds a KML (`feature/imports`): it must look for OOXML's parts (`[Content_Types].xml` with `word/`, `xl/` or `ppt/`) first, or a Word
  file is refused as a broken mission.
- **The Pack panel**'s Items gain the *Documents* group (§7), with *Upload document* for an editor and each row's *Open*, *Rename*, *New
  version…*, *Download PDF*, *Save to Library*, *Remove*.
- `useDocuments` owns the Library's list and the calls; `feature/documents/` holds the viewer (`DocumentViewer`), the upload review and the
  search rule (`documentSearch.js`). An upload is a heavy request (`requestPriority`: the method too, so listing is not).
- `apiSupport.json` lists 3.

### 9.2 Android

- **core-network**: the routes' DTOs, held to the recordings by `DtoFixtureTest`; the upload a multipart call with the heavy read
  timeout (190 s, since D1); **built in D3:** an upload is heavy by its method as well as its path (`PriorityPaths.isHeavy(url, method)`,
  the web's `UPLOADS`, both held to `contracts/fixtures/network/priority.json`), so background calls wait while it converts and listing
  the documents does not; the files read bounded (`Call.maxBytes`: 50 MB for a PDF, 9 MB for its text,
  2,000,000 characters of up to four bytes each).
- **core-sync**: `RecordKind.DOCUMENT`, pulled like any record, its document the JSON of §2; **never in the outbox** (§6): the Library's
  upload, rename, new version and delete call the API directly, hold the server's answer as the next pull would bring it
  (`SyncRepository.take`, an older answer changing nothing; `forget` for a delete) and then ask for a sync; `create`, `edit` and `delete`
  refuse the kind. **Amended in D3: database version 6**, an automatic migration that only forgets the sync cursor once (`ForgetCursor`,
  as version 5 did for threat sets): the plan said none was needed because no `document` entry exists before the server has the kind,
  but staging had the kind before Android did, and a build from before D3 passes over the feed's `document` entries and moves its
  cursor past them.
- **core-data**: `DocumentFiles`, the PDFs and texts kept on the device by their hash in `noBackupFilesDir/documents/`, each downloaded
  whole, **its SHA-256 checked against its name** before it is renamed into place, at most 500 MB, the longest unopened let go first;
  *Keep on this device* pins one past that (per account). Everything is cleared at sign-out (a document is the account's), and a document
  deleted is removed from the device when its tombstone arrives. A pack's documents are kept the same way, by hash, so a Library
  document and its pack copy are one file.
- **feature-documents** (new): the viewer page over `PdfRenderer` reading the kept file in place (one page drawn at a time behind a lock, as
  `RendererBriefPdfs` does, its `Error`s and an out-of-memory caught, §14; a page at most 4,096 pixels a side and 6 million in all), pinch
  and double-tap zoom, a night veil over the paper, the find box over the text, *Share PDF* (the share sheet, a read grant on a copy in
  `cache/exports/`, as the brief's), *Save to device* and *Keep on this device*. It follows its document as the web's does: a new version
  opens again, a rename retitles it, one deleted or removed (or whose pack is left) closes with why. Drawn by `MapHome` over the frame, last,
  as the 3D view is.
- **A pack's uploads and its copy to the Library** go through the server's routes (`PackDocuments`: upload with the item id `doc-<uuid>`
  kept for every try, new version, save to Library), never `LibraryPackKeeper`, since a client never writes a document's content.
- **The Library** gains its Documents tab; the **Pack panel** its *Documents* group; **Import** its *Document* entry (the system picker with
  `application/pdf` and the Office types); and a PDF or Office file **shared to the app** (SEND, SEND_MULTIPLE; not VIEW, which would offer
  EZ/PZ for every PDF on the phone) goes to the same review. `FileKinds` must tell OOXML from a mission as the web must.
- The search rule ported and held to `documents/search.json`; `PackOps` learns the kind, held to `ops-document.json`.

### 9.3 Entitlement

A new feature key, **`documents`** (*Documents*: *Upload PDFs and Office files to your Library and Mission Packs and read them as PDFs*),
in **`entitlements.DEFAULT_OFF`** until it launches: off for everyone but admins and the testers ticked for it. Every `/api/documents` route
and a pack's upload and new-version routes need it. **Reading a pack's documents needs only membership**: a pack is shared with people
whatever their features, and a member without the key would otherwise see items they cannot open (a client without `documents` still shows a
pack's documents and opens them). Launching is taking the key out of `DEFAULT_OFF`.

### 9.4 iOS

**Planned in `docs/IOS_PLAN.md` §1.5** (D4, 2026-11-30), its step **ID**, after mission packs (I8). In short:

- **The same rules as Android's.** `CoreSync` takes the kind from I2, the step that first writes it, so no iOS build needs the cursor
  forgotten as Android's version 6 does; changes online; the files kept by hash and checked; the Library's tab, the Pack panel's group, the
  one import review.
- **PDFKit's `PDFView`** for the viewer, with the shared search rule over the server's text: PDFKit's own search is not used. Drawing the
  hit from PDFKit's selection, which Android cannot, comes later.
- **On iPad, a window of its own**, so the OPORD sits beside the plan.
- **Upload** from the Files picker, a drop, and *Open in EZ/PZ* (document types at the *Alternate* rank, Android's SEND and never VIEW); a
  share extension later.
- **The PDF to ForeFlight**: to its Documents by the share sheet, or attached to a waypoint in the content pack. Crews carry their OPORD in
  ForeFlight on the iPad.

---

## 10. Owner steps (agents do not deploy)

- Deploy Gotenberg at one exact version ≥ 8.34.0 with the flags of §4.1 (and re-check the brief's print with it), or say to keep 8.21.1
  for the brief and run a second Gotenberg for documents.
- **With D5** (§16.8), try on the Gotenberg chosen, before staging takes uploads: that a `.txt` and a `.csv` holding HTML, or Flat
  OpenDocument XML, are printed as text and fetch nothing; that a `.csv` with `=WEBSERVICE("https://…")` or `=cmd|' /c calc'!A0`
  fetches and runs nothing while it converts; and that a `.docx` whose template is fetched from elsewhere converts without fetching
  it (the API keeps such a file as a PDF only, but LibreOffice still reads it). If any does, the text kinds go to LibreOffice as
  something it cannot read as anything else, or are refused, before production.
- Mount `/data/documents/prod` and `/data/documents/staging` and set `DOCUMENTS_DIR` on each API. Decide whether it is backed up off the
  VM: documents can be uploaded again by whoever has the paper, and a backup keeps a deleted one.
- `pip install -r requirements.txt` picks up pypdf.
- Tick `documents` for the testers; take it out of `DEFAULT_OFF` to launch.

---

## 11. Steps

Each as the other features were built: implemented, reviewed independently, fixed, committed with its tests and the build green, AGENTS.md
updated in the same commit, a PR to `develop`.

| Step | What | Depends on |
|---|---|---|
| **D0** | This plan, and the owner's answers (§13) | — |
| **D1 Server** | `saved_document`; `documents/` (the store's root, `convert` through Gotenberg, `pdf` checks and text with pypdf), `/api/documents` and its files, the feed's `document`, the pack routes and the `document` kind (`pack_ops`, `apply_ops`'s refusal, copy in and out, update from original, item files), deletion of files (§5.3) and the sweep, account deletion, `/api/config`'s `documentConversion`, the entitlement; on the web only `packOps.js`'s kind and the fixtures it writes (`ops-document.json`), since the server is held to them, and `packApi`'s calls for the pack's document routes (its test wants one for every pack route in the spec); OpenAPI 3.0.0 with recorded responses, and on Android only core-network's types for them (`DtoFixtureTest` decodes every recording strictly); tests (each limit, each refusal, a hostile PDF, idempotent upload, files deleted only when nothing names them) | D0 |
| **D2 Web** | The Library's tab, the upload review, Import and a drop, the OOXML sniff, the Pack panel's group, the viewer (pdf.js), find in the document (`documentSearch.js`, `documents/search.json`), `apiSupport.json`; USER_GUIDE. No sentences of the client's: the server writes a document's (an upload, a copy, a new version), and a rename's or removal's are the kinds' shared ones (`packSentences.js`), so `describe.json` has none to add | D1 |
| **D3 Android** | core-network, `RecordKind.DOCUMENT`, `DocumentFiles`, `feature-documents`, the Library tab, the Pack panel's group, Import and the share target, `FileKinds`, the ports held to the fixtures, `ezpz.apiMajors`; AGENTS.md §17, `docs/HANDOFF.md`. **Built** (`feat/documents-android`), with database version 6 and the upload's priority by method (§9.2); not yet run on a device | D1 (D2 for the fixtures it writes) |
| **D4 iOS** | The section of §9.4 in `docs/IOS_PLAN.md`. **Planned** (its §1.5, 2026-11-30); built as the iOS plan's step ID | the iOS plan on `develop` |
| launch | Take `documents` out of `DEFAULT_OFF` (the owner) | D2, D3 tried on a device |
| **D5** | More formats and the original kept (§16): D5a server, D5b web, D5c Android, then iOS's §1.5. **D5a and D5b built** (§16.8); D5c and iOS next | D1 to D3 |
| **D6** | A Google Drive folder in a pack (§17): A, the link, then B, files picked from Drive kept in step; server and web first, then Android, then iOS. **Decided** (§19), not built | D5 for B (its files are made PDFs as §16 makes them) |

---

## 12. Rules carried over

- Unclassified only, no CUI (§3); secrets stay on the server (Gotenberg is internal, with no public hostname); no new dependency without
  asking (pdf.js and pypdf were asked and approved, §13); agents do not deploy (§10).
- Auth-gated responses are `Cache-Control: private` (AGENTS.md §14).
- A file from someone else is hostile input: its type is read from its content, its size bounded before it is read whole, a PDF opened by
  a library with a time limit, and nothing in it run.
- Names are 1 to 100 characters, counted as code points, as every item's.
- The web is the reference: the search rule, the pack kind and the sentences change on the web first, through the fixtures.

---

## 13. The owner's decisions (2026-11-22)

1. **Classification at upload** (§3): **nothing** beyond the rule as it stands; no acknowledgement, no marking check.
2. **The original Office file** (§4.3): **the PDF only.**
3. **The web's viewer** (§8.1): **pdf.js** (`pdfjs-dist`, approved as a new dependency).
4. **Find in the document** (§8.2, §8.3): **the server reads each page's text at upload with pypdf** (approved as a new dependency).

Taken as defaults, for the owner to overturn: the limits of §5.4; changes online only (§6); pack roles as every item's (§7); the key
`documents`, off until launch, reading a pack's documents needing membership only (§9.3); *New version* in v1 (§5.5); no off-VM backup of
the store (§10); the viewer as a movable window on the desktop web (§8.1). Left for later: removing every copy at once (§3.1).

---

## 14. What cannot be verified in an agent session

How a real OPORD, sync matrix and briefing deck look once LibreOffice has converted them (try the unit's own templates with the deployed
Gotenberg before launch); pdf.js over the map in each browser, and on a phone's browser; `PdfRenderer` on a device with a large PDF, and its
memory; the share sheet and *Save to device*; TalkBack in the viewer; Gotenberg's private-IP refusal with a document that links to the VM's
own address.

---

## 15. Cost

Medium. The server is two tables, a module and a dozen routes on patterns already here (the asset store, Gotenberg, the saved-record sync,
pack copy-in); the pack kind is a kind like `threatset`, smaller since a document's content never changes by operations. The web's viewer is
the largest new piece (pdf.js adds about 1.5 MB, loaded only when a document opens). Android is a module and a cache on the brief's renderer.
Storage is the new running cost: at the limits, a busy account is 1 GB, so the VM's disk wants watching (the admin's Data tab shows each
volume's free space).

---

## 16. D5: more formats, the original kept (decided 2026-12-02)

The owner, after D1 to D3: *"Let's make sure I can open PowerPoint, Excel sheets, etc. in the documents area as well. They can be
converted to a PDF or use native Android/iOS/browser based tools for previewing. But I want to be able to at least view and download
popular formats."* The questions it asked are §18; the owner's answers, which take every proposal here, are §19. **The server and the web
are built** (D5a, D5b); what they do where it differs from the plan below is §16.8.

### 16.1 What works where today

- **A PDF** is taken on every server and read on every client.
- **Word, Excel and PowerPoint are taken only where `/api/config`'s `services.documentConversion` is true**, which needs a Gotenberg
  the API has asked its version of and found 8.34.0 or later (§4.1). No server has one yet (§10's first owner step: the brief's Gotenberg
  is not deployed either), so today staging and production refuse an Office file and every client offers *PDF* alone in its picker.
  **The first half of what the owner asked is that deploy, not code**: once it is up, Office files are taken, shown as PDFs and found
  in, on the web and Android, with nothing more built.
- Gotenberg's releases are now 9.x (9.11.1, 2026-12-01). The API's check takes any version from 8.34.0, so a 9.x passes it, but the
  brief and the survey pages were tried on 8.21.1 only: the flags of §4.1 and both prints are checked against the exact version chosen
  before it goes on the VM.
- **Downloading** gives the PDF. The original Office file is not kept (§4.3, the owner's decision of 2026-11-22), so there is nothing
  else to download.

### 16.2 Formats

What *popular formats* means is the owner's (§18, question 1). Proposed, each read from its content as `documents/core.kind_of` reads a
PDF or a `.docx` (§12: a file from someone else is hostile input):

| Format | Told by | Made into a PDF by | Needs Gotenberg |
|---|---|---|---|
| PDF | `%PDF-` in its first KB | kept as sent | no |
| Word, Excel, PowerPoint (`.docx` `.xlsx` `.pptx`, `.doc` `.xls` `.ppt`) | as today | LibreOffice | yes |
| The same with macros (`.docm` `.xlsm` `.pptm`; a legacy file with a `Macros`, `VBA` or `_VBA_PROJECT_CUR` storage) | as above, plus `vbaProject.bin` among an OOXML zip's parts | LibreOffice, which runs no macro (today such a file is already taken, as the type without them) | yes |
| OpenDocument (`.odt` `.ods` `.odp`) | a zip whose `mimetype` entry is `application/vnd.oasis.opendocument.text`, `.spreadsheet` or `.presentation` (read before a zip is taken for a mission, as Office's parts are) | LibreOffice, a spreadsheet one page a sheet | yes |
| Rich text (`.rtf`) | `{\rtf` at its start | LibreOffice | yes |
| Plain text and CSV (`.txt` `.csv`) | no other format's mark, at most 5 MB, and it decodes as UTF-8 (or UTF-16 with its byte order mark) with no NUL; a name ending `.csv` makes it a spreadsheet, anything else text | LibreOffice (CSV through Calc, one page a sheet) | yes |
| Images (JPEG, PNG) | their own marks, opened by Pillow with its size limit | **Pillow, on the API** (a dependency already): the survey's `prepare_photo` (turned upright, at most its long side, **no metadata**, so a phone's GPS position goes), laid on one page the image's shape | **no** |

**Left out, each a line of `kind_of` to add later**: HEIC, an iPhone camera's own format (Pillow reads it only with `pillow-heif`, a new
dependency; iOS turns a photo into JPEG before it uploads it, D4); TIFF, which is how a GeoTIFF overlay arrives, and the import still
says image overlays are not supported; Apple's Pages, Numbers and Keynote, Visio, Publisher, HTML, SVG and EPUB. Gotenberg's LibreOffice
route takes some 130 extensions (its source's `Extensions()`), but each is more of LibreOffice's import code open to a hostile file, for
a format crews rarely send; HTML and SVG would also fetch what they link to.

### 16.3 The original kept

**This reverses decision 2 of 2026-11-22** (§4.3, §13), so it is the owner's to make (§18, question 2). Proposed: keep it, and download
both.

- **What changes.** `original: {sha256, bytes}` in the JSON of §2 (an optional field; planned as `source.sha256`), columns
  `original_sha256` and `original_bytes` on `saved_document` (added by `schema_sync`, as the saved records' other columns were), counted with the PDF and the text wherever a file is released or swept
  (§5.3), and a route beside `…/pdf` in the Library and a pack: **`GET …/original`**, always an attachment, its type the format's media
  type, with the file routes' `private, no-cache`, `ETag`, `nosniff` and `sandbox`. A PDF's original is its PDF (one file, one hash: it has no `original`, and `has_original` is false).
  An image's original is the image as kept, without its metadata, not the bytes sent; the review says so.
- **What a download serves: both, named.** *Download PDF* and *Download original (Word)*, on every client. The viewer still shows the
  PDF, so search and the page count are the same everywhere; the original is for editing elsewhere and for the native previews of
  §16.4.
- **What the original carries that the PDF does not**, which is why decision 2 was made: tracked changes and comments, hidden sheets and
  slides, speaker notes, the author and revision history. The upload review says it in one line: *The file is kept as sent, with anything
  hidden in it; the PDF shows what prints.* The rule of §3 (unclassified only) is unchanged.
- **A file with macros keeps its PDF only.** Its original, downloaded and opened, would ask to run its macros on a crew's computer; the
  review says *Kept as a PDF only: this file has macros.* (Refusing it, so the person saves it as `.docx` first, is the stricter choice.)
- **Storage.** An Office document keeps up to 25 MB more than today. The Library's and a pack's 1 GB count every file a document keeps;
  the rest of §5.4 stands. A real OPORD's `.docx` is a few hundred KB; a briefing deck 10 to 25 MB, its PDF often smaller.
- **Documents uploaded before D5 have no original**: their JSON has no `original`, and every client offers the PDF alone for them.
  A new version adds one.

### 16.4 Native previews

Every client keeps showing the PDF. The kept original adds the platform's own look where there is one:

| | What | Notes |
|---|---|---|
| iOS | **QuickLook** (`QLPreviewController`, in the SDK): *Open original* in the viewer's menu | Word, Excel, PowerPoint, Apple's formats, images and text, offline, no dependency. A spreadsheet keeps its columns and sheet tabs, which the PDF's page a sheet does not |
| Android | ***Open in another app***: the original handed to an app the person has (Microsoft 365, Google's Docs, Sheets and Slides, WPS) with `ACTION_VIEW` on a `FileProvider` URI and a read grant for that one file, as *Share PDF* hands the PDF to the share sheet | The platform has no Office renderer. With no such app installed the system says so. The file leaves EZ/PZ for that app, as a share does |
| Web | The PDF, and *Download original*, which the browser hands to the person's own Office | Browsers have no Office viewer. **Microsoft's Office Online viewer and Google's Docs viewer are ruled out**: both render a file on their own servers from a public URL of it, so the file would go to a third party and need an address anyone can open, against §3 and the file routes' sign-in. A spreadsheet's grid drawn in the page (SheetJS, or a `.docx` renderer) is a new dependency and a partial renderer, and not proposed |

### 16.5 Where there is no converter

- **A (proposed): as today.** A format that needs LibreOffice is refused where there is none (503 `conversion_unavailable`), and each
  client offers only what the server takes: PDF, JPEG and PNG everywhere, the rest where `services.documentConversion` is true (the flag
  stays; the clients' lists grow with it).
- **B: keep the original anyway, with no PDF until a converter answers.** The document is listed, downloaded and previewed natively
  (QuickLook, Android's hand-off; the web downloads only), with no search, and the server converts it in the background once Gotenberg is
  there. It costs a JSON whose `pdf` may be null (breaking for every client, so a major of its own), a *not converted yet* state in every
  viewer and list, and a background converter with its retries, for a gap the deploy closes.

### 16.6 The API

`source.type` and the summaries' `source_type` are enums in responses (`contracts/openapi.yaml`), and widening one is breaking (AGENTS.md
§6): D5 is **API 5.0.0**, with majors 1 to 5 served (it was planned as 4.0.0, which the map layers took on `develop` meanwhile). Nothing a client already does breaks on a type it does not know: the web's and
Android's `sourceWords` say nothing for one. `original`, the summaries' `has_original`, `source.pdf_only` and the `…/original` routes are additive.

### 16.7 Steps

| Step | What |
|---|---|
| **D5a Server** | `kind_of` for the new formats and the macro mark; images through Pillow; the original kept, its column, its routes in the Library and a pack, its hash in the release and the sweep; the API at 5.0.0 with recorded responses; tests for each format's sniff and each hostile case (an ODF zip that is not one, a CSV that is binary, an image bomb, a macro file's original not kept) |
| **D5b Web** | `detectImport` for the new formats (ODF's `mimetype` before Office's parts and the mission's; JPEG and PNG out of the image-overlay refusal, TIFF left in it), the accept lists, the review's lines (hidden content, macros, no metadata), *Download original* in the viewer and every document's menu, the source words (*from OpenDocument*, *image*), `apiSupport.json` 5 |
| **D5c Android** | `FileKinds`, `DocumentPick`'s and the SEND filter's types (JPEG and PNG in the SEND filter put EZ/PZ in every photo's share sheet: §18, question 4), the original kept by hash when first asked for, *Open in another app* and *Save original to device*, the source words, `ezpz.apiMajors` 5 |
| **iOS** | `docs/IOS_PLAN.md` §1.5 gains QuickLook of the original, HEIC to JPEG on the device and the new formats in its document types |

### 16.8 As built (D5a, D5b)

What the server and the web do, where it is more exact than, or differs from, the plan above.

- **What is taken, by content** (`documents/core.kind_of`, the web's `detectImport` the same): `%PDF-` in the first KB; a zip, read by
  its central directory (its end record found first), is Office by its parts (`[Content_Types].xml` and Word's, Excel's or
  PowerPoint's main part, the macro-enabled type where a `vbaProject.bin` is among them) or OpenDocument by its `mimetype` entry (80
  bytes read, one of the three types; any other is refused, never taken for a mission); an OLE file is a legacy Office file by its
  name, its macro storages (`Macros`, `VBA`, `_VBA_PROJECT_CUR`, `_VBA_PROJECT`, read in UTF-16 as OLE names them) marking it, and an
  `EncryptedPackage` refused as before; `{\rtf`; JPEG's and PNG's marks. **Text is the one kind taken by its name** (`.txt`, `.csv`),
  once nothing else's mark is found, at most 5 MB (413 `file_too_large`), and only when it reads as text (`text_of`): UTF-8 with or
  without its byte order mark, UTF-16 with one, else Windows-1252, with no control character but tab, line feed, carriage return, form
  feed and DOS's end of file (400 `unreadable`). It goes to LibreOffice as UTF-8 with a byte order mark (so Calc and Writer read it
  whatever it was) and is kept as it was sent. Anything else is 415 `unsupported_type`: GIF, TIFF and HEIC included.
- **What keeps its PDF only** (`source.pdf_only`, and no `original`), a little more than §16.3 planned, from the independent
  review of D5:
  - `macros`: a macro-enabled OOXML file, or one whose relationships name a `vbaProject` part whatever it is called; an
    OpenDocument file with a `Basic/` or `Scripts/` library; a legacy file with a macro storage (its names matched in any case, as
    a compound file's are).
  - `objects`: an RTF holding `\object` or `\objdata`; an OOXML file with an ActiveX control, anything embedded but Office's
    own files and pictures (an OLE object, a package, a macro-enabled workbook), or a template, OLE object, frame or subdocument
    fetched from elsewhere when it opens (`TargetMode="External"`, the "Follina" pattern). A link to the web is no such thing.
    Relationships past 16 MB, or a part that cannot be read, cost the original too.
  - `legacy`: **every `.doc`, `.xls` and `.ppt`** (planned for `.ppt` alone). The server does not read their streams far enough to
    rule out what could run: an `.xls`'s Excel 4.0 macro sheets live in its workbook stream, a `.ppt`'s project in its
    presentation's, and a `.ppt` with a stream named as Word's reads as a `.doc`.
  - The upload review says why (*Kept as a PDF only: this file has macros.*).
  - **Not looked for**, and the owner's to weigh: DDE fields in a Word file or an RTF (Office asks before it runs one), and a CSV's
    formulas (`=cmd|…`, which Excel asks about too); what LibreOffice does with them while it converts is in §10's check of the
    Gotenberg deployed.
- **A picture** is turned upright, kept at most 4,000 px a side (`IMAGE_MAX_EDGE_PX`; the survey's photos stay at theirs) and
  re-encoded with nothing of the file's metadata (`survey/assets.prepare_photo`, its limits read when it is called), JPEG as JPEG and
  PNG as PNG. That is its original. Its PDF is written on the API, one page the picture's shape with its long side 11 in (a JPEG as
  it is, `DCTDecode`; a PNG flattened onto white, `FlateDecode`), so a picture needs no Gotenberg. A picture Pillow will not open
  whole is 400 `unreadable`, one past 50 megapixels (`IMAGE_MAX_PIXELS`: a 48-megapixel phone photo passes) 413
  `image_too_large`. A JPEG holding more than one picture (MPO, a phone's photo with its depth or gain map) is its first; 16-bit
  grey is brought to 8 bits before anything else. **Memory**: a JPEG is decoded reduced where that is still large enough, the
  picture is turned once it is small, and one picture is made at a time (`_picturing`): about half a GB at 49 megapixels, beside
  SAM's gigabyte in the one worker.
- **Gotenberg's routes**: a spreadsheet (`.xls`, `.xlsx`, `.xlsm`, `.ods`, `.csv`) is one page a sheet, as before; the macro-enabled,
  OpenDocument, RTF and text types are sent under their own extensions.
- **The JSON** of §2 gains `original: {sha256, bytes}` where one is kept and `source.pdf_only` where it is not; the summaries gain
  `has_original`. `GET …/original` (the Library's and a pack's) serves it as the PDF is served (`ETag`, ranges, `private, no-cache`,
  `nosniff`, `sandbox`), always `attachment` under the document's name and its type's extension (`.jpg` for a JPEG), its
  `Content-Type` the format's own; 404 `no_original` where only the PDF is kept. Recorded in `contracts/fixtures/network/responses.json`.
- **The room** (the Library's and a pack's 1 GB) counts a document's PDF and its original (`core.kept_bytes_of`) in an upload, a new
  version, a copy in or out and an update from the original; the 25 MB an upload and 50 MB a PDF are unchanged. The original's hash is
  named wherever the PDF's is (`files.hashes_held_by`, the release and the daily sweep; `saved_document.original_sha256` is indexed,
  added at startup on an existing table by `schema_sync.ensure_index`). A pack's new version asked again is the same only when its
  original is the one the item keeps, or, with none, its PDF is (`core.same_version`): the document's own PDF sent to take a
  `.docx`'s place is a new version, and lets the `.docx` go.
- **The web**: every document's menu (the Library's, the Pack panel's) and the viewer's download button offer *Download original
  (Word)* beside *Download PDF* where one is kept (`documentWords.hasOriginal`, `originalTitle`), the viewer following a new
  version's (`libraryOriginal`, a Library document; a pack's opens again); a row says *from OpenDocument*,
  *from CSV*, *from a picture*. The picker and the review offer PDFs, JPEGs and PNGs everywhere and the rest only where the server
  converts (`needsConversion`); a file named `.png` that is not one is no document, and a world file (`.pgw`, `.jgw`, `.tfw`) is
  still refused as a layer. `apiSupport.json` lists 1 to 5.

---

## 17. D6: a Google Drive folder in a pack (decided 2026-12-02)

The owner: *"Since we are already connected to Google with the sign in, in the documents area on Mission Packs, allow a Drive folder to
be selected so that everyone has view/edit/download access to Drive files, viewable inside EZ/PZ."* Nothing here is built. The owner chose A, then B (§19). Google's terms below were read from its own pages on 2026-12-02 (each page's own date in brackets); where Google says
nothing, this says so.

### 17.1 What the sign-in gives today, and what Drive asks

- **The Google sign-in is identity only.** The web's `@react-oauth/google` button and Android's Credential Manager hand the server an ID
  token, which `routes/auth.py` checks against `GOOGLE_CLIENT_ID(S)`. No access token, no scope beyond `openid`, `email` and `profile`, no
  refresh token: EZ/PZ cannot read anyone's Drive, and a person signed in with a password has no Google account in EZ/PZ at all.
- **Many members have no Google account.** A `.mil` address is not one (it can be made one at Google's *sign up without Gmail*, which is
  the member's organisation's to allow). So "everyone has access" cannot mean everyone signs in to Google.
- **Drive's scopes** ([Choose Drive API scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth), 2026-09-03):
  - **`drive.file`** is non-sensitive. It reaches only files the person picked in Google's Picker, or the app made. No verification
    is required (brand verification only to show EZ/PZ's name and logo on the consent screen).
  - **`drive.readonly`, `drive` and `drive.metadata.readonly`** are *restricted*. They read or change the person's whole Drive.
    - Allowed only for some kinds of app (backup and sync, productivity, reporting and security).
    - They need verification: a demo video, a justification, and the Limited Use rules.
    - They need **an annual security assessment by a Google-approved lab** (CASA). Google charges nothing; the lab sets the price, which could not be confirmed. Google's estimate is about 6 weeks.
    - **Exemption: an unverified app used by fewer than 100 people over the project's whole life**, each of whom clicks through Google's *Google hasn't verified this app* screen. The cap cannot be reset. A project in *Testing* status loses every grant after 7 days, refresh tokens included.
- **Picking a folder with `drive.file` does not reach what is in it.** Google's documentation does not say it does. Two tests published
  this autumn found that a folder picked under `drive.file` lists only files the app already had, and no subfolder
  ([calibre-cloud #156](https://github.com/shitikanth/calibre-cloud/issues/156), 2026-10-30;
  [Uppy #6385](https://github.com/transloadit/uppy/pull/6385), 2026-11-25). So the plan assumes it gives nothing: not the files already
  there, not files added later, not subfolders. A forum post of 2026-11-24 reports
  `drive.item` scopes in the Cloud Console for "specific folders… including their contents"; Google lists no such scope yet. If it
  becomes a published non-sensitive scope, it is the one this feature wants (17.4).
- **Editing happens in Google's own apps.** Google documents no way to embed its editors in another site (only *Publish to the web*,
  read only). EZ/PZ links to the file in Drive; whoever has access there edits it there.
- **Viewing inside EZ/PZ** is either:
  - Drive's own preview in a frame. That needs the file to be readable by "anyone with the link", or the viewer signed in to a Google account with access, in a browser that lets the frame have Google's cookies. Undocumented as an embed.
  - The file fetched through the API and shown as a document. Google's formats are exported to PDF by Google (`files.export`, at most 10 MB); every other file is downloaded as it is (`files.get?alt=media`), then made a PDF as §16 makes it.
- **On a phone** there is no native Picker: Android's `AuthorizationClient` (`play-services-auth`, on the app's classpath already at 21.1.1 through the
  Credential Manager sign-in; the Picker's trigger needs 21.6.0 or later, so it would be named directly at a newer version) opens it in the browser and hands back the files picked, under `drive.file` alone; iOS has the same browser
  flow and no Google document of its own. A server can be given offline access from Android (`requestOfflineAccess`), the web (the code
  flow `@react-oauth/google` already has, `useGoogleLogin({flow: 'auth-code'})`) and iOS (`ASWebAuthenticationSession` with Google's
  authorization URL, or GoogleSignIn-iOS, a dependency).

### 17.2 Four ways to do it

| | **A. A link** | **B. Picked files kept in step** | **C. The folder kept in step** | **D. The folder shared with members** |
|---|---|---|---|---|
| What a member gets | A *Drive folder* row in the pack; a tap opens it in Drive (a browser, or the Drive app) | Every file someone *added from Drive* is a document in the pack: read, found in and downloaded in EZ/PZ by every member, Google account or not, offline on Android; *Open in Drive* to edit | Every file in the folder (and its subfolders, to a depth) is a document in the pack, as B, and follows the folder: added, changed, renamed and removed in Drive, so here within minutes | Drive shares the folder with each member's address; each opens and edits it in Drive with their own Google account |
| Members without Google | Only if the folder is shared "anyone with the link" | Yes, through EZ/PZ | Yes, through EZ/PZ | **No** (Drive's sharing with people who have no Google account is Workspace's *visitor sharing*: an organisation's admin setting, a PIN, 7 days at a time, no phones, so not a personal Gmail Drive) |
| Edit | In Drive, if Drive lets them | In Drive, for whoever Drive lets; the change reaches EZ/PZ at the next look (17.3) | As B | In Drive |
| Scope | None | `drive.file` (non-sensitive) | `drive.readonly`, restricted: the unverified screen and at most 100 people ever connecting a Drive, or verification and the yearly assessment | `drive` (restricted), or `drive.file` on a folder EZ/PZ made; changes the owner's sharing in Drive from EZ/PZ |
| What EZ/PZ holds | A link | A refresh token per connected person that reaches only the files they picked; the files' PDFs | A refresh token that **reads the whole of that person's Drive**, not only the folder; the files' PDFs | A refresh token that changes the person's sharing |
| New dependency | None | Google's Picker script on the web (`apis.google.com/js/api.js`, loaded only when it opens); `cryptography` on the server, to keep the token encrypted as Google requires | `cryptography` | `cryptography` |
| Size | Days | Weeks | Weeks, plus verification | Weeks, plus verification |

**Proposed: A now, then B**, with C if the owner wants the folder followed and accepts what it costs.

- A is the folder itself, at no cost and no risk, for the members Drive already lets in.
- B gives every member, Google account or not, the files inside EZ/PZ under the one scope that needs no audit. The cost is that *new* files in the folder come in when someone adds them from Drive, not by themselves.
- C is exactly what was asked. But its token is a key to someone's whole Drive, kept on a home server, and it brings the audit or the 100-person cap.
- D leaves out the members without Google, who are most of them.

**A, as built.** A pack gains an optional `drive_folder` (`{url, name}`), set and cleared by an editor through the pack's own update (an
event, *Sam B. linked the Drive folder "OP DK"*), shown at the head of the Pack panel's *Documents* with *Open in Drive*. Only a link
to a Drive folder is taken (`https://drive.google.com/drive/folders/<id>`, with or without `/u/<n>/`), so a pack carries no other
address. It is a field a client does not know until it does (additive, no API major), and Android and iOS show it as a row that opens
the link.

### 17.3 How B and C would work

Most of it is the documents machinery already built:

- **Connecting a Drive.** A member with Google opens the pack's *Documents* and chooses *Add from Drive* (B) or *Link a Drive folder*
  (C). Google's consent screen asks once. The server exchanges the code for a refresh token with Google's token endpoint (`requests`,
  no client library) and keeps it encrypted (`cryptography`'s AES-GCM, under a key of its own, `DRIVE_TOKEN_KEY`). The web client's
  secret becomes a server secret, `GOOGLE_CLIENT_SECRET`. A person's token is theirs: one connection serves every pack they add from.
- **What is chosen.** In B the Picker's selection: files, several at once. In C a folder, chosen from a list the server reads of that
  person's folders, or its link pasted. The dialog says, before anything is fetched: *Everyone in OP DK will be able to read and download
  these files in EZ/PZ. Unclassified only (§3).*
- **Each file becomes a pack document the server made** (§7), with `source.drive`: `{file, name, mime, modified, link}`. Its PDF is
  made as §16 makes one: Google's formats exported to PDF by Google (at most 10 MB), Office and the rest through Gotenberg, PDFs and
  images as they are. A file Drive will not let be downloaded (`capabilities.canDownload` false) is listed with why and no PDF.
  The pack's limits of §5.4 stand: past 100 documents or 1 GB the rest are listed as left out.
- **Kept in step.** The server looks again every 15 minutes while anyone has the pack open, and at once on *Refresh from Drive*. Only a
  file whose `modifiedTime` moved is fetched again (in B, each picked file; in C, the folder's list too). A change is the server's
  `item.replace`, logged *Sam B.'s Drive: OPORD 24-03 changed*. A file from Drive is renamed and removed in Drive, not in EZ/PZ:
  *Rename* and *Remove* answer *It comes from Drive: change it there* (B can also *stop following* a file).
- **Ending it.**
  - **Unlinking** revokes the token at Google and forgets it. It can be done by whoever connected it, or by the pack's owner for the pack. The documents stay, as they were last fetched (§18, question 6).
  - **Whoever connected it leaves the pack or deletes their account**: the same.
  - **A member who leaves the pack** loses the documents at once, as every item. Drive's own sharing is untouched.
  - **The token stops working** (the person revoked EZ/PZ in their Google account, six months unused, Google's `invalid_grant`): the documents are frozen as they were and the person who connected is told to connect again.
- **Not in v1**: anything written back to Drive (an upload from EZ/PZ into the folder), Drive's comments, a shared drive's own
  permissions model, and the pack's Drive on Android and iOS beyond reading its documents (which they already do: they are documents).
  Connecting a Drive from a phone is a later step on each.

### 17.4 Google's own steps (the owner's)

- **For every option but A:**
  - In the Google Cloud project that holds the sign-in client: enable the Drive API (and the Picker API for B), and make an API key restricted to `ezpztac.app` (B's Picker).
  - Add the scopes to the consent screen.
  - Put the project **in production**, or every grant ends after 7 days.
  - Verify the brand: a homepage on a verified domain (Search Console) describing EZ/PZ, a privacy policy on the same domain saying what EZ/PZ does with Drive files, and the logo. Google says 2 to 3 business days.
- **For C, in addition:** either stay unverified (every person connecting a Drive sees Google's warning, and no more than 100 ever can), or apply for restricted-scope verification: a demo video, a justification, and the yearly assessment by a lab of Google's list, at the lab's price. Google estimates about 6 weeks.
- **Drive's API quota** is free at the Standard tier; Google begins billing its Scaled tier on 2027-04-01, which a pack's few files a
  quarter hour are far below.

---

## 18. Questions for the owner (D5 and D6)

1. **Which formats** (§16.2)? Proposed: Word, Excel and PowerPoint (with macros, kept as a PDF only), OpenDocument, RTF, TXT and CSV
   through LibreOffice, and JPEG and PNG through Pillow, which work without Gotenberg. HEIC would need `pillow-heif`.
2. **Keep the original** (§16.3), reversing decision 2 of 2026-11-22? Proposed: yes, with *Download PDF* and *Download original* on
   every client, a file with macros kept as a PDF only, and the Library's and a pack's 1 GB counting both.
3. **Where there is no converter** (§16.5): A, as today (deploying Gotenberg is what makes Office files work), or B, the original kept
   with no PDF until one answers. Proposed: A.
4. **Photos shared from another app on Android** (§16.7, D5c): JPEG and PNG in the share target put EZ/PZ in every photo's share sheet.
   Proposed: yes, since a photo of a whiteboard or a printed annex is the likely image document; the picker takes them either way.
5. **Drive** (§17.2): A (a link), B (picked files kept in step, `drive.file`), C (the folder kept in step, a restricted scope) or D (the
   folder shared with members). Proposed: A now, then B.
6. **When a Drive connection ends** (§17.3): its documents stay as last fetched (proposed), or go with it.
7. **New dependencies** (AGENTS.md §2): for B, C or D, `cryptography` on the server (to keep the Google token encrypted, as Google's
   policy requires); for B, Google's Picker script on the web, loaded only when it opens. A and D5 need none (Pillow, LibreOffice and
   `@react-oauth/google` are here already).

Taken as defaults, for the owner to overturn: a new API major for D5's new types (§16.6; 5.0.0 as built); a Drive file renamed and removed in Drive, not in
EZ/PZ; the 15-minute look while a pack is open; nothing written back to Drive in v1; connecting a Drive on the web first.

---

## 19. The owner's decisions (2026-12-02)

1. **Formats** (§16.2): **the proposed set**: Word, Excel and PowerPoint (with macros kept as a PDF only), OpenDocument, RTF, TXT and
   CSV through LibreOffice, and JPEG and PNG through Pillow with their metadata dropped. No HEIC.
2. **The original** (§16.3): **kept, with both downloads** on every client. This reverses decision 2 of 2026-11-22 (§13).
3. **Drive** (§17.2): **A now, then B**: the pack's link to its folder, then files picked from Drive kept in step under `drive.file`.
4. **New dependencies**: **`cryptography`** on the server and **Google's Picker script** on the web are approved, for B.

Not asked, taken as proposed, for the owner to overturn: no converter means today's refusal (§16.5, A); JPEG and PNG in Android's share
target (§16.7); a Drive connection's documents stay as last fetched when it ends (§17.3); and the defaults listed under §18.

Order: the server and the web first (D5a and D5b, then D6 A and B), then Android, then iOS in `docs/IOS_PLAN.md`.
