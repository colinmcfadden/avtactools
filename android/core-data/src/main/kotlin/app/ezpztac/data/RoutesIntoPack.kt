package app.ezpztac.data

import app.ezpztac.missionpacks.PackApi
import app.ezpztac.missionpacks.PackEngine
import app.ezpztac.missionpacks.PackItemView
import app.ezpztac.missionpacks.PackRoutes
import app.ezpztac.missionpacks.PackSessions
import app.ezpztac.missionpacks.PackState
import app.ezpztac.sync.RecordKind
import app.ezpztac.sync.SyncRepository
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/** What adding a Library route set's routes into one of a pack's route sets came to ([RoutesInto.addInto]). */
sealed interface IntoOutcome {
    /** In the set. */
    data object Added : IntoOutcome

    /** The Library item holds no route, FLOT or phase line to add. */
    data object NothingToAdd : IntoOutcome

    /** It is no longer in the Library. */
    data object Gone : IntoOutcome

    /** It is open, and its last change could not be written. */
    data object Unsaved : IntoOutcome

    /** The set chosen is no longer in that pack (removed since it was listed): nothing was added, and choosing again is safe. */
    data object SetGone : IntoOutcome

    /** The open pack would not take it: [reason] is the engine's (`read_only`, `loading`, `paused`, `gone`, `closed`, or a malformed operation's). */
    data class Refused(val reason: String) : IntoOutcome
}

/**
 * A Library route set added to a pack into one of the route sets it has, in place of a set of its own (the owner's request of 2026-12-06; the web's
 * `RouteSetChoice` and `addRoutesInto`).
 */
interface RoutesInto {
    /** The route sets of pack [pack] a Library set can join, for account [user] (`PackRoutes.routeSetsOf`): the open pack's as the device holds it, another's as the server has it. */
    suspend fun setsOf(pack: String, user: Int): List<PackRoutes.RouteSetChoice>

    /** Adds the routes of Library route set [uuid] into [into] of pack [pack], for account [user]. A refusal from the server is thrown, as the call throws it. */
    suspend fun addInto(pack: String, uuid: String, into: PackRoutes.RouteSetChoice, user: Int): IntoOutcome
}

/**
 * [RoutesInto] over the pack engine and the server ([PackRoutes.routesIntoSetOps], held to `describe.json`). The routes are the Library record as this person
 * sees it: the open document written first, then read from the device (the web reads the server's copy, which a change not yet uploaded is not in). Into
 * the open pack they are an edit like any other, after whatever the editors hold of it ([flushOpen]), so they go in after the set's last route as the person
 * sees it. Into another pack the operations are sent to it straight (`POST /api/packs/<uuid>/ops`), each with an id of its own, and kept until the pack
 * has taken them all: trying again after an answer that was lost sends the same operations, which the server answers from its log, so the routes never go
 * in twice. Taken but not applied means the set went from the pack meanwhile ([IntoOutcome.SetGone]).
 */
