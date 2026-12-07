# User files in object storage

The plan for moving the files people upload off the VM's disk and into a bucket. Written 2026-12-06. The owner's answers are in
§0; what is built is in §7.

## 0. Decisions

Each decision is set out in §4 with its options. The recommendation is the first option.

| # | Decision | Recommendation | Owner's answer |
|---|---|---|---|
| D1 | Where the files live | Cloudflare R2 | *pending* |
| D2 | New dependencies | `pmtiles` on the server (PyPI) and the web (npm); sign S3 requests ourselves, no boto3 | *pending* |
| D3 | Keep each layer's MBTiles beside its PMTiles | Keep both (Download MBTiles stays) | *pending* |
| D4 | How documents and survey photos are served | PDFs by signed URL; the old route and survey photos through the VM's cache | *pending* |
| D5 | The VM's cache | 20 GB, least recently read goes first | *pending* |
| D6 | Moving the files already on the VM | A command that copies; the old folders are read meanwhile; removed after a week | *pending* |
| D7 | The bucket's settings | One private bucket per deployment, deletions kept 30 days in `trash/`, uploads aborted after a day | *pending* |
| D8 | Credentials | One R2 token per deployment, scoped to its bucket, set as Coolify secrets | *pending* |
| D9 | What the admin sees, and quotas | A Storage page, a Stored column on Users, today's per-person limits, and a cap for the whole deployment | *pending* |
| D10 | When Android follows | With map layers on Android (M4); documents switch to signed URLs in a small change before that | *pending* |

## 1. What is on the VM today, and why it fills

Three kinds of file come from users. Each is kept by its SHA-256, so one file named by many records is stored once.

| Kind | Where | Size | Served |
|---|---|---|---|
| Imported map layers | `MAP_LAYERS_DIR/files/<aa>/<sha>.mbtiles` (`maplayers/files.py`) | up to 2 GB a layer; 50 layers and 5 GB a person; 20 layers and 5 GB a pack | tile by tile from SQLite, by signed link (`maplayers/serve.py`) |
| Documents | `DOCUMENTS_DIR/<aa>/<sha>` (`documents/files.py`), the PDF and its page text | up to 50 MB a PDF; 200 documents and 1 GB a Library; 100 and 1 GB a pack | whole, with `Content-Security-Policy: sandbox` (`routes/document_routes.serve`) |
| LZ survey photos, captures and PDFs | `SURVEY_ASSETS_DIR/<aa>/<sha>` (`survey/assets.py`) | up to 20 MB a photo | through the API, behind the book's access check |

The limits are per person or per pack, not per deployment. A hundred people at their map layer limit is 500 GB, and the VM's disk
is a home server's. A map layer's upload also sits on the disk while it comes in: up to 3 at once a person, up to 2 GB each, for a
day if it is abandoned. Every tile, PDF and photo goes out through the home uplink and the Cloudflare Tunnel.

Terrain (the DEMs, the LiDAR cache, the chart tiles) is the admin's, and stays on the VM. Reading it from a bucket on every
request would be several times slower from a home server.

## 2. The design

### 2.1 What goes where

The bucket becomes the only lasting copy of every user file. The VM keeps a cache of what it has to read itself, and scratch space
for conversions.

| Key in the bucket | What | Who reads it |
|---|---|---|
| `maplayers/<sha>.pmtiles` | a layer's tiles as one PMTiles archive | the browser, by byte range, from a signed URL |
| `maplayers/<sha>.mbtiles` | the same layer as MBTiles, for *Download MBTiles* (D3) | the browser, as a download, from a signed URL |
| `documents/<sha>` | a document's PDF, or its page text (JSON) | the browser by signed URL (PDFs, D4); the API through its cache (text, the old `/pdf` route) |
| `surveys/<sha>` | a survey's photos, 3D captures and printed PDFs | the API, through its cache (D4) |
| `uploads/<id>/source` | a map layer's upload while it comes in and waits to be converted | the API's conversion, once |
| `trash/<yyyy-mm-dd>/<key>` | what was deleted, kept 30 days (D7) | nobody; restored by hand |

