import { vi } from "vitest";
import api from "../auth/api";
import { routeDoghouses } from "../routeDoghouses/routeDoghouses";
import { routeTicks } from "../routeTicks/routeTicks";
import {
  describeStrips,
  exportStrips,
  layerUnder,
  legOnStrip,
  onStrip,
  printStrips,
  routeReady,
  routeRef,
  STRIP_LAYOUTS,
  stripLayout,
  stripsFileName,
} from "./stripExport";

vi.mock("../auth/api", () => ({ default: { post: vi.fn() } }));

const point = (id, lat, lon, extra = {}) => ({ id, lat, lon, kind: "amps", ptType: "turn", name: `.${id}`, ...extra });

// North for about 40 km, then east for about 10: two legs, the first longer than one strip at 1:100,000 (21.5 km).
const ROUTE = {
  id: "r1",
  setId: "set-1",
  name: "ROUTE 1",
  points: [
    point("SP", 34.5, -84.3, { ptType: "ip" }),
    point("CP1", 34.86, -84.3),
    point("TGT", 34.86, -84.19, { ptType: "target" }),
  ],
  plan: { airspeed: { value: 120, type: "true" }, wind: { dirTrue: 0, speedKts: 0 } },
};

describe("the routes cut into strips for printing", () => {
  it("cuts a route as the brief does, each strip with its MGRS grid and the brief's leg notes", () => {
    const { strips, problems } = exportStrips([ROUTE], { scale: 100000 });
    expect(problems).toEqual([]);
    expect(strips.length).toBeGreaterThanOrEqual(2);
    strips.forEach((strip) => {
      expect(strip.ref).toBe(routeRef(ROUTE));
      expect(strip.scale).toBe(100000);
      expect(strip.length).toBeCloseTo(21500);
      expect(strip.grid.lines.length).toBeGreaterThan(0);
      expect(strip.doghouses).toBeUndefined();
      expect(strip.ticks).toBeUndefined();
    });
    expect(strips.flatMap((s) => s.legs).length).toBeGreaterThan(0);
  });

  it("at 1:50,000 a strip is half as long, so there are more of them", () => {
    const at100 = exportStrips([ROUTE], { scale: 100000 }).strips;
    const at50 = exportStrips([ROUTE], { scale: 50000 }).strips;
    expect(at50[0].length).toBeCloseTo(10750);
    expect(at50.length).toBeGreaterThan(at100.length);
  });

  it("cuts to the size a page holds: wider strips see more round the route, and fewer are needed for a long leg", () => {
    const narrow = exportStrips([ROUTE], { scale: 50000 }).strips;
    const cards = exportStrips([ROUTE], { scale: 50000, size: stripLayout("letter", 2) }).strips;
    const page = exportStrips([ROUTE], { scale: 50000, size: stripLayout("a4", 1) }).strips;
    cards.forEach((strip) => {
      expect(strip.width).toBeCloseTo(6000);
      expect(strip.length).toBeCloseTo(8000);
    });
    expect(page[0].width).toBeCloseTo(9000);
    expect(page[0].length).toBeCloseTo(12000);
    expect(cards.length).toBeGreaterThan(narrow.length);
    expect(page.length).toBeLessThan(cards.length);
    // A size that is no size is the brief's.
    expect(exportStrips([ROUTE], { scale: 50000, size: { width: -1, length: "x" } }).strips[0].width).toBeCloseTo(2750);
  });

  it("stops at the most a layout prints at once, and says so", () => {
    const { strips, problems } = exportStrips([ROUTE], { scale: 25000, size: stripLayout("letter", 1), max: 2 });
    expect(strips.length).toBe(2);
    expect(problems).toEqual([{ ref: routeRef(ROUTE), message: "Strip charts stop at 2 strips: the rest of ROUTE 1 has none." }]);
    // Never past the brief's own 60.
    expect(exportStrips([ROUTE], { scale: 25000, max: 1000 }).strips.length).toBeLessThanOrEqual(60);
  });

  it("cuts at 1:25,000, a quarter of 1:100,000's ground", () => {
    const at25 = exportStrips([ROUTE], { scale: 25000, size: stripLayout("letter", 2) }).strips;
    expect(at25.every((s) => s.scale === 25000)).toBe(true);
    expect(at25[0].length).toBeCloseTo(4000);
    expect(at25[0].grid.lines.length).toBeGreaterThan(0);
  });

  it("puts each leg's doghouse on every strip that holds a run of it, in place of the leg notes", () => {
    const { strips } = exportStrips([ROUTE], { scale: 100000, doghouses: true });
    const boxes = routeDoghouses([ROUTE]).map((d) => d.box);
    strips.forEach((strip) => {
      expect(strip.legs).toEqual([]);
      strip.doghouses.forEach((house) => {
        expect(onStrip(strip, house.lat, house.lon)).toBe(true);
        expect(boxes).toContainEqual(house.box);
      });
    });
    // The first leg runs north over two strips at least: its doghouse is on each, saying the same.
    const northbound = strips.flatMap((s) => s.doghouses).filter((d) => d.box.id === "CP1");
    expect(northbound.length).toBeGreaterThanOrEqual(2);
    northbound.forEach((d) => expect(d.course).toBeCloseTo(0, 0));
    expect(strips.flatMap((s) => s.doghouses).some((d) => d.box.id === "TGT")).toBe(true);
  });

  it("puts the tick marks that lie on each strip on it, at the interval asked", () => {
    const { strips } = exportStrips([ROUTE], { scale: 100000, ticks: true, tickInterval: 60 });
    const all = routeTicks([ROUTE], 60);
    expect(all.length).toBeGreaterThan(5);
    const printed = new Set();
    strips.forEach((strip) => {
      strip.ticks.forEach((tick) => {
        expect(onStrip(strip, tick.lat, tick.lon)).toBe(true);
        expect(Object.keys(tick).sort()).toEqual(["bearing", "label", "lat", "lon"]);
        printed.add(tick.label);
      });
      expect(strip.legs.length).toBeGreaterThan(0);
    });
    // Every tick is on a strip (where strips overlap at their margins, on both).
    all.forEach((tick) => expect(printed.has(tick.label)).toBe(true));
  });

  it("draws on a strip only what is on its own piece of the route, not a piece another strip draws across its ground", () => {
    // A bend at a shaping point, then a turn at CP1: three strips at 1:50,000, the later legs crossing the earlier strips' ground.
    const bent = {
      ...ROUTE,
      points: [
        point("SP", 34.62, -84.52, { ptType: "ip" }),
        { id: "x", lat: 34.66, lon: -84.47, kind: "shaping" },
        point("CP1", 34.7, -84.45),
        point("TGT", 34.74, -84.36, { ptType: "target" }),
      ],
    };
    const { strips } = exportStrips([bent], { scale: 50000, doghouses: true, ticks: true, tickInterval: 30 });
    expect(strips.length).toBe(3);
    const near = (strip, place) => {
      const metres = 111200;
      return strip.path.slice(1).some(([lat, lon], k) => {
        const [lat0, lon0] = strip.path[k];
        const kx = Math.cos(lat0 * Math.PI / 180);
        const ax = (lon - lon0) * kx;
        const ay = lat - lat0;
        const t = Math.max(0, Math.min(1, (((place.lon - lon0) * kx) * ax + (place.lat - lat0) * ay) / (ax * ax + ay * ay)));
        return Math.hypot((place.lon - lon0) * kx - ax * t, place.lat - lat0 - ay * t) * metres < 80;
      });
    };
    strips.forEach((strip) => {
      strip.ticks.forEach((tick) => expect(near(strip, tick)).toBe(true));
      strip.doghouses.forEach((house) => expect(near(strip, house)).toBe(true));
    });
    // The second strip carries on through the turn at CP1, so the leg to the target starts on it: its doghouse is on that strip and
    // the last, never on the first, which the leg only crosses.
    expect(strips.map((s) => s.doghouses.filter((d) => d.box.id === "TGT").length)).toEqual([0, 1, 1]);
  });

  describe("the route fills every strip", () => {
    // `km` along a true course from a place, on the planner's sphere near enough for a test.
    const ahead = (from, course, km) => {
      const c = (course * Math.PI) / 180;
      return { lat: from.lat + (km * Math.cos(c)) / 111.2, lon: from.lon + (km * Math.sin(c)) / (111.2 * Math.cos((from.lat * Math.PI) / 180)) };
    };
    // OP OKTOBERFEST's ROUTE 3 as the owner printed it: 0.7 km to the SP, a turn of 82° and 12 km to the RP, then 0.6 km south to
    // the target. Cut as the brief does, the first strip held the 0.7 km leg alone, the rest of it empty map.
    const start = { lat: 34.85, lon: -84.2 };
    const sp = ahead(start, 11, 0.7);
    const rp = ahead(sp, 289, 12);
    const tgt = ahead(rp, 178, 0.6);
    const OKTOBERFEST = {
      ...ROUTE,
      points: [
        point("START", start.lat, start.lon, { ptType: "turn" }),
        point("SP", sp.lat, sp.lon, { ptType: "ip" }),
        point("RP", rp.lat, rp.lon, { ptType: "ip" }),
        point("TGT", tgt.lat, tgt.lon, { ptType: "target" }),
      ],
    };
    // A place as metres along a strip's course from its centre.
    const alongOf = (strip, [lat, lon]) => {
      const [lat0, lon0] = strip.centre;
      const x = (lon - lon0) * 111200 * Math.cos((lat0 * Math.PI) / 180);
      const y = (lat - lat0) * 111200;
      const c = (strip.course * Math.PI) / 180;
      return x * Math.sin(c) + y * Math.cos(c);
    };
    const cut = exportStrips([OKTOBERFEST], { scale: 50000 }).strips;

    it("runs the route from the foot of each strip to its head, through the turns", () => {
      expect(cut.length).toBeGreaterThanOrEqual(2);
      cut.forEach((strip) => {
        const ends = [alongOf(strip, strip.path[0]), alongOf(strip, strip.path[strip.path.length - 1])];
        // The route reaches each end, its margin included, but where the route itself begins or ends (5% of the strip is its margin).
        expect(ends[0]).toBeLessThan(-strip.length * 0.4);
        expect(ends[1]).toBeGreaterThan(strip.length * 0.4);
        strip.path.forEach((p) => expect(onStrip(strip, p[0], p[1])).toBe(true));
      });
      // The 0.7 km to the SP no longer has a strip of its own: the first strip carries on past the turn.
      expect(cut[0].points.map((p) => p.name)).toEqual(expect.arrayContaining(["START", "SP"]));
      expect(alongOf(cut[0], cut[0].path[cut[0].path.length - 1]) - alongOf(cut[0], cut[0].path[0])).toBeGreaterThan(cut[0].length * 0.9);
    });

    it("overlaps each strip with the next: where one's route ends, the next's has begun", () => {
      cut.slice(1).forEach((strip, k) => {
        const before = cut[k];
        const [lat, lon] = before.path[before.path.length - 1];
        expect(onStrip(strip, lat, lon)).toBe(true);
        const [lat1, lon1] = strip.path[0];
        expect(onStrip(before, lat1, lon1)).toBe(true);
      });
    });

    it("sets a route shorter than a strip in its middle, its last leg turning back into the target with it", () => {
      const strips = exportStrips([OKTOBERFEST], { scale: 250000, size: { width: 12, length: 16 } }).strips;
      expect(strips.length).toBe(1);
      const reach = strips[0].path.map((p) => alongOf(strips[0], p));
      expect(Math.abs(Math.min(...reach) + Math.max(...reach))).toBeLessThan(50);
      expect(strips[0].points.map((p) => p.name)).toEqual(["START", "SP", "RP", "TGT"]);
    });

    it("keeps a short last leg that turns back on the strip with the rest, where the brief would start one for it", () => {
      const strips = exportStrips([OKTOBERFEST], { scale: 50000 }).strips;
      expect(strips.length).toBe(2);
      expect(strips[1].points.map((p) => p.name)).toEqual(["RP", "TGT"]);
      const reach = strips[1].path.map((p) => alongOf(strips[1], p));
      expect(Math.max(...reach) - Math.min(...reach)).toBeGreaterThan(strips[1].length * 0.9);
    });
  });

  it("leaves out a route that cannot be cut and says why not of one too long", () => {
    const short = { ...ROUTE, id: "r2", points: ROUTE.points.slice(0, 1) };
    expect(routeReady(short)).toBe(false);
    expect(routeReady({ ...ROUTE, points: [...ROUTE.points, { id: "x", lat: null, lon: 1, kind: "shaping" }] })).toBe(false);
    expect(exportStrips([short]).strips).toEqual([]);
    const far = { ...ROUTE, id: "r3", points: [point("A", 34.5, -84.3), point("B", 34.5 + 70, -84.3)] };
    const { problems } = exportStrips([far], { scale: 50000 });
    expect(problems.some((p) => /Strip charts stop at 60 strips|84°/.test(p.message))).toBe(true);
  });

  it("lists the LZ/PZs and threats on a strip", () => {
    const { strips } = exportStrips([ROUTE], {
      scale: 100000,
      stops: [{ name: "PZ HAWK", target: { lat: 34.51, lon: -84.3 } }, { name: "LZ FAR", target: { lat: 10, lon: 10 } }],
      threats: [{ name: "ZSU", lat: 34.6, lon: -84.29 }],
    });
    expect(strips[0].stops).toEqual([expect.objectContaining({ name: "PZ HAWK", role: "PZ" })]);
    expect(strips.flatMap((s) => s.stops).some((s) => s.name === "LZ FAR")).toBe(false);
    expect(strips.flatMap((s) => s.threats).map((t) => t.name)).toContain("ZSU");
  });
});