class RoutesIntoPack(
    private val records: SyncRepository,
    private val open: OpenWrites,
    private val engine: PackEngine,
    private val api: PackApi,
    /** Writes whatever of the open pack the editors hold now (`PackWorkspace.flushOpen`). */
    private val flushOpen: suspend () -> Unit,
    /** A new id in a pack: a route's (`sketch`), a line's (`flot`, `pl`) or an item's (`rt`), as the web makes them. */
    private val newId: (String) -> String = { prefix -> "$prefix-${UUID.randomUUID()}" },
    /** An operation's `client_op_id` for the server (printable ASCII, 64 characters at most). */
    private val newOpId: () -> String = { UUID.randomUUID().toString() },
) : RoutesInto {
    /** The batches made for a Library set going into another pack's set (account, pack, set, record), kept until the pack has taken them. */
    private val kept = ConcurrentHashMap<String, List<List<JsonObject>>>()

    override suspend fun setsOf(pack: String, user: Int): List<PackRoutes.RouteSetChoice> {
        openState(pack, user)?.let { state -> return routeSetsOf(state) }
        return PackRoutes.routeSetsOf(itemsOf(api.getPack(pack, user)))
    }

    override suspend fun addInto(pack: String, uuid: String, into: PackRoutes.RouteSetChoice, user: Int): IntoOutcome {
        if (openState(pack, user) != null) return intoOpen(pack, uuid, into, user)
        val key = listOf(user, pack, into.uuid, uuid).joinToString("|")
        val batches = kept[key] ?: run {
            val record = when (val read = recordOf(uuid)) {
                is Read.Found -> read
                is Read.Not -> return read.why
            }
            val items = itemsOf(api.getPack(pack, user))
            if (PackRoutes.routeSetsOf(items).none { it.uuid == into.uuid }) return IntoOutcome.SetGone
            val ops = ops(record, into, items, user).ifEmpty { return IntoOutcome.NothingToAdd }
                .map { JsonObject(LinkedHashMap(it).apply { put("client_op_id", JsonPrimitive(newOpId())) }) }
            ops.chunked(PackSessions.MAX_BATCH).also { kept[key] = it }
        }
        for (ops in batches) {
            val answer = api.sendOps(pack, JsonObject(mapOf("ops" to JsonArray(ops))), user)
            // Taken, but not applied: the set went from the pack meanwhile. Nothing is sent again.
            val results = (answer["results"] as? JsonArray).orEmpty()
            if (results.any { ((it as? JsonObject)?.get("status") as? JsonPrimitive)?.contentOrNull != "applied" }) {
                kept.remove(key)
                return IntoOutcome.SetGone
            }
        }
        kept.remove(key)
        return IntoOutcome.Added
    }

    // Into the open pack: its editors' last change first, so the routes go in after the set's last route as the person sees it, then one edit.
    private suspend fun intoOpen(pack: String, uuid: String, into: PackRoutes.RouteSetChoice, user: Int): IntoOutcome {
        val record = when (val read = recordOf(uuid)) {
            is Read.Found -> read
            is Read.Not -> return read.why
        }
        flushOpen()
        val state = openState(pack, user) ?: return IntoOutcome.Refused("closed")
        val items = state.items.map(::packItemJson)
        if (PackRoutes.routeSetsOf(items).none { it.uuid == into.uuid }) return IntoOutcome.SetGone
        val ops = ops(record, into, items, user).ifEmpty { return IntoOutcome.NothingToAdd }
        return engine.edit(pack, ops)?.let(IntoOutcome::Refused) ?: IntoOutcome.Added
    }

    private fun ops(record: Read.Found, into: PackRoutes.RouteSetChoice, items: List<JsonObject>, user: Int): List<JsonObject> =
        PackRoutes.routesIntoSetOps(record.data, record.name, into, items, engine.me.value?.takeIf { it.id == user }?.name, newId)

    /** A Library route set as read for adding: its name and document, or why not. */
    private sealed interface Read {
        data class Found(val name: String, val data: JsonElement) : Read
        data class Not(val why: IntoOutcome) : Read
    }

    // Route set [uuid] as the person sees it: its open document written first (one that cannot be is not added in an older version).
    private suspend fun recordOf(uuid: String): Read {
        val id = try {
            open.write(RecordKind.ROUTE, uuid)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            return Read.Not(IntoOutcome.Unsaved)
        }
        val record = records.record(RecordKind.ROUTE, id) ?: return Read.Not(IntoOutcome.Gone)
        return Read.Found(record.name, record.data)
    }

    // The open pack, when it is [pack] and the device holds it for [user].
    private fun openState(pack: String, user: Int) =
        engine.open.value?.takeIf { it.uuid == pack && it.session != null && engine.me.value?.id == user }

    private fun itemsOf(pack: JsonObject): List<JsonObject> = (pack["items"] as? JsonArray).orEmpty().filterIsInstance<JsonObject>()
}

/** The route sets of the open pack [state] a Library set can join, as the device holds them (`packRouteSetsOf`): every route set but its control measures. */
fun routeSetsOf(state: PackState): List<PackRoutes.RouteSetChoice> = PackRoutes.routeSetsOf(state.items.map(::packItemJson))

// An item as the pack's JSON has it (`{uuid, kind, name, data}`), for the ports that read the web's items.
private fun packItemJson(item: PackItemView): JsonObject = JsonObject(
    linkedMapOf("uuid" to JsonPrimitive(item.uuid), "kind" to JsonPrimitive(item.kind), "name" to JsonPrimitive(item.name), "data" to item.data),
)
