package app.ezpztac.workspace

import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import app.ezpztac.designsystem.EzpzTheme
import app.ezpztac.designsystem.ThemeMode
import app.ezpztac.planning.PlanDraft
import app.ezpztac.planning.PointDraft
import app.ezpztac.sync.SyncStatus
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * When the route's plan asks for an altitude to be checked against the ground (TerrainClearance): once its field is left with a new value, or its reference is
 * chosen. Never as it is typed, when "1" on the way to "1500" would be below any ground, and never for a field only passed through.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w411dp-h891dp-xxhdpi")
class RoutePlanAltitudeTest {
    @get:Rule
    val compose = createComposeRule()

    private val values = PointDraft("50", "agl", "100", "ground", "0", "0")

    private fun point(id: String, name: String, type: String, first: Boolean = false, held: Boolean = false) =
        PlanPointUi(id, name, type, first, values, "--:--:--", false, if (first) "START" else "2.8 nm · 251°T · 100 kt", if (first) "0:00" else "2:10", held, "16S GC 28864 55349")

    private fun page(readOnly: Boolean = false): MutableList<String> {
        val settled = mutableListOf<String>()
        val actions = RoutesActions(applyPoint = { _, _, _, _, _, _ -> null }, settleAltitude = { route, point -> settled += "$route:$point" })
        val route = RouteRowUi("r1", "ROUTE 1", "#E5533D", visible = true, pointCount = 3, routePointCount = 3, summary = "4.2 nm · 2:30 · 40 lb", selected = true)
        val detail = RouteDetailUi(
            "r1", "ROUTE 1", "UH-60L Black Hawk", PlanDraft(date = "2026-10-12"),
            listOf(point("p1", ".TGT", "target", first = true), point("p2", ".SP", "ip", held = true), point("p3", ".TGT", "target")),
            0, null, "4.2 nm · 2:30 · 40 lb", emptyList(), hasElevations = false, isMission = false, color = "#E5533D",
        )
        val lock = if (readOnly) app.ezpztac.data.PackLock("p", "OP DK", "OP DK is finished: nothing in it can be changed.", "Off in a finished pack", true) else null
        val open = OpenSetUi(
            "s1", "NIGHT INFIL", listOf(route), false, canRedo = false, SyncStatus.PENDING, null, isMission = false, madeUpName = false,
            chips = routeSetChips(SyncStatus.PENDING, null, false),
            inPack = lock?.let { InPackUi("OP DK", "Finished by Sam B. on Oct 5 at 14:20", null, readOnly = true, lock = it) },
        )
        compose.setContent { EzpzTheme(ThemeMode.Dark) { RoutePlanPage(RoutesUiState(open = open, detail = detail, planOpen = true), actions, "16S GC 28936 55287", 0) } }
        return settled
    }

    @Test
    fun `an altitude is checked once its field is left with a new value, not as it is typed`() {
        val settled = page()
        compose.onNodeWithText("Alt to").performTextReplacement("1")
        compose.onNodeWithText("Alt to").performTextReplacement("1500")
        assertEquals(emptyList<String>(), settled)
        compose.onNodeWithText("Speed to").performClick()                                    // the focus moves on
        compose.waitForIdle()
        assertEquals(listOf("r1:p2"), settled)
    }

    @Test
    fun `a field only passed through is not checked`() {
        val settled = page()
        compose.onNodeWithText("Alt to").performClick()
        compose.onNodeWithText("Speed to").performClick()
        compose.waitForIdle()
        assertEquals(emptyList<String>(), settled)
    }

    @Test
    fun `choosing a reference checks the altitude`() {
        val settled = page()
        compose.onNodeWithText("MSL").performClick()
        assertEquals(listOf("r1:p2"), settled)
    }
}
