package app.ezpztac.planning

import app.ezpztac.model.AltitudeSetting
import app.ezpztac.model.RoutePoint
import app.ezpztac.model.SketchRoute
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor

/**
 * The guard on an MSL altitude planned below the ground (the owner's, 2026-12-06: a route point planned under its terrain gives AMPS trouble), the web's
 * `terrainClearance.js` function by function, held to `contracts/fixtures/routes/clearance.json`.
 *
 * Only a named point is checked, against the ground at that point (what AMPS reads a point's CmdAlt against), never the ground along the leg flown to it. An MSL
 * altitude below the ground there is raised to 100 ft above it, up to the next 10 ft (ground 1,234 ft: 1,340 ft MSL); one at the ground or above it, however little, is
 * left as it is, and an AGL altitude is never checked. A point that takes the route-wide altitude is given its own, so the route-wide altitude never changes. The ground is
 * the planner's ([RouteCalc]): a charted elevation before the ground fetched for the point; a point whose ground is not known is not below it ([needsGround] says when
 * it must be fetched first). When to check is the caller's.
 */
public object TerrainClearance {
    public const val CLEARANCE_FT: Double = 100.0
    public const val STEP_FT: Double = 10.0

    /** A named point planned below the ground: its id, its name as the route's plan shows it, what it was planned at, the ground there and what it is raised to. [route] names its route in words about several. */
    public data class Low(
        val id: String,
        val name: String,
        val altitudeFt: Double,
        val groundFt: Double,
        val raisedFt: Double,
        val route: String? = null,
    )

    /** The route with [raised] given their own altitudes, and what was raised; [route] is the same instance when nothing was. */
    public data class Raised(val route: SketchRoute, val raised: List<Low>)

    /** The MSL altitude a point over [groundFt] is raised to: 100 ft above it, up to the next 10 ft (never -0). */
    public fun raisedAltitudeFt(groundFt: Double): Double = ceil((groundFt + CLEARANCE_FT) / STEP_FT) * STEP_FT + 0.0

    /** The ground at a named point of [route], in feet, as the planner reads it; null when it is not known. */
    public fun groundAt(route: SketchRoute, point: RoutePoint): Double? =
        point.chartElevationFt?.takeIf { it.isFinite() } ?: point.id?.let { route.elevations[it] }?.takeIf { it.isFinite() }

    /** The name of the named point [pointId] of [route], as the route's plan shows it ("start point", "point 3" for one with none). */
    public fun pointName(route: SketchRoute, pointId: String): String {
        val named = RouteCalc.planPoints(route.points)
        val index = named.indexOfFirst { it.id == pointId }
        return if (index < 0) "the point" else nameOf(named[index], index)
    }

    /** The named points of [route] planned below the ground there, in flight order. With [ids], only those points are looked at. */
    public fun belowGround(route: SketchRoute, ids: Collection<String>? = null): List<Low> =
        RouteCalc.planPoints(route.points).mapIndexedNotNull { index, point ->
            val id = point.id ?: return@mapIndexedNotNull null
            if (ids != null && id !in ids) return@mapIndexedNotNull null
            val altitude = altitudeAt(route, id)
            if (!msl(altitude)) return@mapIndexedNotNull null
            val ground = groundAt(route, point) ?: return@mapIndexedNotNull null
            if (altitude.value >= ground) return@mapIndexedNotNull null
            Low(id, nameOf(point, index), altitude.value, ground, raisedAltitudeFt(ground))
        }

    /** Whether one of [ids] (null: every named point) is planned MSL where the ground is not known, so it cannot be checked until the ground is fetched. */
    public fun needsGround(route: SketchRoute, ids: Collection<String>? = null): Boolean =
        RouteCalc.planPoints(route.points).any { point ->
            val id = point.id ?: return@any false
            (ids == null || id in ids) && msl(altitudeAt(route, id)) && groundAt(route, point) == null
        }

