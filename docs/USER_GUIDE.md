# EZ-PZ Tactical LZ/PZ Planner — User Guide

EZ-PZ is a map-based planning tool for helicopter landing zone / pickup zone (LZ/PZ) operations: analyze terrain, lay out aircraft and control measures, produce LZ/PZ card packages, and sketch or edit AMPS mission routes (`.msnx` files).

![App overview](images/01-overview.png)

The interface has four parts:

- **Left panel** — MGRS search, LZ/PZ analysis data, placement tools, export, and route tools.
- **Top bar** — where your work is saved (**Library**, your own; Mission Packs come later), **Import**, **Export** (a mission overlay, strip charts of the routes, a mission PDF, or every open threat as one file), the **Library** button, and your account (sign out is in its menu).
- **Map** — the working area, with the zoom buttons at its top-left.
- **Dock** (right) — one panel at a time, picked from the icons on its right edge: **LZ/PZ**, **Routes**, **Threats** and **Imports**. Click the open panel's icon again to fold it away. A small amber dot on an icon means something there has unsaved changes. On a narrow window the dock is a sheet along the bottom: drag its handle up or down, or tap a tab.

---

## 1. Getting started: set a target

Type an MGRS grid, or a latitude and longitude in any common form (`34.5457, -84.1234`, `34°32'44.4"N 84°07'24.4"W`, `3432.740N 08407.407W`), in the search box in the top bar (on a phone it is the top of the screen: see [On a phone](#7-on-a-phone)). It opens wider over the map when you click or tap it. As you type, a list under the box shows the grid and the lat/long it reads; choose either (or press **GO** or Enter) to go there. A local point can be found the same way by its name, whether its set is on the map or kept in your Library. The share button on each row, or beside **GO**, sends that grid to someone: by your device's share sheet, a copy, a link or a QR code. If what you typed could mean two places, such as `34 84` with no minus sign or N/S/E/W, the list offers both, nearest the map first, and you choose. The map flies to the location, drops a gold star on the target, and automatically generates two **doghouses** (SP/RP flight-data cards) beside it.

![Search result with doghouses](images/02-search.png)

You can also **right-click anywhere on the map** → **Set as Target** to move the target without typing a grid.

- Doghouse values (heading, time, distance, airspeed) are editable — click a value and enter a new one.
- Use **Layers** (bottom left of the map) to switch between **Satellite**, **USGS** (the USGS topographic map), **Topo** and the **VFR** sectional, and to turn on the **MGRS grid** over any of them. Each map overlay you have open has its own switch right under the grid's. The grid draws zone boundaries, 100 km squares, and lines at 10 km, 1 km or 100 m as you zoom in, labelled with the zone, the square and each line's digits, so a grid reference can be read straight off the map. It is for planning on screen only: it never appears on an exported LZ card.
- **Where the map opens.** The first time the map loads, your browser may ask to share your location. Allow it and the map opens around where you are; refuse it (EZ/PZ will not ask again in that browser) and it opens where it always has. Your location only centres the map: it is not sent to the server, saved with a plan or shown to anyone in a Mission Pack. If an LZ/PZ, a grid link or a pack opens first, or you move the map before the browser answers, the map stays where it is. To be asked again, allow location for the site in your browser's settings.

## 2. Analyze the LZ

With a target set, press **Analyze the LZ**. The app runs terrain and imagery analysis around the target (this takes a moment) and fills the analysis card:

![Analysis results](images/04-analysis.png)

- **Capacity / Area / Elevation** — derived from the detected usable area.
- **Max Slope** — red when it exceeds safe limits.
- **Wind / Temp / Altimeter** — live weather from the nearest station (KDZJ here).
- The detected LZ boundary is drawn as a dashed blue outline (toggle with **LZ Box**).

Enable **Slope Map** to overlay a color-coded slope heatmap (green = flat, red = steep). Hover a cell for the exact slope in degrees:

![Slope heatmap](images/05-slopemap.png)

While the slope map is on, the **Opacity** slider under the switches sets how strongly it is drawn over the imagery, from 10% to 100% (55% to start). The contour lines are not changed. Your choice is remembered in this browser for every LZ/PZ, and it is not saved with a plan.

**Custom LZ**: if the auto-detected boundary isn't what you want, use **Draw LZ** in the tools grid — click the map to outline your own polygon, then click **Finish LZ**. Right-click the polygon for options (set target, analyze, delete).

## 3. Placement tools

The **LZ/PZ Tools** grid places draggable markers on the map:

![Placed tools](images/03-tools.png)

| Tool | What it does |
|---|---|
| **Helo** | Places a helicopter with rotor-diameter footprint. Aircraft too close to each other trigger a red **Separation Alert** banner (visible above). |
| **PZ** | Pickup-zone marker with a draggable direction tip. |
| **Sector** | Sector-of-fire triangle — drag its corner points to shape it. |
| **Unit** | Opens a menu of unit symbols to place. |
| **L-GA / R-GA** | Left/right go-around arrows. |
| **Backstop** | A red dashed line beyond the LZ/PZ for a crew that overflies it. Click along the terrain or landmark you want, then Finish; a red arrow from the line back to the LZ/PZ is labelled with its true azimuth and its length in km. The line stays where you drew it and the arrow is what you move: drag it anywhere along its length to move it whole, or drag its tip to change its length and heading (hover or tap the arrow to see the handles). Drop the tip on the LZ/PZ to point it back there. Right-click the line or the arrow to delete the backstop. |

Everything is draggable; most markers can be deleted from their own controls or right-click.

As you zoom out, the doghouses, go-arounds, units, the LZ's length and width and the feet between aircraft are drawn smaller, so they never hide the LZ or the route; two levels further out they are put away until you zoom back in. Point at one, or select it, to see it at full size with its controls. Helicopters are always drawn to scale.

## 4. Export an LZ/PZ card

1. Press **Set Capture Area** — a red box appears on the map; drag/resize it to frame the imagery for the card.

   ![Capture area](images/12-capture-area.png)

2. Press **Export LZ Card**. The export form opens — LZ name (with name suggestions), grid data, frequencies, formations, weapons status, remarks, and any nearby **NOTAMs** you check are included:

   ![Export form](images/13-export-modal.png)

3. **Export Package** downloads the filled LZ/PZ card as an Excel package with the captured map imagery.

The card is drawn on the map your screen shows, except Mapbox's (**Satellite** and **Topo**), whose terms allow no printed copy: a card
captured on **Satellite** is drawn on USDA's NAIP imagery from USGS (USGS's coarser 2 m imagery when NAIP's service does not answer in
time, and the USGS topographic map outside the lower 48), and one on **Topo** on the USGS topographic map. The export form says which.
The mission brief's PDF follows the same rule: its figures are on the USGS topographic map unless you choose *Imagery* (NAIP) or the
*Sectional*.

## 5. Routes (.msnx)

The **Routes** card in the left panel has the three lines you draw across the map:

- **Route** — sketch a new route by clicking on the map.
- **FLOT** — draw the forward line of own troops (see *The FLOT* below).
- **PL** — draw a phase line and name it (see *Phase lines* below).

![Route, FLOT and PL in the left panel](images/36-routes-tools.jpg)

None of them needs an LZ/PZ. An existing AMPS/Mission X `.msnx` file comes in through **Import** (see *Importing a .msnx* below).

### Sketching a route

Click **Route**, then click along your intended flight path — a dashed preview line follows your clicks:

![Sketch in progress](images/06-sketch-draft.png)

Click **End Route** and name it. The route renders in its own color with the first/last points as designated route points (SP and a checkpoint) and everything between as small **shaping points**:

![Finished sketch](images/07-sketch-done.png)

### Designating AMPS points

This mirrors how AMPS models routes: only *designated* points (SP, checkpoints, RPs, LZ/PZs) appear as route structure in AMPS — shaping points exist only as serpentine geometry so distance/time calculations follow your actual drawn path.

**Right-click any route point** to designate it:

![Designation menu](images/08-designate-menu.png)

- **● Checkpoint (Turn)** — circle symbol
- **■ RP / IP** — square symbol
- **▲ LZ / PZ (Target)** — triangle symbol
- **· Shaping point** — demote back to serpentine geometry
- **Rename** — change the point's label

Symbols match AMPS iconography, and designations survive export/re-import. Each route keeps at least two designated endpoints.

**Editing**: drag any point to move it. Moving the mouse onto a route thickens and lights up its line and names it. Right-click the route *line* → **Add point here** to bend the line there, or **Add checkpoint here** to add a named point. Right-click a *point* → **Delete point** to take it off (a route keeps at least two points, two of them named).

The route's list of points does the same without the map. The trash button deletes a point. **Add point here** under a point, or **Add point** at the end of the list, opens a box that takes a grid, a lat/long, a place or a local point from your Library; the box stays open so you can add several in a row. A point added from a place or a local point takes its name, and a local point its charted elevation. On an imported mission a new point goes on the nearest leg, can't be undone, and points can't be deleted.

### Importing a .msnx

Use **Import → Mission file** in the top bar, **Import .msnx** at the foot of the Routes panel, or drop the file anywhere on the map (see *Importing files* below). Every route in the mission renders in its own color — designated points with their proper symbols and labels, serpentine points as small dots:

![Imported mission alongside a sketch](images/10-import.png)

Imported routes are fully editable: drag points (serpentine geometry updates too) and insert points on legs.

### The FLOT

**FLOT**, beside **Route** in the left panel's Routes card, marks the forward line of troops. Click along the line in order, then **Finish** in the bar over the map (or **End FLOT** in the left panel). It draws as a scalloped blue line labelled FLOT.

- **Flip** beside it in the Routes panel, or **Flip the scallops** on its right-click menu (right-click the line or any of its points), chooses which side the scallops face.
- Hover the line and drag a point to move it. **Delete FLOT** is on the right-click menu, and the panel has a remove button beside it.

A FLOT stands on its own: it belongs to no route set, and you can draw one with no route on the map. It is kept with your control measures (see *Control measures* below), and never goes into an exported `.msnx` or a route sent to ForeFlight.

### Phase lines

**PL**, beside **Route** and **FLOT**, draws a phase line. Click along the line in order, then **Finish** (or **End PL**), and give it a name. The name is what follows PL: type `RED` and the line reads **PL RED**. A name is suggested (ALPHA, BRAVO, …) that you can type over, and it is kept in capitals.

![A route, a FLOT and a phase line](images/33-lines-after.jpg)

It draws as a solid black line on a white edge, with **PL** and its name beyond each end, so it reads over the satellite, topo and VFR maps alike:

![A phase line over satellite, topo and the VFR chart](images/34-phase-line-base-maps.jpg)

- **Rename**: the pencil beside it in the Routes panel, or **Rename…** on its right-click menu (right-click the line or any of its points).
- Hover the line and drag a point to move it. **Delete phase line** is on the right-click menu, and the panel has a remove button beside it.

A phase line stands on its own, as a FLOT does: it belongs to no route set, needs no route, and is never part of an exported `.msnx` or a route sent to ForeFlight.

### Control measures

The FLOT and your phase lines are **control measures**. They are listed in the Routes panel in a section of their own, under the route sets:

![Route sets, and control measures in a section of their own](images/38-control-measures.jpg)

- The first line you draw starts a set called **CONTROL MEASURES**. Lines you draw after it join it.
- **Save** keeps the set in your Library under the name you give it; after that it saves without asking. The pencil renames it, and **⋯** has **Save as…**, **Add to Mission Pack…** and **Close**.
- To get it back, open it from the Library (it is listed with your saved routes). Lines you draw while it is open are added to it.
- In a Mission Pack the pack has its own **CONTROL MEASURES**, made when the first line is drawn there and shared with everyone in the pack as you work. The pack's history names each line, e.g. *added PL RED*.
- Routes never go into a set of control measures, and it is never exported.

**Lines saved inside a route set.** Before control measures stood on their own, a FLOT or a phase line was saved inside the route set it was drawn with. Open such a set and its lines are listed with the control measures, on a card under the route set's name. **Keep on their own** on that card moves them out into your control measures; then save both.

### The Routes panel

Routes are listed in the dock's **Routes** panel, one card per *route set*: the routes you sketched this session, and each imported mission file.

- **Save** — the first time, asks for a name; after that it saves without asking. The card says *Not saved yet*, *Unsaved changes* or *Saved · 14:02*.
- **Export .msnx** — sketched routes export as a new mission file; an imported file re-exports with your edits. Tick **Include threats as a .ths file** to get the threats beside it.
- On each route: the **arrow** opens its plan (date, temperature, fuel flow, and the altitude, speed and wind *to* each point; **Get winds** and **Get elevations** fill them in), the **paper plane** sends it to ForeFlight, the **eye** hides it, and **⋯** removes it.
- **An MSL altitude below the ground is raised.** When you set a point's altitude in MSL and it is under the ground at that point, EZ/PZ raises it to 100 ft above the ground (rounded up to the next 10 ft) and tells you the point, the ground and the new altitude; **Undo** puts back what you typed. If the ground there isn't known yet, it is fetched first. A mission that opens with points below the ground names them, with **Raise them** to fix them all at once, and an export with any still below the ground names them too. AMPS has trouble with a point planned under its terrain.

  ![An MSL altitude below the ground, raised](images/43-msl-below-ground.jpg)

- The **coloured dot** beside a route's name changes its colour.
- **⋯** on a route also has **Combine with…** and **Move to another set…** (below).
- Beside the set's name: the **pencil** renames it, and the **paper plane** sends the whole set to ForeFlight (below).
- **⋯** on a set: **Send to ForeFlight**, **Sketch a route into this set**, **Save as…** (a copy under a new name) and **Close** (asks first if there are unsaved changes).
- **Sketch a route**, **Import .msnx** and **New route set** are at the foot of the panel. The **FLOT** and **phase lines** are drawn from the left panel's Routes card (on a phone, from the map's route tool) and listed below the route sets, under **Control measures**.

