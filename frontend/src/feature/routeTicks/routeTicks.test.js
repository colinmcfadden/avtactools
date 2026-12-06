import { computeRoutePlan, defaultRoutePlan, distanceNm } from "../msnxImport/routeCalc";
import {
  clockSeconds,
  clockText,
  DEFAULT_TICK_INTERVAL,
  elapsedText,
  onStep,
  routeTicks,
  stepsFor,
  tickInterval,
  tickSteps,
} from "./routeTicks";

const point = (id, lat, lon, extra = {}) => ({ id, lat, lon, kind: "amps", ptType: "turn", name: `.${id}`, ...extra });
const PLAN = { airspeed: { value: 100, type: "true" }, wind: { dirTrue: 0, speedKts: 0 } };

// Due north from SP to CP1 (6 nm, 3 min 36 s at 100 kt), then due east to the target.
const ROUTE = {
  id: "r1",
  points: [point("SP", 34.5, -84.5, { ptType: "ip" }), point("CP1", 34.6, -84.5), point("TGT", 34.6, -84.4, { ptType: "target" })],
  plan: PLAN,
};
const withClock = (route, pointId, clock, extra = {}) => ({
  ...route,
  plan: { ...route.plan, ...extra, perPoint: { [pointId]: { clock } } },
});
const planOf = (route) => computeRoutePlan(route, { ...defaultRoutePlan(), ...route.plan }, {});

// How far along the drawn line, in nm, a place on it is.
const alongLine = (route, lat, lon) => {
  let total = 0;
  for (let i = 1; i < route.points.length; i += 1) {
    const a = route.points[i - 1];
    const b = route.points[i];
    const leg = distanceNm(a.lat, a.lon, b.lat, b.lon);
    const toA = distanceNm(a.lat, a.lon, lat, lon);
    const toB = distanceNm(lat, lon, b.lat, b.lon);
    if (Math.abs(toA + toB - leg) < 1e-3) return total + toA;
    total += leg;
  }
  return null;
};

