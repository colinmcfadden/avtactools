/*
 * The fixed sentences a client sends for a mission pack's history, and how a new item and a kept
 * version of one are named. Pure and without imports, so contracts/fixtures/packs/describe.json and
 * shared.json can hold the native apps to them (frontend/src/contracts/packSharedFixtures.test.js).
 * packActions.js re-exports what was there first.
 */

// A document's item and a map layer's are made by the server, from the file it checked (docs/DOCUMENTS.md §7, docs/MAP_LAYERS.md
// §6.5): the client still names it, so an upload asked again after a lost answer is the same item.
const PREFIX = { lz: "lz", route: "rt", pointset: "ps", threatset: "ts", document: "doc", maplayer: "layer" };
const KIND_WORDS = { lz: "LZ/PZ", route: "route set", pointset: "point set", threatset: "threat set", document: "document", maplayer: "map layer" };

/** Who a person is in the history: their name, else their sign-in address, else "Someone". */
export const actorName = (user) => user?.name || user?.email || "Someone";

/** A new item's uuid in a pack: its kind's prefix (lz-, rt-, ps-, ts-, doc-) and an id chosen by the client. */
export const packItemId = (kind, id) => `${PREFIX[kind]}-${id}`;

const DEFAULT_NAMES = {
  lz: (count) => `LZ/PZ ${count + 1}`,
  route: (count) => `ROUTES ${count + 1}`,
  pointset: () => "LOCAL POINTS",
  threatset: (count) => (count ? `THREATS ${count + 1}` : "THREATS"),
};

/**
 * What a new item is called: the name given, trimmed, or when that is blank its kind's default
 * (`count` is how many items of that kind the pack has: "LZ/PZ 3", "ROUTES 2", "LOCAL POINTS", "THREATS").
 */
export const newItemName = (kind, name, count) => (name ?? "").trim() || DEFAULT_NAMES[kind](count);

/** The history's sentence for an item made in the pack (a point set's says how many points it has, a threat set's how many threats). */
export const createSummary = (actor, kind, name, pointCount) => {
  const who = actor || "Someone";
  if (kind === "lz") return `${who} added the LZ/PZ "${name}".`;
  if (kind === "route") return `${who} added the route set "${name}".`;
  if (kind === "threatset") return `${who} added the threat set "${name}" (${pointCount.toLocaleString("en-US")} threat${pointCount === 1 ? "" : "s"}).`;
  return `${who} added the point set "${name}" (${pointCount.toLocaleString("en-US")} point${pointCount === 1 ? "" : "s"}).`;
};

/**
 * The history's sentence for the item a pack's control measures (FLOTs, phase lines) are kept in: a route set's item with
 * no routes, made by the web when the first line is drawn, so it is not called a route set.
 */
export const measuresCreateSummary = (actor, name) => `${actor || "Someone"} started the pack's control measures ("${name}").`;

/** The operation that makes a new item `item` (its uuid) of `kind`, named as newItemName says, with its sentence. */
export const newItemOp = ({ kind, item, name, count, data, actor }) => {
  const label = newItemName(kind, name, count);
  return {
    type: "item.create", item, kind, name: label, data,
    summary: createSummary(actor, kind, label, kind === "pointset" ? data.length : kind === "threatset" ? data.threats.length : undefined),
  };
};

/** The history's sentence for an item renamed from `from` to `to`. */
export const renameSummary = (actor, from, to) => `${actor || "Someone"} renamed "${from}" to "${to}".`;

/** The history's sentence for an item removed. */
export const deleteSummary = (actor, name) => `${actor || "Someone"} removed "${name}".`;

/** The history's sentence for a library record copied in; one with no name is called by its kind. */
export const copySummary = (actor, kind, recordName) =>
  `${actor || "Someone"} added "${recordName || KIND_WORDS[kind].toUpperCase()}" (a copy from their library).`;

/** The history's sentence for a Library route set's routes added into a route set the pack has (`setName`). */
export const routesIntoSummary = (actor, recordName, setName) =>
  `${actor || "Someone"} added the routes of "${recordName || "ROUTE SET"}" to "${setName}" (a copy from their library).`;

/** The history's sentence for those routes' FLOTs and phase lines, added to the pack's control measures (`setName`). */
export const linesIntoSummary = (actor, recordName, setName) =>
  `${actor || "Someone"} added the lines of "${recordName || "ROUTE SET"}" to "${setName}" (a copy from their library).`;

/** The history's sentence for an item updated from the original in the library of whoever copied it in. */
export const updateFromOriginalSummary = (actor, name) => `${actor || "Someone"} updated "${name}" from their library.`;

/**
 * The history's sentence for a route set taken out of the pack because nothing was left in it: its last route moved to another
 * set, or it was closed with nothing in it (the owner, 2026-12-06).
 */
export const emptySetSummary = (actor, name) => `${actor || "Someone"} removed the empty route set "${name}".`;

/** The operation that removes an item, with its sentence for the history. Pass it to useMissionPack's edit(). */
export const deleteItemOp = ({ uuid, name, actor }) => ({
  type: "item.delete",
  item: uuid,
  summary: deleteSummary(actor, name),
});

/** The name a kept version of an item is saved under: whose edits they were is clear from it. */
export const myEditsName = (name) => `${name} (my edits)`.slice(0, 100);

/** The operation that removes a route set left with nothing in it, with its sentence. */
export const emptySetOp = ({ uuid, name, actor }) => ({
  type: "item.delete",
  item: uuid,
  summary: emptySetSummary(actor, name),
});
