import { flotsFromData, savedFlots } from "../flot/flots";
import { phaseLineLabel, phaseLinesFromData, savedPhaseLines } from "../phaseLines/phaseLines";
import { restoreSketchRoute } from "../msnxImport/useRouteSketch";
import { sameData } from "./packDiff";
import { isMeasuresSet, MEASURES_NAME } from "../setLines/setLines";
import { linesIntoSummary, measuresCreateSummary, routesIntoSummary } from "./packSentences";

/*
 * A set of sketched routes as a mission pack item. Its data is what the library saves for sketched
 * routes ({ version: 1, routes }, with `flots` and `phaseLines` beside them when it has any), less what is each
 * person's own: which routes they have hidden, and the set the sketch files them under here
 * (`setId`: packLocalId, the pack and the item).
 */

const OWN_ROUTE_FIELDS = ["visible", "setId"];

const withoutOwn = (route) => {
  const copy = { ...route };
  OWN_ROUTE_FIELDS.forEach((key) => delete copy[key]);
  return copy;
};

/** A set of routes, as the sketch keeps them, as its pack item has them. */
export const routeSetData = (routes, flots = [], phaseLines = []) =>
  JSON.parse(
    JSON.stringify({
      version: 1,
      ...(flots?.length ? { flots: savedFlots(flots) } : {}),
      ...(phaseLines?.length ? { phaseLines: savedPhaseLines(phaseLines) } : {}),
      routes: (routes ?? []).map(withoutOwn),
    }),
  );

/** The shared part of a route item's raw data. */
export const sharedRouteData = (data) => {
  const copy = JSON.parse(JSON.stringify(data ?? {}));
  if (Array.isArray(copy.routes)) copy.routes = copy.routes.map((route) => (route && typeof route === "object" ? withoutOwn(route) : route));
  return copy;
};

/** What Close here is called on a pack's route set with nothing in it, which it takes out of the pack (usePackWorkspace's closeItem). */
export const CLOSING_EMPTY = "Close and remove from pack";

/** Whether a route set's data holds nothing: no route, FLOT or phase line. */
export const holdsNothing = (doc) =>
  !(doc?.routes?.length > 0) && !(doc?.flots?.length > 0) && !(doc?.phaseLines?.length > 0);

/** The routes of a pack item as the sketch keeps them, in the set `setId`. */
export const routesFromItem = (item, setId) =>
  (Array.isArray(item?.data?.routes) ? item.data.routes : [])
    .filter((route) => route && typeof route === "object" && route.id !== undefined)
    .map((route) => restoreSketchRoute(route, setId));

/** The FLOTs of a pack item. */
export const flotsFromItem = (item) => flotsFromData(item?.data);

/** The phase lines of a pack item. */
export const phaseLinesFromItem = (item) => phaseLinesFromData(item?.data);

// -- A Library route set added into a set the pack has ---------------------------------------

const objectsWithIds = (list) => (Array.isArray(list) ? list.filter((e) => e && typeof e === "object" && !Array.isArray(e) && e.id !== undefined) : []);

/** Whether a pack's item is its control measures: a route set's item with no routes, holding lines or named for them. */
const isMeasuresItem = (item) => item?.kind === "route" && isMeasuresSet(item.data ?? {}, item.name === MEASURES_NAME);

/** The route sets of a pack a Library set can be added into (`items`, as the pack has them): every route set but its control measures. */
export const packRouteSetsOf = (items) =>
  (items ?? [])
    .filter((item) => item.kind === "route" && !isMeasuresItem(item))
    .map((item) => ({ uuid: item.uuid, name: item.name, routeCount: objectsWithIds(item.data?.routes).length }));

/**
 * The operations that add a Library route set (`data`, its saved document) into the pack's route set `into` ({ uuid, name }), in
 * place of a set of its own (the owner's request of 2026-12-06). Its routes go after the set's own, in their order, each under a
 * new id (`newId("sketch")`), so two sets never hold a route of one id and the same set can be added twice; nothing else of them
 * changes. Its FLOTs and phase lines, which are no route set's (control measures, AGENTS.md §4), go to the pack's control measures,
 * made for them (`newId("rt")`) where it has none; a line keeps its id unless that set holds it already. `items`: the pack's.
 */
export const routesIntoSetOps = ({ data, recordName, into, items, actor, newId }) => {
  const routes = objectsWithIds(data?.routes);
  const flots = objectsWithIds(data?.flots);
  const phaseLines = objectsWithIds(data?.phaseLines);
  const target = (items ?? []).find((item) => item.uuid === into.uuid);
  const ops = [];
  const said = routesIntoSummary(actor, recordName, into.name);
  let after = objectsWithIds(target?.data?.routes).at(-1)?.id ?? null;
  routes.forEach((route) => {
    const id = newId("sketch");
    ops.push({ type: "insert", item: into.uuid, path: ["routes"], after, value: { ...withoutOwn(route), id }, summary: said });
    after = id;
  });
  if (flots.length === 0 && phaseLines.length === 0) return ops;
  const measures = (items ?? []).find(isMeasuresItem);
  if (!measures) {
    const item = newId("rt");
    ops.push({
      type: "item.create",
      item,
      kind: "route",
      name: MEASURES_NAME,
      data: { version: 1, ...(flots.length ? { flots } : {}), ...(phaseLines.length ? { phaseLines } : {}), routes: [] },
      summary: measuresCreateSummary(actor, MEASURES_NAME),
    });
    return ops;
  }
  const lineSaid = linesIntoSummary(actor, recordName, measures.name);
  [["flots", flots, "flot"], ["phaseLines", phaseLines, "pl"]].forEach(([key, lines, prefix]) => {
    const held = objectsWithIds(measures.data?.[key]);
    const taken = new Set(held.map((line) => line.id));
    let last = held.at(-1)?.id ?? null;
    lines.forEach((line) => {
      const id = taken.has(line.id) ? newId(prefix) : line.id;
      taken.add(id);
      ops.push({ type: "insert", item: measures.uuid, path: [key], after: last, value: { ...line, id }, summary: lineSaid });
      last = id;
    });
  });
  return ops;
};

