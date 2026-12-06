/*
 * Tick marks along a route at a time interval (the owner's request of 2026-12-06): where the aircraft should be every 30 s,
 * say, by the route's plan, so a crew without GPS knows where it should be at a time on the clock and can tie that to the
 * ground under it. Times are the route panel's (routeCalc.computeRoutePlan): each leg flown at its planned ground speed, from
 * its airspeed and wind, along the line as it is drawn (shaping points included), so ticks fall at equal times, not equal
 * distances, and close up on a slow leg or into the wind.
 *
 * With a clock on the route (one point holds it, the TOT), a tick is at each round multiple of the interval on that clock
 * (14:32:00, 14:32:30) and says its time; without one, at each multiple of the interval from the first point, said as the
 * time since it (+05:30). Counted from the first point without a break, as a running clock is. The clock is the plan's as
 * typed, with no zone: worked out here in seconds of the day, never through a Date, so a tick says the same in every time
 * zone and on a day the clocks change. Nothing past a leg with no time (a wind its airspeed cannot fly into).
 *
 * The interval is this browser's (useRouteTicks), never the plan's. Where ticks crowd on the screen they thin to round
 * multiples of the interval, the labels first (tickSteps).
 */
import { computeRoutePlan, defaultRoutePlan, distanceNm, planPoints } from "../msnxImport/routeCalc";
import { project0 } from "../missionOverlay/overlayPlan";

// The intervals offered, in seconds, and the one a browser starts with (the owner's "every 30 seconds or so").
export const TICK_INTERVALS = [15, 30, 60, 120, 300];
export const DEFAULT_TICK_INTERVAL = 30;
// The round steps ticks and labels thin to as the map zooms out, each a multiple of the one before it, so a step's ticks are
// always among the finer step's, and a label always on a tick that is drawn.
export const THINNING_STEPS = [15, 30, 60, 300, 600, 1800, 3600];
// The least room, in CSS pixels on the screen, between two ticks of a route drawn, and between two labelled. A label runs
// across the route, so the next one along needs only its height and a little.
export const TICK_GAP_PX = 8;
export const LABEL_GAP_PX = 24;

const DAY = 24 * 3600;
// A tick this close to the first or last point of a route (in seconds) is that point, which has its own mark.
const EDGE_SEC = 1e-6;

const finite = (value) => typeof value === "number" && Number.isFinite(value);
const two = (n) => String(n).padStart(2, "0");

/** Zoom-0 pixels back to a place: the inverse of project0. */
const unproject0 = ({ x, y }) => ({
  lat: (Math.atan(Math.sinh(Math.PI * (1 - (2 * y) / 256))) * 180) / Math.PI,
  lon: (x / 256) * 360 - 180,
});

/**
 * The place a share of the way along a stretch of line as the map draws it, straight on the screen (a rhumb line): there the
 * distance flown grows with the latitude, and the screen's x with its y, so a tick is on the line and at its time on a long
 * stretch too (straight on the screen, a share of y is not a share of the way: 135 m off on a 100 km leg north or south).
 * A stretch running east or west, with no y to speak of, is shared along its x.
 */
const onLine = ({ from, to, a, b }, share) => {
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  if (Math.abs(dy) <= 1e-6 * Math.abs(dx)) return unproject0({ x: a.x + dx * share, y: a.y + dy * share });
  const lat = from.lat + (to.lat - from.lat) * share;
  const y = project0(lat, 0).y;
  return { lat, lon: unproject0({ x: a.x + (dx * (y - a.y)) / dy, y }).lon };
};

/** An interval as the Layers control offers it: "30 s", "2 min". */
export const intervalText = (seconds) => (seconds < 60 ? `${seconds} s` : `${seconds / 60} min`);

/** An interval this module draws: one of TICK_INTERVALS, else the default. */
export const tickInterval = (value) => (TICK_INTERVALS.includes(value) ? value : DEFAULT_TICK_INTERVAL);

