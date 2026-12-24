# Strip charts for GPS-degraded flight — plan

Status: **proposed** (2026-12-06), waiting on the owner's answers (§9). **The Export menu's strip charts are built** (2026-12-07, §7.4):
the brief's narrow strip printed on its own, at 1:50,000, 1:100,000 or 1:250,000, with the person's map layers, the map's doghouses and
the tick marks. The rest is not built. The samples in §2.2 were drawn on a developer's machine with the brief's own code, plus a few
changes made for the samples only.

The owner asked for an "investigation spike for creating strip charts for gps-degraded environments that can be printed or opened
on a tablet. It would be high-res strip charts with dog houses." This file covers:
- what Army doctrine says goes on a prepared strip map;
- what the app already has;
- what to change, and the formats;
- which base maps may be printed under their terms;
- the person's own imported map layers (MBTiles, GeoTIFF, georeferenced PDF) drawn on a strip over the base map;
- how a strip reaches the tablet;
- the steps.

The owner added, the same day: "make sure that if desired, imported MBTiles/GeoTIFFs, etc being built in the other session can be
included as strip map imagery on top of a basemap where applicable." That is §5.4.

Where this plan and the code disagree once it is built, the code wins (AGENTS.md §16). Sources are in §10.

---

## 1. What doctrine puts on a strip map

Without GPS, a crew flies the route by **dead reckoning** (the clock and the compass) and by **pilotage** (reading the ground). TC 3-04.4,
*Fundamentals of Flight* (July 2022), ch. 5, paras 5-24 to 5-35, says how aviators prepare the map. FM 3-04.203 (2007), which it replaced,
has the same text. The term "strip map" is not used there: TC 3-04.4 speaks of prepared maps and kneeboard cards, and it says
"Xerographic copies of the JOG map cut to appropriate size, with route posted, serve as excellent en route cards".

| What | Doctrine (TC 3-04.4, 5-25 to 5-29) | In the app today |
|---|---|---|
| **Scale** | 1:50,000 from the surface to 200 ft above the highest obstacle; 1:100,000 from 200 to 1,000 ft above it; the 1:250,000 JOG "should be the primary map" en route; 1:500,000 (sectional, TPC) beside them | The brief's strips are 1:100,000 or 1:250,000 |
| **Route** | A solid line. Corridor boundaries `- . - . -`, alternate routes dashed, NOE routes dotted | The brief's strips draw a solid amber line |
| **Checkpoints (ACPs)** | A circle centred on a dot on the feature, named, with the planned arrival time beside it, on the side it is arrived from. ACPs 5 to 20 km apart at 1:100,000 and below | Named points, drawn as dots with names, and no times |
| **LZ/PZ** | A triangle over the objective; each aircraft's touchdown point a `+` | A square |
| **Doghouse** (navigation information block) | In this order: **designator of the next waypoint, magnetic heading to it, the distance (NM or km, said which), estimated time en route**. Altitude and airspeed go on the navigation card, not in the doghouse | The map's route doghouses: next point, **true course**, time mm+ss, **km**, **airspeed**. The brief's strips write each leg's course, nm, h+mm+ss and altitude as text |
| **Tick marks** | On either side of the course line, for elapsed time and distance, always in one unit (NM or km), each on a set side by unit SOP. TC 3-04.4's example puts time on the right and distance on the left. It gives no interval; the Navy's helicopter school uses 1 NM, or 30 s to 1 min, and never both on one route | Not built. Another session is building timed ticks on the map |
| **Hazards** | Posted to at least 10 NM either side of the course line; significant lights (beacons, cities) to 15 NM | What the base map shows |
| **Orientation** | Notes and writing oriented to the direction of flight; a large north symbol on each fold | The brief's strips are course up, with a north arrow |
| **Ink** | Fine or medium **black** for routes, ACPs and time-distance-heading data. When printing, "a line color that contrasts with the background". **Red for hazards**; red or orange for wires and towers; yellow may highlight water. **Never blue**: "they cannot be seen under the blue filters used in the cockpit" | An amber route, a yellow note, a **dark-blue grid** |
| **Times** | Hard `00:00:00`, soft `0000`, elapsed `00+00+00` | The nav log's `h+mm+ss` is the elapsed form |
| **Kneeboard cards** | In black ink, letters and numerals at least ¼ inch, in transparent checklist pages on the kneeboard | — |

Flying without GPS has two consequences:
- **The corridor must be wide enough to recover from being off course.** A 10° error over a 20 km leg puts the aircraft 3.5 km off the
  line. That is past the edge of the brief's 5.5 km strip at 1:100,000.
- **What the crew steers by must be magnetic.** The compass reads magnetic, and the doghouse says magnetic heading. The app has no
  declination (AGENTS.md §15), and north Georgia's is about 5.7° W.

---

## 2. What the app has, and the samples

### 2.1 The brief's strips (B6, docs/MISSION_BRIEF.md §2.6)

The mission brief already prints strip charts in its appendix. They are built across the web, Android and the server, in four parts.

