# Checkpoint suggestions — plan

Status: **a spike; nothing is built.** It waits on the owner's answers to §12. Where this plan and the code disagree once something is
built, the code wins (AGENTS.md §16).

The owner asked, after their company planned a tactical mission with EZ/PZ:

> Is there a way that we can include an AI model or something on the server that (with an option in settings to turn on/off, default
> to off) can analyze the area and recommend better checkpoints/RP's when they are created. The goal would be creating suggestions for
> easy to see terrain features, etc that aid in planning. ACP's and RP's should generally be chosen on easily identifiable features to
> aid in navigation if your gps is compromised.

This file compares three ways to do it, measures the first on a sample route (§10), and recommends one.

**In short.**
- **Yes, and the first version needs no model.** What makes a feature a good checkpoint is mostly what it *is* (a dam, a lake, a bridge,
  a lit tower, a summit), how big it is, whether the inbound leg can see it, and whether anything like it is near. Open map data and our
  own DEMs hold all of that. Plain rules over them (§3.1) can rank the features round a checkpoint, say why in words, and never suggest
  a feature that is not in a source.
- **The rules are cheap where the data is local.** Once the features are on the server, finding and ranking them round a checkpoint took
  under 0.1 s in the spike (§10). Asking OpenStreetMap's public Overpass API instead took 29–55 s a checkpoint, so the data has to be built
  into a file on the server, as the place index is.
- **A local vision model** (§3.2) would run on the VM's CPU, but slowly, and small models read overhead imagery poorly. It would need a
  service of its own, as the LiDAR builds have. Not now; perhaps later, as a second opinion on the top few.
- **A cloud model** (§3.3) would judge best and explain best, but the route goes to a third party. That is the owner's decision (§8);
  this plan does not recommend it.
- **Where it shows**: when a checkpoint or RP is made, up to three suggestions round it, on the map and in the route's plan. *Move here*
  moves the point onto the feature and names it, as typing a local point's name does today. Nothing moves by itself.
- **On and off**: a switch on each person's account, off by default, behind a new entitlement that only admins and ticked testers have at
  first (§6).
- **Judged on real routes**: the owner's company's routes, with each crew's own checkpoints as the answer key (§9).

---

## 1. What a crew gets

1. A crew makes a checkpoint (ACP) or an RP, in any of the ways the app makes one:
   - the web's right-click *Designate point as* (`App.jsx`), or finishing a sketch, which names the SP and RP by itself (`sketchOps.js`);
   - *Add point here* in the route's plan (`AddRoutePoint.jsx`, `insertNamedPoint`);
   - on Android, the held point's type chips (`PointTypeChips`).