describe("where things lie on a strip", () => {
  // Its own piece of the route straight up its middle, end to end.
  const strip = { centre: [34.6, -84.3], course: 0, length: 21500, width: 5500, path: [[34.5, -84.3], [34.7, -84.3]] };

  it("knows its rectangle, about its centre along its course", () => {
    expect(onStrip(strip, 34.6, -84.3)).toBe(true);
    expect(onStrip(strip, 34.6 + 10 / 111.2, -84.3)).toBe(true);
    expect(onStrip(strip, 34.6 + 11 / 111.2, -84.3)).toBe(false);
    expect(onStrip(strip, 34.6, -84.3 + 3 / 91.5)).toBe(false);
    // Turned east, the long side runs east.
    expect(onStrip({ ...strip, course: 90 }, 34.6, -84.3 + 10 / 91.5)).toBe(true);
  });

  it("puts a leg's doghouse at the middle of its run on the strip, and none for a corner of its margin", () => {
    const at = legOnStrip(strip, [{ lat: 34.5, lon: -84.3 }, { lat: 34.7, lon: -84.3 }]);
    expect(at.lat).toBeCloseTo(34.6, 3);
    expect(at.lon).toBeCloseTo(-84.3, 6);
    // From below the strip to a little past its foot: a short run of a long leg.
    expect(legOnStrip(strip, [{ lat: 34.3, lon: -84.3 }, { lat: 34.6 - 10 / 111.2, lon: -84.3 }])).toBeNull();
    // A short leg wholly on the strip keeps its doghouse.
    expect(legOnStrip(strip, [{ lat: 34.6, lon: -84.3 }, { lat: 34.605, lon: -84.3 }])).not.toBeNull();
    expect(legOnStrip(strip, [{ lat: 30, lon: -80 }, { lat: 30.1, lon: -80 }])).toBeNull();
    // On the strip's ground but beside its line: another strip's piece.
    expect(legOnStrip(strip, [{ lat: 34.55, lon: -84.29 }, { lat: 34.65, lon: -84.29 }])).toBeNull();
  });

  it("says whether a map layer reaches the strips", () => {
    const strips = [strip];
    expect(layerUnder({ bounds: [[34.5, -84.4], [34.7, -84.2]] }, strips)).toBe(true);
    expect(layerUnder({ bounds: [[34.69, -84.29], [34.8, -84.1]] }, strips)).toBe(true);
    expect(layerUnder({ bounds: [[35.5, -84.4], [35.7, -84.2]] }, strips)).toBe(false);
    expect(layerUnder({}, strips)).toBe(false);
  });
});

