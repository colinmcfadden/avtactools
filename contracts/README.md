# contracts/

What the clients agree on. The web app (`frontend/`), the Android app
(`android/`) and the future iOS app each compute the same planning numbers on
the device, so none of them is allowed to be "close". This folder holds the
golden answers they are all tested against. See `docs/NATIVE_APPS_PLAN.md`
(Testing, CI/CD and release).

```
contracts/
├─ openapi.yaml     the API routes the apps call (checked against the backend's responses)
├─ tokens/          design tokens (colours for dark, light and night, spacing, type) — tokens.json
├─ briefs/          the mission brief's formats as data (templates, bindings, constants, standards) — see briefs/README.md
├─ fixtures/        golden inputs and expected outputs, one JSON file per domain
│  ├─ mgrs/         forward.json, inverse.json      reference: PyGeodesy; grid.json: the web
│  ├─ coords/       parse.json, reading.json        reference: the web app (coordParse.js; targetReading.js, the target field)
│  ├─ planning/     aircraft.json, route.json, summary.json, graphics.json, backstops.json, graphicScale.json, controlMeasures.json   reference: the web app
│  ├─ workspace/    diagram.json, ops.json, doghouses.json   reference: the web app
│  ├─ routes/       sketch.json, winds.json, handoff.json, handoff-set.json, combine.json, doghouses.json, ticks.json   reference: the web app (sketchOps, routeWinds, foreflight.js, routeSetOps, routeDoghouses, routeTicks)
│  ├─ formats/      number_text.json                reference: the web app (JavaScript's `String(n)`)
│  ├─ aircraft/     limits.json                     reference: the backend (`_apply_fields`, probed)
│  ├─ symbols/      sidc.json, presets.json, script.json, svg/*.svg   reference: the web app (milsymbol)
│  ├─ msnx/         template.msnx, parse.json, ...  reference: the web app
│  ├─ sqlite/       .LPS / .ths files + tables.json reference: SQLite itself (Python's sqlite3)
│  ├─ localpoints/  parse.json                      reference: the web app
│  ├─ threats/      parse.json, export.json, sets.json, send.json, kmz.json   reference: the web app (read, the saved document, what is sent), the backend (write)
│  ├─ foreflight/   rings.json, names.json, shapes.json, pack.json   reference: the web app (feature/foreflight/, the ForeFlight content pack)
│  ├─ overlay/      plan.json   reference: the web app (missionOverlay/overlayPlan.js, a mission overlay's arithmetic and words)
│  ├─ brief/        compile.json (reference: the web, feature/brief/compile.js), light.json (reference: Skyfield, scripts/light_fixtures.py),
│  │                sandtable.json (reference: the web, feature/brief/sandtableSteps.js, read from compile.json's models),
│  │                sandtable-fit.json (reference: the web's fitInsets, and Leaflet's own flyToBounds framing),
│  │                strip-grid.json (reference: the web, feature/brief/stripGrid.js over mgrsGrid.js, the strips' MGRS grid)
│  ├─ packs/        ops.json, ops-brief.json, ops-threatset.json, threats.json, diff.json, edit.json, shared.json, describe.json, session.json, session-brief.json, settings.json, history.json
│  │                reference: the web app (feature/missionPacks/)
│  ├─ charts/       coverage.json   reference: the VFR chart build (backend/charts/build.py's coverage, over the committed outlines)
│  │                words.json   what the map says of the charts under it, over coverage.json   reference: the web app (feature/vfrCharts/)
│  ├─ viewer3d/     routeScene.json, compass.json, terrain.json, lidarFlow.json, lidarFlowStream.json, scene.json   reference: the web app (feature/viewer3d/)
│  │                geodesy.json   geodetic to geocentric points               reference: PROJ (scripts/geodesy_fixtures.py)
│  │                tileset/   a LiDAR tileset as the server serves it        reference: py3dtiles 12.1.1 (scripts/tileset_fixture.py)
│  └─ network/      responses.json, priority.json   reference: the server's own responses; the web's priority rule
└─ scripts/         generators: the fixtures PyGeodesy owns, tokens.py, and the LiDAR tileset (tileset_fixture.py)
```

## Who is the reference

| Fixture | Reference | Why |
|---|---|---|
| `mgrs/*` | **PyGeodesy**, as the backend calls it (`routes/location_routes.py`) | The server's answer is the one crews have been given. The web's `utils/mgrs.js` matches it at every point here (checked in Jest). |
| `mgrs/grid.json` | **The web app** (`feature/mgrsGrid/mgrsGrid.js`) | The map's MGRS grid has no server side: the web's is the one drawn. |
| `coords/*`, `planning/*` | **The web app** | The web is the reference implementation; a change to a formula lands there first (or in the same PR). |