`<sha>` is the same SHA-256 the database already holds. For a map layer it stays the MBTiles' hash, so no record, pack item or
client changes: the PMTiles is the same layer in another container, kept under the same name.

### 2.2 Map layers as PMTiles

[PMTiles](https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md) is one file of tiles with an index a reader finds by byte
range: a 127-byte header, a root directory in the first 16 KB, then leaf directories and the tiles. A browser reads a tile with two
or three range requests straight to the bucket, and after the first the directories are in its memory. Tiles never pass through
the VM, so the home uplink carries none of them.

- **Made where the layer is made.** The conversion's own process (`maplayers.convert`) writes the MBTiles as it does today and then
  a PMTiles from it, in the upload's scratch folder. The job uploads both, then commits the record (§2.5).
- **Read by signed URL.** `POST /api/map-layers/links` answers, beside today's `tiles` and `file`, a `pmtiles` URL: a presigned GET
  of `maplayers/<sha>.pmtiles`. Signing is done on the server with no request to the bucket. The URL's date is the start of the
  current 6-hour window and it lasts 12 hours, so it lives 6 to 12 hours and is the same for everyone in a window, as today's links
  are. Who may see a file is still decided when the link is made (`maplayers/access.files_seen_by`).
- **Drawn by a Leaflet layer of our own** over the `pmtiles` package's reader: a `GridLayer` that asks the reader for each tile and
  draws it, keeping today's bounds, levels, pane and opacity.
- **The old tile route stays.** `/api/map-layer-tiles/…` serves a tile from the PMTiles by range reads to the bucket, with each
  file's header and directories held in memory. Nothing in the web asks it once the web has PMTiles. It is kept for a page loaded
  before the change, and for work the server draws itself (the strip charts, `docs/STRIP_CHARTS.md` §5.4).

### 2.3 Uploads straight to the bucket

A map layer comes in as a multipart upload to `uploads/<id>/source`. The browser sends each 32 MB piece to a presigned URL, so the
pieces never reach the VM, never meet Cloudflare's 100 MB request limit, and an abandoned upload takes no room on its disk.

1. `POST /api/map-layers/uploads` is unchanged, and now answers `direct: true`. The server has started a multipart upload.
2. `POST /api/map-layers/uploads/<id>/parts` with `{parts: [n, …]}` answers a presigned `UploadPart` URL for each, good for an
   hour. Each URL signs the part's exact length, so the bucket should refuse a piece of another size. R2's documentation does not
   say it checks a signed length, so `python -m storage check` tries it on the owner's bucket.
3. The browser `PUT`s each piece with `fetch`, with no credentials and no `Authorization` header.
4. `POST …/finish` makes the server list the parts the bucket holds (`ListParts`). Every part must be there at its exact size, or
   the finish is refused. Then the server completes the upload. The finish never trusts what the browser says it sent.
5. The conversion downloads the source into scratch, converts it, uploads the result, and deletes the source.

`GET …/uploads/<id>` reads `received` from `ListParts`, so a page reloaded part way goes on from what the bucket holds. The old
`PUT …/chunks/<n>` route stays: with a bucket it passes the piece on to the bucket itself, so a page loaded before the change
still works. In local storage (development, the tests) every piece goes through the API, as now, and `direct` is false.

Documents (25 MB) and survey photos (20 MB) still come through the API. The server must read each one before anything is kept: it
converts an Office file, reads a PDF's text, and strips a photo's metadata. Each fits under Cloudflare's limit, and once it is in
the bucket nothing of it stays on the VM's disk.

### 2.4 The VM's cache

`STORAGE_CACHE_DIR` holds copies of objects the API reads itself:

- a document's PDF, for the old `/pdf` route;
- a document's text, for Find;
- survey photos, for the editor and for printing;
- survey PDFs.

