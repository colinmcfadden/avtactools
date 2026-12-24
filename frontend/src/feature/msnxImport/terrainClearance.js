import { defaultRoutePlan, planPoints } from "./routeCalc";
import { withPointOverride } from "./sketchOps";

/*
 * The guard on an MSL altitude planned below the ground (the owner's, 2026-12-06: a route point planned under its terrain
 * gives AMPS trouble). The owner's answers to how it works:
 *
 * - Only a named point is checked, against the ground at that point (what AMPS reads a point's CmdAlt against), never the
 *   ground along the leg flown to it.
 * - An MSL altitude below the ground there is raised to 100 ft above the ground, up to the next 10 ft (ground 1,234 ft:
 *   1,340 ft MSL). One at the ground or above it, however little, is left as it is; an AGL altitude is never checked.
 * - A point that takes the route-wide altitude is given its own: the route-wide altitude is never changed, so the points
 *   that clear the ground with it keep it.
 * - The ground is the planner's (computeRoutePlan): a charted elevation (the local point it was put on) before the ground
 *   fetched for it. A point whose ground is not known is not below it; `needsGround` says when the ground must be fetched
 *   before a point can be checked.
 *
 * Pure: the same rules and words on every client, held to contracts/fixtures/routes/clearance.json. When to check (an
 * altitude typed, ground fetched, a mission opened, an export) is each client's.
 */

export const CLEARANCE_FT = 100;
export const STEP_FT = 10;

const finite = (value) => typeof value === "number" && Number.isFinite(value);

/** The MSL altitude a point over `groundFt` is raised to: 100 ft above it, up to the next 10 ft. (`+ 0` keeps a -0 out of the plan.) */
export const raisedAltitudeFt = (groundFt) => Math.ceil((groundFt + CLEARANCE_FT) / STEP_FT) * STEP_FT + 0;

/** The ground at a named point of `route`, in feet, as the planner reads it; null when it is not known. */
export const groundAt = (route, point) => {
  if (finite(point.chartElevationFt)) return point.chartElevationFt;
  const fetched = route.elevations?.[point.id];
  return finite(fetched) ? fetched : null;
};

// The altitude in force at a point: its own, else the route's. A pack leaves null for an entry that went.
const altitudeAt = (plan, pointId) => plan.perPoint?.[pointId]?.altitude || plan.altitude;

// The named points of a route, or none for something that is not one: a check never stops what it is asked from (an export).
const namedPoints = (route) => (Array.isArray(route?.points) ? planPoints(route) : []);

// A point's name as the route's plan shows it.
const nameOf = (point, index) => point.name || (index === 0 ? "start point" : `point ${index + 1}`);

/** The name of the named point `pointId` of `route`, as the route's plan shows it ("start point", "point 3" for one with none). */
export const pointName = (route, pointId) => {
  const named = namedPoints(route);
  const index = named.findIndex((p) => p.id === pointId);
  return index < 0 ? "the point" : nameOf(named[index], index);
};

const msl = (altitude) => altitude?.ref === "msl" && finite(altitude.value);

const looked = (ids, point) => ids == null || ids.includes(point.id);

/**
 * The named points of `route` planned below the ground there, in flight order: `{ id, name, altitudeFt, groundFt,
 * raisedFt }`. With `ids`, only those points are looked at.
 */
export const belowGround = (route, ids = null) => {
  const plan = { ...defaultRoutePlan(), ...route.plan };
  const found = [];
  namedPoints(route).forEach((point, index) => {
    if (!looked(ids, point)) return;
    const altitude = altitudeAt(plan, point.id);
    if (!msl(altitude)) return;
    const groundFt = groundAt(route, point);
    if (groundFt == null || altitude.value >= groundFt) return;
    found.push({ id: point.id, name: nameOf(point, index), altitudeFt: altitude.value, groundFt, raisedFt: raisedAltitudeFt(groundFt) });
  });
  return found;
};

