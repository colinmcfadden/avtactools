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
    // A bend at a shaping point, then a turn at CP1: two strips at 1:50,000, the leg to the target crossing the first strip's ground.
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
    expect(strips.length).toBe(2);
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
    // The leg to the target is drawn on the second strip alone, and so is its doghouse.
    expect(strips.map((s) => s.doghouses.filter((d) => d.box.id === "TGT").length)).toEqual([0, 1]);
  });

  describe("each strip carries the route on until it leaves it", () => {
    // `km` along a true course from a place, on the planner's sphere near enough for a test.
    const ahead = (from, course, km) => {
      const c = (course * Math.PI) / 180;
      return { lat: from.lat + (km * Math.cos(c)) / 111.2, lon: from.lon + (km * Math.sin(c)) / (111.2 * Math.cos((from.lat * Math.PI) / 180)) };
    };
    // A route of legs, each `[true course, km]`, its points P0, P1, …
    const routeOf = (legs) => {
      let at = { lat: 34.85, lon: -84.2 };
      const points = [point("P0", at.lat, at.lon)];
      legs.forEach(([course, km], i) => {
        at = ahead(at, course, km);
        points.push(point(`P${i + 1}`, at.lat, at.lon));
      });
      return { ...ROUTE, points };
    };
    // A place as metres along a strip's course and across it (right positive), from its centre.
    const localOf = (strip, [lat, lon]) => {
      const [lat0, lon0] = strip.centre;
      const x = (lon - lon0) * 111200 * Math.cos((lat0 * Math.PI) / 180);
      const y = (lat - lat0) * 111200;
      const c = (strip.course * Math.PI) / 180;
      return { along: x * Math.sin(c) + y * Math.cos(c), cross: x * Math.cos(c) - y * Math.sin(c) };
    };
    const onEdge = (strip, place) => {
      const { along, cross } = localOf(strip, place);
      return Math.abs(Math.abs(along) - strip.length / 2) < 30 || Math.abs(Math.abs(cross) - strip.width / 2) < 30;
    };
    const cards = stripLayout("letter", 2);
    // The owner's ROUTE 3, read from the strips it printed (the route's line in the PDF, at 1:25,000): from the PZ north-east, a
    // bend north-west, about 3.9 km west, then south-west and 0.6 km south to the LZ (P13).
    const OKTOBERFEST = routeOf([[11.5, 0.703], [49.6, 0.559], [43, 0.454], [340.7, 0.313], [328.4, 0.396], [324, 0.301], [275, 0.541],
      [260.6, 0.934], [279.5, 0.269], [280.1, 1.376], [262.2, 0.737], [209.6, 0.413], [178.5, 0.607]]);

    it("runs the route on past a turn to where it leaves the strip, at its head or a side", () => {
      // North 3 km then west: the first strip carries the turn and the route west to the strip's side, not 5% past where it turned.
      const strips = exportStrips([routeOf([[0, 3], [270, 5]])], { scale: 25000, size: cards }).strips;
      expect(strips.length).toBe(2);
      const left = strips[0].path[strips[0].path.length - 1];
      expect(onEdge(strips[0], left)).toBe(true);
      expect(Math.abs(Math.abs(localOf(strips[0], left).cross) - strips[0].width / 2)).toBeLessThan(30);
      expect(strips[0].points.map((p) => p.name)).toEqual(["P0", "P1"]);
    });

    it("cuts the owner's ROUTE 3 into two cards: the first runs it to its left edge, the second finishes it to the LZ", () => {
      const strips = exportStrips([OKTOBERFEST], { scale: 25000, size: cards }).strips;
      expect(strips.length).toBe(2);
      const left = strips[0].path[strips[0].path.length - 1];
      expect(localOf(strips[0], left).cross).toBeLessThan(-strips[0].width / 2 + 30);
      expect(strips[1].points[strips[1].points.length - 1].name).toBe("P13");
      expect(onStrip(strips[1], ...left)).toBe(true);
    });

    it("keeps the route off a strip's sides where it turns, moving the strip across where that carries the route further", () => {
      // The route's north-easternmost turn (P3) was on the right edge of the strip moved across to carry the route west: it stays
      // well inside, on every layout (a twentieth of the width, or a little less where a strip the route ends on is set in the
      // middle of what it holds; where the route leaves a strip it may run to the edge, as it must).
      ["letter", "a4"].forEach((paper) => [1, 2, 3].forEach((perPage) => {
        const strips = exportStrips([OKTOBERFEST], { scale: 25000, size: stripLayout(paper, perPage) }).strips;
        const strip = strips.find((s) => s.points.some((p) => p.name === "P3"));
        const turn = strip.points.find((p) => p.name === "P3");
        expect(Math.abs(localOf(strip, [turn.lat, turn.lon]).cross)).toBeLessThan(strip.width * 0.47);
      }));
    });

    it("puts the owner's ROUTE 3 on one page-sized strip, set in its middle", () => {
      const [strip, ...more] = exportStrips([OKTOBERFEST], { scale: 25000, size: stripLayout("letter", 1) }).strips;
      expect(more).toEqual([]);
      expect(strip.points.map((p) => p.name)).toEqual(Array.from({ length: 14 }, (_, k) => `P${k}`));
      const placed = strip.path.map((p) => localOf(strip, p));
      const along = placed.map((q) => q.along);
      const cross = placed.map((q) => q.cross);
      expect(Math.abs(Math.min(...along) + Math.max(...along))).toBeLessThan(50);
      expect(Math.abs(Math.min(...cross) + Math.max(...cross))).toBeLessThan(50);
    });

    it("starts each strip where the route left the one before, its foot overlapping it a little", () => {
      // North 3 km, then west 12 km: four cards, the middle two each a strip's length of the westward leg.
      const strips = exportStrips([routeOf([[0, 3], [270, 12]])], { scale: 25000, size: cards }).strips;
      expect(strips.length).toBe(4);
      strips.slice(0, -1).forEach((strip) => expect(onEdge(strip, strip.path[strip.path.length - 1])).toBe(true));
      strips.slice(1).forEach((strip, k) => {
        const before = strips[k];
        const left = before.path[before.path.length - 1];
        expect(onStrip(strip, ...left)).toBe(true);
        // Where the route left the strip before is at this one's foot, above its margin (but on the last, which is set in its
        // middle); the route drawn below it is the overlap.
        if (k + 2 < strips.length) expect(localOf(strip, left).along).toBeCloseTo(-strip.length / 2 + strip.length * 0.05, -1);
        expect(onStrip(before, ...strip.path[0])).toBe(true);
        // Nothing past the overlap is on the strip before: no strip repeats another.
        const last = strip.path[strip.path.length - 1];
        expect(onStrip(before, last[0], last[1])).toBe(false);
      });
    });

    it("puts all that is left on one strip where it holds it, set in its middle, and makes none to reach back", () => {
      // North 6 km, then 0.6 km east: the second strip takes the rest of the northward leg, the turn and the leg to the end.
      const strips = exportStrips([routeOf([[0, 6], [90, 0.6]])], { scale: 25000, size: cards }).strips;
      expect(strips.length).toBe(2);
      expect(strips[1].points.map((p) => p.name)).toEqual(["P1", "P2"]);
      // From where the route left the first strip to its end: as far from the strip's middle each way.
      const left = strips[0].path[strips[0].path.length - 1];
      const along = [left, ...strips[1].path.slice(1)].map((p) => localOf(strips[1], p).along);
      expect(Math.abs(Math.min(...along) + Math.max(...along))).toBeLessThan(50);
      expect(onStrip(strips[1], ...strips[1].path[0])).toBe(true);
    });

    it("sets a route that is all on one strip in its middle, along it and across", () => {
      const strips = exportStrips([routeOf([[11, 0.7], [289, 6.3], [178, 0.6]])], { scale: 50000, size: cards }).strips;
      expect(strips.length).toBe(1);
      const placed = strips[0].path.map((p) => localOf(strips[0], p));
      const along = placed.map((q) => q.along);
      const cross = placed.map((q) => q.cross);
      expect(Math.abs(Math.min(...along) + Math.max(...along))).toBeLessThan(50);
      expect(Math.abs(Math.min(...cross) + Math.max(...cross))).toBeLessThan(50);
      expect(strips[0].points.map((p) => p.name)).toEqual(["P0", "P1", "P2", "P3"]);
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