/**
 * A clock as the route plan holds it ("HH:MM" or "HH:MM:SS") in seconds of the day, or null where the planner reads no clock
 * (routeCalc's parseClockToDate: the same pattern, and hours or minutes past their range carried on as it carries them).
 */
export const clockSeconds = (text) => {
  if (typeof text !== "string") return null;
  const m = text.trim().match(/^([0-9]{1,2}):([0-9]{2})(?::([0-9]{2}))?$/);
  if (!m) return null;
  return Number(m[1]) * 3600 + Number(m[2]) * 60 + Number(m[3] || 0);
};

// The planner reads no clock on a date it cannot read.
const dateReads = (date) => !date || !Number.isNaN(new Date(`${date}T00:00:00`).getTime());

/** Seconds of the day as a clock: "14:32:30". A time past midnight, or before it, is the next or last day's. */
export const clockText = (seconds) => {
  const s = ((Math.round(seconds) % DAY) + DAY) % DAY;
  return `${two(Math.floor(s / 3600))}:${two(Math.floor((s % 3600) / 60))}:${two(s % 60)}`;
};

/** Seconds since the first point: "+05:30", "+1:02:00" past an hour. */
export const elapsedText = (seconds) => {
  const s = Math.max(0, Math.round(seconds));
  const h = Math.floor(s / 3600);
  const rest = `${two(Math.floor((s % 3600) / 60))}:${two(s % 60)}`;
  return h > 0 ? `+${h}:${rest}` : `+${rest}`;
};

/**
 * Each route's ticks for the routes shown (a route hidden on the map has none), in order along each route:
 * - key: the route's id and the tick's count, so it stays one tick as the plan changes round it;
 * - routeId;
 * - lat, lon: on the line as it is drawn (straight on the screen between two points);
 * - bearing: that stretch of line on the screen, in degrees clockwise from north, which the bar crosses and the label is
 *   turned to (a screen's own course on the conformal map);
 * - seconds: since the first point, by the plan;
 * - count: what it is a multiple of the interval of: seconds of the day on the route's clock (beyond a day, or below 0,
 *   where the route crosses midnight), else seconds since the first point; a whole number;
 * - clock: whether count is the clock's;
 * - label: what it says.
 */
export const routeTicks = (routes = [], interval = DEFAULT_TICK_INTERVAL) => {
  const every = tickInterval(interval);
  const ticks = [];
  for (const route of Array.isArray(routes) ? routes : []) {
    if (!route || route.visible === false || !Array.isArray(route.points)) continue;
    if (!route.points.every((p) => finite(p?.lat) && finite(p?.lon))) continue;
    const amps = planPoints(route);
    if (amps.length < 2) continue;
    const plan = { ...defaultRoutePlan(), ...route.plan };
    const { legs } = computeRoutePlan(route, plan, route.elevations || {});

    // Seconds since the first point at each route point, as far as the legs have times.
    const at = [0];
    for (const leg of legs) {
      if (!finite(leg.timeSec) || leg.timeSec < 0) break;
      at.push(at[at.length - 1] + leg.timeSec);
    }
    const end = at[at.length - 1];
    if (!(end > 0)) continue;

    // The clock, where the planner has one and its point is timed: seconds of the day at the first point.
    const anchor = amps.findIndex((p) => plan.perPoint?.[p.id]?.clock);
    const anchorClock = anchor >= 0 && dateReads(plan.date) ? clockSeconds(plan.perPoint[amps[anchor].id].clock) : null;
    const onClock = anchorClock !== null && anchor < at.length;
    const start = onClock ? anchorClock - at[anchor] : 0;

    // A leg at a time as the ticks go along, and the stretches of line it is drawn as.
    let legIndex = 0;
    let stretches = null;
    const stretchesOf = (i) => {
      const from = route.points.indexOf(amps[i]);
      const to = route.points.indexOf(amps[i + 1]);
      const out = [];
      for (let j = from; j < to; j += 1) {
        const a = route.points[j];
        const b = route.points[j + 1];
        out.push({ from: a, a: project0(a.lat, a.lon), to: b, b: project0(b.lat, b.lon), nm: distanceNm(a.lat, a.lon, b.lat, b.lon) });
      }
      return out;
    };

    for (let count = Math.floor(start / every) * every + every; ; count += every) {
      const seconds = count - start;
      if (seconds <= EDGE_SEC) continue;
      if (seconds >= end - EDGE_SEC) break;
      while (legIndex < legs.length - 1 && at[legIndex + 1] <= seconds) {
        legIndex += 1;
        stretches = null;
      }
      if (!stretches) stretches = stretchesOf(legIndex);
      const leg = legs[legIndex];
      // Along the leg as far as its time has gone, the leg flown at one ground speed.
      let along = ((seconds - at[legIndex]) / leg.timeSec) * leg.distNm;
      let piece = null;
      for (const s of stretches) {
        if (!(s.nm > 0)) continue;
        piece = s;
        if (along <= s.nm) break;
        along -= s.nm;
      }
      if (!piece) continue;
      const { lat, lon } = onLine(piece, Math.min(1, Math.max(0, along / piece.nm)));
      const bearing = (((Math.atan2(piece.b.x - piece.a.x, piece.a.y - piece.b.y) * 180) / Math.PI) + 360) % 360;
      ticks.push({
        key: `${route.id}:${count}`,
        routeId: route.id,
        lat,
        lon,
        bearing,
        seconds,
        count,
        clock: onClock,
        label: onClock ? clockText(count) : elapsedText(count),
      });
    }
  }
  return ticks;
};

