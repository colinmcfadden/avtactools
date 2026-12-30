/*
 * Whether a ring is simple: the port of backend/mask_rings.py's `is_simple`, which the server's threat KMZ keeps every ring to.
 * ForeFlight hangs on a polygon whose ring crosses or touches itself (seen 2026-10-28), so no ring is written that is not simple.
 * Held to contracts/fixtures/foreflight/rings.json (and the server's own check to the same cases).
 */

const sign = (v) => (v > 0 ? 1 : v < 0 ? -1 : 0);

const orient = (p, q, r) => sign((q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x));

// r lies within the box of segment pq (asked only where the three are in line).
const within = (p, q, r) =>
  Math.min(p.x, q.x) <= r.x && r.x <= Math.max(p.x, q.x) && Math.min(p.y, q.y) <= r.y && r.y <= Math.max(p.y, q.y);

const area2 = (ring) => {
  let sum = 0;
  for (let i = 0; i < ring.length; i += 1) {
    const a = ring[i];
    const b = ring[(i + 1) % ring.length];
    sum += a.x * b.y - b.x * a.y;
  }
  return sum;
};

/**
 * True when no point repeats and no edge meets another but its neighbours. `ring` is open (its first point is not repeated at the
 * end), of `{x, y}`; a ring of places is asked as `{x: lon, y: lat}`.
 */
export const isSimple = (ring) => {
  const n = ring.length;
  if (n < 3) return false;
  const seen = new Set(ring.map((p) => `${p.x},${p.y}`));
  if (seen.size !== n) return false;
  if (n === 3) return area2(ring) !== 0;
  for (let i = 0; i < n; i += 1) {
    const p1 = ring[i];
    const q1 = ring[(i + 1) % n];
    for (let j = 0; j < n; j += 1) {
      const gap = (((j - i) % n) + n) % n;
      if (gap <= 1 || gap >= n - 1) continue;
      const p2 = ring[j];
      const q2 = ring[(j + 1) % n];
      const o1 = orient(p1, q1, p2);
      const o2 = orient(p1, q1, q2);
      const o3 = orient(p2, q2, p1);
      const o4 = orient(p2, q2, q1);
      if (
        (o1 * o2 < 0 && o3 * o4 < 0) ||
        (o1 === 0 && within(p1, q1, p2)) ||
        (o2 === 0 && within(p1, q1, q2)) ||
        (o3 === 0 && within(p2, q2, p1)) ||
        (o4 === 0 && within(p2, q2, q1))
      ) {
        return false;
      }
    }
  }
  return true;
};

/** A ring of places, `[{lat, lon}]` open, asked as the server asks a ring of pixels. */
export const isSimpleRing = (places) => isSimple(places.map((p) => ({ x: p.lon, y: p.lat })));
