package app.ezpztac.data

import app.ezpztac.missionpacks.PackEngine
import app.ezpztac.missionpacks.PackItemView
import app.ezpztac.missionpacks.PackKeeper
import app.ezpztac.missionpacks.PackLz
import app.ezpztac.missionpacks.PackNotice
import app.ezpztac.missionpacks.PackRef
import app.ezpztac.missionpacks.PackRoutes
import app.ezpztac.missionpacks.PackSentences
import app.ezpztac.missionpacks.PackState
import app.ezpztac.missionpacks.PackStatus
import app.ezpztac.model.Diagram
import app.ezpztac.model.DiagramJson
import app.ezpztac.model.DiagramNormalizer
import app.ezpztac.model.DiagramTarget
import app.ezpztac.model.RouteSet
import app.ezpztac.planning.SetLines
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * The open mission pack in the editors (docs/MISSION_PACKS.md §5a): its LZ/PZs open in the one [DiagramSession] and its route sets in the one
 * [RouteSession] every editor already uses, under ids naming the pack and the item ([PackRef]), and kept in step with the pack both ways
 * ([PackItemStore] sends, [PackEditorSync] takes everyone else's). Opening and closing a pack goes through here, so the documents of the pack being
 * left are flushed into it while it still takes them; new items are made here, in the open pack.
 *
 * What the person should hear about is [notices]: the engine's, and the editors' own ([PackNotice.Refused], [PackNotice.ItemRemoved]).
 */
@Singleton
class PackWorkspace @Inject constructor(
    private val engine: PackEngine,
    private val diagrams: DiagramSession,
    private val routes: RouteSession,
    private val lzItems: PackItemStore<Diagram>,
    private val routeItems: PackItemStore<RouteSet>,
    private val threats: PackThreatSync,
    private val keeper: PackKeeper,
    /** The control measures' session (a pack's FLOTs and phase lines are one item of their own); none where nothing draws them. */
    private val measures: MeasuresSession? = null,
) : OpenPack {
    // The thread that edits, where the editors' sessions are changed and their pack items' baselines kept.
    private val main = lzItems.main
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val started = AtomicBoolean(false)
    private val editors = MutableSharedFlow<PackNotice>(extraBufferCapacity = 64, onBufferOverflow = BufferOverflow.DROP_OLDEST)

    /** The open pack as the engine holds it, for the panels that show its items. */
    override val state: StateFlow<PackState?> = engine.open

    /** What happened to the packs, and to the items open in the editors, that the person should hear about. Never the server's words. */
    val notices: Flow<PackNotice> = merge(engine.notices, editors)

    /** The items of the open pack open now (an LZ/PZ in the diagram session, a route set in the route session, the sets of threats on the map), by uuid. */
    val openItems: Flow<Set<String>> = combine(
        engine.open, diagrams.active, routes.active, threats.onMap, measures?.active ?: kotlinx.coroutines.flow.flowOf(null),
    ) { state, diagram, set, onMap, held ->
        val pack = state?.uuid ?: return@combine emptySet()
        (listOfNotNull(diagram?.id, set?.id, held?.id) + onMap).mapNotNull(PackRef::parse).filter { it.pack == pack }.map { it.item }.toSet()
    }.distinctUntilChanged()

    /** Joins the editors to whichever pack is open, from now on. Once is enough; again changes nothing. */
    fun start() {
        if (!started.compareAndSet(false, true)) return
        PackEditorSync(diagrams, lzItems, engine, keeper, presence = true, tell = ::tell).start(scope)
        PackEditorSync(routes, routeItems, engine, keeper, presence = false, tell = ::tell).start(scope)
        measures?.let { m -> m.items?.let { PackEditorSync(m, it, engine, keeper, presence = false, tell = ::tell).start(scope) } }
        threats.start(scope, ::tell)
    }

    /**
     * Opens pack [uuid], first closing whatever of another pack is open in the editors, each flushed into its pack while that is still open. A
     * save that fails on the way is thrown once both editors are closed and the pack is open: a failure never leaves one half done.
     */
    suspend fun openPack(uuid: String) {
        withContext(main) {
            val failed = leave(staying = uuid)
            engine.openPack(uuid)
            failed?.let { throw it }
        }
    }

    /** Closes the open pack, first closing its items in the editors, each flushed into it; a save that fails is thrown once all that is done. */
    suspend fun closePack() {
        withContext(main) {
            val failed = leave(staying = null)
            engine.closePack()
            failed?.let { throw it }
        }
    }

    /**
     * Packs stop for this account, whatever the reason (signed out, Mission Packs turned off, the `.mil` gate lost): whatever of a pack is
     * open in the editors is written into its pack and closed first, while the engine still takes it, so its last change waits in this
     * account's queue on the device (for its next enable, never anyone else's) rather than being refused and kept as "NAME (my edits)". Then
     * the engine stops. The person's own documents stay open. Nothing here may be cut short, nor keep the engine running: a save that fails
     * is lost with the stop, as at a sign-out ([DocumentSession.close] closes regardless).
     */
    suspend fun stop() {
        withContext(main + NonCancellable) {
            leave(staying = null)
            engine.disable()
        }
    }

    /**
     * Opens item [itemUuid] of the open pack in its editor: an LZ/PZ in the diagram session, a route set in the route session. False when the
     * open pack has no such item, or it is a point set (shown on the map, edited by nobody, as on the web). A set of threats goes back on the map, where every other is.
     */
    override suspend fun openItem(itemUuid: String): Boolean = withContext(main) {
        val state = engine.open.value ?: return@withContext false
        val item = state.item(itemUuid) ?: return@withContext false
        val localId = PackRef.localId(state.uuid, itemUuid)
        when (item.kind) {
            "lz" -> diagrams.active.value?.id == localId || diagrams.open(localId)
            "route" -> if (measures != null && SetLines.isMeasures(item.data, item.name == SetLines.MEASURES_NAME)) {
                // The pack's control measures open beside its route sets, as the web lists them apart (AGENTS.md §4, *Control measures*).
                measures.active.value?.id == localId || measures.open(localId)
            } else {
                routes.active.value?.id == localId || routes.open(localId)
            }
            "threatset" -> threats.show(localId)
            else -> false
        }
    }

    /**
     * A new LZ/PZ at [target] in the open pack, opened in the diagram session (usePackLz's `createItem`): called [name], or "LZ/PZ n" when that is
     * blank. Its local id; null when no pack is open or the target is not a position, or when the pack would not take it (and the person is told
     * why, [PackNotice.Refused]).
     */
    override suspend fun createLz(target: DiagramTarget, name: String?): String? = withContext(main) {
        val state = engine.open.value ?: return@withContext null
        val uuid = PackSentences.packItemId("lz", UUID.randomUUID().toString())
        val localId = PackRef.localId(state.uuid, uuid)
        val diagram = DiagramNormalizer.fromTarget(DiagramJson.encode(target), mgrs = target.mgrs, id = localId) ?: return@withContext null
        val count = state.items.count { it.kind == "lz" }
        val op = PackSentences.newItemOp("lz", uuid, name, count, PackLz.lzItemData(diagram), engine.me.value?.name)
        if (!made(state.uuid, op)) return@withContext null
        diagrams.open(localId)
        localId
    }

    /**
     * A new, empty route set in the open pack, opened in the route session (usePackRoutes' `createItem`): called [name], or "ROUTES n" when that is
     * blank. Its local id; null when no pack is open, or when the pack would not take it (and the person is told why).
     */
    override suspend fun createRouteSet(name: String?): String? = withContext(main) {
        newRouteSet(name)?.also { routes.open(it) }
    }

    /** A new, empty route set called [name], left closed (usePackRoutes' `createItem` before a route is moved into it). */
    override suspend fun makeRouteSet(name: String): String? = withContext(main) { newRouteSet(name) }

    // A new, empty route set in the open pack, named [name] or "ROUTES n": its local id, or null when no pack is open or it would not take it (and the person is told).
    private suspend fun newRouteSet(name: String?): String? {
        val state = engine.open.value ?: return null
        val uuid = PackSentences.packItemId("route", UUID.randomUUID().toString())
        val localId = PackRef.localId(state.uuid, uuid)
        val data = JsonObject(linkedMapOf("version" to JsonPrimitive(1), "routes" to JsonArray(emptyList())))
        val count = state.items.count { it.kind == "route" }
        val op = PackSentences.newItemOp("route", uuid, name, count, data, engine.me.value?.name)
        return localId.takeIf { made(state.uuid, op) }
    }

    /**
     * The pack's control measures, opened in their session: the item already there (`packMeasuresFor`: one with no routes, with lines or called
     * [SetLines.MEASURES_NAME], so one emptied is used again), else a new one, made with the web's history sentence (*started the pack's control measures*).
     * Its local id; null when no pack is open or the pack would not take it (and the person is told why).
     */
    override suspend fun openMeasures(): String? = withContext(main) {
        val session = measures ?: return@withContext null
        val state = engine.open.value ?: return@withContext null
        session.active.value?.id?.takeIf { PackRef.parse(it)?.pack == state.uuid }?.let { return@withContext it }
        state.items.firstOrNull { it.kind == "route" && SetLines.isMeasures(it.data, it.name == SetLines.MEASURES_NAME) }?.let { item ->
            val localId = PackRef.localId(state.uuid, item.uuid)
            return@withContext localId.takeIf { session.open(it) }
        }
        val uuid = PackSentences.packItemId("route", UUID.randomUUID().toString())
        val localId = PackRef.localId(state.uuid, uuid)
        val data = JsonObject(linkedMapOf("version" to JsonPrimitive(1), "routes" to JsonArray(emptyList())))
        val count = state.items.count { it.kind == "route" }
        val create = PackSentences.newItemOp("route", uuid, SetLines.MEASURES_NAME, count, data, engine.me.value?.name)
        val op = JsonObject(LinkedHashMap(create).apply { put("summary", JsonPrimitive(PackSentences.measuresCreateSummary(engine.me.value?.name, SetLines.MEASURES_NAME))) })
        if (!made(state.uuid, op)) return@withContext null
        session.open(localId)
        localId
    }

    /**
     * Closes item [itemUuid] of the open pack in its editor, if it is open there; it stays in the pack (the web's "Close here"). Its last change
     * goes to the pack first ([DocumentSession.closeIfOpen]), and a save that fails is thrown once it is closed.
     */
    override suspend fun closeItem(itemUuid: String) {
        withContext(main) {
            val pack = engine.open.value?.uuid ?: return@withContext
            val localId = PackRef.localId(pack, itemUuid)
            diagrams.closeIfOpen(localId)
            routes.closeIfOpen(localId)
            measures?.closeIfOpen(localId)
            threats.hide(localId)
        }
    }

    /**
     * *Close here* (the web's `usePackWorkspace.closeItem`): item [itemUuid] closed in its editor, its last change sent first ([closeItem]), and a route set
     * with nothing in it then taken out of the pack for everyone, with the history's sentence ([PackSentences.emptySetOp]: *removed the empty route set*): an
     * empty set is nobody's work (the owner's call of 2026-12-06). Whether it is empty is asked of what this person sees ([seenData]: the editor's document
     * while it is open in one), and again of the pack once it is closed. Never in a pack that would refuse it (read-only, still loading, paused, gone):
     * there it is only closed. Whether it left the pack; a removal the pack would not take is told ([PackNotice.Refused]) and it stays, closed here.
     */
    override suspend fun closeHere(itemUuid: String): Boolean = withContext(main) {
        val state = engine.open.value ?: return@withContext false
        val item = state.item(itemUuid)
        val removable = item != null && item.kind == "route" && state.session != null && !state.readOnly &&
            state.status != PackStatus.PAUSED && state.status != PackStatus.GONE && PackRoutes.holdsNothing(seenData(itemUuid))
        closeItem(itemUuid)
        if (!removable) return@withContext false
        // What it sent as it closed may be something after all; so may what someone else did meanwhile.
        val now = engine.open.value?.takeIf { it.uuid == state.uuid }?.item(itemUuid) ?: return@withContext false
        if (!PackRoutes.holdsNothing(now.data)) return@withContext false
        made(state.uuid, PackSentences.emptySetOp(itemUuid, now.name, engine.me.value?.name))
    }

    /**
     * Renames item [itemUuid] of the open pack for everyone in it, with the history's sentence (the web's rename dialog: the name trimmed and in
     * capitals, as every name in a pack is). Null once it is on its way; else why not: `bad_name` for a blank name or one past the server's 100
     * characters (never cut here: the person chose it), `same_name`, `missing` (no pack open, or no such item), or the engine's refusal
     * (`read_only`, `loading`, `paused`, …). An item open in an editor takes the new name from the pack, as it takes anyone's.
     */
    suspend fun renameItem(itemUuid: String, name: String): String? = withContext(main) {
        val state = engine.open.value ?: return@withContext MISSING
        val item = state.item(itemUuid) ?: return@withContext MISSING
        val to = trimJs(name).uppercase()
        if (to.isEmpty() || to.codePointCount(0, to.length) > MAX_NAME) return@withContext BAD_NAME
        if (to == item.name) return@withContext SAME_NAME
        val op = JsonObject(
            linkedMapOf(
                "type" to JsonPrimitive("item.rename"),
                "item" to JsonPrimitive(itemUuid),
                "name" to JsonPrimitive(to),
                "summary" to JsonPrimitive(PackSentences.renameSummary(engine.me.value?.name, item.name, to)),
            ),
        )
        engine.edit(state.uuid, listOf(op))
    }

    /**
     * Writes whatever of the open pack the editors hold now (a change still in the session's pause), so it is on its way to the pack: before the pack is
     * finished, which would refuse it. Throws when a save failed.
     */
    suspend fun flushOpen() = withContext(main) {
        val pack = engine.open.value?.uuid ?: return@withContext
        if (diagrams.active.value?.id?.let(PackRef::parse)?.pack == pack) diagrams.flush()
        if (routes.active.value?.id?.let(PackRef::parse)?.pack == pack) routes.flush()
        if (measures?.active?.value?.id?.let(PackRef::parse)?.pack == pack) measures.flush()
        threats.flush()
    }

    /**
     * Item [itemUuid] of the open pack as this person sees it, as the pack's data: the editor's document while it is open in one, as its next change would
     * send it (a change the pack has not taken, or holds back while it is paused, included; each person's own fields not), else the pack's own view of it.
     * Null when the open pack has no such item. What a copy saved to the Library is made from.
     */
    suspend fun seenData(itemUuid: String): JsonElement? = withContext(main) {
        val state = engine.open.value ?: return@withContext null
        val item = state.item(itemUuid) ?: return@withContext null
        val localId = PackRef.localId(state.uuid, itemUuid)
        shown(diagrams, lzItems, localId, item) ?: shown(routes, routeItems, localId, item)
            ?: measures?.items?.let { shown(measures, it, localId, item) } ?: threats.shown(localId, item) ?: item.data
    }

    private fun <D : Any> shown(session: DocumentSession<D>, items: PackItemStore<D>, localId: String, item: PackItemView): JsonElement? {
        val document = session.active.value?.takeIf { items.idOf(it) == localId } ?: return null
        return items.kind.docOf(document, items.baseline(localId)?.carryFrom ?: item.data)
    }

    /**
     * Removes item [itemUuid] from the open pack, for everyone in it (the web's "Remove from pack"): closed in its editor first, so its last change
     * reaches the pack before it goes and nothing of it is kept as the person's own, then deleted with the history's sentence. Null once it is
     * on its way; else why not, as [renameItem] says it.
     */
    override suspend fun removeItem(itemUuid: String): String? = withContext(main) {
        val state = engine.open.value ?: return@withContext MISSING
        val item = state.item(itemUuid) ?: return@withContext MISSING
        // What the pack would refuse is refused before anything is closed: closing first would set the item aside, and, paused, keep its last change
        // as the person's own, for a removal that then never happens.
        when {
            state.session == null -> return@withContext "loading"
            state.status == PackStatus.PAUSED -> return@withContext "paused"
            state.status == PackStatus.GONE -> return@withContext "gone"
            state.readOnly -> return@withContext "read_only"
        }
        closeItem(itemUuid)
        engine.edit(state.uuid, listOf(PackSentences.deleteItemOp(itemUuid, item.name, engine.me.value?.name)))
    }

    // [op] made in [pack], on the device once this returns true; false, with the person told why, when the pack would not take it.
    private suspend fun made(pack: String, op: JsonObject): Boolean {
        val refused = engine.edit(pack, listOf(op)) ?: return true
        tell(PackNotice.Refused(pack, null, refused))
        return false
    }

    // Closes what is open in the editors of a pack other than [staying] (any pack, for none): their last change goes to their pack first. Each
    // is closed whatever became of the other's save ([DocumentSession.close] always closes); the first save that failed is given back.
    private suspend fun leave(staying: String?): Exception? {
        var failed: Exception? = null
        suspend fun close(id: String?, session: DocumentSession<*>) {
            if (id == null || !leaving(id, staying)) return
            try {
                session.closeIfOpen(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (failed == null) failed = e
            }
        }
        close(diagrams.active.value?.id, diagrams)
        close(routes.active.value?.id, routes)
        measures?.let { close(it.active.value?.id, it) }
        try {
            threats.leaving(staying)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (failed == null) failed = e
        }
        return failed
    }

    private fun leaving(id: String, staying: String?): Boolean = PackRef.parse(id)?.let { it.pack != staying } ?: false

    private fun tell(notice: PackNotice) {
        editors.tryEmit(notice)
    }

    companion object {
        /** No pack is open, or it has no such item. */
        const val MISSING = "missing"

        /** A name that is blank, or longer than the server takes. */
        const val BAD_NAME = "bad_name"

        /** The name it has already. */
        const val SAME_NAME = "same_name"

        /** The most characters a pack item's name may have (the server's column). */
        const val MAX_NAME = 100

        // JavaScript's trim, as the web's rename dialog trims: Unicode's spaces and the byte order mark go, the information separators stay.
        private fun trimJs(text: String): String = text.trim { (it.isWhitespace() && it !in '\u001C'..'\u001F') || it == '\uFEFF' }
    }
}
