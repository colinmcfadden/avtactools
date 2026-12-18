import { useCallback, useMemo, useReducer, useRef, useState } from "react";
import { nextRouteColor, ROUTE_COLORS } from "./colorPalette";
import { buildSketchMsnx } from "./createMsnx";
import { defaultRoutePlan, ensureRoutePlan, fetchPointElevationsFt } from "./routeCalc";
import { combineRoutes, withRouteColor, withRouteName } from "./routeSetOps";
import { fetchForecastWinds, mergeWindsIntoPlan } from "./routeWinds";
import {
  appendAmpsPoint,
  designatePoint,
  insertNamedPoint,
  insertShapingPoint,
  movePoint,
  nextCheckpointName,
  removePoint,
  renamePoint,
  sketchRouteVersions,
  withPlanPatch,
  withPointClock,
  withPointOverride,
} from "./sketchOps";
import { INITIAL_SKETCH_STATE, routeSketchReducer, setKeyOf, SKETCHES } from "./routeSketchReducer";
import { belowGround, needsGround, pointName, raiseBelowGround, raisedWords, uncheckedWords } from "./terrainClearance";
import { currentFieldVisit } from "../undo/fieldVisit";
import { nextStepSeq } from "../undo/history";

const generateId = (prefix) => `${prefix}-${Date.now()}-${Math.random().toString(36).slice(2)}`;

// The same colour for the same route on every screen, for a set's route saved without one.
const colorFor = (id) => {
  let hash = 0;
  for (const ch of String(id)) hash = (hash * 31 + ch.charCodeAt(0)) >>> 0;
  return ROUTE_COLORS[hash % ROUTE_COLORS.length];
};

/**
 * A route as the sketch keeps it, from saved data: this session's get a new id (loading one save
 * twice must not collide); a set's keep theirs, and anything filled in for one is the same every
 * time, since it is compared with what the set has.
 */
export const restoreSketchRoute = (route, setId = null) =>
  ensureRoutePlan({
    ...route,
    id: setId ? route.id : generateId("sketch"),
    color: route.color || (setId ? colorFor(route.id) : nextRouteColor()),
    visible: true,
    elevations: route.elevations || {},
    ...(setId ? { setId } : {}),
  });

const OPENED = "opened";

/** Whether `setId` is a set opened from the Library beside this session's sketches (openSavedRoutes). */
export const isOpenedSetId = (setId) => String(setId ?? "").startsWith(`${OPENED}-`);

/*
 * Sketched routes, in sets. Each route carries `setId`: none (null) for this session's own sketches,
 * which are saved and exported together as one bundle; an "opened-…" id for a saved set opened from
 * the Library beside them, saved and exported on its own; or the id of a set that lives elsewhere, a
 * mission pack's route set (feature/missionPacks/usePackRoutes.js), whose routes keep their ids so
 * everyone's edits can name them. Everything that changes one route finds it by its id, whichever
 * set it is in.
 *
 * A set is its routes, so one with none is not there, with one exception: a set made here (`newRouteSet`)
 * is there from the moment it is made until it is closed, routes or no routes, so that it can be made
 * first and filled after (sketched into, or routes moved to it).
 */
/** The reducer's key of the set `setId` (null: this session's own sketches; undefined: not said). */
const keyOfSet = (setId) => (setId === undefined ? undefined : setId ?? SKETCHES);