2. If their switch is on, the app asks the server for suggestions round that point. While the point is held, up to **three** show:
   - **on the map**: a numbered ring on each feature, and a faint line from the point to it;
   - **in the route's plan**: under the point's card, one line each, for example
     *1 · Lake, 24 ha · 750 m NE · in view from the last 1.5 km of the leg · reads by day and under NVGs · power line 280 m off*
     (S-EP's best in the spike, §10).
3. ***Move here*** puts the point on the feature: `renamePoint(route, id, name, coords, chartElevationFt)`, the same step a local point's
   name makes today, so it is **one step to undo**.
   - It keeps a name the crew gave the point. It offers the feature's name only in place of a made-up one (`.CP3`).
   - In an imported mission the move is written into its file, as any move is.
   - In a mission pack it is an ordinary change, sent and logged. A read-only pack offers no *Move here*.
4. ***Not these*** puts them away for that point.

**What the app never does:**
- move a point by itself;
- save, sync, send to a pack or export a suggestion. Suggestions are each person's own and live only while the point is held.

**Later, not in the first version:**
- **A catching feature**: a road, river or ridge that crosses the leg just past the checkpoint, so a crew that overflies the checkpoint
  knows it. The LZ/PZ's backstops (AGENTS.md §4, *Planning graphics*) are the same idea at the far end of a route.
- Suggestions for the SP, and for shaping points a crew wants to make named.

---

## 2. What makes a good checkpoint

The owner's rule is the brief: checkpoints and RPs on features easy to identify, so a crew can navigate with GPS gone. Army doctrine
says what that means in practice. **TC 3-04.4, *Fundamentals of Flight* (July 2022), chapter 4, *Rotary-Wing Night Flight*,** has a
section on terrain interpretation. Read from its public excerpt (an NTSB docket), paraphrased with its paragraph numbers:

- **Size and shape.** Large structures and terrain features, such as towers, are easier to recognise at night than small objects (4-107).
  A bend in a river or a prominent hilltop has a shape of its own (4-108).
- **Range.** An object a crew can recognise by its shape and size at 1,500 m in high light may not be recognisable at 500 m in low
  light (4-121).
- **Shadow.** NVGs see little inside a shadow, and even large objects can be lost in one (4-113).
- **Seasons.** Bare trees show small streams, which summer foliage hides (4-130, 4-134). Snow can hide a road intersection: tie it to a
  power line, a fence line or a cut through the woods instead. Frozen lakes and small rivers become unrecognisable (4-133).
- **Rolling, wooded terrain** (most of north Georgia): dirt roads and farm structures are the clearest man-made features; rivers and
  sharp changes in elevation are the clearest natural ones (4-141).
- **Mountains**: their textures can hide towers and wires (4-140).
- **Cultural features:**
  - Roads are not good checkpoints, but make excellent barriers beside one (4-150).
  - An intersection plotted accurately can serve, once the roads' kinds and headings confirm it is the right one (4-151).
  - A bridge is good if it stands up from its surroundings or its surface contrasts with them (4-152).
  - Railroads are poor unless they run through open fields (4-153).
  - Isolated, large or light-coloured buildings are excellent; small dark ones are not (4-154).
  - Western cemeteries, with their light headstones, contrast well (4-155).

The circular's own text on choosing checkpoints and release points could not be read here: the public copy of the whole PDF did not
extract. A secondary summary says the SP and RP sit 3–8 km from the PZ or LZ; that is unconfirmed (§12, Q9).

**What the rules take from it:**
- **Base scores by kind** follow 4-150 to 4-155 (§5): bridges and lakes high, intersections modest, railroads low.
- **Relief and height count**: a summit's relief, a tower's height, a bridge's span.
- **In view, and close enough to recognise**: line of sight from the last 1,500 m of the inbound leg (4-121). On a low-light night, the
  features within 500 m. The brief already computes the night's illumination (`light.js`), so the rules can be told it.
- **No two alike near**: 4-151's check for "the correct intersection", as a rule.
- **Wires are hazards, never suggestions.** A power line's cut through the woods is still a cue to tie a checkpoint to (4-133). The
  rules say a line is near and leave the judgement to the crew.
- **What the sources lack**: buildings' size and colour (OSM has some buildings and few colours), farm structures, dirt roads by their
  contrast. Cemeteries are in OSM (`landuse=cemetery`) and would be a kind to add.

---

## 3. Three ways to do it

| | §3.1 Rules over open data | §3.2 A local vision model | §3.3 A cloud model |
|---|---|---|---|
| **Judges from** | What each feature is, its size, height and lights, the DEM | Imagery of the area | Imagery and text, with wide knowledge |
| **Says why** | Yes, from the data, in fixed words | Weakly; it may make a reason up | Well; it may still make one up |
| **Can suggest a feature that is not there** | No: every suggestion is a row of a source | Yes | Yes, less often |
| **Time a checkpoint** | Under 0.1 s once the data is local (§10) | About 30 s to a minute an image on the VM, so minutes a checkpoint (an estimate, §3.2) | Seconds to tens of seconds (not measured) |
| **Server memory** | Tens of MB | 3–5 GB for a 3–4B model | None |
| **Disk** | About 1 GB of features for CONUS (estimate, §4.7) | 3–4 GB a model | None |
| **Works with no internet on the server** | Yes, once built | Yes | No |
| **The route leaves EZ/PZ** | No | No | **Yes** |
| **Running cost** | None | None; CPU time | Per call (§3.3) |
| **New dependencies** | An OSM reader (§12, Q5) | A model runner and a model, in a service of their own | Anthropic's SDK, an API key |
| **Testable to the metre** | Yes: fixtures, as the place index is | No: answers vary | No: answers vary |

### 3.1 Rules over open data (recommended)

A build, in a process of its own, collects candidate features from the sources in §4 into one SQLite file with a spatial index. A
request for a checkpoint:
1. reads every candidate within a radius (1.5 km to start) of the point;
2. measures each one (§5): what it is, how big, whether the inbound leg sees it from the planned altitude, whether anything like it is
   near, whether a power line is beside it;
3. scores it twice, by day and under NVGs, and answers the best three with the reasons in words.

**Why it comes first:**
- **A crew must be able to trust a suggestion.** A rule can say why: *a 24 ha lake, 750 m NE, in view from the last 1.5 km of the leg,
  nothing like it within 1.5 km*. Each word comes from a source, and nothing is made up (AGENTS.md §14: *never invent a value for "no data"*).
- **It fits the VM.** A query is milliseconds and a few MB. The build is a background job, as the place index's is (§6).
- **It can be held to fixtures**, as the place search is, so the web, the server and later Android agree, and a change is reviewed.
- **It can go to the device later**, as the place index will, so a FARP with no signal still gets suggestions (§7).

**What rules cannot see:**
- features no source lists: a white church steeple, a quarry, a lone clearing in a forest, a distinctive bend in a river;
- whether a feature is still there, or looks today as the source says (a reservoir drawn down, a new subdivision over a field).

Imagery could fill those gaps later (§3.2, §3.4), once the test set shows they matter.

### 3.2 A local vision model

A small vision-language model, quantized, run by llama.cpp on the VM's CPU, shown NAIP imagery round the checkpoint and asked which
features are easy to see.

Nobody this spike could find has published a measurement on a Zen 2 CPU with four threads. The closest:
- **Qwen2.5-VL 3B on a CPU alone** (llama.cpp on a 12-core ARM board, the Radxa Orion O6; the model at Q5_K_M, its vision encoder at
  F16), from Radxa's own page (docs.radxa.com, *Qwen2.5-VL-3B*):
  - one image, 361 tokens, encoded in **8.4 s**;
  - the prompt, those tokens and the question (375 tokens), read at 16.9 tokens a second: **22 s**;
  - an 80-token answer at 8.5 tokens a second: 9 s;
  - **32 s in all**;
  - about 3.5 GB of buffers: the model 2.1 GB, the vision encoder's work 0.73 GB, the rest 0.45 GB.
- **The files** for a newer 4B model, Qwen3-VL 4B (Hugging Face, `Qwen/Qwen3-VL-4B-Instruct-GGUF`): 2.5 GB at Q4_K_M, and 0.45 GB for
  its vision encoder at Q8.

**On the VM, by estimate:** an image's worth of tokens is read before a word is answered, at tens of tokens a second on four threads.
So **about 30 s to a minute an image**, and one to a few minutes a checkpoint at the detail a 1.5 km circle of NAIP needs (a 1,024-pixel
image of it is 1.5 m a pixel). It would be measured only if K6 (§11) comes, and never on production.

**How small models read overhead imagery:**
- **GEOBench-VLM** (arXiv 2411.19325), a benchmark of geospatial questions: the best model it tested, LLaVA-OneVision, answers 41.7% of
  its multiple-choice questions right.
- Fine-tunes for remote sensing exist (TinyRS-R1, arXiv 2505.12099, built on the 2B Qwen2-VL), but none this spike found is packaged
  for llama.cpp.

A small model shown NAIP is likely to say *a lake* and *a road*, which the data already says, and to misjudge what it cannot measure:
height, line of sight, what is alike nearby.

**On this VM** (4 vCPU and 16 GB, no GPU; SAM already holds about 1 GB in the one gunicorn worker, and the VFR chart builds and the
place index builds share the CPU):
- **It cannot run in the API's process.** A run holds every core for tens of seconds or more, and the API has one worker (AGENTS.md §9).
  It would be a service of its own, as the LiDAR build service is: its own container with a CPU limit, a queue of one, the API forwarding
  requests to it, never public.
- **Memory fits; CPU is the limit.** A 3–4B model at Q4 with its vision encoder wants 3–5 GB, which the VM's 16 GB holds beside SAM.
  But a run holds every core for about a minute an image, so the API, the chart builds and the place builds would crawl while one ran.
  It would need its own CPU limit (two cores, at half the speed again), or cores on the host the VM does not use.
- **Its answers are not the rules'.** It reads pixels and has no idea what the DEM says about line of sight. It would at best re-rank the
  rules' candidates, not replace them.

**Not now.** Worth trying only if the test set (§9) shows the rules miss features crews pick from what they see. Then it is measured
first on the owner's machine, then on a copy of the VM.

### 3.3 A cloud model

Anthropic's Claude, called by the API with the candidates the rules found and NAIP imagery round the checkpoint, asked to rank them and
say why in a crew's words. Facts from Anthropic's model list (as of 2026-11-03):

| Model | Input, per million tokens | Output, per million tokens |
|---|---|---|
| Claude Opus 5.5 (`claude-opus-5-5`) | $4.00 | $20.00 |
| Claude Sonnet 5.5 (`claude-sonnet-5-5`) | $2.00 | $10.00 |
| Claude Haiku 5.5 (`claude-haiku-5-5`) | $0.10 (prompts to 100K tokens) | $0.50 |

**What one checkpoint would cost** (an estimate, not measured): four NAIP images of 1,024 pixels square, at about one token for each
28 × 28 pixels (about 1,340 tokens an image), and the candidates as text, about 8,400 tokens in; about 800 tokens out.
- Opus 5.5: about $0.05 a checkpoint, $0.40 for a route of eight.
- Sonnet 5.5: about $0.025 a checkpoint, $0.20 a route.
- Haiku 5.5: about $0.001 a checkpoint, $0.01 a route.
- Seconds to tens of seconds a call (not measured).

**What it would add:** wording a crew reads easily, a judgement of what stands out in the imagery, and knowledge no source here holds.
Which of the three models reads overhead imagery well enough would be measured on the test set (§9), not assumed.

**What it costs beyond money:** the route goes to a third party (§8), the API needs an API key (a secret, held server-side, AGENTS.md §2),
a new dependency (Anthropic's Python SDK), and suggestions stop when the internet or the service does.

### 3.4 SAM's part

SAM (`sam_b`) is already loaded. Given a point on imagery, it outlines the region round it: a clearing, a lake, a quarry. It gives a mask,
not a name. It could later measure what the data lacks, for the top few candidates only:
- how big and how sharp-edged a clearing or quarry is, which no map source sizes;
- whether a lake from the data still shows water.

It runs one at a time behind `_sam_lock`, about 9 s an analysis (AGENTS.md §9), so every SAM call for a suggestion would hold up an LZ
analysis. Not in the first version.

**Imagery for either:** NAIP (USDA, public domain, 0.6 m, leaf-on), which the API already fetches for the 3D view's colour
(`lidar/photo.py`). Mapbox's and Esri's imagery come under their own terms; whether those allow feeding them to a model would be
checked before any were.

---

## 4. The data

| Source | What it gives | Licence | Size | Refreshed | Have it? |
|---|---|---|---|---|---|
| **GNIS** (USGS) | Named summits, gaps, ridges, reservoirs, lakes, falls and towns, as points | Public domain | In the place index | With the place index | **Yes**, `backend/places/` |
| **NASR** (FAA) | Airports, heliports, VFR waypoints | Public domain | In the place index | Every 28 days | **Yes** |
| **Our DEMs**, and Terrarium where they stop | Summits and saddles by relief; line of sight | — | Held already | — | **Yes**, `terrain_provider.py` |
| **OpenStreetMap**, Geofabrik's extracts | Roads and their crossings, bridges, dams, rail, towers, lakes with outlines, cemeteries, power lines | ODbL (§4.1) | Georgia 359 MB; the US 11.5 GB (`.osm.pbf`) | Daily; monthly is plenty | No |
| **NHD** (USGS), Georgia's GeoPackage | Waterbodies with outlines and names; flowlines joined into a network, so confluences; dams | Public domain | Georgia 725 MB zipped | **Frozen since 2023** (§4.2) | No |
| **3DHP** (USGS) | NHD's successor, drawn from the 3DEP elevation | Public domain | CONUS only: an 11.9 GB geodatabase (FY26) | Each fiscal year | No |
| **FAA Digital Obstacle File** | Towers and other obstacles: AGL and MSL height, lighting, marking, accuracy | US government data; no licence found | 20.8 MB zipped CSV, the whole US | Daily | No |
| **USGS LiDAR**, where the API streams it | Tree height, so the canopy allowance is measured, not 20 m | Public domain | Streamed by area | — | **Yes**, the 3D view and the surveys |
| **NAIP** (USDA) | Imagery, for §3.2–§3.4 only | Public domain | Fetched by area | Every 2–3 years a state | **Yes**, `lidar/photo.py` |

Sizes were read from the hosts on 2026-12-06.

### 4.1 OpenStreetMap

**What it adds that nothing else here does:** road crossings and their roads' classes, bridges, rail crossings, towers' places, lakes'
outlines (GNIS gives a lake only as a point), cemeteries. The spike's tags (§10) are OSM's documented ones: `bridge=yes` on a road's
segment, `waterway=dam`, `railway=level_crossing`, `man_made=mast` or `tower`, `natural=water`, `natural=peak` and `saddle`,
`power=line`.

**Its licence is the ODbL** (opendatacommons.org/licenses/odbl/1-0), with the OSM Foundation's community guidelines on how to read it:
- **Credit:** *© OpenStreetMap contributors*, linked to openstreetmap.org/copyright, wherever a suggestion from OSM is shown (§4.3).
- **A suggestion shown to a crew is a *Produced Work*** (§4.5(b)); making one does not by itself make a database.
- **The features file is a *Derivative Database*.** Use inside one organisation is not public (§4.5(c)), but EZ/PZ's users are not the
  owner's organisation, so its suggestions are used publicly. Then §4.6 applies: whoever receives them may have, free, either the file's
  OSM part or the method of making it from OSM (the build's code).
- **Sent to Android as a download**, the file itself is used publicly, and its OSM part must be under the ODbL (§4.4).
- This is the plan's reading of the licence, not legal advice.
- **Mixing sources.** Under the *Horizontal Map Layers* and *Collective Database* guidelines, a kind of feature that is all OSM, or all
  not OSM, in a region keeps the others free of share-alike. Mixing sources within one kind (lakes from NHD and OSM together) brings the
  whole kind under it.
- So the plan keeps OSM's rows apart, by kind: lakes and confluences from NHD, roads, bridges and rail from OSM, towers from the FAA. The
  OSM part can then be offered under the ODbL without the rest (§12, Q6).

**Not the public Overpass API.** The spike used it, and its wiki says plainly that the main instance "is for use by the OSM community
only" and that "usage in commercial apps and websites is against the usage policy in pretty much all cases". It is also slow (29–55 s a
query, §10), and every checkpoint asked about would go to a third party (§8). The build reads Geofabrik's extracts instead.

**Reading an extract needs a library the backend does not have** (§12, Q5): pyosmium (BSD), or the `osmium-tool` program, or Geofabrik's
shapefiles and a shapefile reader. Or the build could run in the LiDAR build service's image, which has GDAL.

### 4.2 Hydrography: NHD now, 3DHP later

USGS retired the NHD in October 2023. It and NHDPlus HR "are no longer updated and maintained" but stay downloadable for reference
(usgs.gov, *Access 3DHP data products*). Its successor, 3DHP, is published as web services, updated quarterly, and a downloadable
product updated early each fiscal year. The download comes only as CONUS (11.9 GB) and Alaska; there is no state file.
- **Start with NHD's state GeoPackages.** Each is a SQLite file Python reads with no new library; frozen is fine for lakes, rivers and
  where they meet, which change slowly.
- **3DHP later**, once a file by state exists or the CONUS one is worth reading once a year.

### 4.3 The FAA's obstacle file

The daily file (`aeronav.faa.gov/Obst_Data/DAILY_DOF_CSV.ZIP`, 20.8 MB) lists each obstacle's place, kind, AGL and MSL height,
lighting, marking and the accuracy of each. It is the right source for towers: their height and whether they are lit decide how they
read at night (4-107). Two cautions:
- **It is built round obstacles over 200 ft AGL**, and lower ones near airports with approaches. A 150 ft tower in the hills is mostly
  not there.
- An obstacle is a hazard as much as a checkpoint. A tower is suggested only with its height, lighting and the wires that may run
  from it said beside it.

### 4.4 Landforms from our DEMs

Summits and their relief come from the DEMs the API already reads (local USGS 1/3″ where it has them, Terrarium elsewhere): the spike
finds local maxima with 60 m of relief within 1 km. GNIS names many of them, and a summit with a name can be briefed. Saddles, ridge
ends and river bends could be found the same way later.

### 4.5 LiDAR

Where the API streams USGS LiDAR (AGENTS.md §13), it knows the canopy's height. The spike uses a flat 20 m. A real canopy makes line of
sight right at low altitude, where a few metres of trees decide it. Later, and only where LiDAR is.

### 4.6 One file, built by the server

The build joins the sources into one SQLite file:
- one row a feature: kind, name, place, its outline's size, its height or relief, lit or not, the source and its licence;
- an R*Tree index on the place.

Where two sources describe one feature (an NHD lake GNIS names, a dam in OSM and NHD), the build joins them by place and kind, keeps one,
and takes the name from GNIS.

### 4.7 Size

Not measured. The candidates are counted in the millions for CONUS: road crossings above residential, about 92,000 dams, hundreds of
thousands of lakes over 2 ha and of obstacles, tens of thousands of named summits. At about 100 bytes a row with its index, that is
**about 1 GB for CONUS, and tens of MB for a state** (an estimate). K2 (§11) measures it on the owner's states first.

---

## 5. The rules

For each candidate within the radius, the request works out:

| Measure | How | Why |
|---|---|---|
| **Kind** | From the source: lake, dam, bridge, confluence, road intersection, rail crossing, town, airfield, tower, summit, gap, VFR waypoint | Each kind has a base score by day and under NVGs (the table below), to be tuned on the test set |
| **Size** | A lake's area, a summit's relief within 1 km, a road's class, a tower's height | Bigger reads from further |
| **In view from the inbound leg** | Line of sight from points every 100 m along the last 1,500 m of the inbound leg (TC 3-04.4 4-121's range for recognising a feature by its shape in high light; 500 m in low light), at the planned altitude (the route plan's altitude for the arriving leg, AGL or MSL), to the feature's top, over the DEM plus a canopy allowance (20 m in the spike) | A dam hidden behind a ridge is no checkpoint for that leg (§10, ACP2) |
| **Alike near** | Others of its kind within 1.5 km | Eighteen subdivision crossroads within 1.5 km are one confusing feature, not eighteen good ones (§10, TRACK) |
| **Distance** | From the point, and off the leg | A suggestion far off the leg changes the route |
| **Hazards** | A power line or tower within 300 m | Said beside the suggestion, and never a reason to suggest it. Wires are hard to see by day and nearly invisible under NVGs |
| **Name** | The source's name, else what it is | A named feature can be briefed and found on a chart |

The spike's base scores, as guesses for the test set to correct (by day / under NVGs, 0 to 1):

| Kind | Day | NVG | Note |
|---|---|---|---|
| Lake or reservoir, 2 ha or more | 0.90 | 0.90 | Water reads by day and under NVGs |
| Dam, with its lake | 0.90 | 0.80 | |
| Airfield (a runway) | 0.85 | 0.80 | |
| Bridge, a road over a river | 0.80 | 0.70 | 4-152 |
| Town | 0.70 | 0.90 | Lights at night |
| Confluence of two named rivers | 0.70 | 0.60 | 4-141 |
| Road intersection | 0.55 | 0.45 | Weighted by the two roads' classes; 4-151: only if plotted accurately |
| Rail crossing | 0.40 | 0.30 | 4-153: railroads are poor unless in open fields |
| Summit, by relief | 0.60 | 0.50 | 4-108, 4-141 |
| Gap | 0.45 | 0.35 | |
| Tower | 0.40 | 0.85 | 4-107. When lit; unlit, far lower at night |

A feature's score by day is its kind's base × its size × (0.4 + 0.6 × the share of the leg it is in view from) × its nearness × 1 / (1 +
half the number alike near). The NVG score uses the NVG base. The spike orders by the sum of the two; the real one would take the
mission's time (the brief knows it) and use one or the other.

---

## 6. Where it runs, and who has it

**The features file** is built as the place index is (`backend/places/`, docs/PLACE_SEARCH.md §0): in a process of its own at low
priority, never in the API's interpreter, waiting while an analysis runs, into a folder of its own (`FEATURES_DIR`, a persistent mount,
one per deployment), the new build checked against the last (counts by kind within 5%) and switched to only then. Two builds are kept.
It refreshes when its sources do (§4): OSM extracts daily but needed far less often, monthly is plenty; the FAA's obstacle file
daily; GNIS and NASR already refresh with the place index.

**The request** (`POST /api/checkpoints/suggest`, web only to start and so not in `contracts/openapi.yaml`, as the place search began):
- in: the point, the point it is flown from, the planned altitude and whether it is AGL or MSL, the radius, the kind of point;
- out: up to three suggestions, each with its kind, name, place, distance, bearing, share in view, the reasons in words, any hazard, and
  the sources to credit;
- answered in the API's process: it reads the file through SQLite's R*Tree (in Python's standard library) and the DEM through
  `terrain_provider.load_best_terrain`, as the slope analysis does;
- **the place is never logged**, sent in a POST body, never a URL, as the place search's text is.

**Who has it:**
- a new entitlement, `checkpoint_suggestions`, in `entitlements.DEFAULT_OFF`: admins and the testers an admin ticks, until it is judged
  good enough (§9);
- **and** a switch each person turns on, off by default, as the owner asked: *Suggest checkpoints* in the account menu, kept on the
  account so it follows them from the web to Android (`User.notification_settings` is the precedent of settings kept on the account).

Both, because they answer different questions: the entitlement is who *may* (off until it is ready); the switch is who *wants* (some
crews will not want suggestions they did not ask for). An entitlement alone would turn it on for everyone the day it launches.

**If a cloud model is ever added**, it gets a third, separate switch, worded to say the route goes to Anthropic, off by default. It is
never folded into *Suggest checkpoints*.

---

## 7. Offline

- **The web** needs the server for everything; suggestions are one more request. Without an answer the point is simply made, with no
  suggestion; nothing waits on it.
- **The server** needs no internet for the rules once the file is built. Only the builds fetch.
- **Android, later**: the features file could go to the device as the place index will (docs/PLACE_SEARCH.md §7), but line of sight needs
  a DEM on the device too, which it does not have yet. Until then Android asks the server, and offline it simply has none.
- **A local model** works offline on the server; **a cloud model** does not.

---

## 8. What leaves where, and the cloud model

| Approach | What leaves the server | To whom | Kept |
|---|---|---|---|
| **Rules** (§3.1) | **Nothing.** The checkpoint goes from the browser to our API, as every planning request does | — | Nothing: no log line, no table |
| The rules' builds | That our server fetched public files | Geofabrik, USGS, the FAA | Their ordinary logs |
| **A local model** (§3.2) | The area's box, to fetch NAIP, as the 3D view's colour already does | USGS | Their ordinary logs |
| **A cloud model** (§3.3) | The checkpoint, the leg flown to it, the altitude, and imagery round it. Asked for every checkpoint, **that is the route** | Anthropic | Up to 30 days (below) |
| The public Overpass API (the spike only, never production) | Each checkpoint's place | The OSM community's server | Its logs |

**What Anthropic's own pages say** (read 2026-12-06):
- Commercial API inputs and outputs are deleted from its backend **within 30 days**. The exceptions: a service with longer retention the
  customer controls (the Files API), a zero-data-retention agreement, enforcing its Usage Policy, and the law (privacy.claude.com, *How
  long do you store my organization's data?*, updated 2026-07-01).
- By default, inputs and outputs from its commercial products are **not used to train models** (privacy.claude.com; the Commercial Terms).
- **Zero data retention is available by agreement**, so nothing is stored once the answer is returned (the same page's exception).

**What that means, plainly:**
- EZ/PZ is unclassified only (AGENTS.md §2), so nothing classified would ever be sent.
- But a route is a unit's plan: where it will fly, where it turns, how high, and to which LZ. Even unclassified, with a date and a unit
  beside it, that is the kind of detail operations security protects.
- Sent to a cloud model, it leaves the server the owner runs, crosses the internet (encrypted) and sits on a third party's servers for
  up to 30 days, or not at all under a zero-retention agreement.
- **Whether that is acceptable is not the app's call, nor this plan's.** It is the owner's, and likely their unit's OPSEC officer's.

**If it is ever chosen:**
- a switch of its own, off by default, worded to name Anthropic (§6);
- NAIP imagery only (public domain);
- the least sent: the checkpoint and the last 1,500 m of its leg, never the route's name, an LZ's name, the pack or the person;
- nothing of it logged; no Batches API, which keeps data longer;
- an API key held server-side (AGENTS.md §2), and Anthropic's SDK as a new dependency, asked for first.

---

## 9. Judging the suggestions

The owner's company has routes its crews planned and flew, with checkpoints and RPs they chose. Those choices are the answer key.

**The test set:**
- 20–30 routes, about 150 checkpoints and RPs, from different terrain (mountains, rolling farmland, suburbs, river valleys), by day and at
  night, exported as `.msnx` from AMPS or as route sets from EZ/PZ.
- **Kept off the repository and off any third party.** They are unclassified, but they are a unit's routes. The evaluation runs on the
  owner's machine (or the server), and only its counts are written down.
- Split in two: the rules are tuned on one half and judged on the other, so the numbers are not fitted to the routes that score them.

**Three measures:**
1. **Find it again.** Move each of the crew's points 500–1,500 m in a random direction, ask for suggestions, and count how often the
   crew's own point is within 150 m of the first suggestion (hit@1) and of any of the three (hit@3). This says whether the rules value
   what crews value, without anyone rating anything.
2. **Would you use it.** For 50 of the points, two pilots who did not plan the routes see the top three suggestions and the crew's own
   choice, shuffled and unlabelled, on the map and in imagery, and mark each *good*, *usable* or *no*, once for day and once for NVGs.
3. **Coverage and hazards.** The share of points with at least one suggestion above a threshold; every suggestion within 100 m of a
   power line or tower, read by hand.

**Done when** the owner says the numbers are good enough; this plan proposes hit@3 of two-thirds or better, and two-thirds of the top
suggestions marked *good* or *usable*, as the bar for leaving `DEFAULT_OFF` (§12, Q7).

**The harness** is the spike's script (§10), grown to read the exported routes and write the counts. It stays out of the app.

---

## 10. The spike's prototype, and what it measured

`tools/spikes/checkpoint_candidates.py` (not part of the app) ranks the features round each checkpoint and RP of the brief's fixture route
ALDERAAN (`contracts/fixtures/brief/compile.json`: four named points in north Georgia, 2,500 ft MSL). It takes OpenStreetMap from the
public Overpass API (one query a checkpoint) and heights from AWS Terrarium tiles at zoom 12 (about 32 m), and uses §5's rules. Run on
2026-12-06 from the owner's Mac:

```
backend/venv/bin/python tools/spikes/checkpoint_candidates.py --radius 1500
```

**The fixture's points were placed by hand for tests, not on features**, so this measures what the data holds round a point, not how well
the rules match a crew. That is §9's job.

| Point | Ground | OSM elements | Candidates | The best | Notes |
|---|---|---|---|---|---|
| TRACK, suburbs NE of Atlanta | 1,046 ft | 121 | 19 road intersections, 2 lakes, 2 summits | An unnamed 2.2 ha lake, 1.4 km, in view 100% | 18 of the 19 intersections have another within 1.5 km; the rule for *alike near* pushes them all down |
| S-EP, rolling farmland | 1,027 ft | 49 | 2 lakes, 2 intersections, 4 summits | Two unnamed lakes, 24.4 and 7.4 ha, 750 and 480 m, both in view 100% | Both intersections on Old Federal Road are 18–26 m from a power line |
| ACP2, the Etowah valley | 1,678 ft | 59 | 1 dam, 1 lake, 1 summit | A summit of 229 ft relief 52 m from the point, in view 100%: the point is on a hilltop already | The named *Etowah River Watershed Number 25 Dam* and its lake, 1.3 km off, are **in view 0%**: from 2,500 ft MSL (about 820 ft above the ground) a ridge hides them from the leg |
| RP1, the mountains | 1,571 ft | 44 | 5 summits | A summit of 443 ft relief, 460 m, in view 100% | No summit is named in OSM here. The Etowah River runs inside the circle, but nothing on it is a point the rules know (no bridge, no named confluence) |

**Times**, per checkpoint:
- the public Overpass API: **29–55 s** (eight queries on two runs);
- finding the candidates in its answer: 0.01–0.03 s; with the first fetch of the terrain tiles, 0.35–0.7 s;
- scoring, line of sight included (15 observers × every candidate, a sample every 30 m): 0.02 s or less;
- **the whole route, four checkpoints, with the data at hand: 0.18 s.**

**What it shows:**
1. **The data has to be local.** The rules themselves are fast; the public API is not, and its policy does not allow a production app to
   lean on it (§4.1). Hence a features file built on the server (§6).
2. **Names are where OSM is thin.** Most lakes and every summit near the route are unnamed in OSM. GNIS (already in the place index) names
   summits, gaps, ridges, reservoirs and lakes, and NHD names waterbodies and streams. Joining them is §4.6.
3. **Line of sight changes the answer.** ACP2's dam is the best feature in its radius on paper and invisible from the leg at the planned
   altitude.
4. **Uniqueness matters as much as size.** In the suburbs the rule for features alike near decides the ranking.
5. **Confluences need sizes, not only names.** No two *named* creeks meet inside any of the four circles (OSM's creeks here came from a
   2009 import of NHD). Named creeks meet unnamed ones often, and most of those are hard to see under trees. NHD's flowlines carry each
   stream's order, so a confluence can be weighed by the size of the streams that meet.
6. **A river or a road is a line, not a point.** RP1 is within 1.5 km of the Etowah River, and the rules offered nothing on it. Doctrine's
   answer is a barrier (4-150): a line crossing the leg near the checkpoint, which §1's *catching feature* would offer.
7. **No road bridge** was found within 1.5 km of any of the four points. A crossing by culvert is not tagged as a bridge, so a road
   crossing a named river may need finding by geometry, not by the tag.

---

## 11. Steps

Each is its own PR off `develop`, with AGENTS.md updated in it.

| Step | What | Done when |
|---|---|---|
| **K0** | This plan and the spike's script. | The owner has answered §12. |
| **K1** | The test set (§9): the owner exports the routes; the script reads `.msnx` and EZ/PZ route sets and measures *find it again* on the tuning half, with the sources fetched for the routes' areas only. No app change. | hit@1 and hit@3 on both halves, with the weights tuned on one. If hit@3 is low, the plan is looked at again before K2 (perhaps imagery, §3.2). |
| **K2** | The features file: the build (§6) from the sources the owner chose (§4), `FEATURES_DIR`, the counts checked, `contracts/fixtures/checkpoints/` (a small file from real rows round the fixture route, and the answers for its points in order). | The fixture's answers right by hand; the real file's size and build time measured. |
| **K3** | `POST /api/checkpoints/suggest`, the entitlement and the account's switch. | The route held to the fixture; no place in any log (a test reads the captured logs). |
| **K4** | The web: the suggestions when a point is made, in the route's plan and on the map; *Move here* as one undo step; nothing in a read-only pack. | Testers use it; §9's *would you use it* run. |
| **K5** | Android, the same request, then the route described in `contracts/openapi.yaml`. | As the web. |
| **K6** | Only if §9 shows a gap the rules cannot close: imagery (SAM's measures, §3.4, or a model, §3.2 or §3.3, as the owner decides). | — |

AGENTS.md changes as each step lands: §4 a *Checkpoint suggestions* row; §6 the route; §8 the sources; §9 the build; §10 `FEATURES_DIR`;
§13 the rules.

---

## 12. Questions for the owner

Each has a recommendation, marked **(rec.)**.

| # | Question | Options |
|---|---|---|
| 1 | Which approach? | **Rules over open data first (rec.)**, imagery later only if the test set shows a gap · a local vision model (§3.2) · a cloud model (§3.3) |
| 2 | A cloud model at all? | **Not now (rec.)**: decide after K1 shows what rules miss · yes, behind its own switch, off by default, NAIP imagery only (§8) · never |
| 3 | On and off | **An entitlement in `DEFAULT_OFF` and a switch on each account, off by default (rec.)** · the switch alone · per browser, as the MGRS grid is |
| 4 | Which area? | **The states the company flies first (rec.)**, CONUS once measured · CONUS from the start |
| 5 | Reading OpenStreetMap needs a new dependency (§4.1) | **pyosmium (BSD), in the build's own process (rec.)** · `osmium-tool` in the image · Geofabrik's shapefiles and a shapefile reader · build in the LiDAR image, which has GDAL |
| 6 | OSM's licence (ODbL, §4.1) | **Accept it (rec.)**: credit *© OpenStreetMap contributors* beside suggestions, keep OSM's rows apart by kind, and offer their part (or the build's code) under the ODbL · leave OSM out and use the government sources alone (§4), losing road crossings, bridges and rail |
| 7 | The bar for leaving `DEFAULT_OFF` | **hit@3 of two-thirds, two-thirds of top suggestions *good* or *usable* (rec.)** · another bar |
| 8 | What *Move here* names the point | **Keep the crew's name; offer the feature's only in place of a made-up one (rec.)** · always the feature's · never |
| 9 | Does an RP weigh anything an ACP does not? | The plan treats them alike. Doctrine or the company's own rules for RPs (distance from the LZ, the run-in's heading) would add rules |
| 10 | The base scores (§5) | **Start from the spike's and tune on the test set (rec.)** · the owner sets them first from experience, especially under NVGs |
| 11 | Who rates for *would you use it* (§9)? | Two pilots who did not plan the routes **(rec.)** · the crews who planned them |

---

## 13. What cannot be verified in an agent session

- **Whether a suggestion is one a crew would fly to.** Only §9's test, on real routes, with pilots, can say.
- **How features look under NVGs** on a given night: illumination, cultural lighting, the goggles. The base scores are guesses for the
  owner and their crews to correct.
- **A local model's speed on the VM itself.** The figures in §3.2 are others' measurements on other CPUs; the VM's own would be measured
  on a copy, never on production.
- **The cloud model's quality on overhead imagery**, and its time and cost on real calls: estimates until the test set is run.