/** Whether a tick's count falls on a step. */
export const onStep = (count, step) => ((count % step) + step) % step === 0;

/** The steps a route's ticks may thin to: the interval and the round steps that are its multiples. */
export const stepsFor = (interval) => {
  const every = tickInterval(interval);
  return [every, ...THINNING_STEPS.filter((step) => step > every && step % every === 0)];
};

/**
 * Which of each route's ticks are drawn at a map zoom (Leaflet's), and which of those are labelled: for each route, as
 * `{ tick, label }`, the finest steps (stepsFor) at which no two of its ticks are closer on the screen than TICK_GAP_PX, and
 * no two labelled ones than LABEL_GAP_PX, the coarsest where none is. A zoom that is no number draws them all. As a Map from
 * the route's id, in the order the routes come.
 */
export const tickSteps = (ticks = [], zoom, interval = DEFAULT_TICK_INTERVAL) => {
  const steps = stepsFor(interval);
  const byRoute = new Map();
  for (const tick of ticks) {
    if (!byRoute.has(tick.routeId)) byRoute.set(tick.routeId, []);
    byRoute.get(tick.routeId).push(tick);
  }
  const out = new Map();
  for (const [routeId, list] of byRoute) {
    if (!finite(zoom)) {
      out.set(routeId, { tick: steps[0], label: steps[0] });
      continue;
    }
    const scale = 2 ** zoom;
    const places = list.map((tick) => ({ count: tick.count, at: project0(tick.lat, tick.lon) }));
    // The least room between two ticks next to each other at a step, in screen pixels.
    const room = (step) => {
      let least = Infinity;
      let last = null;
      for (const place of places) {
        if (!onStep(place.count, step)) continue;
        if (last) least = Math.min(least, Math.hypot(place.at.x - last.at.x, place.at.y - last.at.y) * scale);
        last = place;
      }
      return least;
    };
    const fits = steps.map(room);
    const first = (from, gap) => {
      for (let i = from; i < steps.length; i += 1) if (fits[i] >= gap) return i;
      return steps.length - 1;
    };
    const tick = first(0, TICK_GAP_PX);
    out.set(routeId, { tick: steps[tick], label: steps[first(tick, LABEL_GAP_PX)] });
  }
  return out;
};