**Cutting.**
- `stripChartsOf` in `compile.js` (the brief's `compileBrief`), ported to Android as `StripCharts` in core-brief. Both are held to
  `brief/compile.json`.
- Each route, from its first named point to its last, is cut into strips of 5.5 × 21.5 cm at 1:100,000 or 1:250,000.
- A strip ends at a turn of more than 20°. A long leg runs on over several strips.
- Each strip carries:
  - its route and part, and its course (true);
  - its centre, size and path;
  - its checkpoints;
  - a note for each leg on it: course, nm, h+mm+ss and altitude;
  - the LZ/PZs and threats on it.

**The grid.** `stripGrid.js`, ported to Android as `StripGrid`, held to `brief/strip-grid.json`. It adds the MGRS 1 km lines when the PDF
is asked for.

**Drawing.** `draw_strip` in `backend/brief/figures.py`:
- the base map's tiles are fetched north up round the turned rectangle, brought to the strip's scale, turned course up and cut out, as one
  JPEG at **200 px** to the printed inch;
- the plan goes over it as SVG in the strip's own pixels: the numbered grid, the route, checkpoints, leg notes, a north arrow turned to
  true north, and the attribution.

**Printing.** `pages.py`, `brief.html` and Gotenberg, three strips to a letter or A4 page.

**Base maps.** `options.stripMap` is *topo* unless the brief asks for another. Note what each name means here:
- *topo* is **Mapbox Outdoors**, not USGS's map (`figures.SOURCES`);
- *satellite* is Mapbox Satellite;
- *sectional* is our own FAA chart build where it covers, and ArcGIS's elsewhere.

So a strip chart is already data that both clients make with shared, fixture-held code, and the server only draws it. What is missing
for the owner's request:
- a strip chart on its own (today it comes only inside a whole brief);
- doghouses and ticks;
- magnetic headings;
- doctrine's symbols and colours;
- a resolution and a base map fit for print;
- a wider format;
- a way onto the tablet.

### 2.2 Samples

**How they were made.**
- **Route:** ALDERAAN from the brief fixture (`contracts/fixtures/brief/compile.json`, OP DK): Dobbins to LZ BLUEBIRD in north
  Georgia, 45 nm.
- **Code:** the web's own `compileBrief` and `stripGrid.js`, and the server's `figures.py`.
- **Printing:** Chrome. Gotenberg is Chromium, and Docker was not to hand.

**Changed for the samples only:**
- a USGS topo source;
- the base at 300 px to the inch;
- the card's strip size;
- the route, checkpoints and grid in black;
- a doghouse in doctrine's order in place of each leg's note. The course in it is still true, because the app has no declination.

![The brief's strips today, and the same strips on USGS topo with doghouses](images/strip-charts/as-built-and-usgs.jpg)

*ALDERAAN 2 to 4 of 6, 1:100,000, 5.5 × 21.5 cm. Left, as built: Mapbox Outdoors at 200 px/in, the legs as text. Right: USGS topo at
300 px/in, in doctrine's black, with a doghouse on each leg.*

| Kneeboard card 1:100,000, USGS topo | Kneeboard card 1:50,000, USGS topo | Kneeboard card 1:250,000, VFR sectional | Night, for a tablet |
|---|---|---|---|
| ![](images/strip-charts/card-100k.jpg) | ![](images/strip-charts/card-50k.jpg) | ![](images/strip-charts/card-250k-sectional.jpg) | ![](images/strip-charts/card-night.jpg) |

*Each card is a 5.5 × 8.5 in page holding 12.5 × 18 cm of map, so at 1:100,000 the corridor is 12.5 km wide (the brief's strip has 5.5 km).
The sectional here is ArcGIS's, enlarged about twice, because the developer's machine has no chart build. The night card is the day card
with its lightness turned over.*

![Map words at 300 px/in, as printed](images/strip-charts/labels-at-300-dpi.jpg)

*Crops at the printed size's 300 px/in, each 5 × 3.4 cm of paper. Left: USGS topo at its own level for 1:100,000 (14). Middle: one level
coarser (13), enlarged. Right: 1:50,000 at level 15.*

**What the samples show:**

1. **USGS topo is the better strip map** for pilotage at 1:50,000 and 1:100,000. It has contours, streams, named roads, power lines (the
   dashed line across the left crop), buildings and woods. Mapbox Outdoors at 1:100,000 is mostly flat green and grey with few contours.
2. **A map made of screen tiles prints its words small.**
   - USGS's tiles are drawn for a screen at 96 dpi. At 300 px/in their words come out at about 3 to 4 pt: sharp, but small (left and
     right crops).
   - One level coarser and enlarged, they are about 7 pt, but soft and fewer (middle).
   - Lines, contours and colour print well either way.
   - USGS's own export at 300 dpi does not help, because it resamples the same cache (§5.2). Only a map drawn for print (§5.3) fixes the
     words.
3. **Black reads on every base**, the sectional included, and survives the cockpit's blue filters. The brief's amber line and blue grid
   would not.
4. **The doghouses read.** They are 7 pt monospace in a box 1.1 cm wide. At 1:250,000 they cover more ground than they should.
5. **The 1 km grid is too dense at 1:250,000**: 4 mm squares, and more numbers than the edge holds. That scale wants 10 km lines.
6. **The cutting rules leave a card half empty.** A leg longer than a strip is cut into equal parts, each drawn from the bottom of its own
   strip. So an 18 cm card holds 10.7 km of a 21.5 km leg and nothing ahead of it (the 1:100,000 card). For a card, centre each piece so
   the ground before and after it shows (§4.2).
7. **The sectional at 1:250,000 is crowded and soft.** It is a 1:500,000 chart enlarged twice; a TAC at 1:250,000 is its own size. But
   the sectional is what crews already read for airspace and obstacles.
8. **A night card needs its own colours.** Turning the map's lightness over works for the ground. The route, doghouses and grid need night
   colours of their own.

**Size and cost.**
- A 300 px/in strip's map is 0.5 MB of JPEG (5.5 × 21.5 cm) to 0.9 MB (card).
- Tiles the 45 nm route needs:

  | Layout | Tiles |
  |---|---|
  | Narrow strips, 1:100,000 | about 600 |
  | Cards, 1:100,000 | 1,050 |
  | Cards, 1:50,000 (14 cards) | 1,770 |
  | Cards, 1:250,000, sectional | 230 |

---

## 3. Recommendation

**What to build:**
- a strip chart export of its own, from a route set or a single route;
- printed by the server as a PDF with the brief's code;
- on USGS topo at 300 px/in;
- in doctrine's symbols and colours;
- with a doghouse in doctrine's order and the timed ticks on each strip;
- as kneeboard cards by default;
- kept on the tablet as a document.

**In order:**
1. **Print-safe, sharper strips, in doctrine's colours.** Server-side and small, and the brief's appendix gains it too:
   - USGS topo as a strip base, and the default;
   - Mapbox off printed strips (§5.1);
   - the base at 300 px/in;
   - black route, checkpoints and grid, red for hazards, never blue;
   - ACPs as a circle on a dot, LZ/PZs as a triangle;
   - 10 km grid lines at 1:250,000;
   - 1:50,000 as a scale.
2. **The strip chart export**, web first, then Android:
   - *Strip charts…* from a route set, a route, and the Export menu;
   - a card or the narrow strip;
   - 1:50,000, 1:100,000 or 1:250,000;
   - USGS topo, the VFR chart or USGS imagery;
   - over that base, any of the person's imported map layers that cover the route, each at its own opacity (§5.4);
   - letter or A4;
   - made in the background, as the mission overlay is, and downloaded.
3. **Doghouses on the strip, in doctrine's order:** next point, heading, distance in the scale's unit, time en route. The map's and the
   mission overlay's doghouses follow (§4.4).
4. **Ticks on the strip**, from the tick-mark work's own function, once it lands. Time on one side and distance on the other, or one of
   the two.
5. **Magnetic heading.** Put the World Magnetic Model in the shared code, held to NOAA's test values, so that:
   - doghouses say magnetic heading, with the planner's wind correction;
   - the strip prints the declination.

   This changes every heading in the app, so it is the owner's decision (§9).
6. **On the tablet:**
   - kept in the Library or a pack as a document, which Android reads offline and at night;
   - on the iPad, opened in ForeFlight's Documents, which inverts it at night;
   - and one try of a geospatial PDF in ForeFlight.
7. **Hazards and terrain**, for each strip:
   - the highest ground and the highest obstacle in its corridor;
   - the FAA's obstacles within 10 NM of the line, drawn where they fall on the strip and listed where they fall off it.
8. **Later, a map drawn for print** (§5.3), if crews find the topo's 3–4 pt words too small.

**Not recommended now:**
- a strip view drawn natively in the apps (§6.3);
- any Mapbox map on a printed strip (§5.1).

---

## 4. The strip chart itself

### 4.1 Formats

| | Kneeboard card (**proposed default**) | Narrow strip (the brief's) |
|---|---|---|
| Page | 5.5 × 8.5 in (half letter: the oversized kneeboard page); A5 for A4 | 3 to a letter or A4 page |
| Map | 12.5 × 18 cm (the card less its margins, a title line and a legend line) | 5.5 × 21.5 cm |
| Ground at 1:50,000 | 6.25 × 9 km | 2.75 × 10.75 km |
| Ground at 1:100,000 | 12.5 × 18 km | 5.5 × 21.5 km |
| Ground at 1:250,000 | 31 × 45 km | 13.75 × 53.75 km |
| Printed | One to a page, or two to a letter page cut in half (the print dialog's *2 per sheet*) | As the brief prints it |
| Tablet | One card a screen, portrait, which is the shape of a tablet | Three tall strips a page, small on a screen |

**Why the card is the default.**
- Its corridor is more than twice as wide.
- It is the kneeboard's own page: half letter is the oversized checklist page; a 5 × 8 in page is the common smaller one and could be a
  second size.
- A tablet shows it one page at a time.

The narrow strip stays for the brief's appendix and for crews who fold strips.

### 4.2 Cutting

The brief's rules (`cutIntoStrips`) stand, measured on each format's own size, with one change for the card: **each piece is centred along
its strip**. Today a piece starts at the strip's bottom margin. Centred, a card whose piece is shorter than the card (a turn, or a long leg
cut into equal parts) shows the ground before and after the piece instead of an empty half. Successive strips then overlap by more than
the 5% margin, which is what a crew wants at a turn.

The narrow strip keeps today's rule, so `compile.json`'s strip cases do not move unless the owner wants both alike.

Today the cutting lives inside `compileBrief`, and Android's `StripCharts` follows it exactly. The export takes it out of the brief as a
function of its own, with its own fixture cases for the card. A sketch of the signature:

```
stripCharts(routes, stops, threats, {scale, format})
```

Both apps then make the same strips from a route set without a brief.

### 4.3 What a strip shows

**Colours.** Doctrine's: black for the route, checkpoints, doghouses and grid; red for hazards and threats; nothing that relies on blue.
Each line gets a white casing so it contrasts with any background.

**On the map:**
- **The route**, a solid black line on a white casing, and the strip's part of it.
- **Checkpoints (ACPs)**: a circle centred on a dot, the name, and the **planned arrival time** beside it on the side it is arrived from.
  The time is a clock time where the route has a clock, else elapsed (`00+00+00`). The SP and RP use FM 1-02.2's symbols where the unit
  SOP wants them.
- **LZ/PZs**: a triangle over the target.
- **Threats**: red, with their rings where they cross the strip.
- **A doghouse on each leg** (§4.4).
- **Ticks** (§4.5).
- **The MGRS grid**: 1 km at 1:50,000 and 1:100,000, 10 km at 1:250,000, numbered on the edges as today.
- **A large north arrow** turned to true north. With magnetic (§4.6), a magnetic arrow beside it, and the declination.

**Around the map:**
- **The title line**: route, strip *n* of *N*, the course up the strip, the scale.
- **The legend line**:
  - the MGRS squares;
  - the declination and the model's year (or *headings TRUE*);
  - what the doghouse's rows are;
  - the base map and its date (a chart's edition and expiry);
  - the highest ground and obstacle in the corridor (§4.7);
  - *UNCLASSIFIED*.

### 4.4 Doghouses

**What the map's route doghouse says today** (`routeDoghouses.js`, `doghouseBox.js`), worked out from the route's plan:
- in the roof, the next point;
- then the leg's **true course**;
- its time as mm+ss;
- its length in **km**;
- its planned **airspeed**.

**What doctrine's doghouse says, in this order:**
1. the next point;
2. the **magnetic heading** to it;
3. the distance, saying NM or km;
4. the estimated time en route.

Proposed for every doghouse (the map, the mission overlay, the strip), so a crew sees one doghouse everywhere:
- **The roof**: the next point, as today.
- **Heading, not course.** The heading is the course plus the wind correction, which the planner already works out
  (`solveWindTriangle`'s `windCorrectionDeg`) and nothing shows. It is magnetic once there is a declination (§4.6), and says `T` until then.
- **The distance in the scale's unit.** Doctrine spaces ACPs in km at 1:100,000 and below, and in NM at 1:250,000 and above, so:

  | Where | Unit |
  |---|---|
  | Strips at 1:50,000 and 1:100,000 | km |
  | Strips at 1:250,000 | NM |
  | The map | km, as today |

- **The time en route**, mm+ss.
- **Airspeed** leaves the doghouse, as doctrine has it, or stays as a fifth row: the owner's choice. The LZ/PZ's own landing and takeoff
  doghouses are a separate question and are not changed here.

**On the strip**, the doghouse is drawn from the same function as the map's: an SVG box beside its leg, on the right of the way it is
flown, turned by the leg's course less the strip's (so nearly upright on a course-up strip), and repeated on every strip the leg crosses.
It replaces the text note.

### 4.5 Ticks

The strip takes its ticks from the same function as the map's timed tick marks, which another session is building, so the map, the
mission overlay and the strip agree. For each tick the strip needs:
- its place on the line;
- its label: the planned clock time, or elapsed time from the SP where the route has no clock;
- whether it is a major one.

Doctrine puts time ticks on one side of the course line and distance ticks on the other, in one unit, each side fixed by unit SOP. It
gives no interval; the Navy's school uses 1 NM, or 30 s to 1 min. The proposal:
- **time on the right and distance on the left**, as doctrine's example has it;
- an interval of 1 minute and 1 km, or 1 NM at 1:250,000;
- either set can be turned off;
- the doghouse sits beyond the ticks.

Nothing about the ticks themselves is decided here.

### 4.6 Headings: true until there is a declination

The app's headings are true (AGENTS.md §15). Doctrine's doghouse is magnetic, and a crew steering by the compass without GPS needs
magnetic. Until the app has a declination, every heading on a strip says `T` (`028°T`) and the legend says *headings TRUE*.

**The fix is the World Magnetic Model**, WMM2025, from NOAA and the NGA:
- **Licence:** public domain.
- **Valid** from 2025.0 to the end of 2029.
- **Coefficients** and **official test values** are published (§10).
- **What it is:** a sum of spherical harmonics to degree 12. In code, it would be:
  - written in JavaScript in the shared code;
  - ported to Kotlin, and later Swift;
  - held to NOAA's test values as a fixture, as MGRS is held to PyGeodesy.
- **North Georgia:** the research for this plan evaluated it at 34.6° N 84.3° W and got **5.7° W in 2026**, moving about 0.05° a year. So
  ALDERAAN's 028°T course is about 034°M before wind.

Once it is in, the strip prints:
- magnetic headings (`034°M`);
- the declination at each strip's middle (`Declination 5.7°W, WMM2025`);
- a magnetic north arrow.

Where else magnetic should show is the owner's decision: the map's doghouses, the nav log, the brief, the LZ's landing heading, AMPS. The
strip needs it most. **The model expires**: a build after 2029 needs WMM2030's coefficients, and the strip should say which model it used.

### 4.7 Terrain and hazards

- **The base map shows the ground.** USGS topo has contours, streams, roads, power lines, the towers it knows, woods and names.
- **The highest ground in each strip's corridor.** Taken from the DEMs the server already holds (and Terrarium where it has none), in feet
  MSL. Printed in the legend line and marked on the strip. Cheap (`terrain_provider`).
- **Obstacles: the FAA's Digital Obstacle File (DOF).**
  - Towers, stacks and wind turbines, with their AGL and MSL heights.
  - Public domain; updated every 56 days, with a daily CSV in decimal degrees (§10).
  - Doctrine posts hazards to 10 NM either side of the line, which is wider than any strip's corridor. So: draw the obstacles that fall on
    the strip with their MSL heights, and list the rest in the margin by bearing and distance from the nearest checkpoint.
  - A new data source. The server would keep it current, as it keeps the places index and the VFR charts.
- **Wires** matter most at 50 ft AGL, and the DOF mostly lacks them. USGS topo draws the larger transmission lines. A dataset of them for
  the strip, such as OpenStreetMap's power lines under its licence, is a later question.
- **Light sources** (cities, beacons) to 15 NM, for NVGs: later.
- **The profile.** The ground along the route against the planned altitude is the MSL-below-terrain session's ground. A small profile in a
  card's margin is a later choice.

---

## 5. Base maps, their terms, and resolution

### 5.1 Base maps

| Base | May it be printed? | Good for | Notes |
|---|---|---|---|
| **USGS topo** (The National Map, `USGSTopo`) | **Yes, public domain.** Credit asked: *Map services and data available from U.S. Geological Survey, National Geospatial Program* | 1:50,000 and 1:100,000 | Already the app's USGS base map and the mission overlay's base (`usgs_topo.py`). Tiles to level 16 |
| **VFR chart**: our FAA chart build, or ArcGIS's where it does not reach | **Yes, public domain.** The FAA asks that tailored versions keep the original's notations and symbology, which a crop of the chart does | 1:250,000; airspace and obstacles | A sectional is 1:500,000, a TAC 1:250,000, a helicopter chart 1:125,000; the build stacks them, finest on top. The strip names the chart's edition and expiry, as the brief's figures do |
| **USGS imagery** (The National Map, `USGSImageryOnly`, NAIP in CONUS) | **Yes, public domain** (USDA and USGS). NAIP after 2019 was once said to be heading for a licence; check before release (AGENTS.md §13 already says so for the LiDAR's colour) | Imagery strips: what the ground looks like | Not offered anywhere in the app yet; one source entry |
| **Mapbox** Outdoors or Satellite | **No.** Mapbox's Product Terms §1.7 forbid any printed or static digital copy (PDF, JPG, PNG) except as listed: promotion, 100 Studio exports, and only Mapbox Streets v8. §1.7.4 allows buying print rights in an order | The screen | **What the brief prints today** (MISSION_BRIEF.md's owner decision 10, still open) |
| **An imported map layer** (the map-layers work: an MBTiles, GeoTIFF or georeferenced PDF the person uploaded, §5.4) | **The person's own file, on their own terms.** They chose to upload it and to print it; the strip names it. Unclassified only (AGENTS.md §2) | Whatever it is: a unit's 1:50,000 map, a mosaic of fresh imagery, an air-assault graphic | Drawn **over** the base map where it covers the strip, never in place of the base where it does not |
| None | — | A route on white, for drawing on | With an imported layer, the layer alone |

**Recommended:**
- **USGS topo by default**;
- the VFR chart and USGS imagery as choices;
- **no Mapbox on any printed strip.** The brief's strips take the same default.

**Not this plan's to fix, but the same terms apply:**
- the brief's other figures, whose default is Mapbox Satellite;
- the LZ card, whose imagery is Mapbox's (`export_service.py`).

Both are printed or static copies under §1.7, and should be raised with the owner on their own.

### 5.2 Resolution and vector

- **Everything the app draws is vector**: the route, doghouses, ticks, the grid and its numbers, names, the north arrows. They are SVG, so
  they print as sharp as the printer allows (they already are on the brief's strips).
- **The base map is a raster at 300 px to the printed inch**, up from 200 today. The ground resolution each scale needs, and the USGS level
  that gives it:

  | Scale | Ground per pixel | USGS topo level | Level's ground per pixel at 34° N |
  |---|---|---|---|
  | 1:50,000 | 4.2 m | 15 | — |
  | 1:100,000 | 8.5 m | 14 | about 7.9 m |
  | 1:250,000 | 21 m | 13 | — |

  The server's `StripFrame` already picks the coarsest level as sharp as the strip and shrinks it with Lanczos; only `STRIP_PX_PER_CM`
  changes. Where the strip is finer than the source's finest level, the map is enlarged: the sectional at 1:250,000, or anything at
  1:25,000.
- **The words on the base are the source's.** On USGS topo at 300 px/in they are about 3 to 4 pt (§2.2, item 2).
  - USGS's `export` at a higher dpi does not help. The research for this plan tried it, and the cached `USGSTopo` service resamples its
    96-dpi tiles rather than drawing again.
  - Crews may find the words small in a cockpit. The cure is a map drawn for print.

### 5.3 Later: a map drawn for print

There are two ways to get one, in order of cost.

**1. The National Map's dynamic services, drawn by USGS at 300 dpi.**
- `carto.nationalmap.gov` serves contours, transportation (roads by class, airports, railroads, trails), structures and geographic names as
  dynamic map services. Asked for at 300 dpi, they really draw again, with words and lines at print size (the research tried it).
- They would go over USGS's cached shaded relief (`USGSShadedReliefOnly`) and hydrography (`USGSHydroCached`).
- Each request is at most 4,096 px a side, so one request per layer covers a card.
- Public domain, and no styling of our own to keep. Its words are still drawn north up, then turned with the map. Whether its export
  takes a `rotation`, which would keep words upright on a course-up strip, is to try.

**2. A base of our own, from data that is public domain or already ours.**
- Shaded relief from the DEMs: a raster with no words, which prints well.
- Contours from the same DEMs, using the slope map's contour code (`_slope_contours`) at an interval for the scale.
- Names from the place index: GNIS summits, gaps, lakes, streams, towns, and NASR airports and heliports.
- Obstacles from the DOF.
- Roads, streams and power lines from The National Map's vector services or OpenStreetMap.
- What it buys: every word at a size chosen for print, upright on a turned strip, and night colours of its own.
- What it costs: weeks of work and a style to keep.

**Recommendation:** try the first once crews have flown the USGS strips and said whether the words are too small.

### 5.4 Imported map layers on a strip

Another session (item 6, `docs/MAP_LAYERS.md`, PR #214, not merged yet) lets a person import an MBTiles, a GeoTIFF or a georeferenced PDF as a
**map layer**. Each is drawn on the map as an overlay with an opacity, over whichever base map is chosen.

What that work already does, and what the strip relies on:
- **The server converts every upload into an MBTiles of its own** (raster tiles in Web Mercator) and keeps it by SHA-256 under
  `MAP_LAYERS_DIR`. It keeps nothing else, including the original file.
- **The layer is a Library record** (`SavedMapLayer`) **or a pack item** of kind `maplayer`. Its data names the file and its `bounds`,
  `minzoom`, `maxzoom`, tile format and tile size (`tile_px`: 256 for a GeoTIFF or PDF, the file's own 64 to 1,024 for an MBTiles;
  optional, so a record without it means reading the first tile).
- **The server reads one tile from that file with no HTTP**, as the brief's figures read our VFR chart build (`charts.serve`).
  `maplayers.serve.tile(digest, z, x, y)` takes XYZ rows counted from the north, returns None for a tile the file lacks, and raises
  `LookupError` for a file not on disk.
- **Who may see a file is one check**, `maplayers.access.files_seen_by(user, digests)`, the same one the layers' signed links use. A
  person sees their live Library layers (with `map_layers`), and the live layers of the packs they are in (with `mission_packs`,
  whether or not they have `map_layers`). It imports the models, so it is called from the API's process.
- Its owner's answer 4 left map layers **out of the mission overlay**: the MBTiles download stands in there. The strip is a different
  product, and the owner wants layers on it.

**How a strip draws them:**
- **Chosen in the export dialog.** It lists the person's layers (the Library's, and the open pack's) whose bounds touch the routes'
  strips. Ticked by default: the ones switched on in the Layers control, at the opacity set there. Layers that touch no strip are not
  offered. The brief's setup can offer the same choice later, since it uses the same drawer.
- **Sent by reference, never as pixels.** The client sends each layer's file hash and opacity. The server keeps only the files that
  `files_seen_by` allows for the person asking, as the layers' signed links do, and ignores the rest without a word. This holds in a pack too:
  every member may draw the pack's layers.
- **Drawn in this order:** the base map, then each layer over it in the order the Layers control lists them, then the plan's vector marks
  (grid, route, doghouses, ticks, names). That is the map's own order.
- **Each layer is fetched and turned on its own**, through the same `StripFrame` as the base:
  - at the layer's own finest level that is as sharp as the strip, between its `minzoom` and `maxzoom`;
  - turned course up and cut out with a transparent fill, rather than the base's grey;
  - kept with its alpha, since the base's tile reader flattens transparency onto grey and a layer's must not;
  - laid on the base at its opacity.

  Its tiles come off the server's own disk, so a layer adds next to nothing to the job's time. A missing tile is transparent; a file
  gone from the disk (`LookupError`) leaves the layer off that strip, and the legend says so.
- **"Where applicable":**
  - A layer is drawn only on the strips it reaches. Outside its bounds, and where its tiles are transparent, the base map shows.
  - Where the strip is finer than the layer's finest level, the layer is enlarged, and the legend says so (*ELLIJAY 1-50K enlarged 3×*),
    as the map says for the VFR charts.
  - A layer that covers a whole strip may stand in for the base (*None* under it). One that does not, leaves the base everywhere else.
- **Named in the legend line**, with the base: *USGS The National Map · imported: ELLIJAY 1-50K.pdf*. A layer is the person's own file.
  Printing it follows its own terms and markings, which are theirs to know. The app's rule still holds: unclassified only, no CUI.
- **At night:** the night PDF turns the layer's lightness over with the base's.
- **On Android:** the server draws the layers, so Android's *Strip charts…* (S7) can offer them before Android draws layers on its own
  map (their M4). It needs only to read the `maplayer` records and pack items the feed already carries from API 4.0.0 (names, bounds,
  file hash), which it passes over today.

**What it needs from the map-layers work** is in PR #214 (2026-12-06): `maplayers.serve.tile`, `maplayers.access.files_seen_by` and
`tiles.tile_px`, none of them tied to its routes. `docs/MAP_LAYERS.md` §6.3 and §7 point back here.

Nothing changes in their storage, routes or API version. The strip job takes a list of hashes, as `POST /api/map-layers/links` does.

---

## 6. On the tablet

### 6.1 The PDF is the product

One PDF serves both the printer and the tablet:
- it opens offline in any reader, on Android, an iPad or a phone;
- the brief's PDF route already makes one;
- a strip chart PDF has one card (or one page of narrow strips) to a page, with bookmarks by route and strip.

### 6.2 How it reaches the tablet

| Tablet | Path | Offline | Night |
|---|---|---|---|
| **Android, EZ/PZ** | *Strip charts…* in the Routes panel. The PDF opens in the app's document viewer (D3) or goes to the share sheet. *Save to Library* or *to the pack* keeps it as a **document** that every member can read; *Keep on this device* holds it offline | Yes, once kept | The viewer's night veil, or the night PDF |
| **iPad, ForeFlight** | Download it in Safari (or from the web's document viewer), then into ForeFlight's **Documents**: its + button reads from Files; AirDrop and email also work; or ForeFlight's Cloud Documents (Dropbox, Box, OneDrive) on Essential plans and above | Yes | **ForeFlight can invert documents at night** (a setting since 8.3) |
| **iPad, any reader** | The same file in Files, Books or a PDF app | Yes | The night PDF |
| **The web, a laptop** | Download and print | — | — |

**Keeping a strip chart as a document needs nothing new on the clients.** The server makes the PDF, and can store it as a document itself
(a document's content is only ever the server's: docs/DOCUMENTS.md), in the Library or a pack. Documents are off until launch
(`DEFAULT_OFF`).

**Geospatial PDF.** ForeFlight takes geospatial PDFs in **both the Adobe and the OGC encodings**, and shows the aircraft on them. They are
loaded as a map layer or as a plate, in a content pack, which most subscriptions include; ForeFlight's public pages do not say whether a
geospatial PDF in Documents shows ownship.
- A strip's mapping is a turned affine of its pixels, which the PDF's geospatial dictionary can describe. The server would add it with
  pypdf after Gotenberg prints.
- Worth one try on the owner's iPad before it is built: does ForeFlight take a turned page, and a page of several maps?
- Not needed where GPS is denied, since there is no ownship to draw. Useful when GPS comes back.
- The mission overlay (MBTiles) already puts the same routes on ForeFlight's map.

### 6.3 Not now: a strip view in the apps

A strip drawn natively, course up on the tablet's map, with cached tiles and the night palette, would be live and editable. But it is a
third renderer of the same strip, on two platforms, and its offline tiles are the map's own question. The PDF already works offline,
prints, and opens on any tablet. Revisit if crews want strips that change with the plan while airborne.

### 6.4 Night

**Printed.** The page is read under the cockpit's lighting, often behind blue filters (TC 3-04.4) or under a red light. So:
- the strip's own marks are black and red, never blue;
- a casing sets them off the map;
- the base map's own blues (water, the topo's grid) fade under the filters, which doctrine expects ("An iridescent yellow marker may be
  used to highlight hydrographic features").

**On a tablet:**
- ForeFlight inverts a document at night.
- Android's document viewer has a night veil.
- A **night PDF** (the sample) would darken the base map and draw the route, doghouses, grid and words in the app's night palette. It is
  the owner's call whether that is worth having beside the tablets' own night modes.

---

## 7. How it is built

### 7.1 The export, end to end

1. **The client compiles the strips** (web first, Android later):
   - the routes chosen, through the shared `stripCharts` (§4.2);
   - the grid (`withStripGrids`);
   - the doghouses, ticks and checkpoint times as data, each from its own shared function.

   It sends them to the server with the options: format, scale, base, paper, night, and the imported layers chosen (each file's hash
   and its opacity, §5.4).
2. **The server makes a job**, as the mission overlay does (`overlay_jobs.py`). A 1:50,000 route is about two thousand tiles, more than a
   request may take behind Cloudflare's 100 s. The job:
   - draws each strip (`figures.draw_strip`, extended);
   - lays out the pages (`pages.py`, a strips template);
   - prints them with Gotenberg;
   - keeps the PDF under a token for a while, as the overlay keeps its file.
3. **The client polls, then downloads**, or asks the server to keep the PDF as a document in the Library or the open pack.

**The routes:** `POST /api/strip-jobs` and its companions, needing `exports` (not `mission_brief`). Web only at first, and outside
`contracts/openapi.yaml` until Android calls it.

### 7.2 What the server draws differently

- **`SOURCES`:** `usgs-topo` and `usgs-imagery` join the others, and strips default to `usgs-topo`.
- **`STRIP_PX_PER_CM`:** 300/2.54 for the base. The overlay keeps its own units, since it is vector.
- **Strip sizes:** any size the client sends (the card's or the narrow strip's), each checked against its printed size and scale as today.
- **Doctrine's symbols and colours** in `strip_overlay_svg`: black on white casing, ACP circle-dot, LZ triangle, red hazards.
- **New marks**, from the data sent: doghouses, ticks and checkpoint times.
- **The grid's spacing** follows the strip: 10 km at 1:250,000.
- **Imported layers** (§5.4): only the files `maplayers.access.files_seen_by` allows for the person asking. Each is read through `maplayers.serve.tile`,
  turned with a transparent fill, and laid over the base at its opacity, under the vector marks.

### 7.3 Steps

| Step | What | Where | Depends on |
|---|---|---|---|
| **S1** | USGS topo as the strip base and default, and Mapbox off printed strips; the base at 300 px/in; doctrine's symbols and colours; 10 km grid at 1:250,000 (`stripGrid.js`, `strip-grid.json` regenerated, Android's `StripGrid` follows) | server, web, Android | the owner's answers 3 and 8 |
| **S2** | `stripCharts` taken out of the brief; the card format and its centring rule; 1:50,000; fixture cases; Android's `StripCharts` follows | web, contracts, Android | — |
| **S3** | The export: the dialog (*Strip charts…* on a route set, a route, and the Export menu); the server's strip job and PDF; the download. **Built in part** (§7.4): the Export menu's dialog and a PDF made while the request waits; not the route set's and route's menus, nor a job | web, server | S1, S2 |
| **S3b** | Imported map layers on the strip, over the base: the dialog's list (layers that touch the strips, those switched on ticked); the server's access check, turned layer and composite; the legend line. **Built** (§7.4) | web, server | S3, the map-layers work merged |
| **S4** | Doghouses in doctrine's order on the strip, and on the map and the overlay from the same function; checkpoint arrival times. **The map's own doghouse is on the export's strips** (§7.4); doctrine's order and arrival times wait on answer 4 | web, server, contracts, Android | S3, the owner's answer 4 |
| **S5** | Ticks on the strip. **Built for the export** (§7.4) | web, server | the tick-mark work |
| **S6** | Magnetic: WMM in the shared code, with NOAA's test values as a fixture; the strip's magnetic headings and declination; then wherever else the owner wants it | web, contracts, Android | the owner's answer 5 |
| **S7** | Delivery: keep as a document (Library or pack); Android's *Strip charts…* in the Routes panel; the ForeFlight geospatial-PDF try | server, Android | Documents launched; S3 |
| **S8** | Terrain and hazards: highest ground and obstacle per strip; DOF obstacles within 10 NM | server | S3 |
| **S9** | A night PDF | server | S3, the owner's answer 7 |
| **S10** | A map drawn for print (§5.3), first through The National Map's dynamic services | server | the owner's call after crews have flown S1 to S8 |

**How the steps add up:**
- S1 alone already makes the brief's strips better, and printable under their terms.
- S1 to S4 is the owner's request as stated: "high-res strip charts with dog houses".
- S5 and S6 make it a strip a crew can fly without GPS.

### 7.4 What is built: the Export menu's strip charts (2026-12-07)

The owner asked, on 2026-12-07, for strip charts outside the brief ("we need an option in the export menu"), with the imported map layers
on the map used ("a 1:50k overlay map that I want to be able to use"), and "the doghouses and tick marks if enabled in the layers". What
was built is S3, S3b, S4 and S5 in their smallest form, on the brief's own strips; nothing of S1, S2 or S6 on:

- **Where**: *Strip charts* in the top bar's Export menu, for an account with `exports` and `routes`, offered while a route with two
  named points is shown (`App.jsx`'s `stripsKind`). Its dialog (`feature/stripExport/StripChartsDialog.jsx`) takes the plan as it stood
  when it opened (the app draws again as the map moves, and the strips are not cut again for that).
- **The strips are the brief's**, cut by the same code: `compile.js`'s `stripChartsOfRoutes` runs `stripChartsOf` on the routes shown,
  each planned as it stands, with the open LZ/PZs (`lzCards`) and the visible threats on them. The brief's own output is unchanged, so
  `brief/compile.json` and Android's port need nothing. **1:25,000 and 1:50,000** are offered here (`EXPORT_STRIP_SCALES`), not in the
  brief. At the brief's 200 px/in, in the brief's colours.
- **The route fills every strip** (the owner, the same day: "I want routes to take up the entirety of each chart. I don't like how it
  ends at random places and starts on the new chart. It should take up the entire chart, and the next chart should show the next part
  of the map, with slight overlap"). The brief's cut (`cutIntoStrips`) ends a strip at every turn of more than 20° and cuts a long leg
  into equal parts, so a 0.7 km leg to the SP had a strip of its own, mostly empty map. The export's (`fillIntoStrips`, `stripChartsOf`'s
  `fill`) instead, in its second form (the owner, of the first, which ended a strip where the route bent past its test and had the last
  strip reach back over the one before: "the route should continue all the way to the left … Chart 3 is useless, chart 2 should just
  finish the route to the LZ"):
  - sets a strip's course by the longest run from its start that it holds (`fitsStrip`, turning back along it by up to its margin), then
    **runs the route on, through any turn, until it leaves the strip** at its head or a side, and starts the next strip where it left;
  - **moves a strip across** by up to 35% of its width (`ACROSS`) where that carries the route further before it leaves, the least
    move that does, while the route keeps a twentieth of the width off the sides (`SIDE_INSET`, so a checkpoint at a turn is never on
    an edge) but where it leaves;
  - **puts all that is left on one strip where one holds it** (`restFits`: turned up to 45° off the line from its start to its end, no
    longer than the strip less its margins, within the brief's band either side, never back along it by more than a margin), set in its
    middle; a route that ends on a strip is set in the middle of what it holds too. So no strip repeats another, and a short tail is
    never a strip of its own when the strip before can be followed by one that finishes the route;
  - **draws the route on into each strip's foot** (5% of its length, as far back along the route as the margin reaches), with the
    checkpoints, ticks and doghouses there, so a strip overlaps the one before a little and shows the same route there.

  The owner's ROUTE 3 of OP OKTOBERFEST (7.6 km: north-east from the PZ, a bend north-west, about 3.9 km west, then south-west and
  0.6 km south to the LZ), read back from the strips it printed, is held in `stripExport.test.js`: two cards at 1:25,000, the first
  running the route to its left edge and the second finishing it to the LZ; one page-sized strip for the whole. The brief keeps its
  own cut, so `brief/compile.json` and Android's port are unchanged; whether the brief should fill its strips too is the owner's to say.
- **One, two or three a page** (the owner, the same day, after a first print: the brief's strips are "really skinny … you can't see other
  things around the route"; "if one or two on a page, they should be sized to fit", "more in line with a kneeboard size, like 4x6").
  The strips are cut to the size the page holds (`stripExport.js`'s `STRIP_LAYOUTS`, `brief/pages.py`'s, held together by
  `contracts/fixtures/brief/strip-layouts.json`; `stripChartsOf` takes the printed size, the brief's `STRIP_CM` unless the export asks
  another, so a wider strip holds more of a bend before a new one starts):

  | A page | Letter | A4 | At most a print | How |
  |---|---|---|---|---|
  | One | 18.5 × 22 cm | 18 × 24 cm | 20 | Portrait, filling the page |
  | **Two** (the default) | 12 × 16 cm | 13 × 15 cm | 40 | **Kneeboard cards** side by side on a landscape page, each with its own header and footer (`strips_header.html`, `strips_footer.html`), so cutting the page in half leaves each card whole |
  | Three | 5.5 × 21.5 cm | 5.5 × 21.5 cm | 60 | The brief's strip, portrait; its caption kept to two lines and its note to three, so a long route name never pushes a strip off the page |

  The two-a-page card is §3's card in spirit, not its 5.5 × 8.5 in: a half-page card on Letter is 4.7 × 6.3 in of map once its header
  and footer are printed. The server draws a strip at the size it was cut to (`StripFrame`) and only where that is the size the page asked for
  (`valid_strip`'s `sizes`; `perPage` in the body, 3 when it is missing). Measured with Chromium printing as Gotenberg does: every
  layout on both papers holds its count to a page with the longest names.

  **A larger strip is more tiles**, and the PDF is made while the request waits, so each layout prints at most so many at once
  (`max` in the table; the client cuts no more, `stripChartsOf`'s `max`, and says where it stopped; the server refuses more), and the
  server draws three strips at once (`STRIP_DRAWERS`, each fetching its tiles 8 at a time). Measured cold on USGS topo
  (2026-12-07, a developer's machine): one strip alone took 6 to 7 s at a page, 0.5 to 3 s as a card and 1.5 to 3 s as the brief's
  strip; six pages at 1:25,000 together took 11 s, so 20 pages are about 40 s and inside Cloudflare's 100 s.
- **Map layers** (§5.4, answer 11's first part given by the owner's request): the layers **switched on in Layers** (`mapLayers.drawn`) are
  listed and ticked, each at its opacity; one that does not reach the strips cannot be ticked; one switched off is not listed. The server
  draws only those `maplayers.access.files_seen_by` allows the person (the body's list is never trusted), reads its levels and tile size
  from the file (`maplayers.serve.describe`), reads each tile through `serve.tile` at the strip's level or the layer's nearest
  (`StripFrame`'s `min_zoom`), turns it with the strip (premultiplied, so a transparent edge darkens nothing) and lays it over the base at
  its opacity (`figures.layer_image`), and names the layers drawn in the strip's corner (`SHEET 4157 over USGS The National Map`). A
  layer that would take more than 1,200 tiles for one strip (far finer than the strip) is left off it.
- **Doghouses and ticks** start as Layers' **Route doghouses** and **Route ticks** are (`useRouteDoghouses`, `useRouteTicks`, the
  interval too) and can be changed in the dialog. A doghouse is **the map's** (`routeDoghouses.js`: point flown to, true course, time, km,
  airspeed; doctrine's order waits on answer 4), placed at the middle of its leg's run on each strip that holds at least a tenth of a
  strip of it (or nearly all of the leg), turned by the leg's course less the strip's, its text at the legs' 7 pt
  (`figures._strip_doghouses`). **It never covers the route or a tick** (the owner, the same day: "make sure doghouses aren't covering
  the route or tickmarks"; on a printed card one stood over a bend in the line): the ticks are placed first, and each doghouse then
  stands beside the line on the right of the way flown where it is clear of the route, its checkpoints, LZ/PZs and threats, the ticks'
  bars and times, the names, the north arrow and the attribution, and the doghouses before it (`figures._Clutter`); else slid along its
  leg (up to 144 px each way), further off the line (up to 72 px more) or on its left, nearest first; and where nothing on the strip is
  clear, where it covers least, a name before the line. With doghouses on, the brief's leg notes are left off. Ticks are
  `routeTicks.js`'s at the chosen interval, a bar across the line and the time on a pill off its left end, a time left out where it would
  cover another's (`figures._strip_ticks`). **Only the strip's own piece of the route carries them**
  (`stripExport.js`'s `onStripLine`, `legOnStrip`): where a later leg crosses a strip's ground, its doghouse and ticks are on the strip
  that draws that leg, never floating beside a line that is not there.
- **The PDF**: `POST /api/strips/pdf` (`routes/strip_routes.py`, needs `exports`, a heavy request) draws each strip (`figures.draw_strip`
  with its layers), lays them out three to a page, a route's together (`pages.build_strips`, `templates/strips.html`), and Gotenberg prints
  them; nothing is kept. **Made while the request waits, not as a job**: the brief's PDF does the same with as many strips (60). Measured
  on a developer's machine (2026-12-07), a strip at 1:50,000 on USGS topo drew in 0.16 to 0.34 s in a fresh process (tiles USGS's CDN
  had lately served) and 0.06 s with its tiles in memory; tiles USGS's CDN had not served lately took 1.5 to 3 s a strip, which is why
  strips are now drawn three at a time (above). A slow day at USGS, or the sectional's or NAIP's slower services, is what could meet
  Cloudflare's 100 s, and the job of §7.1 is the way out if it does.
- **Not built**: *Strip charts…* on a route set or a route; §3's 5.5 × 8.5 in card; 300 px/in; doctrine's colours; magnetic; keeping the
  PDF as a document; Android; and the brief's own strips still have no doghouses, ticks or map layers (the owner's answer 11's third part).

---

## 8. What stays true whichever is built

- **The clients make the strips, the server draws them.** Cutting, the grid, doghouses and ticks are shared code held to fixtures, so the
  web and Android make the same strip from the same route. The server projects and draws, and decides nothing.
- **One doghouse and one tick, everywhere.** The map, the mission overlay, the brief and the strip all take them from the same functions.
- **Nothing is kept** except what the person asks to keep: the PDF lives for its download, or as a document they made.
- **Unclassified only.** No CUI goes in (AGENTS.md §2). The Export menu's pages carry no marking (the owner, 2026-12-07: "Unclassified
  can be removed"; nor the format's name, the time or a route heading over the strips, the operation's name alone at the top left);
  every page still says that it is generated from the plan and is not an official form. The brief keeps its markings.
- **Nothing is drawn from a map whose terms do not allow printing.** An imported layer is the person's own, and is named on the strip.
- **A layer is drawn only for someone who may see it**: the same check as the map's signed links.

---

## 9. Questions for the owner

1. **Format.** Is the kneeboard card (5.5 × 8.5 in, 12.5 × 18 cm of map, a wider corridor) the export's default, with the narrow strip as
   a choice? Is a 5 × 8 in card wanted too? Or only the narrow strip?
2. **Scales.** Offer 1:50,000, 1:100,000 and 1:250,000? 1:100,000 is the proposed default, with 1:50,000 for flight below 200 ft above
   the highest obstacle.
3. **Base map.** Should USGS topo be the default, for the brief's strips too, with Mapbox off every printed strip? Offer USGS imagery? And
   take the brief's other figures and the LZ card off Mapbox as their own task?
4. **The doghouse.** Use doctrine's order (next point, heading, distance, time en route) on the map, the overlay and the strip? Heading
   (with the wind correction) rather than course? Distance in km at 1:100,000 and below, and NM at 1:250,000? Drop airspeed, or keep it as
   a fifth row?
5. **Magnetic.** Add the World Magnetic Model (§4.6)? On the strips only, or on every heading in the app (the map's doghouses, the nav log,
   the brief, the LZ's headings, AMPS)? This lifts AGENTS.md §15's *True or magnetic*.
6. **Ticks.** Time on the right and distance on the left, every minute and every km (NM at 1:250,000)? Labelled with clock time, or
   elapsed time from the SP?
7. **The tablet.** Is the PDF enough (kept as a document on Android, in ForeFlight's Documents on the iPad)? A night PDF too? Try a
   geospatial PDF in ForeFlight on your iPad?
8. **Colours.** Doctrine's black and red with a white casing, and never blue. Anything your unit's SOP changes?
9. **Obstacles.** Draw the FAA's obstacles, and from what height AGL? List those within 10 NM that fall off the strip?
10. **Access.** Can everyone with `exports` make strips, or should strips be a feature of their own, off until launch as the brief was?
11. **Imported layers** (§5.4; the owner asked for them on 2026-12-06). Should the layers switched on in the Layers control be ticked by
    default? Should a layer that covers a whole strip be allowed to stand in for the base map? Should the brief's strips offer layers
    too? *The first is answered by the owner's request of 2026-12-07: those switched on are used, so the export ticks them (§7.4).*

---

## 10. Sources

Read 2026-12-06. Where a site refused automated reading, an Internet Archive copy was read instead.

- **TC 3-04.4, *Fundamentals of Flight*, 5 July 2022**, ch. 5, paras 5-24 to 5-35: map scales, preparation, ink colours, symbols,
  doghouses, tick marks and kneeboard cards. Read from
  https://web.archive.org/web/20240314035238id_/https://irp.fas.org/doddir/army/tc3-04-4.pdf. FM 3-04.203 (2007), paras 5-21 to 5-31,
  has the same text: https://www.globalsecurity.org/military/library/policy/army/fm/3-04-203/fm3-04-203.pdf
- **CNATRA P-479, HT-8 Navigation FTI** (Navy helicopter school), p. 6-9 and 6-11: tick intervals, and its doghouse.
  https://www.cnatra.navy.mil/tw5/ht8/assets/docs/university/Navigation-FTI.pdf
- **Mapbox Product Terms**, 20 October 2026, §1.7 (*Print or Video Use*), §1.9, §2.8; linked from
  https://www.mapbox.com/legal/product-terms. Print attribution: https://docs.mapbox.com/help/dive-deeper/attribution/
- **USGS, The National Map: terms of use.** "Map services and data downloaded from The National Map are free and in the public domain."
  https://www.usgs.gov/faqs/what-are-terms-uselicensing-map-services-and-data-national-map ;
  https://www.usgs.gov/information-policies-and-instructions/copyrights-and-credits
- **USGSTopo map service:** a fused tile cache to level 16, 256 px at 96 dpi; its `export` resamples the cache.
  https://basemap.nationalmap.gov/arcgis/rest/services/USGSTopo/MapServer?f=json . The dynamic vector services:
  https://carto.nationalmap.gov/arcgis/rest/services?f=json
- **FAA aeronautical charts:** "All digital products published by the FAA are in the public domain and are not copyright protected …
  all notations and symbology in the original products are to be included in any tailored versions." Read from
  https://web.archive.org/web/20260114213326id_/https://www.faa.gov/air_traffic/flight_info/aeronav/faq/ ; and the Print Ready Files
  page, https://www.faa.gov/air_traffic/flight_info/aeronav/Print_Ready_Files/
- **FAA Digital Obstacle File:** every 56 days, a daily CSV, public domain, and "you are not allowed to change the data".
  https://www.faa.gov/air_traffic/flight_info/aeronav/digital_products/dof/ ;
  https://www.faa.gov/air_traffic/flight_info/aeronav/digital_products/dailydof/
- **ForeFlight:**
  - geospatial PDFs (Adobe and OGC) in content packs: https://foreflight.com/support/content-packs/ and
    https://foreflight.com/enhancements/import-geospatial-pdfs
  - Documents: https://foreflight.com/documents
  - inverting documents at night: https://foreflight.com/enhancements/ios-system-theme-support
  - GeoTIFF, Military Flight Bag only: https://www.foreflight.com/enhancements/military-flight-bag-geotiff-support
- **World Magnetic Model 2025:** public domain; valid 2025.0 to the end of 2029; coefficients (`WMM2025COF.zip`) and test values
  (`WMM2025_TEST_VALUES.txt`). https://www.ncei.noaa.gov/products/world-magnetic-model . North Georgia's 5.7° W was computed for this plan
  from the official coefficients, by a script that reproduces every official test value; it is not a published figure.
- **Kneeboard pages:** no doctrinal size. FlyBoys' oversized checklist page is 5½ × 8½ in, its standard one 8 × 5 in.
  https://www.aircraftspruce.com/pdf/2026Individual/Cat26931.pdf