It is filled on a read that misses, written whole and renamed into place. When it passes `STORAGE_CACHE_GB` (D5), the files read
longest ago go first, down to 90% of the limit. A file read in the last 10 minutes is never evicted, since it may still be being
sent. The cache is never the only copy: a write goes to the bucket first, and the cache only after. Deleting the cache loses
nothing.

Map layers are never cached. Their tiles are read from the bucket by browsers, and the server's own tile reads (§2.2) are range
reads.

Scratch is `MAP_LAYERS_DIR/incoming/`, as now. It holds one conversion's source, MBTiles and PMTiles while it runs, about three
times the upload, and they go when the job ends.

### 2.5 Writing and deleting, and the locks

The rule from today's stores holds: a file is written before the row that names it commits, and a file is deleted only after the
commit that left nothing naming it, each under the kind's lock (`files.held()`). The lock is the process's, which holds while the
API runs one worker (AGENTS.md §9). The bucket changes only where that would hold the lock too long:

- **A map layer's files are uploaded before the lock is taken.** A 2 GB upload under the lock would hold every release and every
  other layer's commit for minutes. Under the lock the server checks the object is still there and uploads it again if a release
  took it meanwhile (rare: another record held the same hash and was deleted in that moment). Then it commits.
- **A delete is a move.** The object is copied to `trash/<today>/<key>`, then deleted. A lifecycle rule removes `trash/` after 30
  days (D7). R2 has no object versioning, so this is how a deletion is taken back.
- **What exists is remembered.** An object once seen in the bucket stays until this process deletes it, since content-addressed
  objects never change. So the signed links ask the bucket nothing.

### 2.6 One interface, two backends

`backend/storage/` holds an object store with the calls the kinds need: put a file or bytes, get bytes or a range, download to a
path, ask whether a key exists, list a prefix, delete (as a move to `trash/`), presign a GET, and the multipart calls. There are two
backends:

- **`local`**, the default, keeps every kind where it is today (`MAP_LAYERS_DIR`, `DOCUMENTS_DIR`, `SURVEY_ASSETS_DIR`), so a
  developer's machine and the tests need no bucket. Its "presigned" URLs are API paths signed the way today's tile links are, and
  are answered with ranges. The web takes the same steps either way.
- **`s3`** talks to any S3-compatible endpoint (R2, S3, MinIO) with requests signed by AWS Signature Version 4.

The survey's `AssetStore` (put, get, delete, `path`) and the documents' and map layers' `files.py` keep their interfaces, and call
`storage` underneath. The routes barely change.

## 3. Cost

Prices checked on 2026-12-06:

- **Cloudflare R2**, from <https://developers.cloudflare.com/r2/pricing/>:
  - storage is $0.015 per GB-month;
  - Class A operations (writes and lists, among them each part of an upload) are $4.50 a million;
  - Class B operations (reads, HEAD) are $0.36 a million;
  - egress is free;
  - free each month: 10 GB stored, 1 million Class A and 10 million Class B.
- **Amazon S3 Standard, US East (N. Virginia)**, from AWS's own price map behind <https://aws.amazon.com/s3/pricing/>:
  - storage is $0.023 per GB-month for the first 50 TB;
  - PUT and LIST are $0.005 per 1,000;
  - GET is $0.0004 per 1,000;
  - data out to the internet is $0.09 a GB for the first 10 TB, after 100 GB a month free across AWS;
  - transfer from S3 to CloudFront is free.
- **CloudFront, pay as you go, United States**, from <https://aws.amazon.com/cloudfront/pricing/pay-as-you-go/>:
  - the first 1 TB a month is free, then $0.085 a GB to 10 TB;
  - HTTPS requests are $0.01 per 10,000 after the first 10 million a month.
- **CloudFront flat-rate plans**, from <https://aws.amazon.com/cloudfront/pricing/>. Each is per distribution, with no overage
  charges:

  | Plan | Per month | Requests | Data out | S3 storage credit |
  |---|---|---|---|---|
  | Free | $0 | 1M | 100 GB | 5 GB |
  | Pro | $15 | 10M | 50 TB | 50 GB |
  | Business | $200 | 125M | 50 TB | 1 TB |
  | Premium | $1,000 | 500M | 50 TB | 5 TB |