export const useRouteSketch = ({ aircraftProfile = null, notify = null } = {}) => {
  const [isSketching, setIsSketching] = useState(false);
  const [draftPoints, setDraftPoints] = useState([]);
  const [madeSets, setMadeSets] = useState([]);
  const [{ routes: sketchedRoutes, history: sketchHistory }, dispatch] = useReducer(routeSketchReducer, INITIAL_SKETCH_STATE);
  // One thing a person did to one route: `op` is route -> route, and a typed field's keystrokes share `key`. `setId` is the
  // set the route is in (null: this session's own), where two sets hold a route of one id; left out, the first of that id.
  const editRoute = useCallback((routeId, label, op, key = null, setId = undefined) => {
    dispatch({
      type: "edit",
      routeId,
      setKey: keyOfSet(setId),
      update: (routes) => routes.map((route) => (route.id === routeId ? op(route) : route)),
      step: { seq: nextStepSeq(), label, key },
    });
  }, []);
  const sessionRoutes = useMemo(() => sketchedRoutes.filter((route) => !route.setId), [sketchedRoutes]);
  // What is here now, not when the caller's render began: opening a saved set waits on the network.
  const routesRef = useRef(sketchedRoutes);
  routesRef.current = sketchedRoutes;

  /** This session's sketches (`setId` null) and each set opened beside them, in the order opened: [{ setId, routes }]. */
  const sketchSets = useMemo(() => {
    const sets = sessionRoutes.length > 0 ? [{ setId: null, routes: sessionRoutes }] : [];
    const opened = new Map();
    sketchedRoutes.forEach((route) => {
      if (!isOpenedSetId(route.setId)) return;
      if (!opened.has(route.setId)) opened.set(route.setId, []);
      opened.get(route.setId).push(route);
    });
    // A set made here with no routes yet (or none any more) is still a set.
    madeSets.forEach((setId) => {
      if (!opened.has(setId)) opened.set(setId, []);
    });
    opened.forEach((routes, setId) => sets.push({ setId, routes }));
    return sets;
  }, [sessionRoutes, sketchedRoutes, madeSets]);

  /** A new, empty set beside the others, there until it is closed. Returns its id. */
  const newRouteSet = useCallback(() => {
    const setId = generateId(OPENED);
    setMadeSets((list) => [...list, setId]);
    return setId;
  }, []);

  const startSketch = () => {
    setDraftPoints([]);
    setIsSketching(true);
  };

  const cancelSketch = () => {
    setDraftPoints([]);
    setIsSketching(false);
  };

  /**
   * Adds a point to the in-progress sketch. `designation` (from the draw-mode
   * right-click menu) pre-marks it as a named AMPS point: { ptType, name }.
   */
  const addDraftPoint = (lat, lon, designation = null) => {
    setDraftPoints((prev) => [...prev, { lat, lon, designation }]);
  };

  const removeLastDraftPoint = () => {
    setDraftPoints((prev) => prev.slice(0, -1));
  };

  /** Returns true if a route was created (needs >= 2 points). `setId`: the set it goes in (none: this session's). */
  const finishSketch = (name, setId = null) => {
    setIsSketching(false);
    if (draftPoints.length < 2) {
      setDraftPoints([]);
      return false;
    }

    // AMPS model: only designated points ("amps") become real route points;
    // everything else exports as serpentine shaping geometry on the leg
    // between them. Points designated during drawing keep their type/name;
    // otherwise the standard attack profile is applied automatically (see
    // sketchOps.autoDesignation).
    const versions = sketchRouteVersions(draftPoints, {
      name,
      id: generateId("sketch"),
      color: nextRouteColor(),
      plan: defaultRoutePlan(aircraftProfile),
      newPointId: () => crypto.randomUUID(),
    }).map((route) => (setId ? { ...route, setId } : route));

    // A step for each point, so undo takes the route back as it was drawn. Two points are the least
    // that is a route: the first step is both of them.
    versions.forEach((route, index) => {
      dispatch({
        type: "edit",
        setKey: setKeyOf(route),
        update: (routes) => (index === 0 ? [...routes, route] : routes.map((r) => (r.id === route.id ? route : r))),
        step: { seq: nextStepSeq(), label: index === 0 ? "Draw route" : "Add point" },
      });
    });
    setDraftPoints([]);
    return true;
  };

  /**
   * Changes a point's designation. Demoting one of a route's two remaining
   * AMPS points to shaping is refused — legs need at least two endpoints.
   */
  const designateSketchPoint = (routeId, pointId, designation) => {
    editRoute(routeId, "Change point type", (route) => designatePoint(route, pointId, designation));
  };

  // `chartElevationFt` is set when a drag snaps onto a local point (its charted
  // elevation) and cleared (undefined) on any normal drag, so the point reverts
  // to the DEM elevation when moved off a known point.
  const updateSketchPointPosition = useCallback((routeId, pointId, lat, lon, chartElevationFt, setId = undefined) => {
    editRoute(routeId, "Move point", (route) => movePoint(route, pointId, lat, lon, chartElevationFt), null, setId);
  }, [editRoute]);

  /** A point on the line. With a `designation` it is a named point; without, one that only bends the line. */
  const insertSketchPoint = (routeId, lat, lon, designation = null) => {
    const pointId = crypto.randomUUID();
    editRoute(routeId, "Add point", (route) => {
      const added = insertShapingPoint(route, lat, lon, () => pointId);
      return designation ? designatePoint(added, pointId, { kind: "amps", ...designation }) : added;
    });
  };

  /** A named point typed or chosen in the route's plan, after `afterPointId` (null: at the end). Answers its id. */
  const addRoutePoint = (routeId, afterPointId, { lat, lon, name, chartElevationFt }) => {
    const pointId = crypto.randomUUID();
    editRoute(routeId, "Add point", (route) =>
      insertNamedPoint(route, afterPointId, lat, lon, { name: name || nextCheckpointName(route), chartElevationFt }, () => pointId));
    return pointId;
  };

  const removeSketchPoint = (routeId, pointId) => {
    editRoute(routeId, "Delete point", (route) => removePoint(route, pointId));
  };

  /** Appends a designated AMPS point to the end of a route (used to snap the
   *  route line onto a named local point, carrying its charted elevation). */
  const appendSketchPoint = (routeId, lat, lon, options = {}) => {
    const pointId = crypto.randomUUID();
    editRoute(routeId, "Add point", (route) => appendAmpsPoint(route, lat, lon, options, () => pointId));
  };

  /**
   * Restores saved sketch routes. Route ids are regenerated so loading the
   * same save twice can't collide (point ids are UUIDs and stay as saved);
   * the "sketch-" prefix matters — App routes context-menu actions on it.
   * A set's routes (`setId`) keep their ids: others name them in their edits.
   */
  const loadSketchRoutes = (routes, { setId = null } = {}) => {
    const restored = routes.map((route) => restoreSketchRoute(route, setId));
    dispatch({ type: "append", routes: restored });
  };

  /**
   * Opens a saved set of routes from the Library. With none of this session's own sketches here,
   * they become them, so new sketches join the set just opened. Otherwise they come in as a set of
   * their own: merged in, the sketches already here would be written into the record just opened, or
   * cut loose from the one they came from (docs/MENU_REDESIGN.md §5: opening never replaces unsaved
   * work). Returns the set's id, null for this session's own sketches. `beside`: this session already
   * has something of its own that is not a route (a FLOT), so the set goes beside it too.
   */
  const openSavedRoutes = (routes, { beside = false } = {}) => {
    const setId = beside || routesRef.current.some((route) => !route.setId) ? generateId(OPENED) : null;
    // New route ids either way: a record and its copy (Save as…) can be open side by side. Where a
    // route is filed is this session's business, never the record's.
    const restored = routes.map(({ setId: _filed, ...route }) => ({ ...restoreSketchRoute(route), ...(setId ? { setId } : {}) }));
    // Two opens can resolve before the next render; the second must see the first's routes, or both
    // become the sketches and the second's record takes the first's routes with it.
    routesRef.current = [...routesRef.current, ...restored];
    dispatch({ type: "append", routes: restored });
    return setId;
  };

  /**
   * Puts a set's routes in place of the ones it has (`routes`: the set's routes as it now has them),
   * keeping where the set sits in the list and which of its routes this person has hidden.
   */
  const replaceRouteSet = useCallback((setId, routes, { rebase, dropHistory } = {}) => {
    dispatch({ type: "place", setId, routes: routes.map((route) => restoreSketchRoute(route, setId)), rebase, dropHistory });
  }, []);

  /** Closes a set (`setId` null: this session's own sketches). Not something to undo. */
  const removeRouteSet = useCallback((setId) => {
    dispatch({ type: "removeSet", setKey: setId ?? SKETCHES });
    setMadeSets((list) => (list.includes(setId) ? list.filter((id) => id !== setId) : list));
  }, []);

  const undoSketch = useCallback((setKey) => {
    dispatch({ type: "undo", setKey, seq: nextStepSeq() });
  }, []);

  const redoSketch = useCallback((setKey) => {
    dispatch({ type: "redo", setKey, seq: nextStepSeq() });
  }, []);

  /** Merges plan settings (airspeed, altitude, wind, TOT, ...) into a route. */
  const updateRoutePlan = (routeId, patch) => {
    editRoute(routeId, "Edit route plan", (route) => withPlanPatch(route, patch), currentFieldVisit());
  };

  /** Merges a per-point "to" override (altitude/airspeed/wind). Pass null to clear the point. */
  const updatePointPlanOverride = (routeId, pointId, patch) => {
    editRoute(routeId, "Edit point plan", (route) => withPointOverride(route, pointId, patch), currentFieldVisit());
  };

  /**
   * Sets (or clears, with empty string) a point's clock/TOT time. Only one
   * point anchors the clock at a time, so setting one clears the others.
   */
  const setSketchPointClock = (routeId, pointId, clock) => {
    editRoute(routeId, "Set clock", (route) => withPointClock(route, pointId, clock));
  };

  /** Renames a sketch point, optionally snapping it to a known local point's
   *  coords + charted elevation. */
  const updateSketchPointName = (routeId, pointId, name, coords, chartElevationFt) => {
    editRoute(routeId, "Rename point", (route) => renamePoint(route, pointId, name, coords, chartElevationFt), currentFieldVisit());
  };

  /**
   * Fetches winds for each of a route's points from the nearest station and
   * writes them as per-point "to" wind overrides. Each point uses its planned
   * clock time (or the plan date at midday) so future points draw from the TAF
   * and current ones from the METAR — the backend decides per point. Returns
   * { winds, error? } for the caller to surface a status.
   */
  const applyForecastWinds = async (routeId) => {
    const route = sketchedRoutes.find((r) => r.id === routeId);
    if (!route) return { error: "Route not found." };

    const { winds, amps, error } = await fetchForecastWinds(route);
    if (error) return { error };

    dispatch({ type: "quiet", routeId, change: (r) => ({ ...r, plan: mergeWindsIntoPlan(r.plan, amps, winds) }) });
    return { winds };
  };

  /**
   * Raises the MSL altitudes of `ids` (null: every named point) of `route` that are below the ground there
   * (terrainClearance.js), as one step to undo of its own, and says so. `route` is the route as it is now, which
   * the caller may know before this render does (ground just fetched). Returns what was raised.
   */
  const raiseBelowGroundIn = (routeId, ids = null, route = routesRef.current.find((r) => r.id === routeId)) => {
    const raised = route ? belowGround(route, ids) : [];
    if (raised.length === 0) return raised;
    const which = raised.map((p) => p.id);
    // Worked out again from the route as the step finds it, so a point changed meanwhile is raised only if it still needs to be.
    editRoute(routeId, raised.length === 1 ? "Raise altitude above the ground" : "Raise altitudes above the ground", (r) => raiseBelowGround(r, which).route);
    notify?.({ tone: "warn", message: raisedWords(raised), duration: 12000 });
    return raised;
  };

  /**
   * Fetches ground elevations for a route's points (AGL altitudes, TAS), then raises any MSL altitude the ground
   * shows to be below it.
   */
  const refreshRouteElevations = async (routeId) => {
    const route = routesRef.current.find((r) => r.id === routeId);
    if (!route) return;
    const elevations = await fetchPointElevationsFt(route);
    dispatch({ type: "quiet", routeId, change: (r) => ({ ...r, elevations: { ...r.elevations, ...elevations } }) });
    const now = routesRef.current.find((r) => r.id === routeId);
    if (now && Object.keys(elevations).length > 0) raiseBelowGroundIn(routeId, null, { ...now, elevations: { ...now.elevations, ...elevations } });
    return elevations;
  };

  /**
   * After an altitude was set at a point (its field left, its reference chosen): an MSL altitude below the ground
   * there is raised to 100 ft above it. With the ground there not known yet, the route's ground is fetched first,
   * and every point it shows to be below the ground is raised.
   */
  const settlePointAltitude = async (routeId, pointId) => {
    const route = routesRef.current.find((r) => r.id === routeId);
    if (!route) return;
    if (!needsGround(route, [pointId])) {
      raiseBelowGroundIn(routeId, [pointId], route);
      return;
    }
    const fetched = await refreshRouteElevations(routeId);
    if (fetched?.[pointId] == null) notify?.({ tone: "warn", message: uncheckedWords(pointName(route, pointId)) });
  };

  /** Deletes a route from its set (`setId`, where two sets hold a route of one id). */
  const removeSketchRoute = (routeId, setId = undefined) => {
    dispatch({
      type: "edit",
      routeId,
      setKey: keyOfSet(setId),
      update: (routes) => routes.filter((route) => route.id !== routeId),
      step: { seq: nextStepSeq(), label: "Delete route" },
    });
  };

  const toggleSketchVisibility = (routeId, setId = undefined) => {
    dispatch({ type: "visible", routeId, setKey: keyOfSet(setId) });
  };

  /** A route's name, in capitals; a blank one changes nothing. */
  const renameSketchRoute = (routeId, name, setId = undefined) => {
    editRoute(routeId, "Rename route", (route) => withRouteName(route, name), null, setId);
  };

  /** One of the route colours (routeSetOps.js); anything else changes nothing. */
  const setSketchRouteColor = (routeId, color, setId = undefined) => {
    editRoute(routeId, "Change route colour", (route) => withRouteColor(route, color), null, setId);
  };

  /**
   * Joins the route `secondId` onto the end of `firstId` (routeSetOps.combineRoutes): one route, the
   * first's, and the second is gone. Both are of one set, so it is one step there. Returns whether it was done.
   */
  const combineSketchRoutes = (firstId, secondId) => {
    const first = routesRef.current.find((route) => route.id === firstId);
    const second = routesRef.current.find((route) => route.id === secondId);
    if (!first || !second || first === second || setKeyOf(first) !== setKeyOf(second)) return false;
    // New ids for points the two share are made here, once: a reducer runs twice under StrictMode.
    const joined = combineRoutes(first, second);
    dispatch({
      type: "edit",
      routeId: firstId,
      update: (routes) => routes.filter((route) => route.id !== secondId).map((route) => (route.id === firstId ? { ...joined, visible: route.visible } : route)),
      step: { seq: nextStepSeq(), label: "Combine routes" },
    });
    return true;
  };

  /**
   * Files a route under another set (`toSetId`; null: this session's own sketches). `fromSetId`
   * names the set it is in, for the case of two sets holding a route of one id. One step, which
   * undo takes back in both sets at once.
   */
  const moveSketchRoute = (routeId, toSetId, fromSetId) => {
    // A set opened from the Library that a route leaves stays, with or without routes, until it is
    // closed: gone the moment it emptied, it would take its place in the Library's record with it.
    const leaving = routesRef.current.find((route) => route.id === routeId && (fromSetId === undefined || (route.setId ?? null) === (fromSetId ?? null)));
    if (leaving && isOpenedSetId(leaving.setId) && leaving.setId !== toSetId) {
      setMadeSets((list) => (list.includes(leaving.setId) ? list : [...list, leaving.setId]));
    }
    dispatch({
      type: "move",
      routeId,
      fromKey: fromSetId === undefined ? undefined : fromSetId ?? SKETCHES,
      toKey: toSetId ?? SKETCHES,
      // Taken only where the set it goes to holds a route of its id already. Made here: a reducer runs twice under StrictMode.
      newId: generateId("sketch"),
      step: { seq: nextStepSeq(), label: "Move route" },
    });
  };

  /**
   * Exports this session's sketches, or `routes` (a set's), as a .msnx download. Resolves to what
   * buildSketchMsnx says about the file, whose `warning` is set when AMPS will open it as another
   * airframe than the one planned with; throws when the file could not be made. The caller tells
   * the person either way: a failure kept in here would let it carry on as if the file were made.
   */
  const exportSketches = async (routes = sessionRoutes) => {
    if (routes.length === 0) return null;
    return buildSketchMsnx(routes, undefined, aircraftProfile);
  };

  return {
    isSketching,
    draftPoints,
    sketchedRoutes,
    sessionRoutes,
    sketchSets,
    sketchHistory,
    undoSketch,
    redoSketch,
    replaceRouteSet,
    removeRouteSet,
    startSketch,
    cancelSketch,
    addDraftPoint,
    removeLastDraftPoint,
    finishSketch,
    designateSketchPoint,
    updateSketchPointPosition,
    insertSketchPoint,
    removeSketchPoint,
    addRoutePoint,
    appendSketchPoint,
    loadSketchRoutes,
    openSavedRoutes,
    removeSketchRoute,
    toggleSketchVisibility,
    renameSketchRoute,
    setSketchRouteColor,
    combineSketchRoutes,
    moveSketchRoute,
    newRouteSet,
    exportSketches,
    updateRoutePlan,
    updatePointPlanOverride,
    setSketchPointClock,
    updateSketchPointName,
    refreshRouteElevations,
    settlePointAltitude,
    applyForecastWinds,
  };
};