### Doghouses on the legs

Every leg of a route, between two of its route points (a checkpoint, the SP or RP, the target), has a doghouse, as on a strip map. Its roof names the point the leg flies to; under it are the leg's **true course**, its **time** (minutes+seconds), its **length in km** and the planned **airspeed**, all from the route's plan, so they change as you change the plan. Shaping points only bend the line: a leg runs through them, and its doghouse stands beside the longest straight part of it, on the right of the way it is flown.

Each doghouse is turned to its leg, so it reads upright when the map is turned that way (ForeFlight's track-up view while flying the leg). Every doghouse is drawn the same size, however long its leg. As you zoom out they all get smaller together (half their size two zoom levels out), down to a small mark that is not meant to be read; they never disappear. One goes into a mission overlay at the size it has at the overlay's detail, and never smaller than three-quarters of its full size, so it can be read when you zoom in on the route in ForeFlight. Turn them all off and on with **Route doghouses** in **Layers**; your browser remembers the choice.

**A route flown into an LZ/PZ takes the place of its doghouse.** When a route shown on the map has a point within 500 m of an LZ/PZ's target, the leg arriving there stands in for the LZ/PZ's landing doghouse, and a leg leaving it for its takeoff doghouse: the LZ/PZ's own is not drawn, so the map shows one heading for one approach. The slope is then judged on that leg's true course, and the slope tile says which route and leg it came from (`From ROUTE 2, RP to TGT`); the slope profile, the LZ card's LAND and T/O and the brief use it too. Nothing in the LZ/PZ is changed: hide the route, move it off, or close it, and the LZ/PZ's own doghouses and headings come back as they were. The Android app does the same, and draws the leg doghouses too.

![Route doghouses in an exported overlay](images/39-route-doghouses.jpg)

### Tick marks along a route

Along every route on the map there is a tick mark at each interval of flight, every 30 seconds unless you choose another, with the time the aircraft should be there, so a crew flying without GPS knows where it should be at a time on the clock and can tie that to the ground under it. The times are the route's plan, the same as the route panel's: each leg flown at its planned ground speed, from its airspeed and wind, along the line as it is drawn, shaping points included. So the ticks fall at equal times, not equal distances: they close up on a slow leg or into the wind.

- **With a clock on the route** (a point holding the time, such as the TOT), each tick is on a round time of that clock (`14:32:00`, `14:32:30`) and says it. The clock is written as you typed it, with no Z or L.
- **Without a clock**, each tick says the time since the first point (`+05:30`), as a stopwatch started at the SP would.
- Ticks count from the first point without a break, and stop at a leg the plan cannot time (a wind its airspeed cannot fly into).

A tick is a short black bar across the line, with its time on the left of the way flown (the doghouses are on the right), turned to the line so it reads upright when the map is turned track-up. Zoomed out they are not drawn at all: a route's ticks show, every one with its time, only when you are zoomed in far enough that each has room for its label, so a longer interval shows them from further out. Turn them off and on, and choose the interval (15 s, 30 s, 1 min, 2 min or 5 min), with **Route ticks** in **Layers**; your browser remembers both, and they are not saved with the route. They go into a mission overlay as they are drawn, and onto [strip charts](#strip-charts) while they are on. The Android app does not draw them yet.

![Route ticks, and their switch and interval in Layers](images/43-route-ticks.jpg)

### Arranging routes: sets, moving, combining and colours

| A route's menu | Its colours |
|---|---|
| ![A route's menu](images/28-route-menu.jpg) | ![The colours a route can take](images/29-route-colours.jpg) |

- **New route set**, at the foot of the panel, makes an empty set under the name you give it. The routes you sketch next go into it, and its card says so. To sketch into another set, use that set's **⋯** → **Sketch a route into this set**. A set with no routes yet cannot be saved.
- **Move to another set…**, in a route's **⋯**, moves the route to another of your sets, or to a new one you name there. It keeps its points, its plan and its colour.

  ![Moving a route](images/30-route-move.jpg)

- **Combine with…**, in a route's **⋯**, joins another route of the same set onto the end of this one. The one route keeps this route's name and colour, and the other is no longer a route of its own. The route that begins where this one ends is offered first, and where the two meet on the same point, that point is kept once.

  ![Combining two routes](images/31-route-combine.jpg)

  Every point keeps its type and name, so look at the points where the two were joined: a target in the middle of the longer route is probably not what you want, and its type is changed in the plan as for any point. The plan is this route's; the legs that came from the other route keep the altitude, speed and wind they were planned with. To join routes of two sets, move one first. To put the other route first, start from that route.
- **Colour**: click the dot beside a route's name, or **⋯** → **Colour…**, and pick one of twelve.

Each of these is one **Undo**. In a Mission Pack they are shared like any other change and appear in the pack's history. The routes of an imported `.msnx` can change colour but cannot be moved or combined: which routes a mission has is its file's.

### Sending routes to ForeFlight and other apps

The **paper plane** on a route opens its export screen:

- a **QR code** to scan with the iPad's camera, which opens the route in ForeFlight directly. A route with too many points for that gets a code to a download page instead (the link lasts 30 minutes);
- **Download GPX** and **Download .fpl** (Garmin's flight plan format), to open on the iPad and share into ForeFlight, or into any other app that reads them;
- the route as text, to paste into ForeFlight's search.

**A whole route set** has the same screen: the paper plane beside the set's name, next to the pencil.

| The set's card | Its export screen |
|---|---|
| ![The paper plane beside a set's name](images/24-route-set-send.jpg) | ![The export screen showing a set](images/25-route-set-foreflight.jpg) |

- **Download GPX · ROUTE NAME**, one for each route, is **a GPX file for each route of the set**, with every point of it. Import them into ForeFlight one at a time: each comes in as a flight plan of its own. Routes you have hidden on the map are offered too. A route with fewer than two points is left out, and the screen says which. A FLOT is not a route and is never exported.
- The **QR code** opens a page with the same files, a download for each route (you need to be signed in and online to make it; the link lasts 30 minutes).
- **Download one GPX**, below them, is **one file with every route of the set**, in the order the panel lists them, for EZ/PZ itself and other apps. **Do not send it to ForeFlight**: ForeFlight joins the routes of one file into one flight plan, with a straight line from each route's end to the next route's start. The share page offers it last, with the same warning.
- A Garmin `.fpl`, the route text and ForeFlight's direct QR code hold **one route each**, by their formats. For those, choose a route under **Send** at the top of the screen; the first choice there, every route a file each, goes back to the set. A set with a single route is offered all of them straight away.
- Opened again with **Import**, the one file comes back as a route set with the same routes, in the same order, named for the file. As with any GPX, a point's name comes back as letters and digits (`.TGT` as `TGT`).

The paper plane is greyed out while the set has no route of two points, and says why. It is there in a finished Mission Pack too: sending changes nothing. On a phone it is in the Routes sheet:

| The Routes sheet | The export screen |
|---|---|
| ![The set's card on a phone](images/26-phone-route-set-send.jpg) | ![The export screen on a phone](images/27-phone-route-set-foreflight.jpg) |

### Opening exports in AMPS

Exported files deliberately contain geometry only — after opening one in AMPS, **recalculate the route** to regenerate performance data (fuel, timing, elevations, speeds).

## 6. Saving and the Library

**Save is on the thing you are working on.** The open LZ/PZ's card in the **LZ/PZ** panel has a **Save** button, and so does each route set in **Routes**. The first save asks for a name (a name already in your Library offers *Keep both* or *Replace*); every later save happens without asking and shows a short note at the bottom of the screen. **Ctrl S** (**⌘ S** on a Mac) saves whatever the dock is showing.

**Undo and Redo** are in the top bar (on a phone, at the foot of the map beside the tools, once there is something to undo), and on **Ctrl Z** and **Ctrl Shift Z** (**⌘ Z** and **⇧⌘ Z** on a Mac). They take back the last thing you did on the map, wherever you did it: moving or changing an object, a route or its plan, a boundary. An analysis and fetched winds are not taken back, and neither is anything someone else did in a Mission Pack. While you are drawing a route or a boundary, Ctrl Z removes the last point. A route you have finished comes back the same way, one point at a time, until its last two points go together.

- An LZ/PZ must be analyzed before it can be saved. Saving captures the target, boundary, analysis, everything placed on it and the doghouse edits. Threats and routes are not part of it.
- **Close** (in an LZ/PZ's **⋯** menu) takes it out of this session; with unsaved changes it asks *Cancel / Don't save / Save*.

**The Library** (top bar) is everything you have saved, in tabs: LZ/PZ, Routes, Local points, Threats and Overlays, and Documents where your account has them. Search, sort, and **Open** one to add it to this session (one already open says *Open in session*). Its **⋯** menu renames, duplicates or deletes it; deleting asks first, because it is gone from every device. The LZ/PZ panel also lists the three most recent LZ/PZs with a quick **Open**.

Your account menu (your name, top right) holds **Sign out**, and for admins a link to the admin dashboard.

### Importing files

**Import** in the top bar takes AMPS mission files (`.msnx`), local points (`.LPS`), threats (`.ths`), flight plans (`.fpl` and `.gpx`), map overlays (`.kmz` and `.kml`) and, where your account has them, documents (below). You can also drop files anywhere on the map. EZ-PZ works out what each file is from its content, then shows what it found and asks where each should live: local points and missions can be saved to your Library or kept in this session; a threat file becomes a set of threats in your Library. Anything it cannot read is listed with the reason and left out.

The **Imports** panel lists what you have brought in, with where it lives; mission files and threat files link to the panel where they are edited.

**Flight plans.** A Garmin `.fpl` or a `.gpx` opens as a route set in **Routes**, to save and plan like one you drew. Neither format says what kind of point each one is, so EZ-PZ goes by the name: `TGT`, `LZ` or `PZ` is a target, `SP`, `RP` or `IP` an IP point, and any other name a checkpoint; a point with no name only bends the line. Check them before you export for AMPS. A `.gpx` that holds only waypoints comes in as local points.

**Map overlays.** A `.kmz` or `.kml` is drawn over the map as a layer of your own: points, lines, areas and any picture laid on the ground that is inside the file. Save it to your Library (the **Overlays** tab) or keep it for this session. **Layers** has a switch for each one that is open, and clicking a point or line shows what the file says about it. The review says what was left out: nothing in the file is ever fetched from the internet, so network links and pictures held elsewhere do not come in, nor do rotated pictures or 3D models. Overlays are yours alone and are not shared in a Mission Pack.

**Your own local points.** **New local point** in the Imports panel, or right-click the map and choose **Add Local Point Here**, makes one with a name, a place (an MGRS grid or a lat/long), and if you like an elevation, a group and a description. Add it to a set you have open or start a new one. Under a set, the arrow shows its points by group: add to a group, change a point with the pencil, or use **⋯** to delete it or export it. A set's own **⋯** menu saves it to your Library, once it has at least one point, and exports the whole set as `.LPS` for AMPS or as GPX; a group or a single point exports the same way.

### Documents

Keep the OPORD, its annexes and the other papers of a mission beside the plan, to read while you plan. A document can be a PDF; a Word, Excel or PowerPoint file (`.docx`, `.xlsx`, `.pptx`, the older `.doc`, `.xls`, `.ppt` and the macro-enabled ones); an OpenDocument file (`.odt`, `.ods`, `.odp`); rich text (`.rtf`); plain text or CSV (`.txt`, `.csv`, up to 5 MB); or a JPEG or PNG picture; up to 25 MB. EZ-PZ turns each into a PDF when you upload it, and that PDF is what you read and search; a spreadsheet is one page a sheet. It also keeps the file you uploaded, to download and open in your own Office or viewer: that file carries everything in it, comments, tracked changes, hidden sheets and speaker notes included, where the PDF shows what prints. Some are kept as a PDF only, because their file could run something on the computer that opens it: a file with macros (`.docm`, `.xlsm`, `.pptm`), one with an embedded object or control, or that fetches something from elsewhere when it opens, and any older Office file (`.doc`, `.xls`, `.ppt`). A picture is kept turned the right way up and without its metadata, so a phone's GPS position is not kept with it. Documents are for reading: nothing in one is changed here.

- **Upload** from **Import › Document**, the **Upload document** button in the Library's **Documents** tab, or by dropping the file on the map. The review asks where it goes: your Library, or the open Mission Pack, where everyone in the pack can read it. Converting a large file can take a minute; the review waits and says so. A server without its converter takes PDFs and pictures only, and the review says so of anything else. If the upload fails (no connection, the converter busy), the review stays open with the reason, and **Import** tries the same upload again.
- **Read** with **Open** (Library) or a click on its row (Pack panel). The document opens in a window over the map, which you can move and resize; on a phone it is the whole screen. Zoom with **−** and **+**, and **Find** searches the document's text, listing every page it is on: a click goes to it. A scanned paper has no text to search, and the window says so.
- **⋯** on a document renames it, uploads a **New version…** (it replaces the old one under the same name, for you or for the whole pack), **Download PDF**, **Download original** (the file it was made from, where one is kept; the reading window's download button offers both too), adds a Library document to a Mission Pack or saves a pack's to your Library, and deletes or removes it.
- **Classification**: documents are unclassified only, like everything in EZ-PZ. Do not upload anything marked CUI or higher.

![The Library's Documents tab](images/40-library-documents.jpg)

![Reading a document, with Find](images/41-document-viewer.jpg)

![A Mission Pack's documents](images/42-pack-documents.jpg)

### Map layers of your own

Lay a map of your own over any base map: a sectional or a topo cut for the operation, a scanned overlay, a photo map. EZ-PZ takes three kinds of file, each up to 2 GB:

- **MBTiles**: a file of map tiles, as made by QGIS, Mobile Atlas Creator or ForeFlight's own exports. Picture tiles only; a vector MBTiles is refused.
- **GeoTIFF**: an image that says where it lies on the earth, in any projection.
- **Georeferenced PDF** (a GeoPDF, such as a USGS topo map): the map inside its border, from the first page. The page's margins and legend are left off.

**Import** the file from **Import › Map layer**, the Library's **Map layers** tab, or a drop on the map. A PDF that could be either a document or a map asks which you mean (**Read as**); one with a map's georeferencing in it is offered as a map layer first. The review asks where the layer goes: your Library, or the open Mission Pack, where everyone in the pack sees it. The server then makes the file into map tiles. A large file can take some minutes; the **Imports** panel shows how far it has got, and you can carry on planning meanwhile. Once it is ready the layer is switched on and the map goes to it.

**Layers** lists every map layer of yours and of the open pack under **Imported layers**. Each has a switch and, while it is on, an **Opacity** slider. They are drawn over the base map and under everything you plan. What you switch on and how see-through you make it are kept in this browser only. They are never saved with a plan or shared.

In the Library's **Map layers** tab, **Show** switches a layer on and goes to it. **⋯** renames it, switches it off, downloads it as an MBTiles file, adds it to a Mission Pack, or deletes it. In a pack's panel, a layer's row goes to it; its **⋯** switches it off, saves a copy to your Library or downloads it. Map layers are not in the mission overlay export. Those switched on are printed on [strip charts](#strip-charts), over the base map.

![Two imported map layers in Layers, each with its opacity](images/44-map-layers.jpg)

### Mission Packs

A Mission Pack is a shared space for one operation: everyone in it edits the same LZ/PZs, route sets, point sets and threats, reads the same documents, and sees each other's changes as they are made. Use the workspace switcher at the top left (it says **Library** until a pack is open).

- **New pack**: name it, say what it is for, and choose who can open it (just you, a team as editors or viewers, or particular people). People on your teams are found by name; anyone else gets an email.
- **While a pack is open** the top bar turns violet and says whether everything has reached everyone. Anything you start goes into the pack: a new target, a sketched route, imported local points, a threat. There is no Save: the pack keeps every change. Your Library work is put aside meanwhile and comes back as you left it when you switch back.
- **The Pack panel** lists what is in the pack and who changed it last; a violet dot marks what someone else changed since you looked. **History** is every change, newest first. An item copied from your Library says so, and offers **Update** when your original has changed.
- **Adding a route set from your Library** (**Add from Library** in the Pack panel, or **Add to Mission Pack…** in the Library) asks where its routes go when the pack has route sets: into a route set of its own, as before, or into one the pack has, beside its routes. Routes added into a set are copies with names of their own there; they are not updated from your Library later. Its FLOTs and phase lines go to the pack's control measures.

  ![Adding a Library route set into one of the pack's](images/43-pack-routes-into.jpg)

- **A route set left empty leaves the pack.** Moving the last route out of a pack's route set removes the set (the history says so), and a set with nothing in it offers **Close and remove from pack** in place of **Close here**. A set emptied by deleting its last route stays until you close it, so **Undo** can bring the route back.
- **Members** (Invite, for the owner): add people, change roles, share with a team, resend or withdraw invitations. Everyone in a pack sees everything in it, threats included.
- **Finish pack** makes it read-only for everyone; the owner can reopen it. Anyone can still view, export and save copies to their Library.
- **Manage teams** (bottom of the switcher): make a team, invite people by email, and set who manages it.

### Threats

Threats have their own panel. They are kept in your Library as you work, with no Save to press, in named sets: the first threat starts a set called THREATS, and an imported `.ths` becomes a set named for its file. The sets you had open come back when you next sign in, terrain masks included. Several can be open at once: each is a section of the panel with its own **⋯** menu (rename, put new threats here, close), and closing one leaves it in the Library's **Threats** tab. Add one in the middle of the map (or right-click the map → **Add Threat Here**), import a `.ths`, and export them as a `.ths` for AMPS or a KMZ for ForeFlight, ATAK or Aero App. **Remove all threats** asks first; the sets stay, empty. If cloud save is off for your account, the panel says **Session only** and threats stay in that browser tab.

While a Mission Pack is open the threats on the map are the pack's, and anyone who can edit it can add, move or remove them; yours are put aside and come back when you leave it. Copy a set in from the Library's **Threats** tab. Whether you have hidden a threat stays yours, and a terrain mask is worked out on each person's own screen rather than sent to the others.

**Exporting threats.** The foot of the Threats panel exports **every open set as one file** (it says **Export all** and the count when more than one set is open), and so does **Export → All threats** in the top bar. A set's own **⋯** menu exports that set alone. The export screen asks:

- **Send**: all the open sets, or one of them. In a KMZ or KML each set is a folder of its own, named for the set, so ForeFlight and ATAK list them apart. Threats you have hidden on the map are in the file too.
- **KMZ** (what ForeFlight, ATAK and Aero App expect) or **KML** (the same, unzipped, for an app that takes only KML).
- **Download .ths for AMPS**: the same threats as one list (AMPS keeps no folders).
- A **QR code** of the KMZ, to scan on the iPad or phone that will open it. The link lasts 10 minutes and works three times.

The threats' positions go to the server once, to make the file, and nothing is kept.

### Mission overlay

**Export → Mission overlay** in the top bar makes **one map layer of the routes and what goes with them**, for ForeFlight: routes with their labels and leg doghouses, the FLOT and phase lines, threats with their rings and masks, local points and your own overlays, as they are drawn on the screen. **An LZ/PZ never goes in**: while the dialog is open the open LZ/PZ (its boundary, slope map, doghouses and other graphics) is taken off the map, so what you see behind the dialog is what goes in, and it comes back when the dialog closes. Send it in place of the routes and threats one by one when a crew only needs to see the plan.

- **Area**: *The whole mission* (everything drawn, with a margin) or *The map as shown*. An imported KMZ overlay counts toward the whole mission only when nothing else is planned.
- **Base map**: *None* (only what is planned, see-through, over whichever chart ForeFlight shows under it) or *USGS topo* (the USGS topographic map under it, at its own finest, about 1:20,000; the lower 48, Alaska, Hawaii and the territories only). It starts on USGS topo when that is the map on your screen. Satellite and the Mapbox maps cannot go in: their terms do not allow it.
- **Detail**: *Finest* is as much as the file holds for the area, and no finer than the USGS map goes when it is under it; *Lighter* is a level coarser, a quarter of the size. Each says the scale it comes to (about 1:20,000 is 2 m a pixel), how much ground a pixel covers and how many pixels it is. An **MBTiles** file keeps the USGS map's own finest detail over a whole operation, about 110 by 140 km; the dialog says about how large the file will be and how long it takes to make (a whole operation on the USGS map is several hundred MB and ten minutes or more). A **GeoTIFF** is one image of at most 10,000 pixels a side, so a larger area gets less detail in it: an LZ at its sharpest, a valley at about 2 m a pixel, a county coarser.
- **File**: *MBTiles* is ForeFlight's own map layer format and works on every subscription: AirDrop it to the iPad or open it from Files, and it appears under **Map Layers**. *GeoTIFF* is one image in latitude and longitude, at most 10,000 pixels a side: ForeFlight takes it with Military Flight Bag (open it from Files or email; AirDrop puts it in Photos), and ATAK and GIS apps open it too.
- **Layer name**: what ForeFlight lists it as, and the file's name.

The map is drawn in pieces, so a phone draws as much detail as a computer, and only the pieces with something planned in them are drawn and sent. The file is then made on the server while the dialog shows how far it has got; keep the page open until it downloads (closing the dialog or the tab stops it). The download link works for 30 minutes. What is left out besides the LZ/PZ: the base map on your screen, the MGRS grid, popups, the LZ card's frame and other people's pointers in a Mission Pack. **Hide anything that should not go in first.** It is a picture: nothing in it can be selected or changed in ForeFlight, and its labels grow and shrink as ForeFlight zooms. What is drawn goes to the server once, to be made into the file (with the USGS map fetched there, if you chose it); the server deletes the file 30 minutes after making it, and everything else as soon as it has.

### Strip charts

**Export → Strip charts** in the top bar prints the routes on the map as **kneeboard strips**, without making a brief: each route cut into strips, the direction of flight up the strip, a route's strips together and the next route on a page of its own, each with the MGRS grid. **The route runs on across each strip until it leaves it**, at its top or a side, through any turn, and the next strip picks up where it left; a strip is moved sideways where that carries the route further, while keeping the route's turns off its edges. The bottom 5% of each strip shows the route coming from the one before, so neighbouring strips overlap a little. Whatever is left that fits on one strip goes on one, set in its middle, so the last strip finishes the route rather than repeating the one before; a route that fits on one strip is set in its middle.

- **Routes**: every route shown on the map with two named points or more, all ticked. A hidden route is not offered; one with fewer than two named points is listed but cannot be ticked.
- **Strips a page**: how many go on a page, each sized to fill its share of it, so the fewer a page, the more you see round the route.

  | | Letter | A4 | |
  |---|---|---|---|
  | **One a page** | 18.5 × 22 cm | 18 × 24 cm | A portrait page |
  | **Two a page** (the default) | 12 × 16 cm | 13 × 15 cm | Kneeboard cards side by side on a landscape page. Each card has the operation's name at its top and its own footer, so you can cut the page in half |
  | **Three a page** | 5.5 × 21.5 cm | 5.5 × 21.5 cm | The brief's narrow strips, to cut out |

  The larger the strips, the fewer are printed at once: at most 20 at one a page, 40 at two and 60 at three. Past that the dialog says where the strips stop: choose fewer routes, more strips a page, or a smaller scale.
- **Paper**: Letter or A4.
- **Scale**: *1:25,000* or *1:50,000* (to go with a sheet at that scale), *1:100,000* (the default) or *1:250,000*. Each says how much ground a strip covers at the size chosen: two a page on Letter at 1:50,000, for example, is 8 km along the route by 6 km across.
- **Base map**: *Topo* (USGS's topographic map), *Imagery* (USDA's NAIP; the topographic map outside the lower 48) or *Sectional* (the FAA's charts). Mapbox's maps are never printed: their terms do not allow it.
- **Map layers over it**: the map layers you imported ([Map layers of your own](#map-layers-of-your-own)) that are **switched on in Layers** are listed and ticked, each at the opacity it has on the map, so a 1:50,000 sheet you have on the screen is on the strips too, over the base map. Untick one to leave it off. A layer that does not reach the strips is listed but cannot be ticked; to print one that is switched off, switch it on in Layers first. Each strip names the layers drawn on it in its corner.
- **On the strips**: *Doghouses* and *Tick marks* start as **Route doghouses** and **Route ticks** are in Layers, and can be changed here for this print alone. A doghouse is the one the map draws (the point flown to, true course, time, km, airspeed), beside its leg on the right of the way flown, turned to the leg, and never over the route or a tick mark (it moves along its leg, further off it or to its left to keep clear); a leg that runs over two strips has it on both. With doghouses on, the brief's short note on each leg (course, distance, time and altitude) is left off, since the doghouse says it. Tick marks are at the interval chosen in Layers, with their times on the left. A strip shows only its own piece of the route: where a later leg crosses its ground, that leg's doghouse and ticks are on the strip that draws it.
- **Name**: at the top left of each page (each card), and the file's name. Nothing else is printed over the strips but each strip's own line (its course, scale, part and route); the pages carry no classification marking.

The strips are printed by the server when you press **Download PDF** and nothing is kept there. The PDF needs the server's PDF printer; where it has none, the dialog says so. Print at 100% (no "fit to page") so the scale holds, then cut the strips out along their borders, or cut a page of two cards in half.

![The Strip charts dialog, with a 1:50,000 sheet switched on](images/strip-export/dialog.jpg)

![Two kneeboard cards a page at 1:25,000: the route runs to the first card's edge and the second finishes it, the doghouses clear of the line and the tick marks](images/strip-export/page-cards.jpg)

![Three strips a page at 1:25,000](images/strip-export/page-topo.jpg)

### Mission PDF

**Export → Mission PDF** in the top bar prints **the whole mission as a map book on landscape pages**, for a simulator or to keep everyone's picture the same: an overview of everything planned, pages at a set scale over the routes, then the tables.

- **The overview** (page 1) fits everything planned on one page at a round scale (1:200,000, 1:250,000…; never larger than 1:25,000), with the MGRS grid every 10 km. Each page of the book is a numbered rectangle on it, and beside the map **Pages at 1:50,000** lists them with what each covers (*ALPHA: CP1*, *BRAVO: TGT · LZ HAWK*).
- **The pages** cover the routes (and every LZ/PZ's target) as a grid of sheets laid over the mission, so neighbouring sheets meet edge to edge with 1 cm of overlap each side; only the sheets a route or a target reaches are printed. They are numbered from 2 in reading order, so a sheet's number is its page in the PDF. Each has the MGRS grid every kilometre with its digits round the edge, a scale bar and a north arrow on the map, and beside it the grid zone and squares, **Where it lies** (the sheet's place on a small copy of the overview), **Adjoining pages** (which sheet is north, east, south and west) and **On this page**. Where another printed sheet lies beyond an edge or a corner, its number is on the map there, with an arrow to it.
- **What is drawn**: every route shown on the map with its named points (an IP a square, a target a triangle, a checkpoint a circle), the FLOT and phase lines, every shown threat with its detection ring (dashed) and engagement ring, each open LZ/PZ's target and boundary, and the local points of every shown set. Hidden routes, threats and point sets are left out. Not drawn: the routes' doghouses and tick marks, your own map layers and the slope map.
- **The tables**, after the maps: a **nav log** for each route, as its plan in the Routes panel has it (each point's grid, course, distance, leg time, elapsed time, clock time, altitude, airspeed and ground speed, then the totals); the **threats** (grid, detection and engagement ranges, notes); and the **LZ/PZs** (grid, elevation, size, landing heading and the slope call at that heading, or that it has not been analysed).

In the dialog:

- **Paper**: *Letter* (the default), *Tabloid*, *A4* or *A3*, all landscape. Letter and A4 print at most 24 pages at once, Tabloid and A3 at most 12; past that the dialog says how many the routes need and asks for a smaller scale or larger paper.
- **Pages at**: *1:50,000* (the default) or *1:100,000*. Each says how much ground a page covers on the paper chosen: on Letter, 10 by 9.1 km at 1:50,000.
- **Base map**: *Topo* (USGS's topographic map), *Imagery* (USDA's NAIP; the topographic map outside the lower 48) or *Sectional* (the FAA's VFR charts, which are 1:500,000 charts and so look coarse enlarged to 1:50,000). Mapbox's maps are never printed: their terms do not allow it.
- **Name**: at the top of each page, and the file's name (`NAME map.pdf`). In a Mission Pack it starts as the pack's name.

The PDF is printed by the server when you press **Download PDF** and nothing is kept there; it takes a few seconds, longer for a big mission. It needs the server's PDF printer; where there is none, the dialog says so. Print at 100% (no "fit to page") so the scale holds.

![The Mission PDF dialog](images/mission-pdf/dialog.jpg)

![The overview: the routes, the FLOT and phase lines, a threat's rings, an LZ/PZ and local points, with the book's pages numbered on it and listed beside it](images/mission-pdf/overview.jpg)

![A page at 1:50,000 with the 1 km grid, where it lies on the overview, the pages adjoining it and the arrows to them at its edges](images/mission-pdf/page.jpg)

![The tables: a nav log for each route, the threats and the LZ/PZs](images/mission-pdf/tables.jpg)

## 7. On a phone

On a phone (a window 850 px wide or narrower) the app is laid out for one hand, and shows you only what you can use next.

| Nothing set | Target set | Drawing | Analysed |
|---|---|---|---|
| ![Nothing set](images/16-phone-start.jpg) | ![Target set](images/18-phone-target.jpg) | ![Drawing the boundary](images/19-phone-drawing.jpg) | ![Analysed](images/20-phone-analysed.jpg) |

- **Search** is the top of the screen. Tap it and it opens across the whole width with its list under it; **GO** is at its end. A grid is spaced for you as you type it.
- **Menu** (☰, beside GO) holds everything else from the top bar: the workspace, your account, **Tools** (the left panel: aircraft, analysis data, the slope map and LZ box switches), **Brief**, **Import** and the **Library**. Tap ☰ again, or the map, to put it away.
- **The crosshair** marks the middle of the map you can see. **Set Target** puts the target there: move the map until the crosshair is on the spot, then tap it. (Searching a grid, or a long press on the map → **Set as Target**, still work.)
- **The tools come in the order you use them**, at the bottom right where your thumb is:
  1. With no target: the route tool and **Set Target**. The route tool opens a short list: **Sketch a route**, **Draw the FLOT** or **Draw a phase line (PL)**. While you sketch a route, the same button ends it.
  2. With a target: **Analyze** and **Draw LZ** appear.
  3. While you draw a boundary, **Analyze** is greyed out until you tap **Finish LZ**.
  4. Once the LZ is analysed, the planning tools appear (helicopter, PZ marker, sector, backstop, unit, go-around). Set Target, Re-analyze and Draw LZ stay, as icons.
- **Capture** appears at the left once the LZ is analysed, and **Export** once you have set a capture area.
- **Undo and redo** appear beside the tools while there is something to undo.
- **Hide and show**: the **⌄** button under the tools folds them away (it then reads **Tools ⌃**). A tap on the map hides everything except the search bar, and the next tap brings it all back; so does ☰. A tap never hides anything while you are drawing, and a tap that closed a menu or folded the search does only that.
- On a short screen (a phone on its side, or with the bottom sheet raised) the tools that do not fit are behind **⋯ More**.

The route tool's choice, naming a phase line, and the phase line on the map:

![The route tool's choice of lines, naming a phase line, and the line drawn](images/35-phone-lines.jpg)

| Search open | Everything hidden | Menu |
|---|---|---|
| ![Search open](images/17-phone-search.jpg) | ![Hidden](images/21-phone-hidden.jpg) | ![Menu](images/22-phone-menu.jpg) |

---

## Tips & troubleshooting

- **First action after idle is slow** — the backend spins down when unused; the first analysis/search after a while can take up to a minute while it wakes. Subsequent requests are fast.
- **Sign-in button does nothing / login popup blocked** — make sure your browser allows popups for the site, and give a slow backend a moment to respond after choosing an account.
- **Imported route looks like a straight line between two named points** — that's correct: the serpentine shaping points still exist (small dots). If a route is cluttering the view, hide it with the eye toggle instead of deleting.
- **On mobile**, the search is the top of the screen, the rest of the top bar and the left panel are behind the ☰ button beside it, the tools appear on the map as you need them, and the dock is a sheet along the bottom. See [On a phone](#7-on-a-phone).