**Storing**, a month:

| Stored | R2 | S3 Standard |
|---|---|---|
| 100 GB | $1.35 | $2.30 |
| 1 TB | $14.85 | $23.00 |
| 5 TB | $74.85 | $115.00 |

**Viewing tiles**, a month. A tile is taken as about 33 KB, so 30 million tiles is about 1 TB out. Every tile is one range request.
R2's presigned URLs work only on the account's S3 endpoint, not through Cloudflare's cache, so each tile is a Class B read. The S3
plus CloudFront column assumes from none to all of the tiles missing CloudFront's cache.

| Tiles read | About | R2 | S3, no CDN | S3 + CloudFront, pay as you go | CloudFront flat plan that fits |
|---|---|---|---|---|---|
| 3 million | 100 GB | $0 | $1.20 | about $1 | Pro, $15 |
| 30 million | 1 TB | $7.20 | $93 | $20 to $32 | Business, $200 |
| 300 million | 10 TB | $104.40 | about $1,011 | $1,055 to $1,175 | Premium, $1,000 |

Uploads cost almost nothing on either. A gigabyte in 32 MB pieces is about 35 write operations: well inside R2's free million, and
about 18¢ on S3 for a thousand gigabytes a month.

So 1 TB stored and 30 million tiles read a month cost:

- about $22 on R2;
- about $43 to $55 on S3 with CloudFront paid as you go;
- $200 on CloudFront's Business plan, which covers the storage too.

## 4. The decisions

### D1. Where the files live

- **Cloudflare R2 (recommended).**
  - Egress is free, which matters most for tiles read by many people (§3).
  - The app is already behind Cloudflare, so there is one account and one bill.
  - It speaks the S3 API, so nothing here is R2's alone, and moving out later costs nothing in egress.
  - Its limits fit:
    - presigned URLs last at most 7 days, and we use 12 hours;
    - every part but the last must be the same size, as ours are;
    - CORS rules may hold one wildcard in an origin;
    - lifecycle rules can abort unfinished uploads and expire a prefix.
  - What it lacks:
    - object versioning: §2.5's `trash/` stands in;
    - presigned URLs on a custom domain: they use `<account>.r2.cloudflarestorage.com`, whose account id is not a secret;
    - Cloudflare's cache in front of presigned reads: every tile is a Class B read, $0.36 a million.
- **S3 with CloudFront.**
  - The pay-as-you-go price is close to R2's until about 1 TB out a month, then several times R2's.
  - Its signed URLs need an RSA key pair registered with CloudFront, and RSA signing on the server (the `cryptography` package).
  - It is another account and another bill.
  - Choose it if the files must sit in AWS.
- **S3 alone.** Simple, but $0.09 a GB out: the 30-million-tile month costs $93.

### D2. New dependencies

- **S3 requests: sign them ourselves (recommended).** We need about a dozen calls:
  - put, get with a range, head, delete, copy and list;
  - the five multipart calls;
  - presigning.

  AWS Signature Version 4 is about 150 lines over `hashlib`, `hmac` and `requests`, which the backend already has. It is held to
  AWS's published examples and to signatures botocore makes for the same requests (recorded once as test data), and the tests run
  every call against a fake S3 that checks each signature as the bucket would. boto3 would bring botocore (24 MB installed),
  s3transfer and jmespath, each also on `backend.yaml`'s install list.
- **PMTiles writer: the `pmtiles` package from PyPI (recommended).**
  - Version 3.8.1, BSD-3-Clause, pure Python, no dependencies, 48 KB. It is protomaps' reference implementation of the format.
  - It holds every tile's entry in memory while it writes. Our layers stop at 4 million tiles, which is a few hundred MB at most,
    in the conversion's own process.
  - The alternative is our own writer, about 300 lines. That is a file format to get exactly right, with leaf directories once the
    root passes 16 KB.
