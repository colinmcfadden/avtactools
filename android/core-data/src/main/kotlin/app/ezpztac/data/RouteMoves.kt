package app.ezpztac.data

import app.ezpztac.missionpacks.PackRef
import app.ezpztac.missionpacks.PackRoutes
import app.ezpztac.missionpacks.PackState
import app.ezpztac.missionpacks.PackStatus
import app.ezpztac.model.RouteSet
import app.ezpztac.planning.SetLines
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import javax.inject.Inject
import javax.inject.Singleton

/** Where a route goes ([RouteMoves.move]). */
sealed interface MoveTo {
    /** Into set [id]: one of the person's own open now, or another of the open pack's route sets (its local id). */
    data class Into(val id: String) : MoveTo

    /** Into a set made now, called [name]: in the open pack while one is open, else the person's own. */
    data class New(val name: String) : MoveTo
}

/** What became of a move ([RouteMoves.move]). */
sealed interface MoveOutcome {
    /**
     * [routeName] left [fromName] for [toName] (set [to]), where it is [routeId]: its own id, or another where that set held a route of its id already. [left]: the
     * set it left had nothing else in it, and left the pack. [opened]: that set had nothing else in it, so [to] is the set on the map now, with the route held.
     */
    data class Moved(
        val routeName: String,
        val fromName: String,
        val to: String,
        val toName: String,
        val routeId: String,
        val left: Boolean = false,
        val opened: Boolean = false,
    ) : MoveOutcome {
        /** The toast's words (the web's `moveRouteToSet`): `Moved ROUTE 2 to SERIAL 2.`, and why the set it left is gone when it is. */
        val words: String get() = "Moved $routeName to $toName." + if (left) " $fromName had nothing else in it, so it left the pack." else ""
    }

    /** Not moved: nothing changed, for [why]; null when the pack has said it ([app.ezpztac.missionpacks.PackNotice.Refused]). */
    data class Refused(val why: String?) : MoveOutcome
}

/**
 * A route of the open set filed under another set (the web's *Move to another set…*, the owner's request of 2026-11-14): one of the person's own sets open now, or
 * another of the open pack's route sets, or a set made for it, named there. The route goes whole, as it is (its points, its plan, its colour, whether this person
 * hides it); a set that holds a route of its id already takes it under another (`r-1-2`), so a set never holds one id twice (the web's `move`'s `renamed`).
 *
 * It goes into the other set first, through the route session ([DocumentSession.update]: a record of the Library written, or the pack sent the change with the
 * history's sentence, *added the route ROUTE 2 to SERIAL 2*), and is taken out of the open set only once it is there, so a move the pack would not take leaves it
 * where it was, never in neither. Taken out for good ([DocumentSession.updateForGood]): **not like the web**, whose move is one step in both sets' histories, an undo
 * here never brings it back (it would then be in both); it is moved back as it was moved. The other set is not open here, so no undo of its could take its half.
 *
 * In a pack, a set its last route leaves with nothing in it (no route, FLOT or phase line) leaves the pack for everyone ([OpenPack.closeHere]: *removed the empty route
 * set*), as the web's `usePackRoutes.moveRoute` takes it out, the owner's call of 2026-12-06. Outside one it stays open, empty, as the web keeps it. Either way the set the
 * route went to is opened, the route held, so it is still in front of the person; while the set it left still holds something, that set stays on the map, so moving
 * several routes out of it one after another needs no opening it again.
 */
