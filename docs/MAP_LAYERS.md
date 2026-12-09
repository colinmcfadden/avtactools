# Imported map layers: MBTiles, GeoTIFF and georeferenced PDF

The owner's request (2026-12-06, after the flight company's first tactical mission planned in EZ/PZ):

> I'd like to add the ability to import mbtiles, geo referenced pdfs, and geotiff layers that would show in the layers/maps
> selector.

This is the plan, the owner's answers to its questions, and what was built. AGENTS.md §4 (*Map layers*, *Imported map layers*)
holds the short form.

## 0. Where it stands

| Step | What | State |
|---|---|---|
| M1 | The server: chunked uploads, conversion in a process of its own, the store, signed tile links, the Library's routes, the sync feed's `maplayer` | built |
| M2 | Mission packs: the item kind `maplayer` (API 4.0.0), uploads into a pack, copies in and out, the pack's limits | built |
| M3 | The web: the import review, the Layers control's *Imported layers*, the map, the Library's *Map layers* tab, the Pack panel | built |
| M4 | Android: the layers listed and drawn from the same signed links (MapLibre raster sources) | later (the owner's answer 8) |
| S | In a bucket: a PMTiles beside each MBTiles, read by range from a signed link, and uploads straight to the bucket (`docs/STORAGE.md`) | built, server and web; the bucket is the owner's to turn on |

## 1. What already existed

- **KMZ and KML overlays** (`SavedOverlay`, `/api/overlays`, `feature/overlays/`): the file kept as it came and read in the browser,
  web only, 32 MB, no sync, never in a pack.
- **Base maps and the Layers control** (`feature/mapStyles/`): four base maps, the MGRS grid's and the route doghouses' switches,
  and a switch for each KMZ overlay open.
- **VFR charts**: the API serves tiles from an MBTiles file it built (`charts/serve.py`), public and cached by Cloudflare.
- **The mission overlay** writes MBTiles and GeoTIFFs (`overlay_image.py`), and makes them in the background with a download link of
  its own (`overlay_jobs.py`).
- **Documents** keep their files by SHA-256 in a store under a persistent mount, named by Library records and pack items and deleted
  once nothing names them (`documents/files.py`), and set the pattern for a file the server makes and a client only renames or
  removes, in the Library (synced) and in a pack (an item kind) alike.

## 2. What was checked first

- **rasterio's GDAL cannot read a PDF.** rasterio 1.4.4 bundles GDAL 3.10.3 with the PDF driver registered, but built with no PDF
  backend (no Poppler, PDFium or PoDoFo in `rasterio.libs/` of the manylinux wheel the image installs, nor the macOS wheel): it writes a
  geospatial PDF and refuses to open one ("not recognized as being in a supported file format"). Checked 2026-12-06 by writing a
  GeoPDF with GDAL and opening it again.
- **pypdfium2** 5.15.2 is a 4 MB manylinux wheel of PDFium (Chrome's PDF engine), BSD-3-Clause and Apache-2.0. It renders; the
  georeferencing is read with pypdf, already a dependency.
- **GTiff, MBTiles, PNG, JPEG and WebP** are all in rasterio's GDAL and Pillow.

## 3. The owner's answers (2026-12-06)

| # | Question | Answer |
|---|---|---|
| 1 | **Storage**: how much a person may keep | **2 GB a file, 5 GB and 50 layers a person.** Uploads in 32 MB pieces (Cloudflare caps a request at 100 MB); an upload that would leave less than 20 GB free on the store's disk is refused. One folder per deployment under a persistent mount. |
| 2 | **Georeferenced PDFs**: how a page becomes a picture | **pypdfium2 on the server** (the new dependency, approved). The server reads the georeferencing and renders the page in a restricted process. |
| 3 | **Placement**: base map or overlay | **An overlay with opacity**, over whichever base map is chosen, under the KMZ overlays, the MGRS grid and everything planned. A switch and an opacity slider for each in the Layers control; outside its area the base map shows. |
| 4 | **Reach**: beyond the Layers control | **The Library** (a *Map layers* tab: rename, delete, zoom to, download the server's MBTiles, which ForeFlight imports) **and Mission packs**. Not the mission overlay export (the MBTiles download stands in). |
| 5 | **Packs**: how a pack holds a layer | **An item kind, `maplayer`**, as documents work: the server makes the item, a member renames or removes it. A widened enum, so **API 4.0.0**, majors 1 to 3 still served. |
| 6 | **Serving behind sign-in** | **Signed tile links**: a server-signed token in the tile's path, good for 6 to 12 hours and renewed by the app. Not a cookie (Safari keeps none for an API on another site, AGENTS.md §15). |
| 7 | **Processing and hostile input** | **Convert at upload, keep only ours**: in a process of its own with memory and time limits, a GeoTIFF or a PDF is warped and tiled into an MBTiles of our own, and an MBTiles is copied tile by tile into a clean one. The uploaded file is not kept. |
| 8 | **Android** | **Later, web first.** |

Decided here, the owner's to overturn: the feature is **`map_layers`, in `DEFAULT_OFF`** (admins and the testers an admin ticks, as
documents and place search were), and a Library write needs `cloud_save` too, as every saved record does.

## 4. The formats

| Format | Read as | Refused, in words |
|---|---|---|
| **MBTiles** | a SQLite file with `tiles` and `metadata`: raster tiles, PNG, JPEG or WebP, in XYZ Web Mercator with TMS rows (the spec) | vector tiles (`pbf`), anything that is not an image, a tile over 1,024 px a side, a file with no tiles |
| **GeoTIFF** | a TIFF or BigTIFF georeferenced in any CRS PROJ knows, 8-bit: grey, paletted, RGB or RGBA (a nodata value or a mask is transparent) | a TIFF with no georeferencing, heights or other data (16-bit, float: a DEM is not a picture), more than 4 bands |
| **Georeferenced PDF** | the first page that is georeferenced, by **ISO 32000** (Adobe's: the page's `/VP` viewports, `/Measure` of subtype `/GEO`, `/GPTS` and `/LPTS`, `/GCS` by EPSG or WKT; what GDAL, QGIS, ArcGIS, Avenza and the USGS write) or the **OGC best practice** (TerraGo's `/LGIDict`: `/Registration` or `/CTM`, a `/Projection` of type GEO, UT (UTM), TC (transverse Mercator) or LE (Lambert conformal), on WGS 84, NAD 83 or NAD 27). **Only the map is kept**: what is outside its neatline (the collar, the legend) is transparent | a PDF with no georeferencing (it is a document: the import offers that instead), a projection or datum not in that list, a password |

Every MBTiles the server keeps is one it wrote: a `tiles` table with a unique index, `metadata` (`name`, `format`, `bounds`,
`minzoom`, `maxzoom`, `type` overlay, `version` 1.3), tiles PNG where any pixel is transparent and JPEG (quality 85) where none is,
`format` `png` if any tile is. Levels below what a file holds are made from it, down to the level at which the whole area is one tile
(at most 8 levels), so zooming out never asks for thousands of tiles.

**A GeoTIFF or PDF is tiled** at the level whose ground resolution first matches the source's at the area's middle latitude (at most
20, and dropped a level at a time until it is at most 250,000 tiles), with Lanczos, into Web Mercator (rasterio's `reproject`, the
source's own nodata and mask kept). **A PDF page is rendered** at 300 dpi, at most 12,000 px on its longer side and 100 megapixels.

## 5. Storage and limits

*With `STORAGE_BACKEND=s3` the files are in a bucket and `MAP_LAYERS_DIR` is scratch, and each layer has a PMTiles beside its MBTiles:
`docs/STORAGE.md`. What follows is how they are kept on this machine, which stays the default.*

- `MAP_LAYERS_DIR`: a persistent mount, **one per deployment** (`/data/maplayers/prod`, `/data/maplayers/staging`), read-write. Unset:
  the system's temp directory (a bare local run, lost on reboot). **Production makes no layer it could not keep** (`files.store_problem`,
  since 2026-12-07): with it unset, or on the container's own disk (no volume mounted over it, `data_admin.volumes.on_container_disk`,
  the Data tab's own check), an upload is refused at its start, 503 `no_store`, and the startup log says why. A layer made before that,
  on staging's first deploy, kept its record (the database) and lost its file with the next container: the links answer lists such a
  file in `missing`, and the web says so (§7).
  - `files/<aa>/<sha256>.mbtiles`: the MBTiles we wrote, by its SHA-256: one file however many records and pack items name it, deleted
    once no live Library record or pack item does (as documents': `maplayers/files.py`, `release` after the commit and a daily sweep).
  - `incoming/<upload>/`: an upload's pieces as one file, its state (`upload.json`) and, while it converts, its output. Removed when
    the job ends; one never finished is swept after 24 hours.
- **Limits** (`maplayers/core.py`): an upload at most 2 GB, and so the MBTiles made from it; a Library at most 50 layers and 5 GB; a
  pack at most 20 layers and 5 GB; at most 3 uploads open a person. An upload is refused when its size three times over (the pieces,
  the output, a margin) would leave less than `MAP_LAYERS_RESERVE_GB` (20) free on the store's disk, asked again before it converts.

## 6. The server

### 6.1 Uploads, in pieces

Cloudflare gives a request 100 MB, so a file goes in 32 MB pieces, and conversion is a job that outlives the request:

1. `POST /api/map-layers/uploads` `{name, file_name, size, client_uuid}` (the Library) or `{…, pack, item}` (a pack, `item` the
   client's id for the new item): 201 `{id, chunk_bytes, chunks, received, state}`. The same `client_uuid` or `item` again is the same
   upload, or answers with what it made.
2. `PUT …/uploads/<id>/chunks/<n>` with the piece's bytes as the body (`application/octet-stream`), each `chunk_bytes` but the last:
   written at its place in one file, so pieces may come in any order and a piece sent again is the same piece.
3. `POST …/uploads/<id>/finish`: every piece in, the type read from the content (`maplayers/core.kind_of`), queued: 202.
4. `GET …/uploads/<id>`: `{state: receiving | queued | converting | done | failed, stage, done, total, ahead, layer | item, code,
   error}`, asked every 2 s by the web. `GET /api/map-layers/uploads` lists the caller's, so a page reloaded finds what it started.
5. `DELETE …/uploads/<id>`: stops it, at any stage.

A job finishes whether or not anyone is asking (the file is up: unlike a mission overlay, nothing is lost by finishing it), and an
API restarted mid-job takes it up again from its `upload.json`.

### 6.2 Conversion, in a process of its own

`maplayers/jobs.py` runs one job at a time on a thread of the API, waiting while an analysis runs (`terrain_tiles.wait_while_analysing`),
and each job is `python -m maplayers.convert <kind> <in> <out> <progress>` (`maplayers/convert.py`): a fresh interpreter (never a fork:
SAM's gigabyte), at `nice` 10, with an address space of 3 GB and 30 minutes of CPU (`RLIMIT_AS`, `RLIMIT_CPU`) and a wall clock of 45
minutes, that dies with the API (`PR_SET_PDEATHSIG` on Linux). It writes how far it has got to its progress file, and its result (the
description, or a refusal's code and words) as its last line. So a file crafted to crash libtiff, SQLite or PDFium, or to make one
spin, costs that process and never the API; a refusal is said in the app's words, never a library's.

- **MBTiles** (`maplayers/mbtiles.py`): opened read-only with SQLite's defensive setting and a progress handler that stops a query
  past its budget (a `tiles` view of a recursive query cannot spin); its tiles copied in order of their place, each checked by its
  first bytes and its header (Pillow, never decoded whole), into a file we write; anything else in it (other tables, views, triggers)
  is not carried over.
- **GeoTIFF** (`maplayers/raster.py`): opened by GDAL's GTiff driver alone (`rasterio.open(…, driver='GTiff')`), alone in its folder,
  with `GDAL_DISABLE_READDIR_ON_OPEN=EMPTY_DIR` and no `.aux.xml` read or written, so it reaches no other file and no network.
- **PDF** (`maplayers/geopdf.py`): the georeferencing read with pypdf, the page rendered with pypdfium2 (no JavaScript, no forms), then
  tiled as a GeoTIFF is, from a picture with its corners placed.

### 6.3 Serving the tiles: signed links

Leaflet's tile requests carry no bearer token. `POST /api/map-layers/links` `{files: [sha256, …]}` answers, for each file the caller
may see (a live layer of their Library, or a live item of a pack they are a member of: `maplayers/access.files_seen_by`), `{tiles, file}`,
and in `missing` each such file that is not on this server (its record stands; the file went with a container, §5):

- `tiles`: `/api/map-layer-tiles/<sha256>/<token>/{z}/{x}/{y}`: public, no JWT, the token checked (an HMAC under a key made from
  `JWT_SECRET_KEY`, naming the file, the person and when it ends), answered from the file's read-only connection
  (`maplayers/serve.py`, as `charts/serve.py` keeps one a file), `private, max-age=86400`, `nosniff`, the image's own type. A tile not
  in the file is a 404.
- `file`: `/api/map-layer-files/<sha256>/<token>/<name>.mbtiles`: the whole file, an attachment, ranges answered.

**Work drawn on the server reads the same two things without the routes**: whether a person may see a file
(`access.files_seen_by(user, digests)`) and a tile's bytes (`serve.tile(digest, z, x, y)`, rows from the north, `None` for a tile the
file does not hold). The strip charts are to draw a person's layers that way (docs/STRIP_CHARTS.md §5.4).

**A token ends at the second 6-hour boundary from when it is made** (so it lives 6 to 12 hours) and is the same throughout a window,
so a tile's address is stable and the browser's cache holds; the web asks again every hour. Access is decided when a link is made:
a layer deleted, or a pack left, stops new links at once and old ones within 12 hours. No place is in any address.

### 6.4 The Library: `SavedMapLayer`, synced

A synced record (`SyncMixin`), as `SavedDocument`: `layer_data` is the JSON a pack item of kind `maplayer` holds too,

```json
{"version": 1,
 "tiles": {"sha256": "…", "bytes": 81234567, "format": "png", "minzoom": 9, "maxzoom": 16,
           "bounds": [-84.62, 34.41, -84.11, 34.92], "count": 21843, "tile_px": 256},
 "source": {"type": "mbtiles | geotiff | pdf", "name": "ELLIJAY 1-50K.pdf", "bytes": 48213004},
 "added_at": "2026-12-06T18:04:05Z"}
```

(`tile_px` is the tiles' side in pixels: 256 for a GeoTIFF or a PDF, an MBTiles' own for one; a description made before it was
recorded has none, and a reader takes it from the file's first tile), with `tiles_sha256` and `tiles_bytes` columns beside it so the store finds what names a file without reading JSON. **A client never
writes a layer's content**: the server makes every one (an upload, a copy), and a client renames (`PUT {name}`, `If-Match`) or deletes
one (a tombstone). The feed's `maplayer` entries carry `data`. Routes: `GET /api/map-layers`, `GET/PUT/DELETE /api/map-layers/<id>`.

### 6.5 Mission packs: the item kind `maplayer`

As a document (docs/DOCUMENTS.md §7): the server makes the item (an upload with `pack` and `item`, or a copy in, `POST
/api/packs/<uuid>/items` with `source: {kind: "maplayer", id}`), a client's `item.create` of the kind, or any operation on one but a
rename or a delete, is refused (`bad_kind`, `invalid_op`), *Save a copy to Library* makes a Library record naming the same file, and a
removal releases its file once nothing names it. A layer never has a new version, so a copy's original changes only by name. Every
member draws the pack's layers; an editor uploads, copies in, renames and removes. Held to `contracts/fixtures/packs/ops-maplayer.json`.

**API 4.0.0**: `maplayer` widens the pack items' `kind` (and a copy's `source.kind`, `LibraryCopy`'s `kind`) and the sync feed's
`type`. Majors 1 to 3 are still served; an Android build from before it skips the kind as it skipped documents before D3 (AGENTS.md
§15). `item_counts` is left as it is (`pack_support.SOURCE_MODELS` beside `LIBRARY_MODELS`): a new field there would fail Android's
strict reading of the recorded answers (`DtoFixtureTest`) and tell an installed app nothing it can use. The map-layer routes
themselves are the web's and not in `contracts/openapi.yaml` until Android draws layers (M4).

## 7. The web

- **Import** (`feature/imports/`): the Import menu's *Map layer*, the Library tab's *Import map layer*, or a drop on the map. An MBTiles
  (SQLite holding `tiles` and `metadata`), a TIFF or BigTIFF, and a PDF go through the one review. A PDF offers *Document* or *Map
  layer* (the second chosen where its bytes name a `/GPTS`, `/LGIDict` or `/Subtype /GEO`, the first otherwise: a GeoPDF that keeps
  them compressed is still one choice away; past 25 MB a PDF is a map layer only). A layer goes to the Library, or into the open pack for an
  editor; never this session (it must be on the server to be tiled). Started from the review, it goes on after it closes: the Imports
  panel lists each upload with its progress, and when it is made it is switched on and the map goes to it.
- **The map** (`feature/mapLayers/`): one Leaflet tile layer for each layer switched on, in a pane of their own (z-index 250, above the
  base map's 200 and under the KMZ overlays' 310), within the layer's bounds and levels (`bounds`, `minNativeZoom`, `maxNativeZoom`),
  at its opacity. Its links are asked for once and every hour, and again (at most once a minute) after a tile fails. A file an answer
  left out (not the caller's to see, or `missing`) is not asked for again until the links are due: before 2026-12-07 a page asked
  again the moment each such answer came, without end. One `missing` is still listed in the Layers control, which says it cannot be
  drawn (remove it and import it again), and so do its *Show* and *Download MBTiles*.
- **The Layers control**: *Imported layers*, below the switches: every layer of the Library and of the open pack, each with a switch
  and, while on, an opacity slider (10 to 100%, steps of 5). Which are on and their opacity are this browser's (`ezpz.mapLayers`, by
  file, so a Library layer and its copy in a pack are one switch), never saved with a plan. A pack's layers are every member's to
  draw, the feature or not (the links route answers them for `mission_packs` alone), as a pack's documents are every member's to read.
- **The Library**: a *Map layers* tab (*Show*: switched on and gone to, offered while it is on too; switch off, rename, delete, *Download MBTiles*, *Add to Mission Pack…*).
- **The Pack panel**: a *Map layers* group (a row switches it on and goes to it; rename, remove, *Save a copy to Library…*, *Download
  MBTiles*).
- **Left out**: the mission overlay (each piece is drawn with them off, as the base map is); the LZ card shows them as the screen does.
  Strip charts are to draw them on the server, over their base map (docs/STRIP_CHARTS.md §5.4; *Work drawn on the server*, §6.3).

## 8. Later

- **Android** (M4): its Layers menu lists the Library's and the pack's layers and draws each as a MapLibre raster source from the same
  signed links (MapLibre reads MBTiles natively too, should a layer be kept on the device for flying without signal).
- A layer kept on the device for offline use; GeoTIFFs of 16-bit imagery (a stretch); world files beside a PNG or JPEG; more than one
  page of a PDF; the original file kept so a layer can be tiled again (the owner's answer 7 keeps only ours).