- **PMTiles reader for the web: the `pmtiles` package from npm (recommended).**
  - Version 4.5.0, BSD-3-Clause, with one dependency (`fflate`, for gzipped directories).
  - It reads the header and directories by range and caches them.
  - We draw with our own small Leaflet `GridLayer` over its reader, since its own Leaflet adapter does not keep a layer's bounds and
    levels.
  - The alternative is our own reader, about 200 lines on the browser's `DecompressionStream`.
- **Or no PMTiles at all**: keep the MBTiles in the bucket and have the VM fetch a whole layer into its cache on its first tile, and
  serve tiles as now. That needs no new dependency, but every tile still crosses the home uplink, and a 2 GB layer fills the cache
  the first time anyone looks at it. Not recommended.

### D3. Keep the MBTiles beside the PMTiles

*Download MBTiles* (the Library and the Pack panel) hands the file to ForeFlight and other apps, which read MBTiles, not PMTiles.

- **Keep both (recommended).** A layer is stored twice, at $0.015 a GB-month each. A person at their 5 GB limit costs 15¢ a month.
  The download is a presigned GET that names the file in its `Content-Disposition`.
- PMTiles only, with the MBTiles made again on the VM when asked for. This is a job of its own, and up to 2 GB out through the home
  uplink for each download.
- PMTiles only, and no *Download MBTiles*.

The per-person limits keep counting the layer's MBTiles size (`tiles.bytes`), as now.

### D4. Documents and survey photos

- **PDFs by signed URL; text, survey photos and the old `/pdf` route through the VM's cache (recommended).**
  - The web asks `GET /api/documents/<id>/pdf-link`, or the pack's `…/items/<item>/pdf-link`. Each answers `{url, expires}`, a
    presigned GET for 10 minutes, after the same access check the `/pdf` route makes. The viewer then fetches the bytes with no
    credentials.
  - The object is stored with `Content-Type: application/pdf` and `Content-Disposition: attachment`, and the URL asks for
    `attachment` again with the document's name. A PDF opened at the bucket's own address is therefore saved, never shown.
  - That address is the bucket's origin, which holds no cookie or storage of ours. So `Content-Security-Policy: sandbox`, which
    keeps a PDF's scripts from running in our origin, has nothing left to protect, and R2 cannot add that header to a presigned
    answer anyway.
  - The `/pdf` route stays for Android as installed today, served from the cache with today's headers.
  - Text is small JSON and stays a plain API route.
  - Survey photos stay behind each request's access check. They are small, few, and read by the server to print.
- **Everything through the VM's cache.** The headers stay exactly as they are, but every document opened crosses the home uplink, up
  to 50 MB each time.

### D5. The VM's cache

- **20 GB, the files read longest ago going first (recommended).** It holds documents and survey files only (§2.4). Today that is
  everything there is; once there is more, it is the files people read most.
- 50 GB.
- 5 GB.

### D6. Moving the files already on the VM

- **Copy with a command, and read the old folders meanwhile (recommended).**
  1. With `STORAGE_BACKEND=s3` set, the API reads from the bucket. Where the bucket has no copy of a file yet, it reads the old
     folders, which are still mounted. So everything is served from the moment the setting changes.
  2. `python -m storage migrate`, run in the API's container from Coolify's terminal, copies every file into the bucket:
     - documents' PDFs and texts;
     - survey files;
     - each map layer's MBTiles, and a PMTiles made from it.

     Each copy carries `Content-MD5`, so the bucket refuses a damaged one. Each is then checked by its size. Progress is written to
     the old folder, so the command can be stopped and run again and goes on from where it was. `--dry-run` says what it would copy.
  3. A week later, `python -m storage migrate --remove-local` deletes each local file the bucket holds at its size. Then the old
     mounts can go.
- Copy in the background inside the API. Nothing for the owner to run, but a 2 GB layer made into a PMTiles then runs inside the API's
  interpreter.
