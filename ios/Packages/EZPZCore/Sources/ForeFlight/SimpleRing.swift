import CoreModel

/// Whether a ring is simple: the web's `simpleRing.js`, the port of backend/mask_rings.py's `is_simple`, held to
/// contracts/fixtures/foreflight/rings.json. ForeFlight hangs on a polygon whose ring crosses or touches itself, so no ring is written
/// that is not simple.
public enum SimpleRing {
    private struct P: Hashable {
        let x: Double
        let y: Double
    }

    private static func sign(_ v: Double) -> Int { v > 0 ? 1 : v < 0 ? -1 : 0 }
    private static func orient(_ p: P, _ q: P, _ r: P) -> Int { sign((q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)) }
    private static func within(_ p: P, _ q: P, _ r: P) -> Bool {
        min(p.x, q.x) <= r.x && r.x <= max(p.x, q.x) && min(p.y, q.y) <= r.y && r.y <= max(p.y, q.y)
    }

    private static func area2(_ ring: [P]) -> Double {
        var sum = 0.0
        for i in ring.indices {
            let (a, b) = (ring[i], ring[(i + 1) % ring.count])
            sum += a.x * b.y - b.x * a.y
        }
        return sum
    }

    /// True when no point repeats and no edge meets another but its neighbours. `ring` is open, of `(x, y)`.
    public static func isSimple(_ points: [(x: Double, y: Double)]) -> Bool {
        // -0 and 0 are one point, as JavaScript's text and Python's tuples have them.
        let ring = points.map { P(x: $0.x + 0, y: $0.y + 0) }
        let n = ring.count
        if n < 3 { return false }
        if Set(ring).count != n { return false }
        if n == 3 { return area2(ring) != 0 }
        for i in 0..<n {
            let (p1, q1) = (ring[i], ring[(i + 1) % n])
            for j in 0..<n {
                let gap = ((j - i) % n + n) % n
                if gap <= 1 || gap >= n - 1 { continue }
                let (p2, q2) = (ring[j], ring[(j + 1) % n])
                let o1 = orient(p1, q1, p2)
                let o2 = orient(p1, q1, q2)
                let o3 = orient(p2, q2, p1)
                let o4 = orient(p2, q2, q1)
                if (o1 * o2 < 0 && o3 * o4 < 0) || (o1 == 0 && within(p1, q1, p2)) || (o2 == 0 && within(p1, q1, q2))
                    || (o3 == 0 && within(p2, q2, p1)) || (o4 == 0 && within(p2, q2, q1))
                {
                    return false
                }
            }
        }
        return true
    }

    /// A ring of places, asked as the server asks a ring of pixels (`x` the longitude).
    public static func isSimple(_ places: [LatLon]) -> Bool { isSimple(places.map { (x: $0.lon, y: $0.lat) }) }
}
