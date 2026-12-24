package app.ezpztac.data

import app.ezpztac.data.PackEditorRig.Companion.COLIN
import app.ezpztac.data.PackEditorRig.Companion.PACK
import app.ezpztac.data.PackEditorRig.Companion.SAM
import app.ezpztac.data.PackEditorRig.Companion.STILL
import app.ezpztac.data.PackEditorRig.Companion.create
import app.ezpztac.data.PackEditorRig.Companion.json
import app.ezpztac.missionpacks.PackNotice
import app.ezpztac.missionpacks.PackRoutes
import app.ezpztac.network.NetworkException
import app.ezpztac.sync.RecordKind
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
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.Timeout
import java.util.concurrent.TimeUnit

/**
 * A Mission Pack's route sets as the owner asked for them on 2026-12-06 (PR #212 on the web), on two devices, Colin's (A) and Sam's (B), over one pack server:
 * a set with nothing in it leaves the pack when it is closed (*Close and remove from pack*); a Library route set's routes go into a set the pack has, in the
 * open pack as an edit and into another pack straight, never twice; and a route two sets hold under one id (copies made before the server renamed them) is
 * deleted, hidden and recoloured in the set it is changed in alone (the web's routeSketchSets.test.js).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class PackRouteSetsTest {
    @get:Rule
    val timeout: Timeout = Timeout.builder().withTimeout(60, TimeUnit.SECONDS).withLookingForStuckThread(true).build()

    private companion object {
        /** Longer than a poll (3 s), and the sends either side of it. */
        const val POLL = 4_000L

        const val SERIAL_1 = "rt-serial-1"
        const val SERIAL_2 = "rt-serial-2"
        const val EXFIL = "rt-exfil"

        fun point(id: String, lat: Double, lon: Double, name: String) =
            """{"id": "$id", "lat": $lat, "lon": $lon, "kind": "amps", "ptType": "turn", "name": "$name", "role": "waypoint"}"""

        fun route(id: String, name: String, color: String = "#FF453A", at: Double = 34.5) =
            """{"id": "$id", "name": "$name", "color": "$color", "points": [${point("$id-1", at, -84.1, ".SP")}, ${point("$id-2", at + 0.1, -84.2, ".RP")}]}"""

        fun set(vararg routes: String, lines: String = "") = json("""{"version": 1, ${lines}"routes": [${routes.joinToString()}]}""")

        val COMIT = route("r-comit", "COMIT")
        val MOON = route("r-moon", "MOON", "#0A84FF", at = 34.7)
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

    private fun PackEditorRig.routeIds(item: String): List<String>? =
        engine.open.value?.item(item)?.let { (it.data as JsonObject).getValue("routes").jsonArray.map { r -> r.jsonObject.getValue("id").jsonPrimitive.content } }

    private fun PackEditorRig.serverRouteIds(item: String, pack: String = PACK): List<String> =
        serverData(item, pack).getValue("routes").jsonArray.map { it.jsonObject.getValue("id").jsonPrimitive.content }

    // -- A set with nothing in it leaves the pack when it is closed -----------------------------------------------------------------------------------

    @Test
    fun `an empty set closed leaves the pack for everyone, in the history's words`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT)), create(SERIAL_2, "route", "SERIAL 2", set()))
        b.openItem(SERIAL_2)
        assertTrue("left the pack", b.workspace.closeHere(SERIAL_2))
        b.advance(STILL)
        a.advance(POLL)
        assertNull("Sam's set is closed", b.routes.active.value)
        assertNull("gone from the server", b.server.data(PACK, SERIAL_2))
        assertNull("gone from Colin's device", a.engine.open.value?.item(SERIAL_2))
        assertEquals(listOf("r-comit"), a.routeIds(SERIAL_1))
        val summary = b.sent().flatten().single { it["type"] == JsonPrimitive("item.delete") }.getValue("summary").jsonPrimitive.content
        assertEquals("Sam B. removed the empty route set \"SERIAL 2\".", summary)
    }

    @Test
    fun `a set with a route, or with lines alone, is only closed, and stays`() = twoDevices { a, b ->
        val flot = """"flots": [{"id": "flot-1", "points": [{"lat": 34.5, "lon": -84.1}, {"lat": 34.5, "lon": -84.0}]}], """
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT)), create(SERIAL_2, "route", "SERIAL 2", set(lines = flot)))
        for (item in listOf(SERIAL_1, SERIAL_2)) {
            b.openItem(item)
            assertFalse(b.workspace.closeHere(item))
            b.advance(STILL)
            assertNull(b.routes.active.value)
            assertTrue("$item still in the pack", b.server.data(PACK, item) != null)
        }
        assertTrue(b.sent().flatten().none { it["type"] == JsonPrimitive("item.delete") })
    }

    @Test
    fun `a set emptied by deleting its last route stays until it is closed, then its last change goes and it leaves`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT)))
        b.openItem(SERIAL_1)
        b.routes.edit("Delete route") { it.copy(routes = emptyList()) }
        b.advance(STILL)
        a.advance(POLL)
        assertEquals("emptied, still there for Colin", emptyList<String>(), a.routeIds(SERIAL_1))
        b.routes.edit("Rename set") { it.copy(name = "SERIAL ONE") }                                      // a change still in the session's pause
        assertTrue(b.workspace.closeHere(SERIAL_1))
        b.advance(STILL)
        a.advance(POLL)
        assertNull(b.server.data(PACK, SERIAL_1))
        assertNull(a.engine.open.value?.item(SERIAL_1))
        val types = b.sent().flatten().map { it.getValue("type").jsonPrimitive.content }
        assertEquals("the delete goes last", "item.delete", types.last())
    }

    @Test
    fun `a read-only pack's empty set is only closed`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_2, "route", "SERIAL 2", set()))
        b.openItem(SERIAL_2)
        b.server.finish(PACK, COLIN.id)
        b.engine.refresh()
        b.advance(POLL)
        assertTrue(checkNotNull(b.engine.open.value).readOnly)
        assertFalse(b.workspace.closeHere(SERIAL_2))
        b.advance(STILL)
        assertNull(b.routes.active.value)
        assertTrue(b.server.data(PACK, SERIAL_2) != null)
        assertTrue(b.notices.none { it is PackNotice.Refused })
    }

    @Test
    fun `an empty set not open here leaves too, and an item not in the pack is nothing`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_2, "route", "SERIAL 2", set()))
        assertTrue(b.workspace.closeHere(SERIAL_2))
        b.advance(STILL)
        assertNull(b.server.data(PACK, SERIAL_2))
        assertFalse(b.workspace.closeHere("rt-not-there"))
    }

    // -- A Library route set's routes into a set the pack has ------------------------------------------------------------------------------------------

    private fun PackEditorRig.into(ids: Iterator<Int> = generateSequence(1) { it + 1 }.iterator()) = RoutesIntoPack(
        library.repository, SessionWrites(diagrams, routes, null, measuresSession), engine, server, workspace::flushOpen,
        newId = { prefix -> "$prefix-new-${ids.next()}" }, newOpId = { "into-op-${ids.next()}" },
    )

    private suspend fun PackEditorRig.libraryRed(lines: String = ""): String =
        library.repository.create(RecordKind.ROUTE, "RED", set(route("r-red-1", "RED 1"), route("r-red-2", "RED 2", at = 34.9), lines = lines)).uuid

    @Test
    fun `the open pack's sets are listed as the device holds them, its control measures left out`() = twoDevices { a, b ->
        started(
            a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT, MOON)), create(SERIAL_2, "route", "SERIAL 2", set()),
            create("rt-cm", "route", "CONTROL MEASURES", set()),
        )
        assertEquals(
            listOf(PackRoutes.RouteSetChoice(SERIAL_1, "SERIAL 1", 2), PackRoutes.RouteSetChoice(SERIAL_2, "SERIAL 2", 0)),
            b.into().setsOf(PACK, SAM.id),
        )
    }

    @Test
    fun `into the open pack, the routes go after the set's own under new ids, and its lines to the control measures, on both devices`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT)))
        b.openItem(SERIAL_1)
        val red = b.libraryRed(lines = """"flots": [{"id": "flot-1", "points": [{"lat": 34.5, "lon": -84.1}, {"lat": 34.5, "lon": -84.0}]}], """)
        val choice = b.into().setsOf(PACK, SAM.id).single()
        assertEquals(IntoOutcome.Added, b.into().addInto(PACK, red, choice, SAM.id))
        b.advance(STILL)
        a.advance(POLL)
        val expected = listOf("r-comit", "sketch-new-1", "sketch-new-2")
        assertEquals(expected, b.serverRouteIds(SERIAL_1))
        assertEquals("Colin's device", expected, a.routeIds(SERIAL_1))
        assertEquals("Sam's open set takes them", expected, checkNotNull(b.routes.active.value).routes.map { it.id })
        assertEquals(listOf("RED 1", "RED 2"), checkNotNull(b.routes.active.value).routes.drop(1).map { it.name })
        val measures = b.server.data(PACK, "rt-new-3") as JsonObject
        assertEquals("flot-1", measures.getValue("flots").jsonArray.single().jsonObject.getValue("id").jsonPrimitive.content)
        val summaries = b.sent().flatten().map { it.getValue("summary").jsonPrimitive.content }.distinct()
        assertEquals(
            listOf("Sam B. added the routes of \"RED\" to \"SERIAL 1\" (a copy from their library).", "Sam B. started the pack's control measures (\"CONTROL MEASURES\")."),
            summaries,
        )
    }

    @Test
    fun `into another pack, the operations go straight to it, and a lost answer never adds the routes twice`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT)))
        b.server.createPack("p-2", "OP RAVEN", owner = COLIN.id, members = mapOf(SAM.id to "editor"))
        b.server.elsewhere("p-2", COLIN.id, create(EXFIL, "route", "EXFIL", set(MOON)))
        val red = b.libraryRed()
        val into = b.into()
        val choice = into.setsOf("p-2", SAM.id).single()
        assertEquals(PackRoutes.RouteSetChoice(EXFIL, "EXFIL", 1), choice)
        b.server.loseAnswers = 1
        try {
            into.addInto("p-2", red, choice, SAM.id)
            fail("the answer was lost")
        } catch (_: NetworkException) {
        }
        assertEquals(IntoOutcome.Added, into.addInto("p-2", red, choice, SAM.id))                  // the same operations, answered from the log
        assertEquals(listOf("r-moon", "sketch-new-1", "sketch-new-2"), b.serverRouteIds(EXFIL, "p-2"))
        assertNull("the open pack is not touched", b.engine.open.value?.item(EXFIL))
        assertEquals(listOf("r-comit"), b.serverRouteIds(SERIAL_1))
    }

    @Test
    fun `a set gone from the other pack before the routes went is said, and nothing goes in`() = twoDevices { a, b ->
        started(a, b)
        b.server.createPack("p-2", "OP RAVEN", owner = COLIN.id, members = mapOf(SAM.id to "editor"))
        b.server.elsewhere("p-2", COLIN.id, create(EXFIL, "route", "EXFIL", set(MOON)))
        val red = b.libraryRed()
        val into = b.into()
        val choice = into.setsOf("p-2", SAM.id).single()
        // The first try never left the device; meanwhile Colin removes the set: the same operations, sent again, are taken and not applied.
        b.server.offline = true
        try {
            into.addInto("p-2", red, choice, SAM.id)
            fail("no connection")
        } catch (_: NetworkException) {
        }
        b.server.offline = false
        b.server.elsewhere("p-2", COLIN.id, json("""{"type": "item.delete", "item": "$EXFIL"}"""))
        assertEquals(IntoOutcome.SetGone, into.addInto("p-2", red, choice, SAM.id))
        // Listed again, it is not there to choose; asked for anyway, nothing is sent.
        assertTrue(into.setsOf("p-2", SAM.id).isEmpty())
        val sent = b.server.batches.size
        assertEquals(IntoOutcome.SetGone, into.addInto("p-2", red, choice, SAM.id))
        assertEquals(sent, b.server.batches.size)
    }

    @Test
    fun `a Library set with nothing to add, or gone, adds nothing`() = twoDevices { a, b ->
        started(a, b, create(SERIAL_1, "route", "SERIAL 1", set(COMIT)))
        val empty = b.library.repository.create(RecordKind.ROUTE, "NOTHING", set()).uuid
        val choice = b.into().setsOf(PACK, SAM.id).single()
        assertEquals(IntoOutcome.NothingToAdd, b.into().addInto(PACK, empty, choice, SAM.id))
        assertEquals(IntoOutcome.Gone, b.into().addInto(PACK, "not-a-record", choice, SAM.id))
        b.advance(STILL)
        assertEquals(listOf("r-comit"), b.serverRouteIds(SERIAL_1))
    }

    // -- A route two sets hold under one id: changed in its own set alone ------------------------------------------------------------------------------

    @Test
    fun `a route two sets hold under one id is deleted, hidden and recoloured in the set it is changed in alone`() = twoDevices { a, b ->
        // CHALK 4 and EXFIL both hold COMIT, as two copies of one Library record did before the server renamed a copy's route ids (DEC DRILL, 2026-12-04).
        started(a, b, create(SERIAL_1, "route", "CHALK 4", set(COMIT)), create(EXFIL, "route", "EXFIL", set(COMIT, MOON)))
        // Deleted in EXFIL: CHALK 4 keeps it.
        b.openItem(EXFIL)
        b.routes.edit("Delete route") { set -> set.copy(routes = set.routes.filter { it.id != "r-comit" }) }
        b.advance(STILL)
        a.advance(POLL)
        assertEquals(listOf("r-moon"), b.serverRouteIds(EXFIL))
        assertEquals(listOf("r-comit"), b.serverRouteIds(SERIAL_1))
        assertEquals("Colin's device", listOf("r-comit"), a.routeIds(SERIAL_1))
        // Undone there: back in EXFIL, and CHALK 4 never changed.
        b.routes.undo()
        b.advance(STILL)
        assertEquals(listOf("r-comit", "r-moon"), b.serverRouteIds(EXFIL))
        assertEquals(listOf("r-comit"), b.serverRouteIds(SERIAL_1))
        // Recoloured in CHALK 4: EXFIL's keeps its colour.
        b.openItem(SERIAL_1)
        b.routes.edit("Change route colour") { set -> set.mapRoute("r-comit") { it.copy(color = "#FFFFFF") } }
        b.advance(STILL)
        a.advance(POLL)
        fun colorIn(item: String) = b.serverData(item).getValue("routes").jsonArray.first { it.jsonObject["id"] == JsonPrimitive("r-comit") }.jsonObject["color"]
        assertEquals(JsonPrimitive("#FFFFFF"), colorIn(SERIAL_1))
        assertEquals(JsonPrimitive("#FF453A"), colorIn(EXFIL))
        // Hidden in CHALK 4: each person's own, and in that set only.
        b.routes.edit("Show or hide route") { set -> set.mapRoute("r-comit") { it.copy(visible = false) } }
        b.advance(STILL)
        assertFalse(checkNotNull(b.routes.active.value).route("r-comit")!!.visible)
        b.openItem(EXFIL)
        assertTrue("shown in EXFIL", checkNotNull(b.routes.active.value).route("r-comit")!!.visible)
        b.openItem(SERIAL_1)
        assertFalse("still hidden in CHALK 4", checkNotNull(b.routes.active.value).route("r-comit")!!.visible)
        assertTrue("never sent", b.sent().flatten().none { it.toString().contains("\"visible\"") })
        assertEquals("Colin's EXFIL as it was", listOf("r-comit", "r-moon"), a.routeIds(EXFIL))
        assertEquals("Colin's CHALK 4 as it was", listOf("r-comit"), a.routeIds(SERIAL_1))
    }
}