describe("a route's ticks", () => {
  it("falls every interval of flight from the first point, at the leg's ground speed, without one at either end", () => {
    const ticks = routeTicks([ROUTE], 30);
    const total = planOf(ROUTE).totals.timeSec;
    expect(ticks).toHaveLength(Math.ceil(total / 30) - 1);
    ticks.forEach((tick, i) => {
      expect(tick.seconds).toBe(30 * (i + 1));
      expect(tick.count).toBe(30 * (i + 1));
      expect(tick.clock).toBe(false);
      // 100 kt is 0.8333 nm every 30 s, along the line as drawn.
      expect(alongLine(ROUTE, tick.lat, tick.lon)).toBeCloseTo((100 * 30 * (i + 1)) / 3600, 3);
    });
    expect(ticks.slice(0, 3).map((t) => t.label)).toEqual(["+00:30", "+01:00", "+01:30"]);
  });

  it("is turned to the stretch of line it is on: north, then east", () => {
    const ticks = routeTicks([ROUTE], 60);
    expect(ticks[0].bearing).toBeCloseTo(0, 6);
    expect(ticks[ticks.length - 1].bearing).toBeCloseTo(90, 6);
  });

  it("falls on round clock times when the route has a clock, said as the clock", () => {
    const ticks = routeTicks([withClock(ROUTE, "SP", "14:31:47")], 30);
    expect(ticks[0]).toMatchObject({ count: 14 * 3600 + 32 * 60, clock: true, label: "14:32:00" });
    expect(ticks[0].seconds).toBeCloseTo(13, 9);
    expect(ticks[1].label).toBe("14:32:30");
    expect(ticks.every((t) => t.count % 30 === 0)).toBe(true);
  });

  it("counts the clock back from a point later on the route (a TOT)", () => {
    const plan = planOf(ROUTE);
    const ticks = routeTicks([withClock(ROUTE, "TGT", "15:00:00")], 60);
    const atTarget = plan.totals.timeSec;
    // The last tick before the target is a whole minute before it, or less.
    const last = ticks[ticks.length - 1];
    expect(last.label).toBe(clockText(15 * 3600 - 60 * Math.ceil(atTarget / 60) + 60 * ticks.length));
    expect(15 * 3600 - last.count).toBeCloseTo(atTarget - last.seconds, 6);
  });

  it("goes on past midnight", () => {
    const ticks = routeTicks([withClock(ROUTE, "SP", "23:59:50")], 30);
    expect(ticks.slice(0, 3).map((t) => t.label)).toEqual(["00:00:00", "00:00:30", "00:01:00"]);
    expect(ticks[0].count).toBe(24 * 3600);
  });

  it("reads a clock as the planner does: HH:MM too, and none on a date it cannot read or a clock it cannot", () => {
    expect(routeTicks([withClock(ROUTE, "SP", "14:31")], 30)[0].label).toBe("14:31:30");
    expect(routeTicks([withClock(ROUTE, "SP", "14:31", { date: "2026-12-06" })], 30)[0].clock).toBe(true);
    expect(routeTicks([withClock(ROUTE, "SP", "14:31", { date: "not a date" })], 30)[0].clock).toBe(false);
    expect(routeTicks([withClock(ROUTE, "SP", "2pm")], 30)[0].label).toBe("+00:30");
  });

  it("follows the line as drawn round a shaping point", () => {
    const bent = {
      ...ROUTE,
      points: [ROUTE.points[0], { id: "s1", lat: 34.55, lon: -84.45, kind: "shaping" }, ...ROUTE.points.slice(1)],
    };
    const ticks = routeTicks([bent], 30);
    const plan = planOf(bent);
    expect(ticks).toHaveLength(Math.ceil(plan.totals.timeSec / 30) - 1);
    for (const tick of ticks) expect(alongLine(bent, tick.lat, tick.lon)).toBeCloseTo((100 * tick.seconds) / 3600, 3);
    // Out to the shaping point the line runs north-east.
    expect(ticks[0].bearing).toBeGreaterThan(30);
    expect(ticks[0].bearing).toBeLessThan(60);
  });

  it("stays on a long stretch as it is drawn, at its share of the way", () => {
    // A degree of latitude, 60 nm: straight on the screen a share of the height is 135 m from a share of the way.
    const long = { ...ROUTE, points: [point("A", 34, -84.5), point("B", 35, -84.5)] };
    const ticks = routeTicks([long], 300);
    const total = planOf(long).totals.timeSec;
    for (const tick of ticks) {
      expect(tick.lat).toBeCloseTo(34 + tick.seconds / total, 9);
      expect(tick.lon).toBeCloseTo(-84.5, 9);
    }
    // And on one running north-east, every tick on the line between its ends on the screen.
    const slant = { ...ROUTE, points: [point("A", 34, -85), point("B", 35, -84)] };
    const [first] = routeTicks([slant], 300);
    const slantTotal = planOf(slant).totals.timeSec;
    expect(first.lat).toBeCloseTo(34 + first.seconds / slantTotal, 9);
    expect(first.bearing).toBeCloseTo(routeTicks([slant], 300)[1].bearing, 9);
  });

  it("closes up on a leg flown slower", () => {
    const slow = { ...ROUTE, plan: { ...PLAN, perPoint: { TGT: { airspeed: { value: 50, type: "true" } } } } };
    const ticks = routeTicks([slow], 30);
    const gap = (a, b) => distanceNm(a.lat, a.lon, b.lat, b.lon);
    expect(gap(ticks[0], ticks[1])).toBeCloseTo(100 / 120, 3);
    expect(gap(ticks[ticks.length - 2], ticks[ticks.length - 1])).toBeCloseTo(50 / 120, 3);
  });

  it("stops at a leg with no time", () => {
    const blown = { ...ROUTE, plan: { ...PLAN, perPoint: { TGT: { wind: { dirTrue: 90, speedKts: 150 } } } } };
    const toCp = planOf(ROUTE).legs[0].timeSec;
    const ticks = routeTicks([blown], 30);
    expect(ticks.length).toBeGreaterThan(0);
    expect(ticks.every((t) => t.seconds < toCp)).toBe(true);
  });

  it("draws none for a hidden route, one without two route points, one that goes nowhere, or a point that is no place", () => {
    expect(routeTicks([{ ...ROUTE, visible: false }])).toEqual([]);
    expect(routeTicks([{ ...ROUTE, points: [ROUTE.points[0], { ...ROUTE.points[1], kind: "shaping" }] }])).toEqual([]);
    expect(routeTicks([{ ...ROUTE, points: [ROUTE.points[0], { ...ROUTE.points[0], id: "B" }] }])).toEqual([]);
    expect(routeTicks([{ ...ROUTE, points: [ROUTE.points[0], { ...ROUTE.points[1], lat: "34.6" }] }])).toEqual([]);
    expect(routeTicks(null)).toEqual([]);
  });

  it("takes only an interval it offers", () => {
    expect(tickInterval(45)).toBe(DEFAULT_TICK_INTERVAL);
    expect(tickInterval(120)).toBe(120);
    expect(routeTicks([ROUTE], "60")[0].seconds).toBe(DEFAULT_TICK_INTERVAL);
  });

  it("keys a tick by its route and its time, so it stays the same tick", () => {
    const keys = routeTicks([ROUTE], 30).map((t) => t.key);
    expect(new Set(keys).size).toBe(keys.length);
    expect(keys[0]).toBe("r1:30");
  });
});

