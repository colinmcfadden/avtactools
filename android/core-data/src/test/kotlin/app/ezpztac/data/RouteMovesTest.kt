package app.ezpztac.data

import app.ezpztac.model.RoutePlan
import app.ezpztac.model.RoutePoint
import app.ezpztac.model.RouteSet
import app.ezpztac.model.SketchRoute
import app.ezpztac.sync.Device
import app.ezpztac.sync.FakeServer
import app.ezpztac.sync.InMemorySyncStore
import app.ezpztac.sync.RecordingScheduler
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A route of the open set moved to another of the person's own sets (the web's *Move to another set…*): it goes whole, the set it left stays on the map while it holds
 * anything, a set that holds its id takes it under another, a new set is made for it, and an undo never brings it back. A pack's are [PackRouteMovesTest]'s.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class RouteMovesTest {
    private class Rig(scope: TestScope) {
        val device = Device("A", FakeServer())
        val repository = RouteRepository(device.repository, device.store as InMemorySyncStore, RecordingScheduler())
        val session = RouteSession(repository, scope.backgroundScope)
        val openSets = OpenRouteSets(InMemoryOpenRouteSetStore())
        val selection = RouteSelection()
        val moves = RouteMoves(session, repository, openSets, OpenPack.None, selection)

        suspend fun saved(uuid: String): RouteSet = repository.open(uuid)!!

        suspend fun ids(uuid: String): List<String> = saved(uuid).routes.map { it.id }

        suspend fun opened(set: RouteSet) {
            assertTrue(session.open(set.id))
            openSets.add(set.id)
        }
    }

    private fun route(id: String, name: String, color: String = "#FF453A", at: Double = 34.7) = SketchRoute(
        id = id, name = name, color = color,
        points = listOf(
            RoutePoint(id = "$id-1", lat = at, lon = -84.1, kind = RoutePoint.KIND_AMPS, ptType = "turn", name = ".SP"),
            RoutePoint(id = "$id-2", lat = at + 0.1, lon = -84.0, kind = RoutePoint.KIND_AMPS, ptType = "target", name = ".TGT"),
        ),
        plan = RoutePlan(),
    )

    private val one = route("r-1", "ROUTE 1")
    private val two = route("r-2", "ROUTE 2", "#0A84FF", at = 34.9)
    private val three = route("r-3", "ROUTE 3", "#30D158", at = 35.1)

    @Test
    fun `a route goes whole into another of the person's sets, and the set it left stays on the map`() = runTest {
        val r = Rig(this)
        val serial1 = r.repository.create("SERIAL 1", listOf(one, two))
        val serial2 = r.repository.create("SERIAL 2", listOf(three))
        r.opened(serial1)
        r.selection.select("r-1", "r-1-2")

        val moved = r.moves.move("r-1", MoveTo.Into(serial2.id)) as MoveOutcome.Moved

        assertEquals("Moved ROUTE 1 to SERIAL 2.", moved.words)
        assertEquals(listOf("r-2"), r.ids(serial1.id))
        assertEquals(listOf("r-3", "r-1"), r.ids(serial2.id))
        assertEquals("points, plan and colour, as they were", one, r.saved(serial2.id).route("r-1"))
        assertEquals("the set it left is still the one on the map", serial1.id, r.session.active.value!!.id)
        assertEquals(listOf("r-2"), r.session.active.value!!.routes.map { it.id })
        assertNull("the route held went with it", r.selection.held.value)
    }

    @Test
    fun `an undo never brings a moved route back, and spends nothing on a step the move left empty`() = runTest {
        val r = Rig(this)
        val serial1 = r.repository.create("SERIAL 1", listOf(one, two))
        val serial2 = r.repository.create("SERIAL 2", listOf(three))
        r.opened(serial1)
        r.session.edit("Rename route") { set -> set.mapRoute("r-2") { it.copy(name = "MOON") } }
        r.session.edit("Rename route") { set -> set.mapRoute("r-1") { it.copy(name = "COMIT") } }
        assertEquals(2, r.session.undoDepth.value)

        r.moves.move("r-1", MoveTo.Into(serial2.id))

        assertEquals("the moved route's own step is gone", 1, r.session.undoDepth.value)
        assertEquals("Rename route", r.session.undo())
        assertEquals("ROUTE 2", r.session.active.value!!.route("r-2")!!.name)
        assertNull("not back in the set it left", r.session.active.value!!.route("r-1"))
        assertEquals("it went as it was when moved", "COMIT", r.saved(serial2.id).route("r-1")!!.name)
    }

    @Test
    fun `a set that holds the route's id already takes it under another`() = runTest {
        val r = Rig(this)
        val serial1 = r.repository.create("SERIAL 1", listOf(one, two))
        val serial2 = r.repository.create("SERIAL 2", listOf(one.copy(name = "THEIRS"), route("r-1-2", "ALSO")))
        r.opened(serial1)

        val moved = r.moves.move("r-1", MoveTo.Into(serial2.id)) as MoveOutcome.Moved

        assertEquals("r-1-3", moved.routeId)
        assertEquals(listOf("r-1", "r-1-2", "r-1-3"), r.ids(serial2.id))
        assertEquals("THEIRS", r.saved(serial2.id).route("r-1")!!.name)
        assertEquals("ROUTE 1", r.saved(serial2.id).route("r-1-3")!!.name)
    }

    @Test
    fun `a new set is made for it, among the sets open now, and the set it left stays`() = runTest {
        val r = Rig(this)
        val serial1 = r.repository.create("SERIAL 1", listOf(one, two))
        r.opened(serial1)

        val moved = r.moves.move("r-1", MoveTo.New("EXFIL")) as MoveOutcome.Moved

        assertEquals("Moved ROUTE 1 to EXFIL.", moved.words)
        assertEquals("EXFIL", r.saved(moved.to).name)
        assertEquals(listOf("r-1"), r.ids(moved.to))
        assertTrue(moved.to in r.openSets.ids.value)
        assertEquals(serial1.id, r.session.active.value!!.id)
        assertEquals(listOf("r-2"), r.ids(serial1.id))
    }

    @Test
    fun `the last route out opens the set it went to, held, and the empty set stays open beside it`() = runTest {
        val r = Rig(this)
        val serial1 = r.repository.create("SERIAL 1", listOf(one))
        val serial2 = r.repository.create("SERIAL 2", listOf(three))
        r.opened(serial2)
        r.opened(serial1)

        val moved = r.moves.move("r-1", MoveTo.Into(serial2.id)) as MoveOutcome.Moved

        assertTrue(moved.opened)
        assertEquals("no pack to leave", "Moved ROUTE 1 to SERIAL 2.", moved.words)
        assertEquals(serial2.id, r.session.active.value!!.id)
        assertEquals(RouteHeld("r-1"), r.selection.held.value)
        assertEquals("kept, empty, as the web keeps it", emptyList<String>(), r.ids(serial1.id))
        assertTrue(serial1.id in r.openSets.ids.value)
    }

    @Test
    fun `what cannot take a route refuses it, and nothing moves`() = runTest {
        val r = Rig(this)
        val serial1 = r.repository.create("SERIAL 1", listOf(one, two))
        val mission = r.repository.createMission(RouteSet(id = "m-1", name = "GOAT", routes = listOf(three)), "GOAT.msnx", byteArrayOf(1, 2, 3))
        val lines = Json.parseToJsonElement("""{"version": 1, "flots": [{"id": "f-1", "points": [{"lat": 34.5, "lon": -84.1}, {"lat": 34.5, "lon": -84.0}]}]}""").jsonObject
        val measures = r.repository.create("CONTROL MEASURES", emptyList(), extras = lines)
        r.opened(serial1)

        assertEquals(MoveOutcome.Refused(RouteMoves.INTO_MISSION), r.moves.move("r-1", MoveTo.Into(mission.id)))
        assertEquals(MoveOutcome.Refused(RouteMoves.NOT_ROUTES), r.moves.move("r-1", MoveTo.Into(measures.id)))
        assertEquals(MoveOutcome.Refused(RouteMoves.SAME_SET), r.moves.move("r-1", MoveTo.Into(serial1.id)))
        assertEquals(MoveOutcome.Refused(RouteMoves.SET_GONE), r.moves.move("r-1", MoveTo.Into("not-a-set")))
        assertEquals(MoveOutcome.Refused(RouteMoves.NAME_IT), r.moves.move("r-1", MoveTo.New("  ")))
        assertEquals(MoveOutcome.Refused(RouteMoves.ROUTE_GONE), r.moves.move("r-9", MoveTo.New("EXFIL")))

        assertEquals(listOf("r-1", "r-2"), r.ids(serial1.id))
        assertEquals(listOf("r-1", "r-2"), r.session.active.value!!.routes.map { it.id })
        assertEquals("the control measures took nothing", emptyList<String>(), r.ids(measures.id))
        assertEquals(0, r.session.undoDepth.value)
    }
}