- Start empty. The beta's files would be lost.

### D7. The bucket's settings

- **One bucket per deployment: `ezpz-prod` and `ezpz-staging` (recommended).** Prod and staging have separate databases, so each
  would take the other's files for files nothing names, and sweep them. Separate buckets with separate tokens make that impossible.
  Each bucket is:
  - **private**: no `r2.dev` address and no public custom domain;
  - located with the hint *Eastern North America*;
  - **without versioning** (R2 has none) and **without bucket locks**, so deletes work;
  - given these **lifecycle rules**:
    - abort unfinished multipart uploads after 1 day (R2's default is 7);
    - expire `trash/` after 30 days;
    - expire `uploads/` after 3 days, which catches a source left behind by a crash;
  - given these **CORS rules**:
    - origins: on prod `https://ezpztac.app`. On staging `http://localhost:3000` and the project's Vercel previews, one pattern
      with one `*` as R2 allows, for example `https://avtactools-*.vercel.app`. Never `https://*.vercel.app`, which is everyone's;
    - methods `GET`, `HEAD`, `PUT`;
    - allowed headers `range`, `content-type`;
    - exposed headers `ETag`, `Content-Range`, `Content-Length`, `Accept-Ranges`;
    - `MaxAgeSeconds` 3600.

  CORS decides only which page may read what the bucket answers. Every request still needs its signature.
- One bucket, with `prod/` and `staging/` prefixes. This is simpler to set up, but a token for one can reach the other.

### D8. Credentials

- **An R2 API token per deployment (recommended).**
  - Its permission is *Object Read & Write*, scoped to that deployment's bucket alone, so it can neither list other buckets nor
    change settings.
  - Its access key id and secret go into Coolify as the API app's environment variables, marked secret and not set at build time,
    so they never reach the image, the repository or the web's bundle:
    - `STORAGE_BACKEND`;
    - `S3_ENDPOINT`;
    - `S3_BUCKET`;
    - `S3_REGION=auto`;
    - `S3_ACCESS_KEY_ID`;
    - `S3_SECRET_ACCESS_KEY`.
  - The lifecycle and CORS rules are set once in Cloudflare's dashboard, so the app never holds an admin token.
  - A secret that shows up in a chat or a log is rotated: make a new token, set it, and delete the old one.
- One token for both buckets. Fewer steps, but staging's leaked key would reach prod.

### D9. What the admin sees, and quotas

- **Recommended:**
  - A **Storage** page (`/admin/storage`). It shows:
    - the bytes and files of each kind, from the database, counted once per hash, which is what the bucket holds;
    - the bucket's own count and bytes by prefix, from the daily sweep's listing, so a difference shows something nothing names;
    - what the last sweep moved to `trash/`, or why it held back (§5);
    - the cache's size and limit;
    - scratch's free space;
    - uploads in flight;
    - the 25 people storing most.
  - A **Stored** column on Users: the person's Library map layers and documents, plus the packs they own.
  - **Today's per-person limits stay**, counted from the database:
    - map layers: 5 GB and 50 layers a person, 5 GB and 20 a pack;
    - documents: 1 GB and 200 a Library, 1 GB and 100 a pack.
  - A **deployment cap**, `STORAGE_MAX_GB` (recommended 500 on prod; unset means none). Past it, new map layers and documents are
    refused with 507 `storage_full`, *The server's storage is full just now*, so a bill cannot run away. It is counted from the
    database, kept five minutes.
- The page and column with no cap.

### D10. When Android follows

MapLibre Native for Android reads PMTiles from version 11.8.0, as a `pmtiles://https://…` source, and the app is on 13.6.1. Android
draws no imported map layer yet (M4 of `docs/MAP_LAYERS.md`), so:

- **Recommended:**
  - Map layers on Android (M4) read the same signed PMTiles URL. Whether MapLibre keeps a presigned URL's query string is not
    documented, so it is the first thing to try on a device.
  - Documents on Android keep using `/pdf`, through the VM's cache, until a small change moves them to `pdf-link`. That change can
    come before M4, and takes document bytes off the uplink.
  - Nothing in this change touches Android, and `contracts/openapi.yaml` does not move: `pdf-link` and the map layer routes are
    the web's until Android uses them.
- Android in this change.

## 5. When things go wrong

- **An upload abandoned part way.**
  - Its parts in the bucket are billed as storage until aborted.
  - The API's hourly sweep aborts the multipart upload of any upload of its own that has not finished in a day, and deletes any
    source left behind.
  - The bucket's lifecycle rule aborts any unfinished upload after a day, whatever the API knows.
  - Nothing of it is ever on the VM's disk.
- **The bucket cannot be reached.**
  - Signing needs no request, so links and signed URLs are still made, and what a browser already has keeps working.
  - A request the API must answer from the bucket is answered 503 `storage_unavailable`, in words: a new upload, a finish, a
    document not in the cache, a survey photo not in the cache.
  - A document upload writes to the bucket before its row commits, so a failed write keeps nothing and commits nothing.
  - A map layer made while the bucket is away keeps its files in scratch. Its job tries the upload again after 1, 5, 15 and 60
    minutes and then fails in words.
  - Reads already in the cache go on (survey printing, Find, the old `/pdf`).
  - Every call to the bucket has a 10-second connect timeout. Each call is tried three times when no answer came or the answer was
    a 5xx.
- **The daily sweep deleting what nothing names.**
  - For documents and map layers, the sweep lists the kind's prefix and moves to `trash/` each object older than an hour whose hash
    no live record or pack item names.
  - It holds back if it would move more than half the prefix's objects, or more than 1,000 in one run. A database pointed at the
    wrong bucket, or one restored empty, would otherwise empty the bucket. It logs why, and the Storage page says so.
  - What it does move stays in `trash/` for 30 days.
  - Survey files are never deleted, as now: a published revision may show a photo.
- **A pack's copy of a file.**
  - A copy names the same hash, so nothing is copied in the bucket.
  - A file goes only once no live Library record and no live pack item names it. That check is unchanged.
  - A layer copied out of a pack into a Library, or the other way, costs no bytes in the bucket. It does count against the
    receiver's limit, as now.
- **Quotas.**
  - The per-person and per-pack limits are asked before an upload starts and again as its record is kept.
  - A direct upload cannot grow past what it declared. Each part's URL signs its length. The finish lists the parts and refuses any
    of the wrong size. An upload that declares a size past the limit is refused before any URL is made.
  - The deployment cap (D9) is the backstop.

## 6. Configuration

| Variable | Purpose |
|---|---|
| `STORAGE_BACKEND` | `local` (default): files on this machine's disk, under the kinds' own folders. `s3`: in the bucket below. |
| `S3_ENDPOINT` | The S3 API's address, e.g. `https://<account id>.r2.cloudflarestorage.com`. |
| `S3_BUCKET` | The deployment's bucket. |
| `S3_REGION` | `auto` for R2, the bucket's region for S3. |
| `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY` | The token's key (D8). Secret. |
| `STORAGE_CACHE_DIR` | The VM's cache (§2.4). A persistent mount, e.g. `/data/cache/storage/prod`. Unset: the system's temp directory. |
| `STORAGE_CACHE_GB` | The cache's size (D5). Default 20. |
| `STORAGE_MAX_GB` | The deployment cap (D9). Unset: none. |
| `MAP_LAYERS_DIR`, `DOCUMENTS_DIR`, `SURVEY_ASSETS_DIR` | With `local`, where each kind is kept, as now. With `s3`, the old folders read while files are moved (D6). `MAP_LAYERS_DIR` stays as scratch. |

## 7. What is built

*To be filled in once the owner has answered §0.*

## 8. The owner's steps

*To be filled in with the build: the bucket, its rules, the tokens, Coolify, the move, and checks.*