describe("thinning ticks on the screen", () => {
  it("draws every tick and labels each where there is room", () => {
    const ticks = routeTicks([ROUTE], 30);
    // 0.83 nm apart is about 52 px at zoom 13 here.
    expect(tickSteps(ticks, 13, 30).get("r1")).toEqual({ tick: 30, label: 30 });
  });

  it("labels fewer first, then draws fewer, each on round steps", () => {
    const ticks = routeTicks([ROUTE], 30);
    expect(tickSteps(ticks, 11, 30).get("r1")).toEqual({ tick: 30, label: 60 });
    const far = tickSteps(ticks, 8, 30).get("r1");
    expect(far.tick).toBeGreaterThan(30);
    expect(far.label % far.tick).toBe(0);
  });

  it("draws every tick at a zoom that is no number, and as few as a step allows zoomed right out", () => {
    const ticks = routeTicks([ROUTE], 30);
    expect(tickSteps(ticks, undefined, 30).get("r1")).toEqual({ tick: 30, label: 30 });
    // A route of 7 minutes has one tick on the five-minute step.
    expect(tickSteps(ticks, 0, 30).get("r1")).toEqual({ tick: 300, label: 300 });
  });

  it("steps through round multiples of the interval only", () => {
    expect(stepsFor(15)).toEqual([15, 30, 60, 300, 600, 1800, 3600]);
    expect(stepsFor(120)).toEqual([120, 600, 1800, 3600]);
    expect(stepsFor(300)).toEqual([300, 600, 1800, 3600]);
    expect(onStep(-60, 30)).toBe(true);
    expect(onStep(90, 60)).toBe(false);
  });
});

describe("what a tick says", () => {
  it("writes a clock and the time since the first point", () => {
    expect(clockText(14 * 3600 + 32 * 60 + 30)).toBe("14:32:30");
    expect(clockText(24 * 3600 + 5)).toBe("00:00:05");
    expect(clockText(-30)).toBe("23:59:30");
    expect(elapsedText(330)).toBe("+05:30");
    expect(elapsedText(3720)).toBe("+1:02:00");
  });

  it("reads a clock as the planner does", () => {
    expect(clockSeconds("14:32")).toBe(14 * 3600 + 32 * 60);
    expect(clockSeconds(" 7:05:09 ")).toBe(7 * 3600 + 5 * 60 + 9);
    expect(clockSeconds("14:32:3")).toBeNull();
    expect(clockSeconds(1432)).toBeNull();
    expect(clockSeconds("")).toBeNull();
  });
});