@Singleton
class RouteMoves @Inject constructor(
    private val session: RouteSession,
    private val repository: RouteRepository,
    private val openSets: OpenRouteSets,
    private val pack: OpenPack,
    private val selection: RouteSelection,
) {
    /** Moves [routeId] of the open set to [to]. Call it from the thread that edits, as [DocumentSession.update] asks. */
    suspend fun move(routeId: String, to: MoveTo): MoveOutcome {
        val from = session.active.value ?: return MoveOutcome.Refused(NOTHING_OPEN)
        val route = from.route(routeId) ?: return MoveOutcome.Refused(ROUTE_GONE)
        if (from.mission != null) return MoveOutcome.Refused(MISSION_ROUTES)
        val ref = PackRef.parse(from.id)
        if (ref != null) {
            val state = pack.state.value?.takeIf { it.uuid == ref.pack } ?: return MoveOutcome.Refused(PACK_LEFT)
            pack.lockNow()?.reasonFor(from.id)?.let { return MoveOutcome.Refused(it) }
            notReady(state)?.let { return MoveOutcome.Refused(it) }
        }
        val made = to is MoveTo.New
        val into = when (to) {
            is MoveTo.New -> {
                val name = to.name.trim()
                if (name.isEmpty()) return MoveOutcome.Refused(NAME_IT)
                if (ref != null) pack.makeRouteSet(name) ?: return MoveOutcome.Refused(null)
                else repository.create(name).id.also(openSets::add)
            }
            is MoveTo.Into -> {
                if (to.id == from.id) return MoveOutcome.Refused(SAME_SET)
                if (ref != null) {
                    val toRef = PackRef.parse(to.id)?.takeIf { it.pack == ref.pack } ?: return MoveOutcome.Refused(SET_GONE)
                    val item = pack.state.value?.item(toRef.item) ?: return MoveOutcome.Refused(SET_GONE)
                    if (item.kind != "route" || SetLines.isMeasures(item.data, item.name == SetLines.MEASURES_NAME)) return MoveOutcome.Refused(NOT_ROUTES)
                } else {
                    if (PackRef.parse(to.id) != null) return MoveOutcome.Refused(SET_GONE)
                    if (repository.isMission(to.id)) return MoveOutcome.Refused(INTO_MISSION)
                }
                to.id
            }
        }

        // Into the other set first.
        var placed: String? = null
        var toName = ""
        val there = session.update(into) { set ->
            toName = set.name
            if (SetLines.isMeasures(set)) {
                set
            } else {
                val id = freeId(route.id, idsOf(set))
                placed = id
                set.plus(route.copy(id = id))
            }
        }
        val routeIdThere = placed
        if (!there || routeIdThere == null) {
            if (made) takeBack(into)
            return MoveOutcome.Refused(if (!there) SET_GONE else NOT_ROUTES)
        }
        if (!landed(into, routeIdThere)) {
            if (made) takeBack(into)
            return MoveOutcome.Refused(NOT_TAKEN)
        }

        // Then out of this one, for good.
        if (selection.held.value?.routeId == routeId) selection.clear()
        session.updateForGood(from.id) { it.withoutFirst(routeId) }
        try {
            session.flush()                                                     // both halves go together; one that fails stays owed, and is tried again
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }

        val left = session.document(from.id)
        if (left == null || !holdsNothing(left)) return MoveOutcome.Moved(route.name, from.name, into, toName, routeIdThere)
        val leftPack = ref != null && pack.closeHere(ref.item)
        val opened = open(into)
        if (opened) selection.select(routeIdThere)
        return MoveOutcome.Moved(route.name, from.name, into, toName, routeIdThere, left = leftPack, opened = opened)
    }

    // Opens set [id] on the map: the pack's item in its editor, or one of the person's own, which joins the sets open now.
    private suspend fun open(id: String): Boolean {
        val ref = PackRef.parse(id)
        if (ref != null) return pack.openItem(ref.item)
        return session.open(id).also { if (it) openSets.add(id) }
    }

    // Whether set [into] holds [routeId] now: the Library's record as written, or the pack's item as the device has it (a change the pack refused, or held back, is not).
    private suspend fun landed(into: String, routeId: String): Boolean {
        val ref = PackRef.parse(into) ?: return repository.read(into)?.route(routeId) != null
        val routes = ((pack.state.value?.item(ref.item)?.data as? JsonObject)?.get("routes") as? JsonArray).orEmpty()
        return routes.any { idOf(it) == routeId }
    }

    // A set made for a route that could not be put in it goes again: nobody asked for an empty one.
    private suspend fun takeBack(into: String) {
        try {
            val ref = PackRef.parse(into)
            if (ref != null) pack.removeItem(ref.item) else {
                openSets.remove(into)
                repository.delete(into)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }
    }

    companion object {
        const val NOTHING_OPEN = "Open the set the route is in first."
        const val ROUTE_GONE = "That route is no longer in the set."
        const val MISSION_ROUTES = "An AMPS mission's routes are part of its file: they can't be moved to another set."
        const val INTO_MISSION = "Routes can't be moved into an AMPS mission: its routes are part of its file."
        const val SAME_SET = "It is in that set already."
        const val SET_GONE = "That set is no longer here."
        const val NOT_ROUTES = "Control measures take no routes. Choose a route set."
        const val NAME_IT = "Give the new set a name."
        const val NOT_TAKEN = "The route could not be put in that set, so it stays where it is."
        const val PACK_LEFT = "That pack is no longer open."
        const val PACK_OPENING = "The pack is still opening. Try again in a moment."
        const val PACK_PAUSED = "Sending to the pack is paused for now. Try again once it is back."
        const val PACK_GONE = "The pack is no longer available."

        // Why nothing can be moved in [state] yet: a route moved now would wait in one set while the other had it.
        private fun notReady(state: PackState): String? = when {
            state.session == null -> PACK_OPENING
            state.status == PackStatus.PAUSED -> PACK_PAUSED
            state.status == PackStatus.GONE -> PACK_GONE
            else -> null
        }

        /** [id], or the first of `id-2`, `id-3`… not in [taken]. */
        internal fun freeId(id: String, taken: Set<String>): String {
            if (id !in taken) return id
            var n = 2
            while ("$id-$n" in taken) n++
            return "$id-$n"
        }

        // Every route id [set] holds, the routes this version cannot read included.
        private fun idsOf(set: RouteSet): Set<String> = (set.routes.map { it.id } + set.unreadable.mapNotNull(::idOf)).toSet()

        private fun idOf(route: Any?): String? = ((route as? JsonObject)?.get("id") as? JsonPrimitive)?.contentOrNull

        // Whether [set] holds nothing: no route (one the types cannot read counts), FLOT or phase line.
        private fun holdsNothing(set: RouteSet): Boolean = set.routes.isEmpty() && set.unreadable.isEmpty() && PackRoutes.holdsNothing(set.extras)

        // [set] without the first route of [routeId]: where a set holds two of one id (copies made before the server renamed them), the other stays.
        private fun RouteSet.withoutFirst(routeId: String): RouteSet {
            val at = routes.indexOfFirst { it.id == routeId }
            return if (at < 0) this else copy(routes = routes.filterIndexed { i, _ -> i != at })
        }
    }
}