// -- What a change was, in words, for the pack's history -----------------------------------

const byId = (list) => new Map((Array.isArray(list) ? list : []).filter((e) => e && e.id !== undefined).map((e) => [e.id, e]));

const pointName = (point) => point?.name || "a point";

// A phase line is told as it is drawn (PL RED); one whose name is not words is "a phase line".
const named = (line) => (typeof line?.name === "string" && line.name.trim() ? phaseLineLabel(line) : "a phase line");

/**
 * One sentence for the pack's history about a change to a route set ("Sam B. moved .RP on RED 1.").
 * `before` and `after` are the set's shared data; `name` is the set's.
 */
export const describeRouteChange = (before, after, { name, actor }) => {
  const set = name || "the routes";
  const phrases = [];
  const was = byId(before?.routes);
  const now = byId(after?.routes);
  // A route that is gone, with its points now another route's, was not removed: it was joined onto
  // that route (routeSetOps.combineRoutes), all of its points or all but the first, where the two met.
  const taken = new Map(); // the route that grew -> { route: the one joined onto it, points: the ids that came over }
  const joined = new Set(); // the routes joined onto another
  was.forEach((gone, goneId) => {
    if (now.has(goneId)) return;
    const goneIds = [...byId(gone.points).keys()];
    if (goneIds.length === 0) return;
    for (const [id, route] of now) {
      const old = was.get(id);
      if (!old || taken.has(id)) continue;
      const oldPoints = byId(old.points);
      const newPoints = byId(route.points);
      const carried = goneIds.filter((pointId) => newPoints.has(pointId) && !oldPoints.has(pointId));
      if (carried.length > 0 && carried.length >= goneIds.length - 1) {
        taken.set(id, { route: gone, points: new Set(carried) });
        joined.add(goneId);
        break;
      }
    }
  });
  now.forEach((route, id) => {
    const label = route.name || "a route";
    const old = was.get(id);
    if (!old) {
      phrases.push(`added the route ${label} to ${set}`);
      return;
    }
    const onto = taken.get(id);
    if (onto) phrases.push(`combined ${onto.route.name ? `the route ${onto.route.name}` : "a route"} into ${label}`);
    if (old.name !== route.name) phrases.push(old.name ? `renamed the route ${old.name} to ${label}` : `named a route ${label}`);
    if (old.color !== route.color) phrases.push(`changed the colour of ${label}`);
    const oldPoints = byId(old.points);
    const newPoints = byId(route.points);
    newPoints.forEach((point, pointId) => {
      const previous = oldPoints.get(pointId);
      if (!previous) {
        if (!onto?.points.has(pointId)) phrases.push(`added ${pointName(point)} to ${label}`);
      } else if (previous.lat !== point.lat || previous.lon !== point.lon) phrases.push(`moved ${pointName(point)} on ${label}`);
      else if (!sameData(previous, point)) phrases.push(`changed ${pointName(point)} on ${label}`);
    });
    oldPoints.forEach((point, pointId) => {
      if (!newPoints.has(pointId)) phrases.push(`removed ${pointName(point)} from ${label}`);
    });
    if (!sameData(old.plan, route.plan)) phrases.push(`changed the plan of ${label}`);
    if (!sameData(old.elevations, route.elevations)) phrases.push(`updated the ground elevations of ${label}`);
  });
  was.forEach((route, id) => {
    if (!now.has(id) && !joined.has(id)) phrases.push(route.name ? `removed the route ${route.name} from ${set}` : `removed a route from ${set}`);
  });
  const flotsBefore = byId(before?.flots);
  const flotsAfter = byId(after?.flots);
  flotsAfter.forEach((flot, id) => {
    const old = flotsBefore.get(id);
    if (!old) phrases.push(`added a FLOT to ${set}`);
    else if (Boolean(old.flipped) !== Boolean(flot.flipped)) phrases.push(`flipped a FLOT on ${set}`);
    else if (!sameData(old.points, flot.points)) phrases.push(`moved a FLOT on ${set}`);
  });
  flotsBefore.forEach((_flot, id) => {
    if (!flotsAfter.has(id)) phrases.push(`removed a FLOT from ${set}`);
  });
  const linesBefore = byId(before?.phaseLines);
  const linesAfter = byId(after?.phaseLines);
  linesAfter.forEach((line, id) => {
    const old = linesBefore.get(id);
    if (!old) phrases.push(`added ${named(line)} to ${set}`);
    else if (old.name !== line.name) phrases.push(`renamed ${named(old)} to ${named(line)} on ${set}`);
    else if (!sameData(old.points, line.points)) phrases.push(`moved ${named(line)} on ${set}`);
  });
  linesBefore.forEach((line, id) => {
    if (!linesAfter.has(id)) phrases.push(`removed ${named(line)} from ${set}`);
  });
  const what = phrases[0] ?? `edited ${set}`;
  return `${actor || "Someone"} ${what}.`.slice(0, 300);
};
