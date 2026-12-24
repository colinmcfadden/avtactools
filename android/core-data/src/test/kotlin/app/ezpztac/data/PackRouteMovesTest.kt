package app.ezpztac.data

import app.ezpztac.data.PackEditorRig.Companion.COLIN
import app.ezpztac.data.PackEditorRig.Companion.PACK
import app.ezpztac.data.PackEditorRig.Companion.STILL
import app.ezpztac.data.PackEditorRig.Companion.create
import app.ezpztac.data.PackEditorRig.Companion.json
import app.ezpztac.missionpacks.PackRef
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.Timeout
import java.util.concurrent.TimeUnit

/**
 * A route moved between a Mission Pack's route sets ([RouteMoves], the web's `usePackRoutes.moveRoute`), on two devices, Colin's (A) and Sam's (B), over one pack
 * server: it is taken out of one item and put into the other, each in the history's words; the set it leaves with nothing in it leaves the pack (the owner's call of
 * 2026-12-06); a set that holds its id takes it under another; a new set is made for it in the pack; an undo never brings it back; and nothing moves in a read-only pack.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class PackRouteMovesTest {
    @get:Rule
    val timeout: Timeout = Timeout.builder().withTimeout(60, TimeUnit.SECONDS).withLookingForStuckThread(true).build()

    private companion object {
        /** Longer than a poll (3 s), and the sends either side of it. */
        const val POLL = 4_000L

        const val SERIAL_1 = "rt-serial-1"
        const val SERIAL_2 = "rt-serial-2"

        fun point(id: String, lat: Double, lon: Double, name: String) =
            """{"id": "$id", "lat": $lat, "lon": $lon, "kind": "amps", "ptType": "turn", "name": "$name", "role": "waypoint"}"""

        fun route(id: String, name: String, color: String = "#FF453A", at: Double = 34.5) =
            """{"id": "$id", "name": "$name", "color": "$color", "points": [${point("$id-1", at, -84.1, ".SP")}, ${point("$id-2", at + 0.1, -84.2, ".RP")}]}"""

        fun set(vararg routes: String, lines: String = "") = json("""{"version": 1, ${lines}"routes": [${routes.joinToString()}]}""")

        val COMIT = route("r-comit", "COMIT")
        val MOON = route("r-moon", "MOON", "#0A84FF", at = 34.7)
        val local1 = PackRef.localId(PACK, SERIAL_1)
        val local2 = PackRef.localId(PACK, SERIAL_2)
    }

    private fun twoDevices(body: suspend TestScope.(a: PackEditorRig, b: PackEditorRig) -> Unit) = runTest {
        val b = PackEditorRig(this)
        val a = b.other(COLIN)
        try {
            body(a, b)
        } finally {
            a.close()
            b.close()
        }
    }

    private suspend fun started(a: PackEditorRig, b: PackEditorRig, vararg items: JsonObject) {
        b.pack(PACK, "OP DK", *items)
        a.start(); a.openPack()
        b.start(); b.openPack()
    }

    private val selections = mutableMapOf<PackEditorRig, RouteSelection>()

    private fun PackEditorRig.selection() = selections.getOrPut(this) { RouteSelection() }

    private fun PackEditorRig.moves() = RouteMoves(routes, routeRepository, OpenRouteSets(InMemoryOpenRouteSetStore()), workspace, selection())

    private fun PackEditorRig.routeIds(item: String): List<String>? =
        engine.open.value?.item(item)?.let { (it.data as JsonObject).getValue("routes").jsonArray.map { r -> r.jsonObject.getValue("id").jsonPrimitive.content } }

    private fun PackEditorRig.serverRouteIds(item: String): List<String> =
        serverData(item, PACK).getValue("routes").jsonArray.map { it.jsonObject.getValue("id").jsonPrimitive.content }

    private fun PackEditorRig.summaries(): List<String> = sent().flatten().mapNotNull { (it["summary"] as? JsonPrimitive)?.content }.distinct()

    @Test
    fun `a route moved to another of the pack's sets is taken out of one and put in the other, on both devices, in the history's words`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT, MOON)), create(SERIAL_2, "route", "SERIAL 2", set()))
        b.openItem(SERIAL_1)

        val moved = b.moves().move("r-comit", MoveTo.Into(local2)) as MoveOutcome.Moved
        b.advance(STILL)
        a.advance(POLL)

        assertEquals("Moved COMIT to SERIAL 2.", moved.words)
        assertEquals(listOf("r-moon"), b.serverRouteIds(SERIAL_1))
        assertEquals(listOf("r-comit"), b.serverRouteIds(SERIAL_2))
        assertEquals("Colin's device", listOf("r-moon"), a.routeIds(SERIAL_1))
        assertEquals("Colin's device", listOf("r-comit"), a.routeIds(SERIAL_2))
        assertEquals("the route went whole", "COMIT", b.serverData(SERIAL_2, PACK).getValue("routes").jsonArray.single().jsonObject.getValue("name").jsonPrimitive.content)
        assertEquals("Sam's map still shows the set it left", local1, b.routes.active.value?.id)
        assertEquals(
            listOf("Sam B. added the route COMIT to SERIAL 2.", "Sam B. removed the route COMIT from SERIAL 1."),
            b.summaries(),
        )
    }

    @Test
    fun `the last route out takes the set out of the pack for everyone, and opens the one it went to`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT)), create(SERIAL_2, "route", "SERIAL 2", set(MOON)))
        b.openItem(SERIAL_1)

        val moved = b.moves().move("r-comit", MoveTo.Into(local2)) as MoveOutcome.Moved
        b.advance(STILL)
        a.advance(POLL)

        assertTrue(moved.left)
        assertEquals("Moved COMIT to SERIAL 2. SERIAL 1 had nothing else in it, so it left the pack.", moved.words)
        assertNull("gone from the server", b.server.data(PACK, SERIAL_1))
        assertNull("gone from Colin's device", a.engine.open.value?.item(SERIAL_1))
        assertEquals(listOf("r-moon", "r-comit"), a.routeIds(SERIAL_2))
        assertEquals("Sam's map shows where it went", local2, b.routes.active.value?.id)
        assertEquals(RouteHeld("r-comit"), b.selection().held.value)
        val last = b.sent().flatten().last()
        assertEquals("item.delete", last.getValue("type").jsonPrimitive.content)
        assertEquals("Sam B. removed the empty route set \"SERIAL 1\".", last.getValue("summary").jsonPrimitive.content)
    }

    @Test
    fun `a set its last route leaves with lines in it stays, and stays on the map`() = twoDevices { a, b ->
        val flot = """"flots": [{"id": "flot-1", "points": [{"lat": 34.5, "lon": -84.1}, {"lat": 34.5, "lon": -84.0}]}], """
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT, lines = flot)), create(SERIAL_2, "route", "SERIAL 2", set()))
        b.openItem(SERIAL_1)

        val moved = b.moves().move("r-comit", MoveTo.Into(local2)) as MoveOutcome.Moved
        b.advance(STILL)
        a.advance(POLL)

        assertFalse(moved.left)
        assertFalse(moved.opened)
        assertEquals(emptyList<String>(), a.routeIds(SERIAL_1))
        assertEquals("flot-1", b.serverData(SERIAL_1, PACK).getValue("flots").jsonArray.single().jsonObject.getValue("id").jsonPrimitive.content)
        assertEquals(local1, b.routes.active.value?.id)
        assertTrue(b.sent().flatten().none { it["type"] == JsonPrimitive("item.delete") })
    }

    @Test
    fun `a set that holds the route's id already takes it under another, and each is its own on both devices`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT, MOON)), create(SERIAL_2, "route", "SERIAL 2", set(route("r-comit", "THEIRS"))))
        b.openItem(SERIAL_1)

        val moved = b.moves().move("r-comit", MoveTo.Into(local2)) as MoveOutcome.Moved
        b.advance(STILL)
        a.advance(POLL)

        assertEquals("r-comit-2", moved.routeId)
        assertEquals(listOf("r-comit", "r-comit-2"), a.routeIds(SERIAL_2))
        assertEquals(listOf("r-moon"), a.routeIds(SERIAL_1))
        // Colin changes the one that was there: the one moved in is untouched.
        a.openItem(SERIAL_2)
        a.routes.edit("Rename route") { set -> set.mapRoute("r-comit") { it.copy(name = "THEIRS 2") } }
        a.advance(STILL)
        b.advance(POLL)
        val names = b.serverData(SERIAL_2, PACK).getValue("routes").jsonArray.map { it.jsonObject.getValue("name").jsonPrimitive.content }
        assertEquals(listOf("THEIRS 2", "COMIT"), names)
    }

    @Test
    fun `a new set is made for it in the pack, named there, and the set it left stays on the map`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT, MOON)))
        b.openItem(SERIAL_1)

        val moved = b.moves().move("r-comit", MoveTo.New("EXFIL")) as MoveOutcome.Moved
        b.advance(STILL)
        a.advance(POLL)

        assertEquals("Moved COMIT to EXFIL.", moved.words)
        val item = checkNotNull(PackRef.parse(moved.to)).item
        assertEquals("EXFIL", a.engine.open.value?.item(item)?.name)
        assertEquals(listOf("r-comit"), a.routeIds(item))
        assertEquals(listOf("r-moon"), a.routeIds(SERIAL_1))
        assertEquals(local1, b.routes.active.value?.id)
        assertEquals(
            listOf("Sam B. added the route set \"EXFIL\".", "Sam B. added the route COMIT to EXFIL.", "Sam B. removed the route COMIT from SERIAL 1."),
            b.summaries(),
        )
    }

    @Test
    fun `an undo never brings a moved route back into the set it left`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT, MOON)), create(SERIAL_2, "route", "SERIAL 2", set()))
        b.openItem(SERIAL_1)
        b.routes.edit("Rename route") { set -> set.mapRoute("r-moon") { it.copy(name = "SUN") } }
        b.advance(STILL)

        b.moves().move("r-comit", MoveTo.Into(local2))
        assertEquals("Rename route", b.routes.undo())
        b.advance(STILL)
        a.advance(POLL)

        assertEquals(listOf("r-moon"), b.serverRouteIds(SERIAL_1))
        assertEquals("MOON", b.serverData(SERIAL_1, PACK).getValue("routes").jsonArray.single().jsonObject.getValue("name").jsonPrimitive.content)
        assertEquals(listOf("r-comit"), a.routeIds(SERIAL_2))
    }

    @Test
    fun `nothing moves in a read-only pack, nor into its control measures`() = twoDevices { a, b ->
        started(
            a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT, MOON)), create(SERIAL_2, "route", "SERIAL 2", set()),
            create("rt-cm", "route", "CONTROL MEASURES", set()),
        )
        b.openItem(SERIAL_1)
        assertEquals(MoveOutcome.Refused(RouteMoves.NOT_ROUTES), b.moves().move("r-comit", MoveTo.Into(PackRef.localId(PACK, "rt-cm"))))
        assertEquals(MoveOutcome.Refused(RouteMoves.SET_GONE), b.moves().move("r-comit", MoveTo.Into(PackRef.localId("p-other", SERIAL_2))))

        b.server.finish(PACK, COLIN.id)
        b.engine.refresh()
        b.advance(POLL)
        val refused = b.moves().move("r-comit", MoveTo.Into(local2)) as MoveOutcome.Refused
        assertNotNull(refused.why)
        b.advance(STILL)
        assertEquals(listOf("r-comit", "r-moon"), b.serverRouteIds(SERIAL_1))
        assertEquals(emptyList<String>(), b.serverRouteIds(SERIAL_2))
        assertTrue(b.sent().isEmpty())
    }
}
