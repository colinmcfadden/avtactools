/*
 * The mission a content pack is made of (contentPack.js's shape), from what is open: in a mission pack everything in it, else the
 * LZ/PZs, route sets and local points of this session, as the brief's plan is taken (feature/brief/briefPlan.js).
 */

const list = (v) => (Array.isArray(v) ? v : []);

/** Each airframe's rotor diameter in metres, by slug. */
export const rotorsOf = (profiles) =>
  Object.fromEntries(list(profiles).filter((p) => p?.slug && Number(p.rotor_diameter_m) > 0).map((p) => [p.slug, Number(p.rotor_diameter_m)]));

/** From a mission pack's live items. */
export const missionFromPack = (name, items, profiles) => {
  const live = list(items).filter((item) => !item.deleted && item.data);
  return {
    name: name ?? "",
    lzs: live.filter((item) => item.kind === "lz").map((item) => ({ ...item.data, name: item.data.name || item.name })),
    rotors: rotorsOf(profiles),
    routeSets: live.filter((item) => item.kind === "route").map((item) => ({ ...item.data, name: item.name })),
    pointSets: live.filter((item) => item.kind === "pointset").map((item) => ({ name: item.name, points: Array.isArray(item.data) ? item.data : list(item.data.points) })),
    grid: null,
  };
};

/** From this session: the LZ/PZs open, the route sets (control measures included) and the local points shown. */
export const missionFromSession = (name, diagrams, routeSets, pointSets, profiles) => ({
  name: name ?? "",
  lzs: list(diagrams),
  rotors: rotorsOf(profiles),
  routeSets: list(routeSets).map((set) => ({ name: set.fileName || set.name || "", routes: list(set.routes), flots: list(set.flots), phaseLines: list(set.phaseLines) })),
  pointSets: list(pointSets).map((set) => ({ name: set.name || "", points: list(set.points) })),
  grid: null,
});