describe("the pages", () => {
  it("has one, two or three a page on each paper, two on a landscape page, three the brief's strip, fewer at once the larger", () => {
    Object.values(STRIP_LAYOUTS).forEach((layouts) => {
      expect(Object.keys(layouts)).toEqual(["1", "2", "3"]);
      expect(layouts[3]).toEqual({ width: 5.5, length: 21.5, landscape: false, max: 60 });
      expect(layouts[1].max).toBeLessThan(layouts[2].max);
      expect(layouts[2].max).toBeLessThan(layouts[3].max);
      expect(layouts[2].landscape).toBe(true);
      expect(layouts[1].width).toBeGreaterThan(layouts[2].width);
      expect(layouts[2].width).toBeGreaterThan(layouts[3].width);
    });
  });

  it("falls back to the brief's three to a Letter page for a paper or count it does not know", () => {
    expect(stripLayout("tabloid", 2)).toEqual(STRIP_LAYOUTS.letter[2]);
    expect(stripLayout("a4", 4)).toEqual(STRIP_LAYOUTS.letter[3]);
  });
});

describe("what is said of the strips", () => {
  it("counts routes, strips and pages, so many to a page and each route on a page of its own", () => {
    const strips = [{ ref: "a" }, { ref: "a" }, { ref: "a" }, { ref: "a" }, { ref: "b" }];
    expect(describeStrips(strips)).toBe("2 routes · 5 strips on 3 pages");
    expect(describeStrips(strips, 2)).toBe("2 routes · 5 strips on 3 pages");
    expect(describeStrips(strips, 1)).toBe("2 routes · 5 strips on 5 pages");
    expect(describeStrips([{ ref: "a" }])).toBe("1 route · 1 strip on 1 page");
  });

  it("names the file for what the person called it", () => {
    expect(stripsFileName("OP DK")).toBe("OP DK strips.pdf");
    expect(stripsFileName("../<x>")).toBe("x strips.pdf");
    expect(stripsFileName("")).toBe("routes strips.pdf");
  });
});

describe("printing", () => {
  it("asks the server for the PDF", async () => {
    const blob = new Blob(["%PDF"]);
    api.post.mockResolvedValueOnce({ data: blob });
    await expect(printStrips({ strips: [] })).resolves.toBe(blob);
    expect(api.post).toHaveBeenCalledWith("/strips/pdf", { strips: [] }, { responseType: "blob" });
  });

  it("says why not in the app's words", async () => {
    const answer = (code) => ({ response: { status: 503, data: new Blob([JSON.stringify({ code, error: "Python said things" })]) } });
    api.post.mockRejectedValueOnce(answer("pdf_unavailable"));
    await expect(printStrips({})).rejects.toThrow("cannot make a PDF yet");
    api.post.mockRejectedValueOnce(answer("something_new"));
    await expect(printStrips({})).rejects.toThrow("The PDF could not be made.");
    api.post.mockRejectedValueOnce(new Error("Network Error"));
    await expect(printStrips({})).rejects.toThrow("No connection");
  });
});
