package app.ezpztac.planning

import app.ezpztac.model.RouteSets
import app.ezpztac.model.SketchRoute
import app.ezpztac.testing.Fixtures
import app.ezpztac.testing.JsonCompare
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * Held to contracts/fixtures/routes/clearance.json: which named points are planned below the ground, what each is raised to, what the route then holds, and the
 * words, as the web's `terrainClearance.js` has them. A route is read as the app reads one a mission pack holds ([RouteSets]), its nulls none.
 */
class TerrainClearanceFixtureTest {
    private val fixture = Fixtures.load("routes/clearance.json")
    private val json = Json { encodeDefaults = true; explicitNulls = false }

    private fun cases(key: String) = fixture.getValue(key).jsonArray.map { it.jsonObject }

    private fun route(element: JsonElement): SketchRoute =
        RouteSets.parse("set", null, "SET", JsonObject(mapOf("version" to JsonPrimitive(1), "routes" to JsonArray(listOf(element))))).routes.single()

    private fun ids(c: JsonObject): List<String>? = c["ids"]?.takeIf { it !is JsonNull }?.jsonArray?.map { it.jsonPrimitive.content }

    private fun lowOf(o: JsonObject) = TerrainClearance.Low(
        id = o.getValue("id").jsonPrimitive.content,
        name = o.getValue("name").jsonPrimitive.content,
        altitudeFt = o.getValue("altitudeFt").jsonPrimitive.double,
        groundFt = o.getValue("groundFt").jsonPrimitive.double,
        raisedFt = o.getValue("raisedFt").jsonPrimitive.double,
        route = o["route"]?.jsonPrimitive?.content,
    )

    private fun lowJson(p: TerrainClearance.Low): JsonObject = JsonObject(
        buildMap {
            if (p.route != null) put("route", JsonPrimitive(p.route))
            put("id", JsonPrimitive(p.id))
            put("name", JsonPrimitive(p.name))
            put("altitudeFt", JsonPrimitive(p.altitudeFt))
            put("groundFt", JsonPrimitive(p.groundFt))
            put("raisedFt", JsonPrimitive(p.raisedFt))
        },
    )

    private fun same(expected: JsonElement, actual: JsonElement, label: String) {
        val differences = JsonCompare.differences(expected, actual)
        assertTrue(differences.isEmpty(), "$label: ${differences.take(8)}")
    }

    @Test
    fun `an altitude is raised to what the web raises it to`() {
        val all = cases("raisedAltitude")
        assertTrue(all.size >= 10)
        for (c in all) {
            val ground = c.getValue("groundFt").jsonPrimitive.double
            val raised = TerrainClearance.raisedAltitudeFt(ground)
            assertEquals(c.getValue("raisedFt").jsonPrimitive.double, raised, 0.0, "ground $ground")
            assertEquals(0, raised.compareTo(raised + 0.0), "ground $ground: never -0")
        }
    }

    @Test
    fun `each route is checked and raised as the web checks and raises it`() {
        val all = cases("check")
        assertTrue(all.size >= 20)
        for (c in all) {
            val label = c.getValue("label").jsonPrimitive.content
            val expected = c.getValue("expected").jsonObject
            val input = route(c.getValue("route"))
            val ids = ids(c)

            same(expected.getValue("belowGround"), JsonArray(TerrainClearance.belowGround(input, ids).map(::lowJson)), "$label: below the ground")
            assertEquals(expected.getValue("needsGround").jsonPrimitive.boolean, TerrainClearance.needsGround(input, ids), "$label: needs its ground")

            val (next, raised) = TerrainClearance.raise(input, ids)
            if (expected.getValue("unchanged").jsonPrimitive.boolean) assertSame(input, next, "$label: unchanged") else assertTrue(next != input, "$label: changed")
            val perPoint = JsonObject(raised.associate { it.id to json.encodeToJsonElement(next.plan.perPoint.getValue(it.id)) })
            same(expected.getValue("raisedPerPoint"), perPoint, "$label: the points raised")
            same(expected.getValue("altitude"), json.encodeToJsonElement(next.plan.altitude), "$label: the route-wide altitude")
            val words = expected.getValue("words")
            if (words is JsonNull) assertTrue(raised.isEmpty(), label) else assertEquals(words.jsonPrimitive.content, TerrainClearance.raisedWords(raised), "$label: words")
        }
    }

    @Test
    fun `a mission's routes are named as the web names them`() {
        val all = cases("routes")
        assertTrue(all.size >= 2)
        for (c in all) {
            val label = c.getValue("label").jsonPrimitive.content
            val routes = c.getValue("routes").jsonArray.map(::route)
            same(c.getValue("expected"), JsonArray(TerrainClearance.belowGroundOf(routes).map(::lowJson)), label)
        }
    }

    @Test
    fun `the words are the web's`() {
        for (c in cases("words")) {
            val label = c.getValue("label").jsonPrimitive.content
            val found = c.getValue("found").jsonArray.map { lowOf(it.jsonObject) }
            val expected = c.getValue("expected").jsonObject
            assertEquals(expected.getValue("raised").jsonPrimitive.content, TerrainClearance.raisedWords(found), "$label: raised")
            assertEquals(expected.getValue("opened").jsonPrimitive.content, TerrainClearance.openedBelowGroundWords(found), "$label: opened")
            assertEquals(expected.getValue("raiseLabel").jsonPrimitive.content, TerrainClearance.raiseLabel(found), "$label: action")
            assertEquals(expected.getValue("exported").jsonPrimitive.content, TerrainClearance.exportedBelowGroundWords(found), "$label: exported")
        }
        for (c in cases("unchecked")) {
            assertEquals(c.getValue("expected").jsonPrimitive.content, TerrainClearance.uncheckedWords(c.getValue("name").jsonPrimitive.content))
        }
    }
}
