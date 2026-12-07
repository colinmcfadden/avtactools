import { useCallback, useEffect, useMemo, useState } from "react";
import { describeRouteChange, flotsFromItem, holdsNothing, phaseLinesFromItem, routeSetData, routesFromItem, sharedRouteData } from "./packRoutes";
import { packLocalId } from "./packRef";
import { emptySetOp, measuresCreateSummary, newItemOp, packItemId } from "./packSentences";
import { restoreSketchRoute } from "../msnxImport/useRouteSketch";
import { applyOpsTo } from "./packRebase";
import { usePackItemSync } from "./usePackItemSync";

/*
 * The route sets of an open mission pack, kept in step with the sketch (useRouteSketch) both ways;
 * usePackItemSync has the rules. A set's routes sit in the sketch filed under the set (`setIdOf`),
 * keep their ids, and are changed with every route tool as any route is. A route drawn while a set
 * is chosen goes into it (finishSketch(name, setIdOf(uuid))).
 *
 * A set's name is not in the sketch: it is kept here, and changes when it is renamed here
 * (renameSet) or by someone else.
 *
 * A set with nothing in it (no route, FLOT or phase line) leaves the pack when its last route is moved to another set
 * (moveRoute), or when it is closed (removeEmpty): the owner's call of 2026-12-06, after the sets copied in from a Library and
 * emptied into another stayed behind until someone removed them. One emptied by deleting its last route stays, so Undo can
 * bring the route back. A removed set cannot come back (a pack never reuses an item's id), so its history goes with it.
 */


const randomId = () =>
  typeof crypto !== "undefined" && crypto.randomUUID ? crypto.randomUUID() : `${Date.now()}-${Math.random().toString(16).slice(2)}`;