/** The named points below the ground of each of `routes`, each named with its route (`route`) when there are several. */
export const belowGroundOf = (routes) => {
  const several = routes.length > 1;
  return routes.flatMap((route) => belowGround(route).map((p) => (several ? { ...p, route: route.name } : p)));
};

/** Whether one of `ids` (null: every named point) is planned MSL where the ground is not known, so it cannot be checked until the ground is fetched. */
export const needsGround = (route, ids = null) => {
  const plan = { ...defaultRoutePlan(), ...route.plan };
  return namedPoints(route).some((point) => looked(ids, point) && msl(altitudeAt(plan, point.id)) && groundAt(route, point) == null);
};

/**
 * `route` with every point `belowGround` finds (of `ids`, or all) given its own MSL altitude of `raisedFt`, its other
 * values as they were: `{ route, raised }`, `route` unchanged (the same object) when nothing was below the ground.
 */
export const raiseBelowGround = (route, ids = null) => {
  const raised = belowGround(route, ids);
  if (raised.length === 0) return { route, raised };
  const next = raised.reduce((r, p) => withPointOverride(r, p.id, { altitude: { value: p.raisedFt, ref: "msl" } }), route);
  return { route: next, raised };
};

// Words. Feet are whole, with commas, never through the device's locale. An altitude is written rounded down and a ground
// rounded up, so an altitude a fraction below the ground never reads as the same number of feet.

const thousands = (ft) => String(ft + 0).replace(/\B(?=(\d{3})+(?!\d))/g, ",");
const altitude = (ft) => `${thousands(Math.floor(ft))} ft`;
const ground = (ft) => `${thousands(Math.ceil(ft))} ft`;
// A point named with its route's name before it, when the route is given (a mission or a set of several routes).
const called = (p) => (p.route ? `${p.route} ${p.name}` : p.name);
// A sentence starts with a capital, a point called "start point" included.
const sentence = (text) => text.charAt(0).toUpperCase() + text.slice(1);

/** What is said when `raised` (from `belowGround`, each with `route` where there were several routes) were raised. */
export const raisedWords = (raised) => {
  if (raised.length === 1) {
    const [p] = raised;
    return sentence(`${called(p)} was ${altitude(p.altitudeFt)} MSL, below the ground there (${ground(p.groundFt)}). Raised to ${altitude(p.raisedFt)} MSL.`);
  }
  const each = raised.map((p) => `${called(p)} to ${altitude(p.raisedFt)} MSL (ground ${ground(p.groundFt)})`).join(", ");
  return `${raised.length} points were below the ground. Raised ${each}.`;
};

const listed = (found) => found.map((p) => `${called(p)} at ${altitude(p.altitudeFt)} MSL (ground ${ground(p.groundFt)})`).join(", ");

/** What is said when a mission opens with `found` below the ground; `raiseLabel` names the action that raises them. */
export const openedBelowGroundWords = (found) =>
  found.length === 1
    ? sentence(`${called(found[0])} is planned at ${altitude(found[0].altitudeFt)} MSL, below the ground there (${ground(found[0].groundFt)}).`)
    : `${found.length} points are planned below the ground: ${listed(found)}.`;

/** The action that raises what `openedBelowGroundWords` names. */
export const raiseLabel = (found) => (found.length === 1 ? "Raise it" : "Raise them");

/** What is said when a mission is exported with `found` still below the ground. */
export const exportedBelowGroundWords = (found) =>
  found.length === 1
    ? `Exported with ${called(found[0])} below the ground: ${altitude(found[0].altitudeFt)} MSL, ground ${ground(found[0].groundFt)}.`
    : `Exported with ${found.length} points below the ground: ${listed(found)}.`;

/** What is said when the ground under `name` could not be fetched, so its MSL altitude was not checked. */
export const uncheckedWords = (name) =>
  sentence(`${name}'s MSL altitude was not checked against the ground: the ground elevation there could not be fetched.`);
