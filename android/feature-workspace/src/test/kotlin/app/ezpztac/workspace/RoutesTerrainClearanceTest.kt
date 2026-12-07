package app.ezpztac.workspace

import app.ezpztac.data.ActiveAircraftChoice
import app.ezpztac.data.AircraftProfiles
import app.ezpztac.data.DrawingMode
import app.ezpztac.data.InMemoryOpenRouteSetStore
import app.ezpztac.data.LocalPoints
import app.ezpztac.data.MasterProfileStore
import app.ezpztac.data.OpenRouteSets
import app.ezpztac.data.PlanningApi
import app.ezpztac.data.PointSetRepository
import app.ezpztac.data.PointSetView
import app.ezpztac.data.PointSetViewStore
import app.ezpztac.data.PointSetViews
import app.ezpztac.data.RouteExport
import app.ezpztac.data.RouteHandoffExport
import app.ezpztac.data.RoutePlanning
import app.ezpztac.data.RouteRepository
import app.ezpztac.data.RouteSelection
import app.ezpztac.data.RouteSession
import app.ezpztac.data.RouteSketching
import app.ezpztac.model.AircraftProfile
import app.ezpztac.model.AltitudeSetting
import app.ezpztac.model.LatLon
import app.ezpztac.network.NetworkException
import app.ezpztac.network.PointWindDto
import app.ezpztac.network.WindQuestion
import app.ezpztac.sync.ConflictResolver
import app.ezpztac.sync.Device
import app.ezpztac.sync.FakeServer
import app.ezpztac.sync.InMemorySyncStore
import app.ezpztac.sync.RecordingScheduler
import app.ezpztac.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * An MSL altitude below the ground on Android's route plan (TerrainClearance, held to contracts/fixtures/routes/clearance.json): raised once it is set, as a step of its
 * own, the ground fetched first where it is not known; every point below the ground raised when ground is fetched; a mission opened with some offered a raise; an export
 * with some named; nothing in a read-only pack.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class RoutesTerrainClearanceTest {
    private val dispatcher = StandardTestDispatcher()

    @Before
    fun before() = Dispatchers.setMain(dispatcher)

    @After
    fun after() = Dispatchers.resetMain()

    private class Store : MasterProfileStore {
        override fun read() = emptyList<AircraftProfile>()
        override fun write(profiles: List<AircraftProfile>) {}
    }

    private class Choice : ActiveAircraftChoice {
        override fun slug(): String? = null
        override fun choose(slug: String) {}
    }

    private class FakeApi : PlanningApi {
        var asked = 0
        var elevationsAnswer: suspend (List<LatLon>) -> List<Double?> = { points -> points.map { 1000.0 } }
        override suspend fun elevations(points: List<LatLon>): List<Double?> = elevationsAnswer(points).also { asked++ }
        override suspend fun routeWinds(points: List<WindQuestion>): Map<String, PointWindDto> = emptyMap()
    }

    private class Rig(scope: TestScope, val pack: FakeOpenPack = FakeOpenPack()) {
        val device = Device("A", FakeServer())
        val repository = RouteRepository(device.repository, device.store as InMemorySyncStore, RecordingScheduler(), StandardTestDispatcher(scope.testScheduler))
        val session = RouteSession(repository, scope.backgroundScope, pack.routeStore)
        val selection = RouteSelection()
        val profiles = AircraftProfiles(
            device.store as InMemorySyncStore, Store(), { emptyList() }, Choice(),
            CoroutineScope(SupervisorJob() + StandardTestDispatcher(scope.testScheduler)), device.repository, RecordingScheduler(),
        )
        val sketching = RouteSketching(session, profiles, DrawingMode())
        val api = FakeApi()
        val pointSets = PointSetRepository(device.repository, device.store as InMemorySyncStore, RecordingScheduler())
        val pointViews = PointSetViews(object : PointSetViewStore {
            override fun load() = emptyMap<String, PointSetView>()
            override fun save(views: Map<String, PointSetView>) {}
        })
        val model = RoutesViewModel(
            repository, session, selection, sketching, ConflictResolver { _, _, _ -> }, RoutePlanning(api, session),
            RouteExport { Fixtures.repoBytes("frontend/public/msnx_template.msnx") }, RouteHandoffExport(), LocalPoints(pointSets, pointViews),
            OpenRouteSets(InMemoryOpenRouteSetStore()), pack,
        ).also { it.worker = StandardTestDispatcher(scope.testScheduler) }
        val notices = mutableListOf<String>()
        val offers = mutableListOf<RaiseOffer>()

        init {
            pack.opener = { session.open(it) }
            pack.closer = { session.closeIfOpen(it) }
            scope.backgroundScope.launch(UnconfinedTestDispatcher(scope.testScheduler)) { model.notices.collect { notices += it } }
            scope.backgroundScope.launch(UnconfinedTestDispatcher(scope.testScheduler)) { model.raiseOffers.collect { offers += it } }
        }

        val state get() = model.state.value
        fun route(id: String) = session.active.value!!.route(id)!!
        fun altitude(id: String, point: String) = route(id).plan.perPoint[point]?.altitude
    }

    private fun TestScope.settle() = advanceUntilIdle()

    /** A set with one route of four named points, finished and held. */
    private fun TestScope.planned(r: Rig): String {
        r.model.createSet(""); settle()
        r.model.startDrawing()
        for (at in listOf(LatLon(34.70, -84.10), LatLon(34.71, -84.09), LatLon(34.72, -84.08), LatLon(34.73, -84.07))) r.model.addAtCrosshair(at)
        r.model.finishDrawing(); settle()
        return r.state.open!!.routes.single().id
    }

    /** The altitude of the [index]th named point typed as [feet] MSL, as the route's plan applies it. */
    private fun TestScope.typeMsl(r: Rig, routeId: String, index: Int, feet: Int): String {
        val point = r.state.detail!!.points[index]
        assertNull(r.model.applyPoint(routeId, point.id, point.values.copy(altitudeValue = feet.toString(), altitudeRef = "msl"), point.values, first = index == 0, coalesce = "visit-$index"))
        settle()
        return point.id
    }

    @Test
    fun `an MSL altitude set below the ground is raised to 100 ft above it, says so, and is a step of its own to undo`() = runTest(dispatcher) {
        val r = Rig(this).also { settle() }
        val id = planned(r)
        r.api.elevationsAnswer = { listOf(500.0, 1234.0, 1500.0, 800.0) }
        r.model.fetchElevations(); settle()
        assertTrue("every altitude is AGL: nothing raised", r.notices.isEmpty())
        val point = typeMsl(r, id, 1, 1200)
        val depth = r.session.undoDepth.value
        r.model.settleAltitude(id, point); settle()
        assertEquals(AltitudeSetting(1340.0, "msl"), r.altitude(id, point))
        assertEquals(depth + 1, r.session.undoDepth.value)
        assertEquals(listOf(".SP was 1,200 ft MSL, below the ground there (1,234 ft). Raised to 1,340 ft MSL."), r.notices)
        assertEquals("1340", r.state.detail!!.points[1].values.altitudeValue)
        r.model.undo(); settle()
        assertEquals(AltitudeSetting(1200.0, "msl"), r.altitude(id, point))           // what was typed, under the ground
        assertEquals(1234.0, r.route(id).elevations.getValue(point), 0.0)               // the ground fetched stays
    }

    @Test
    fun `with no ground there it is fetched first, and every point it shows below the ground is raised`() = runTest(dispatcher) {
        val r = Rig(this).also { settle() }
        val id = planned(r)
        val second = typeMsl(r, id, 1, 1200)
        val third = typeMsl(r, id, 2, 1000)
        r.api.elevationsAnswer = { listOf(500.0, 1234.0, 1500.0, 800.0) }
        r.model.settleAltitude(id, second); settle()
        assertEquals(1, r.api.asked)
        assertEquals(AltitudeSetting(1340.0, "msl"), r.altitude(id, second))
        assertEquals(AltitudeSetting(1600.0, "msl"), r.altitude(id, third))
        assertEquals(listOf("2 points were below the ground. Raised .SP to 1,340 ft MSL (ground 1,234 ft), .RP to 1,600 ft MSL (ground 1,500 ft)."), r.notices)
    }

    @Test
    fun `when the ground cannot be fetched, the toast says the altitude was not checked`() = runTest(dispatcher) {
        val r = Rig(this).also { settle() }
        val id = planned(r)
        val point = typeMsl(r, id, 1, 1200)
        r.api.elevationsAnswer = { throw NetworkException("no signal", null, requestMayHaveBeenSent = false) }
        r.model.settleAltitude(id, point); settle()
        assertEquals(AltitudeSetting(1200.0, "msl"), r.altitude(id, point))
        assertEquals(listOf(".SP's MSL altitude was not checked against the ground: the ground elevation there could not be fetched."), r.notices)
    }

    @Test
    fun `an AGL altitude asks for no ground and changes nothing`() = runTest(dispatcher) {
        val r = Rig(this).also { settle() }
        val id = planned(r)
        val point = r.state.detail!!.points[1]
        r.model.settleAltitude(id, point.id); settle()
        assertEquals(0, r.api.asked)
        assertTrue(r.notices.isEmpty())
    }

    @Test
    fun `an export with a point still below the ground goes ahead and names it`() = runTest(dispatcher) {
        val r = Rig(this).also { settle() }
        val id = planned(r)
        r.model.fetchElevations(); settle()                                              // 1,000 ft everywhere
        val point = r.state.detail!!.points[3]
        r.session.edit("Low") { set -> set.mapRoute(id) { app.ezpztac.planning.SketchOps.withOverride(it, point.id, app.ezpztac.planning.OverridePatch(AltitudeSetting(900.0, "msl"))) } }
        settle()
        r.model.exportSet(); settle()
        assertTrue(r.notices.contains("Exported with .TGT below the ground: 900 ft MSL, ground 1,000 ft."))
    }

    @Test
    fun `a mission opened with points below the ground offers to raise them, in one step`() = runTest(dispatcher) {
        val r = Rig(this).also { settle() }
        val bytes = Fixtures.bytes("msnx/template.msnx")
        app.ezpztac.data.MissionImporter(r.repository, r.session, app.ezpztac.data.MapFocus())
            .import(bytes, app.ezpztac.formats.MsnxReader.read(bytes), "Template.msnx")
        settle()
        val mission = r.state.open!!.uuid
        val route = r.session.active.value!!.routes.first()
        r.model.fetchElevations(); settle()                                              // nothing held: the file's own ground, if any, stands
        // Every named point planned under ground it is given here.
        r.session.edit("Low") { set ->
            set.mapRoute(route.id) { rt ->
                val named = app.ezpztac.planning.RouteCalc.planPoints(rt.points).mapNotNull { it.id }
                rt.copy(
                    elevations = named.associateWith { 3000.0 },
                    plan = rt.plan.copy(perPoint = named.associateWith { app.ezpztac.model.PointOverride(altitude = AltitudeSetting(2000.0, "msl")) }),
                )
            }
        }
        settle()
        r.session.flush(); settle()
        // Opened again: another set, and back.
        r.model.createSet("OTHER"); settle()
        r.model.openSet(mission); settle()
        val offer = r.offers.last()
        assertEquals(mission, offer.setId)
        val count = app.ezpztac.planning.RouteCalc.planPoints(r.session.active.value!!.routes.first().points).size
        assertEquals(if (count == 1) "Raise it" else "Raise them", offer.label)
        val depth = r.session.undoDepth.value
        r.model.raiseMission(mission); settle()
        assertEquals(depth + 1, r.session.undoDepth.value)
        val raised = r.session.active.value!!.routes.first()
        app.ezpztac.planning.RouteCalc.planPoints(raised.points).forEach { assertEquals(AltitudeSetting(3100.0, "msl"), raised.plan.perPoint[it.id]?.altitude) }
    }

    @Test
    fun `in a read-only pack nothing is raised`() = runTest(dispatcher) {
        val r = Rig(this).also { settle() }
        val id = planned(r)
        r.api.elevationsAnswer = { listOf(500.0, 1234.0, 1500.0, 800.0) }
        r.model.fetchElevations(); settle()
        val point = typeMsl(r, id, 1, 1200)
        val planned = r.session.active.value!!.copy(id = "pack:p:rt-1", name = "OP DK INGRESS")
        val item = FakeOpenPack.routesOf("rt-1", planned)
        r.pack.state.value = FakeOpenPack.open(listOf(item), session = FakeOpenPack.finished())
        r.model.openSet("pack:p:rt-1"); settle()
        r.model.settleAltitude(id, point); settle()
        assertEquals(AltitudeSetting(1200.0, "msl"), r.session.active.value!!.route(id)!!.plan.perPoint[point]?.altitude)
        assertTrue(r.notices.isEmpty())
    }
}
