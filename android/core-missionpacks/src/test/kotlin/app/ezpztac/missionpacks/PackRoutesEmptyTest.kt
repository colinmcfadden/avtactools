package app.ezpztac.missionpacks

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * A pack's route set with nothing in it leaves the pack when it is closed (the web's `holdsNothing` and `CLOSING_EMPTY`, the owner's call of 2026-12-06): no
 * route, FLOT or phase line, each counted as JavaScript counts a list (a field that is no list counts as none).
 */
class PackRoutesEmptyTest {
    private fun json(text: String): JsonElement = Json.parseToJsonElement(text)

    @Test
    fun `a set with no route, FLOT or phase line holds nothing`() {
        assertTrue(PackRoutes.holdsNothing(json("""{"version": 1, "routes": []}""")))
        assertTrue(PackRoutes.holdsNothing(json("""{"version": 1, "routes": [], "flots": [], "phaseLines": []}""")))
        assertTrue(PackRoutes.holdsNothing(json("""{"version": 1}""")))
        // Not a list: as JavaScript's `length > 0` reads it, nothing.
        assertTrue(PackRoutes.holdsNothing(json("""{"routes": {"0": {"id": "r"}}, "flots": null}""")))
        assertTrue(PackRoutes.holdsNothing(null))
        assertTrue(PackRoutes.holdsNothing(JsonNull))
    }

    @Test
    fun `a route, a FLOT or a phase line is something`() {
        assertFalse(PackRoutes.holdsNothing(json("""{"version": 1, "routes": [{"id": "r-1", "points": []}]}""")))
        assertFalse(PackRoutes.holdsNothing(json("""{"version": 1, "routes": [], "flots": [{"id": "flot-1", "points": []}]}""")))
        assertFalse(PackRoutes.holdsNothing(json("""{"version": 1, "routes": [], "phaseLines": [{"id": "pl-1", "name": "RED", "points": []}]}""")))
        // A route the types cannot read is still a route the pack holds: counted as the web counts it.
        assertFalse(PackRoutes.holdsNothing(json("""{"routes": [null]}""")))
    }

    @Test
    fun `its close is called what it does, in the web's words`() {
        assertEquals("Close and remove from pack", PackRoutes.CLOSING_EMPTY)
    }
}