If a fixture and a client disagree, the client is wrong until someone decides the
reference is.

## Who checks them

| Fixture | Web (Jest) | Backend (pytest) | Android (JUnit) |
|---|---|---|---|
| `mgrs/forward.json` | `frontend/src/contracts/mgrsFixtures.test.js` | `backend/tests/test_contract_fixtures.py` | `core-geo` |
| `mgrs/inverse.json` | — (the web asks the server) | same | `core-geo` |
| `mgrs/grid.json` | `frontend/src/contracts/mgrsGridFixtures.test.js` | — | `core-geo` (`MgrsGrid`) |
| `coords/parse.json` | `frontend/src/contracts/webFixtures.test.js` | — | `core-geo` |
| `coords/reading.json` | `frontend/src/contracts/webFixtures.test.js` | — | `core-geo` (`PlaceSearch.read`, `nearestFirst`, `formatLatLong`) |
| `planning/*.json` | `frontend/src/contracts/webFixtures.test.js` | — | `core-planning` (`summary.json`: `LzSummary`; `graphics.json`: `PlanningGraphics`) |
| `planning/backstops.json` | `frontend/src/contracts/backstopFixtures.test.js` | — | not ported: Android carries a backstop and does not draw one; iOS: `CorePlanning`'s `Backstops` |
| `planning/graphicScale.json` | `frontend/src/contracts/graphicScaleFixtures.test.js` | — | not ported: Android does not scale graphics; iOS: `CorePlanning`'s `GraphicScale` |
| `planning/controlMeasures.json` | `frontend/src/contracts/controlMeasuresFixtures.test.js` | — | not ported: Android carries FLOTs and phase lines and does not draw them; iOS: `CorePlanning`'s `SetLines`, `Flots`, `PhaseLines` |
| `workspace/diagram.json` | `frontend/src/contracts/webFixtures.test.js` | — | `core-model` |
| `brief/compile.json` | `frontend/src/contracts/briefCompileFixtures.test.js` | `backend/tests/test_brief_pdf.py` (prints its first model) | `core-brief` (`CompileBrief`: every case, strictly: null kept apart from absent, numbers in JavaScript's digits, keys in JavaScript's order, the strips' numbers and the slope calls too; `CompileFixtureTest`) |
| `brief/light.json` | `frontend/src/contracts/briefLightFixtures.test.js` | — (reference: Skyfield, `scripts/light_fixtures.py`) | `core-brief` (`Light`, within the file's tolerances; `LightFixtureTest`) |
| `brief/strip-grid.json` | `frontend/src/contracts/briefStripGridFixtures.test.js` | `backend/tests/test_brief_pdf.py` (draws OP DK's strips with it) | `core-brief` (`StripGrid`, `StripGridTest`): the MGRS 1 km grid Android adds to each strip of `compile.json` before printing, compared within `mgrs/grid.json`'s tolerances (a line sampled with other points, an end a millimetre off) |
| `brief/sandtable.json` | `frontend/src/contracts/briefSandtableFixtures.test.js` | — | `core-brief` (`SandtableSteps`, `SandtableFixtureTest`): each step as the sandtable lists it and what the map shows for it, from `compile.json`'s models (both are made from the same cases, `briefCases.js`, so one `UPDATE_CONTRACTS=1` run writes both), strictly, as `compile.json` is held |
| `brief/sandtable-fit.json` | `frontend/src/contracts/briefSandtableFitFixtures.test.js` | — | `core-brief` (`SandtableSteps.fitInsets`, `SandtableFitFixtureTest`: what is kept clear of the card, the constants and the steps, squeezes and ties included) and `feature-brief` (`SandtableCamera`, `SandtableCameraFixtureTest`): where Leaflet itself flies for a step's area with those insets (`flyToBounds`, `maxZoom` 17, `zoomSnap` 0.1, the app's Leaflet named in the file), which Android works out for MapLibre (its zoom one less, never below 0) |
| `workspace/ops.json` | `frontend/src/contracts/workspaceOpsFixtures.test.js` | — | `core-model` (`DiagramOps`) |
| `workspace/doghouses.json` | `frontend/src/contracts/doghouseFixtures.test.js` | — | `core-model` (`Doghouses`, `JsValue.parseInt` / `parseFloat`) |
| `formats/number_text.json` | `frontend/src/contracts/numberTextFixtures.test.js` | — | `core-model` (`JsNumber.toText`) |
| `routes/sketch.json` | `frontend/src/contracts/sketchFixtures.test.js` | — | `core-planning` (`SketchOps`) |
| `routes/winds.json` | `frontend/src/contracts/routeWindsFixtures.test.js` | — | `core-planning` (`RouteWinds`: the question a route asks for winds and how the answer is merged into the plan; times are wall-clock to the millisecond, so the fixture does not depend on the zone it was made in) |
| `routes/handoff.json` | `frontend/src/contracts/handoffFixtures.test.js` | — | `core-formats` (`RouteHandoff`: the Garmin FPL, the GPX, the ForeFlight route string and URL a route is handed to other apps as; byte for byte, with the FPL's clock fixed) |
| `routes/combine.json` | `frontend/src/contracts/routeSetOpsFixtures.test.js` | — | iOS `CorePlanning` (`RouteSetOps.combine`: two routes of a set joined into one, the second's points after the first's; where the second begins on the first's last point, to 1e-5°, that is one point; the clock one point keeps, the values the second's legs were planned at, ids renewed by a counter). Not ported on Android |
| `routes/handoff-set.json` | `frontend/src/contracts/handoffSetFixtures.test.js` | — | not ported yet: Android sends one route at a time. What a whole route set is handed over as: one GPX with a `<rte>` for each route of two points or more, in the set's order, each `<rte>` what `handoff.json` says of that route alone (`expected.written` lists which of `routes` the file holds). A file of its own because every case of `handoff.json` is one route with a flight plan and a URL, and `RouteHandoffFixtureTest` reads every case that way |
| `routes/doghouses.json` | `frontend/src/contracts/routeDoghouseFixtures.test.js` | — | `core-planning` (`RouteDoghouses`, `LzLegs`; `RouteDoghousesFixtureTest`), iOS `CorePlanning` (the same names): a doghouse on each leg of the routes shown (its place, turn, offset off the line and what it says), its offset rule, its size at a zoom (the same for every doghouse, whatever its leg) and texts, and the legs into and out of an LZ/PZ that stand in for its doghouses (the headings judged, the doghouses still drawn, what the slope tile says). Places and turns to a billionth, so x86-64 and ARM write the same file; one case (`aPointThatIsNoPlace`) reads differently on Android, which takes a place written as text as its number, and iOS with it |
| `routes/clearance.json` | `frontend/src/contracts/terrainClearanceFixtures.test.js` | — | `core-planning` (`TerrainClearance`; `TerrainClearanceFixtureTest`): which named points are planned at an MSL altitude below the ground there, what each is raised to (100 ft above the ground, up to the next 10 ft, never -0), what the route then holds (each raised point's whole entry, the route-wide altitude untouched), whether the ground must be fetched first, a mission's points named with their routes, and every word said. Routes are read as a mission pack can hold them (a null ground or entry is none) |
| `routes/ticks.json` | `frontend/src/contracts/routeTickFixtures.test.js` | — | not ported yet (Android, and the brief's strip charts, are to follow it). Tick marks along each route shown at a time interval (`routeTicks`): where each falls on the line as the map draws it (straight on the screen between two points, at the share of the way its time gives), the stretch's bearing, its seconds since the first point, its count (a whole multiple of the interval: seconds of the day on the route's clock where it has one, worked out with no Date so no time zone or daylight saving moves it), its label; whether each route's ticks are drawn at each zoom (`ticksShown`: all or none); the texts. Places and bearings to a billionth, so x86-64 and ARM write the same file. Its unreadable date is one both V8's `Date` and `java.time.LocalDate` refuse: V8 reads `06 DEC` as a date, and also rolls `2026-02-30` over where `LocalDate` refuses it |
| `aircraft/limits.json` | — | `backend/tests/test_contract_fixtures.py` (`AircraftLimitsTests`; `UPDATE_CONTRACTS=1` regenerates) | `core-model` (`AircraftDraft`) |
| `symbols/*` | `frontend/src/contracts/symbolFixtures.test.js` | — | `core-model` (`Sidc`, `SymbolPresets`, `UnitMarkers`), `core-symbols` (`ScriptAnswer`, `PresetSymbols`; the `svg/` files are the app's assets) |
| `msnx/edits.json`, `msnx/edits/*.msnx` | `frontend/src/contracts/msnxEditFixtures.test.js` | — | `core-formats` (`MsnxMutator`: what the web writes when an imported mission is edited, compared as parsed documents) |
| `msnx/*` | `frontend/src/contracts/msnxFixtures.test.js` | — | `core-formats` (`MsnxReader`; `MsnxWriter` for the `sketch-*.msnx` the web exports, all seven parts it changes, compared as parsed documents) |
| `sqlite/tables.json` | `frontend/src/contracts/sqliteFixtures.test.js` | `backend/tests/test_contract_fixtures.py` | `core-formats` |
| `localpoints/parse.json` | `frontend/src/contracts/sqliteFixtures.test.js` | — | `core-formats` |
| `threats/parse.json` | `frontend/src/contracts/sqliteFixtures.test.js` | — | `core-formats` |
| `network/responses.json` | — (it is *written* from the server) | `backend/tests/test_network_fixtures.py` | `core-network` |
| `network/priority.json` | `frontend/src/contracts/networkFixtures.test.js` | — | `core-network` |
| `places/*` | — (the web asks the server) | `backend/tests/test_places.py` (`PlaceFixtureTests`: `contracts/scripts/place_fixtures.py check`) | not yet (P3 of `docs/PLACE_SEARCH.md`: Android's search over `places.sqlite` must answer every case of `queries.json`, in order) |
| `threats/export.json` | — | `backend/tests/test_contract_fixtures.py` (the rows the exporter writes) | `core-formats` (`ThsExport`) |
| `threats/sets.json` | `frontend/src/contracts/threatSetFixtures.test.js` | — | `core-model` (`ThreatSets`: what is made of a saved set of threats and what is written back) |
| `threats/send.json` | `frontend/src/contracts/threatSendFixtures.test.js` | — | iOS `CoreFormats` (`ThreatSend`: what the web asks `POST /api/threats-kmz` for, and the file names) |
| `threats/kmz.json` | — | `backend/tests/test_threat_kmz_fixture.py` (the real route's answer to each body of `send.json`, over a made-up terrain) | iOS `CoreFormats` (the file reads back as an overlay) |
| `foreflight/rings.json` | `frontend/src/contracts/foreflightFixtures.test.js` | `backend/tests/test_foreflight_rings.py` (the server's `mask_rings.is_simple` judges each ring alike) | iOS `ForeFlight` (`SimpleRing`) |
| `foreflight/names.json`, `shapes.json`, `pack.json` | `frontend/src/contracts/foreflightFixtures.test.js` | — | iOS `ForeFlight` (the waypoint names, colours and escapes; the shapes; every layer's KML and the pack's files, byte for byte) |
| `overlay/plan.json` | `frontend/src/contracts/overlayFixtures.test.js` (rounded to 9 decimals: two maths libraries differ past that) | — | iOS `CoreMap` (`OverlayPlan`: the area, zoom, pieces, limits, and what is said of size and time) |
| `packs/ops.json` | `frontend/src/contracts/packOpsFixtures.test.js` | `backend/tests/test_pack_ops.py` (the server applies every mission-pack edit with it) | `core-missionpacks` (`PackOps`: every case, strictly: status, reason, null kept apart from absent, keys in JavaScript's order; `PackOpsFixtureTest`) |
| `packs/ops-brief.json` | `frontend/src/contracts/packOpsFixtures.test.js` | `backend/tests/test_pack_ops.py` | `core-missionpacks` (`PackOpsFixtureTest`, its cases beside `ops.json`'s, as strictly) |
| `packs/ops-threatset.json` | `frontend/src/contracts/packOpsFixtures.test.js` | `backend/tests/test_pack_ops.py` | `core-missionpacks` (`PackOpsFixtureTest`, its cases beside `ops.json`'s, as strictly) |
| `packs/threats.json` | `frontend/src/contracts/packThreatsFixtures.test.js` | — | `core-missionpacks` (`PackThreatsFixtureTest`): a set as the pack holds it, what of it is each person's own, the history's sentence |
| `packs/session-brief.json` | `frontend/src/contracts/packSessionFixtures.test.js` | — | `core-missionpacks` (`PackSessionFixtureTest`, every scenario as `session.json`'s are played): brief edits taken in a read-only pack, sent in batches of their own, kept when the pack turns read-only |
| `packs/diff.json` | `frontend/src/contracts/packDiffFixtures.test.js` | — | `core-missionpacks` (`PackDiff`: the operations an editor's change is sent as, every case strictly and in order, each rebuilt with `PackOps`, and every `sameData` pair; the `webBug` cases and pairs are not copied and have tests of the right behaviour; `PackDiffFixtureTest`) |
| `packs/shared.json`, `packs/describe.json`, `packs/edit.json` | `frontend/src/contracts/packSharedFixtures.test.js` | — | `core-missionpacks` (`PackLz`, `PackRoutes`, `PackPoints`, `PackSentences`, `PackEdit`: what is each person's own, the history's sentences and new items' names, how one edit is put together; every case, the `webBug` ones not copied and tested for the right behaviour; `PackSharedFixtureTest`, `PackDescribeFixtureTest`, `PackEditFixtureTest`) |
| `packs/settings.json` | `frontend/src/contracts/packSettingsFixtures.test.js` | — | `core-missionpacks` (`LzPackKind`, `RoutePackKind`, `PackDiff`: each setting's item read and written back unchanged, the web's operations for it strictly and in order, and what the port sends instead, kept whole, rebuilding the same item; `PackSettingsFixtureTest`) |
| `packs/history.json` | `frontend/src/contracts/packHistoryFixtures.test.js` | — | `core-missionpacks` (`PackHistory`: a pack's log read as the history's lines, every case, its events read strictly as the server's; `PackHistoryFixtureTest`) |
| `packs/session.json` | `frontend/src/contracts/packSessionFixtures.test.js` | `backend/tests/test_openapi_contract.py` (`PackSessionFixtureTests`: every input is what `openapi.yaml` says the server sends) | `core-missionpacks` (`PackSessions`: every scenario step by step, with the whole session, what is visible, each answer and the `dropped_versions`, strictly: null kept apart from absent, keys in JavaScript's order; `PackSessionFixtureTest`) |
| `charts/coverage.json` | `frontend/src/contracts/chartWordsFixtures.test.js` (as `words.json`'s input) | `backend/tests/test_charts.py` (`CoverageFixtureTests`: its outlines are what the build makes of the committed ones, its charts what the catalog says; `UPDATE_CONTRACTS=1` regenerates) | `ChartWordsFixtureTest` (`feature-map`, as `words.json`'s input) |
| `charts/words.json` | `frontend/src/contracts/chartWordsFixtures.test.js` (`UPDATE_CONTRACTS=1` regenerates) | — | `ChartWordsFixtureTest` (`feature-map`) |
| `viewer3d/*.json` | `frontend/src/contracts/viewer3dFixtures.test.js` | — | `core-scene3d` (the route scene, the compass, the terrain tiles), `core-data` (the build flow) |
| `viewer3d/tileset/` | — (py3dtiles's own output, by `contracts/scripts/tileset_fixture.py`) | `backend/tests/test_network_fixtures.py` (served as the recorded tileset) | `core-scene3d` (`TilesetReader`, `PntsReader`) |
| `viewer3d/geodesy.json` | — (PROJ's own transform, by `contracts/scripts/geodesy_fixtures.py`) | — | `core-scene3d` (`geodeticToEcef`, `ecefToGeodetic`, `LocalFrame`) |

iOS reads the same files through `CoreTesting` (`ios/Packages/EZPZCore`, found from its own path, `EZPZ_CONTRACTS` to name another
folder). So far: in I0 `formats/number_text.json` (`CoreJS`'s `JsNumber.toText`), `workspace/doghouses.json`'s `jsParse`
(`JsNumber.parseInt`, `parseFloat`), and every JSON fixture here read and written back unchanged by `JSONTree`; in I1 `mgrs/*` and `coords/*`
(`CoreGeo`), `workspace/*`, `symbols/sidc.json`, `aircraft/limits.json`, `localpoints/match.json` and `threats/sets.json` (`CoreModel`), and
`planning/*` (with `backstops.json`, `graphicScale.json` and `controlMeasures.json`), `routes/sketch.json` and `routes/winds.json`
(`CorePlanning`). Each later step names the files it ports to here.

### The `msnx/` fixtures

`*.msnx` are real zip files (the web's template and four files the web's own export
produced, each reduced to the five parts the readers use) and `parse.json` holds what
the web's `parseMsnx` reads from each. `amps_values.json` is the text-to-number step on
its own: the airspeed, wind and metres fields AMPS writes as prose. The `.msnx` bytes
are fixtures too: the web suite fails if a rebuild differs from what is committed, so
the Kotlin reader is always tested on the files the web would produce today.
Everything inside is invented; no file from a real mission. A real, unclassified AMPS
export from the owner would be added as a further case, and is the better test.

### The `viewer3d/` fixtures

The 3D LZ view (`docs/ANDROID_3D_PLAN.md`). The web draws it with Cesium, which cannot be a fixture; everything that decides what it
shows can:

| File | What it pins | Web code |
|---|---|---|
| `routeScene.json` | Where each route's line, curtain, drop lines and labels go, in metres above the ellipsoid: the samples asked for, and the shapes made from each answer (hidden routes, touchdowns, AGL with no MSL, the 50 ft mismatch, missing ground and geoid, a long route sampled coarsely, the labels' text); for each answer the sphere *Routes* frames, and a route's colours as Cesium reads them, both from Cesium itself (its CommonJS build, required by the test: never through webpack) | `routeScene.js`, `routeEntities.js`, Cesium's `BoundingSphere.fromPoints` and `Color.fromCssColorString` |
| `compass.json` | How the compass turns and tilts for a camera's heading and pitch, and the heading it shows (`330°T`) | `compass.js` |
| `terrain.json` | Which terrain tile holds a place at each level (Cesium's geographic tiling), and the tiles' size | `terrainProvider.js` |
| `lidarFlow.json` | Finding or building a point cloud while someone waits: every request, how long after the last answer it came, the answer, and what the view shows then, through every answer the server can give | `useLidarTileset.js` |
| `lidarFlowStream.json` | The same lookup by a viewer that frames on `frame` and so asks for a streamed survey (`stream: true` on `resolve` only): what it sends, and what it shows of a streamed answer, a built one and the build flow (docs/DATA_ADMIN_AND_PREBUILT_3D_PLAN.md, Part C). Android holds `LidarBuilds` to it (`LidarBuildsFixtureTest`) | `useLidarTileset.js` |
| `scene.json` | How the view looks and moves (the opening pose, the point sizes, the screen-space errors, the eye-dome lighting, the flights' lengths), the twenty draws Cesium sizes a leaf's points from (`PntsLoader`'s twister from seed 0, from the `mersenne-twister` package Cesium itself uses), and how far back a sphere is framed for views of each shape, wider than tall to an upright phone (`framing`) | `sceneSettings.js`, `framing.js` |

`tileset/` is a LiDAR tileset as the server serves it (`backend/lidar/tiles.py`): a synthetic point cloud converted by py3dtiles 12.1.1, the
build image's version, with `context/` beside it as the thinned ring. Regenerate with `python contracts/scripts/tileset_fixture.py` in the
LiDAR image or a venv with that version; py3dtiles stamps the time it was made, and its previews are random, so a regenerated tileset
differs there and nowhere else.

`geodesy.json` is the earth's frame the 3D view puts everything in: latitude, longitude and height above the ellipsoid to geocentric metres,
from PROJ (pyproj, as the backend pins it; EPSG:4979 to EPSG:4978) at the LZ, the poles, the antimeridian, below the ellipsoid and far above
it. `python contracts/scripts/geodesy_fixtures.py` writes it with the backend's Python, and `... check` fails if the committed file differs.

### The `charts/` fixture

`coverage.json` is what the VFR chart build writes beside its tiles (`docs/VFR_CHARTS.md` §4.5), from C0's prototype: seven charts of the
10-29-2026 edition, every tier (the Atlanta and Washington sectionals, the Atlanta and Baltimore-Washington TACs, the Washington and
Baltimore helicopter charts and the Washington inset), levels 5 to 14. `words.json` is what the web says over it for 24 views (`feature/vfrCharts/vfrCharts.js`'s `chartWords`): which
charts are in view, their editions and expiry, and how far past a chart's own scale the map is. Android is held to it too (`ChartWordsFixtureTest`). The FAA's files are not here (hundreds of
megabytes), so the backend's test rebuilds it from its own editions and counts over the committed outlines: an outline changed, or the
way they are simplified, fails it until it is written again.

```powershell
cd backend; $env:UPDATE_CONTRACTS="1"; python -m pytest tests/test_charts.py -k fixture
```

### The `packs/` fixtures

Mission packs (`docs/MISSION_PACKS.md`) are edited through id-addressed operations, and the web's
`frontend/src/feature/missionPacks/` is the reference for every step a client takes. The native apps' pack
sync is held to these files:

| File | What it pins | Web code |
|---|---|---|
| `ops.json` | What one operation does to a pack's items (the server applies it the same way) | `packOps.js` |
| `ops-brief.json` | The same, for the `brief` kind | `packOps.js` |
| `ops-threatset.json` | The same, for the `threatset` kind | `packOps.js` |
| `threats.json` | A set of threats in a pack: its shared part, an item read for the map, the history's sentence, a new set's operation | `packThreats.js` |
| `session-brief.json` | `session.json`'s rules for brief edits: taken in a read-only pack, their own batches, kept when the pack turns read-only | `packSession.js` |
| `diff.json` | The operations an editor's change to an item is sent as, in order | `packDiff.js` |
| `edit.json` | One change as sent: the rename, the operations that bring an old item to today's shape, the change, one sentence on each | `packEdit.js` (`composeEdit`, from `usePackItemSync`) |
| `shared.json` | What of an item is each person's own and never sent; a set's points made ready; the name and library form of a person's own version of an item ("NAME (my edits)"); the shape an editor gives an LZ/PZ or route set it opens, which the reshape in `edit.json` brings an older item to | `packLz.js`, `packRoutes.js` (with `useLzWorkspace.normalizeLzDiagram` and `useRouteSketch.restoreSketchRoute`), `usePackPoints.js`, `packSentences.js`, `packActions.js` |
| `describe.json` | The history's sentences, who a person is in them, and how a new item is named and made | `packLz.js`, `packRoutes.js`, `usePackPoints.js`, `packSentences.js`, `packActions.js` |
| `session.json` | How an open pack is held: edits made here, batches, the server's events and refusals, reloads, what is shown, and what is kept when the pack will not take an edit | `packSession.js` |
| `settings.json` | Every setting of a planning graphic or a route the web makes in a pack, as the item before and after it and the operations sent for it, made by the web's own code | the graphics' hooks through `useLzWorkspace`'s reducer as `App.js` wires them, `sketchOps.js` and `routeWinds.js` as `useRouteSketch` applies them, `packDiff.js` |
| `history.json` | How a pack's log is read as its history's lines: one line for each change, however many operations it went to the pack as (a doghouse turned is two, an analysis five), never across where "new since you looked" starts | `packHistory.js` (the Pack panel's History, `ui/PackPanel.jsx`) |

- **`webBug: true`** marks a case that pins a known web bug, kept because the web is the reference until it
  is fixed and the file regenerated (`AGENTS.md` §15): a sentence or name cut through an emoji (a lone
  surrogate the server cannot store), fields read through JavaScript's prototype in `packDiff.js`, and in
  `shared.json`'s shapes a field a newer version wrote, which the web drops (a port keeps it), and a route
  the web's shape leaves out while its editor keeps it. A port's test finds them by the mark and does not
  copy them; the web suite fails if a mark no longer matches a bug, so each goes when the web is fixed.
- A key missing from a case is JavaScript's `undefined`. In `session.json` an absent key and a null one are
  different (the session builds some shapes narrower than the server's types); each file's `description`
  says how to read it.
- `session.json` is written with values up to 800 characters on one line and longer ones broken up, so a
  regenerated scenario diffs step by step.

```powershell
cd frontend
$env:UPDATE_CONTRACTS="1"; npx vitest run src/contracts/pack
Remove-Item Env:UPDATE_CONTRACTS; npx vitest run src/contracts/pack src/feature/missionPacks
```

### The `network/` fixtures

`responses.json` is what the server really answered, recorded from its own code by
`backend/tests/test_network_fixtures.py`: sign-in (native and web), the refresh rotation (including a repeat
inside the grace period and a spent token after it), sign-up, verification, password reset and the `.mil` gate
(each with its refusals and a real 429), saved LZs, the conflict and error shapes, the change feed,
aircraft profiles and account deletion. Each response of a route that `openapi.yaml` describes is also checked
against it as it is recorded, so the spec cannot lag the server. Tokens, timestamps, generated ids and the server version are replaced by
placeholders, so the file is stable. The native clients decode every body with their own types (strictly: an
unknown field fails there) and replay the bodies against a mock server to test their auth and retry logic. A
change in what the server says fails the backend test until the file is regenerated, and then the clients'
tests show what they have to follow.

```powershell
cd backend; $env:UPDATE_CONTRACTS="1"; python -m pytest tests/test_network_fixtures.py
```

### The `places/` fixtures

The place search (`docs/PLACE_SEARCH.md`): the server builds one SQLite index of the FAA's airports, heliports,
navaids and fixes (NASR) and USGS's place names (GNIS), and answers `POST /api/places/search` from it; Android is to
search its own copy of the same file. `sources/` holds real rows, unchanged, from the 10-29-2026 NASR cycle's CSV
extract and GNIS's file of 2026-11-02 (north Georgia round Blairsville, Civil and Census rows that must be left out,
a river listed in two states, towns named alike in nine states, a parish, a borough, a city of its own, a
territory). `places.sqlite` is what `backend/places/index.py` builds from them (a fixed build time), and
`queries.json` what `backend/places/search.py` answers over it, in order, as the API says each place.

```powershell
python contracts/scripts/place_fixtures.py write   # after a change to the reader, the index or the ranking
python contracts/scripts/place_fixtures.py check   # the backend test runs this
```

`check` rebuilds the index from `sources/` and asks every query of it and of the committed file; it compares
answers and meta, never bytes. The index's schema (`index.SCHEMA`) is in its meta: a reader of another schema must
not read it.

### The `sqlite/` fixtures

`.LPS` and `.ths` files are SQLite databases, and the web and the apps each read them with a small
reader of their own, so the reader needs a reference that is not itself: **SQLite**. `tables.json` is
every table of every file as Python's `sqlite3` reads it, and both readers are held to it, including
a table three b-tree levels deep, a value spread over overflow pages, and one value of every
storage class and integer width, positive and negative. `parse.json` files are then what the web's
parsers make of those files.

- `threats.ths` is written by the backend's own exporter (`backend/ths_export.py`), so the reader is
  tried on real exporter output and the native exporters are held to its rows (`threats/export.json`
  has the inputs; the rows are `tables.json["threats.ths"]`).
- The `.LPS` files are synthetic (a `Points` table with SpatiaLite POINT blobs). A real, unclassified
  `.LPS` and `.ths` from AMPS would be the better test and are added here when the owner has them.
- `check` compares *content*, never bytes: the bytes of a SQLite file carry the version of SQLite that
  wrote them, so they differ between machines while meaning the same.
- `utf16le.db` and `utf16be.db` are for the native readers only; the web's reader assumes UTF-8.

```powershell
python contracts/scripts/sqlite_fixtures.py write    # regenerate the databases and tables.json
python contracts/scripts/sqlite_fixtures.py check    # needs nothing but Python
```

## Changing a fixture

Fixtures change only when someone regenerates them, and the diff is reviewed like
code — a changed number is a changed plan on a crew's kneeboard.

```powershell
# MGRS (needs pygeodesy, as pinned in backend/requirements.txt)
python contracts/scripts/mgrs_fixtures.py write
python contracts/scripts/mgrs_fixtures.py check    # regeneration check: text exact, numbers to 1e-12, ~20 s

# Everything the web app is the reference for
cd frontend
$env:UPDATE_CONTRACTS="1"; npx vitest run src/contracts
```

Without `UPDATE_CONTRACTS`, the web suite *fails* if the committed fixture differs
from what the web code produces. So a formula change cannot reach `develop`
without the fixture diff in the same PR — and the Android tests then fail until
`core-planning` follows.

## Conventions

- **Format.** JSON, one case per line, so a regenerated file diffs case by case.
  Bulk tables are `columns` plus arrays; small ones are objects.
- **Tolerances** are stated inside each file (`tolerance`, `toleranceDeg`) and
  are the loosest the plan promises. Exact outputs (grid strings, formatted text,
  integer capacities) are compared exactly.
- **Not-a-number and absent values** are written `null`, so every language reads
  the same thing.
- **Clock times** are the local time-of-day on the plan's date, on dates without a
  daylight-saving change.
- **No clock, no randomness.** A case that omits a timestamp or an id would make the
  web read the clock or invent a random id, and the fixture could never be
  reproduced. While a fixture is built those throw, so give each case what it needs.
- **Never hand-edit a fixture.** Change the reference or the generator and
  regenerate.
- **No real data.** Everything here is invented or public. Nothing from a real
  mission, no CUI. Real, unclassified AMPS files for round-trip tests come from
  the owner and are added deliberately.
- `openapi.yaml` is the other half of this folder: the routes the apps call, one at
  a time as each arrives. The mission-pack routes are described ahead of any client and
  held by `backend/tests/test_packs.py`. `backend/tests/test_openapi_contract.py`
  holds the server's responses to it and fails on an added, removed or retyped
  field. Changes are additive within an API major (its `info.version`): store builds
  stay in the field for months. `scripts/api_version.py check --base <branch>` fails
  on a breaking change whose major did not move, and on a client build that supports
  no major the server serves; `bump` writes the version a change calls for (AGENTS.md §6).

## Known limits

- **MGRS covers 80°S–84°N** (UTM). The polar caps use UPS, which no landing zone
  needs. The web, Android and iOS answer "no answer" there; the server's
  `/api/convert-grid` could parse a UPS grid, but the web never sends one (its
  grid pattern requires a zone number).
- The inverse accepts any even number of digits, as PyGeodesy does. Past ten
  digits the square is smaller than a metre.

## Design tokens

`tokens/tokens.json` is the one place a colour, a spacing step or a type size is decided. The clients keep the same
names, so "primary" or "touchTarget" means the same on every platform. `scripts/tokens.py write` generates the Android
`Tokens.kt` and the iOS `Tokens.swift` (`ios/Packages/EZPZCore/Sources/DesignTokens`), and `tokens.py check` fails if either is
stale; CI runs it, and `ios.yaml` too.

The palettes start from the web app's colours (the navy `#092137` app background, the blues, and its red, amber and
green). The **night** palette is dimmed and red-shifted for a night cockpit. Android's `TokenContrastTest` holds every
palette to WCAG contrast (4.5:1 for text, 3:1 for icons and large text), so a colour edit that would be hard to read
fails there; the first run of that test found two real problems in the first draft.

```powershell
python contracts/scripts/tokens.py write
python contracts/scripts/tokens.py check
```