export const usePackRoutes = ({
  packUuid,
  items,
  edit,
  readOnly = false,
  actor,
  sketchedRoutes,
  flots = [],
  setFlotsOf,
  phaseLines = [],
  setPhaseLinesOf,
  loadSketchRoutes,
  replaceRouteSet,
  removeRouteSet,
  moveSketchRoute,
  onGone,
  onRefused,
  newId = randomId,
  delayMs = 400,
}) => {
  const [open, setOpen] = useState([]);
  const [names, setNames] = useState({});
  // Sets this person has just emptied by moving their last route out, to take out of the pack once the move has gone.
  const [emptying, setEmptying] = useState([]);
  const setIdOf = useCallback((uuid) => packLocalId(packUuid, uuid), [packUuid]);

  // The pack's route sets open here, as their items would have them.
  const local = useMemo(() => {
    const map = new Map();
    open.forEach((uuid) => {
      const setId = setIdOf(uuid);
      map.set(uuid, {
        doc: routeSetData(
          (sketchedRoutes ?? []).filter((route) => route.setId === setId),
          flots.filter((flot) => flot.setId === setId),
          phaseLines.filter((line) => line.setId === setId),
        ),
        name: names[uuid] ?? "",
      });
    });
    return map;
  }, [open, names, sketchedRoutes, flots, phaseLines, setIdOf]);

  const forget = (uuid) => {
    setOpen((list) => list.filter((u) => u !== uuid));
    setNames(({ [uuid]: _gone, ...rest }) => rest); // eslint-disable-line no-unused-vars
  };

  const currentShape = useCallback(
    (item) => routeSetData(routesFromItem(item, setIdOf(item.uuid)), flotsFromItem(item), phaseLinesFromItem(item)),
    [setIdOf],
  );
  // A set's FLOTs and phase lines, as its item has them (none: the set has gone from here).
  const setLinesOf = useCallback(
    (setId, item = null) => {
      setFlotsOf?.(setId, item ? flotsFromItem(item) : []);
      setPhaseLinesOf?.(setId, item ? phaseLinesFromItem(item) : []);
    },
    [setFlotsOf, setPhaseLinesOf],
  );
  const applyTheirs = useCallback(
    (uuid, item, { ops, dropHistory } = {}) => {
      const setId = setIdOf(uuid);
      replaceRouteSet(setId, item.data?.routes ?? [], {
        dropHistory,
        // A version is the set's routes; a route someone else added comes in as the pack has it.
        rebase: ops?.length
          ? (routes) => applyOpsTo({ routes }, ops).routes.map((route) => (route.setId ? route : restoreSketchRoute(route, setId)))
          : undefined,
      });
      setLinesOf(setId, item);
      setNames((n) => ({ ...n, [uuid]: item.name }));
    },
    [replaceRouteSet, setLinesOf, setIdOf],
  );
  const removeLocal = useCallback(
    (uuid) => {
      removeRouteSet(setIdOf(uuid));
      setLinesOf(setIdOf(uuid));
      forget(uuid);
    },
    [removeRouteSet, setLinesOf, setIdOf],
  );

  const sync = usePackItemSync({
    kind: "route",
    items,
    local,
    edit,
    readOnly,
    actor,
    currentShape,
    shared: sharedRouteData,
    applyTheirs,
    removeLocal,
    describe: describeRouteChange,
    onGone,
    onRefused,
    delayMs,
  });

  /** Puts a route set's routes on the map and in the route tools. */
  const openItem = useCallback(
    (uuid) => {
      const item = sync.items.get(uuid);
      if (!item || open.includes(uuid)) return Boolean(item);
      loadSketchRoutes(item.data?.routes ?? [], { setId: setIdOf(uuid) });
      setLinesOf(setIdOf(uuid), item);
      setNames((n) => ({ ...n, [uuid]: item.name }));
      setOpen((list) => [...list, uuid]);
      return true;
    },
    [sync.items, open, loadSketchRoutes, setLinesOf, setIdOf],
  );

  /** Takes a route set off the map (it stays in the pack). A change still waiting is sent first. */
  const closeItem = useCallback(
    (uuid) => {
      if (!open.includes(uuid)) return;
      removeRouteSet(setIdOf(uuid));
      setLinesOf(setIdOf(uuid));
      forget(uuid);
    },
    [open, removeRouteSet, setLinesOf, setIdOf],
  );

  /**
   * A new, empty route set in the pack, opened here. Returns its uuid, or null if refused. `measures`: it is made for the
   * pack's control measures (FLOTs, phase lines), which are a route set's item with no routes, and the history says so.
   */
  const createItem = useCallback(
    (name, { measures = false } = {}) => {
      const uuid = packItemId("route", newId());
      const op = newItemOp({ kind: "route", item: uuid, name, count: sync.items.size, data: { version: 1, routes: [] }, actor });
      if (measures) op.summary = measuresCreateSummary(actor, op.name);
      const refused = edit([op]);
      if (refused) {
        onRefused?.(refused, null);
        return null;
      }
      setNames((n) => ({ ...n, [uuid]: op.name }));
      setOpen((list) => [...list, uuid]);
      return uuid;
    },
    [sync.items, edit, actor, onRefused, newId],
  );

  const renameSet = useCallback((uuid, name) => setNames((n) => ({ ...n, [uuid]: name })), []);

  /** Whether a set holds nothing: as it is here when it is open, else as the pack has it. */
  const isEmpty = useCallback(
    (uuid) => {
      if (local.has(uuid)) return holdsNothing(local.get(uuid).doc);
      const item = sync.items.get(uuid);
      return Boolean(item) && holdsNothing(currentShape(item));
    },
    [local, sync.items, currentShape],
  );

  /**
   * Takes a set with nothing in it out of the pack, after whatever was still waiting to go (the route just moved out of it), and
   * off the map here. Returns whether it went (a pack that will not take it says why through onRefused).
   */
  const removeEmpty = useCallback(
    (uuid) => {
      if (readOnly || !isEmpty(uuid)) return false;
      sync.flush();
      const refused = edit([emptySetOp({ uuid, name: sync.items.get(uuid)?.name ?? names[uuid] ?? "", actor })]);
      if (refused) {
        onRefused?.(refused, uuid);
        return false;
      }
      closeItem(uuid);
      return true;
    },
    [readOnly, isEmpty, sync, edit, names, actor, onRefused, closeItem],
  );

  /**
   * Moves a route from a set of the pack open here to another of its sets (moveSketchRoute: one step, which undo takes back in
   * both). Answers `{ emptied }`: the set it left had nothing else in it, so it leaves the pack once the move has gone; null if the
   * set it is in is not open here.
   */
  const moveRoute = useCallback(
    (routeId, fromUuid, toUuid) => {
      const from = local.get(fromUuid)?.doc;
      // The set it goes to may have been made a moment ago (createItem), before it is open here.
      if (!from || !toUuid || fromUuid === toUuid) return null;
      moveSketchRoute(routeId, setIdOf(toUuid), setIdOf(fromUuid));
      const emptied = holdsNothing({ ...from, routes: (from.routes ?? []).filter((route) => route.id !== routeId) });
      if (emptied) setEmptying((list) => [...list, fromUuid]);
      return { emptied };
    },
    [local, moveSketchRoute, setIdOf],
  );

  // Once the move is in the sets here (usePackItemSync has seen it and holds both halves to send), the set it emptied goes.
  useEffect(() => {
    if (emptying.length === 0) return;
    setEmptying([]);
    emptying.forEach((uuid) => {
      if (local.has(uuid)) removeEmpty(uuid);
    });
  }, [emptying, local, removeEmpty]);

  return { openItem, closeItem, createItem, renameSet, setIdOf, open, moveRoute, isEmpty, removeEmpty, flush: sync.flush };
};