    /** [route] with every point [belowGround] finds (of [ids], or all) given its own MSL altitude of [Low.raisedFt], its other values as they were. */
    public fun raise(route: SketchRoute, ids: Collection<String>? = null): Raised {
        val raised = belowGround(route, ids)
        if (raised.isEmpty()) return Raised(route, raised)
        val next = raised.fold(route) { r, p -> SketchOps.withOverride(r, p.id, OverridePatch(altitude = AltitudeSetting(p.raisedFt, AltitudeSetting.REF_MSL))) }
        return Raised(next, raised)
    }

    // The altitude in force at a point: its own, else the route's.
    private fun altitudeAt(route: SketchRoute, pointId: String): AltitudeSetting = route.plan.perPoint[pointId]?.altitude ?: route.plan.altitude

    private fun msl(altitude: AltitudeSetting): Boolean = altitude.ref == AltitudeSetting.REF_MSL && altitude.value.isFinite()

    // A point's name as the route's plan shows it.
    private fun nameOf(point: RoutePoint, index: Int): String = point.name?.takeIf { it.isNotEmpty() } ?: if (index == 0) "start point" else "point ${index + 1}"

    // -- Words. Feet are whole, with commas, never through the device's locale. An altitude is written rounded down and a ground rounded up, so an altitude a fraction
    // below the ground never reads as the same number of feet.

    private fun thousands(value: Long): String {
        val grouped = abs(value).toString().reversed().chunked(3).joinToString(",").reversed()
        return if (value < 0) "-$grouped" else grouped
    }

    private fun altitude(ft: Double): String = "${thousands(floor(ft).toLong())} ft"
    private fun ground(ft: Double): String = "${thousands(ceil(ft).toLong())} ft"
    private fun called(p: Low): String = if (p.route != null) "${p.route} ${p.name}" else p.name
    private fun sentence(text: String): String = text.replaceFirstChar { it.uppercase() }

    /** What is said when [raised] were raised. */
    public fun raisedWords(raised: List<Low>): String {
        if (raised.size == 1) {
            val p = raised.single()
            return sentence("${called(p)} was ${altitude(p.altitudeFt)} MSL, below the ground there (${ground(p.groundFt)}). Raised to ${altitude(p.raisedFt)} MSL.")
        }
        val each = raised.joinToString(", ") { p -> "${called(p)} to ${altitude(p.raisedFt)} MSL (ground ${ground(p.groundFt)})" }
        return "${raised.size} points were below the ground. Raised $each."
    }

    private fun listed(found: List<Low>): String = found.joinToString(", ") { p -> "${called(p)} at ${altitude(p.altitudeFt)} MSL (ground ${ground(p.groundFt)})" }

    /** What is said when a mission opens with [found] below the ground; [raiseLabel] names the action that raises them. */
    public fun openedBelowGroundWords(found: List<Low>): String =
        if (found.size == 1) {
            val p = found.single()
            sentence("${called(p)} is planned at ${altitude(p.altitudeFt)} MSL, below the ground there (${ground(p.groundFt)}).")
        } else {
            "${found.size} points are planned below the ground: ${listed(found)}."
        }

    /** The action that raises what [openedBelowGroundWords] names. */
    public fun raiseLabel(found: List<Low>): String = if (found.size == 1) "Raise it" else "Raise them"

    /** What is said when a mission is exported with [found] still below the ground. */
    public fun exportedBelowGroundWords(found: List<Low>): String =
        if (found.size == 1) {
            val p = found.single()
            "Exported with ${called(p)} below the ground: ${altitude(p.altitudeFt)} MSL, ground ${ground(p.groundFt)}."
        } else {
            "Exported with ${found.size} points below the ground: ${listed(found)}."
        }

    /** What is said when the ground under [name] could not be fetched, so its MSL altitude was not checked. */
    public fun uncheckedWords(name: String): String =
        sentence("$name's MSL altitude was not checked against the ground: the ground elevation there could not be fetched.")

    /** The named points below the ground of each of [routes], each named with its route when there are several. */
    public fun belowGroundOf(routes: List<SketchRoute>): List<Low> {
        val several = routes.size > 1
        return routes.flatMap { route -> belowGround(route).map { if (several) it.copy(route = route.name) else it } }
    }
}
