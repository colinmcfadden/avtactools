package app.ezpztac.missionpacks

import app.ezpztac.model.RoutePlan
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

/**
 * A set of sketched routes as a mission pack item: the web's `packRoutes.js`, held to `contracts/fixtures/packs/shared.json` and
 * `describe.json`. Its data is what the library saves for sketched routes (`{version: 1, routes}`), less what is each person's own:
 * which routes they have hidden, and the set the web's sketch files them under (`visible`, `setId`).
 */
public object PackRoutes {
    public val OWN_ROUTE_FIELDS: List<String> = listOf("visible", "setId")

    // The palette a route with no colour is given one from, by its id (useRouteSketch's colorFor): the web's ROUTE_COLORS.
    private val COLORS = listOf("#FF453A", "#0A84FF", "#32D74B", "#FFD60A", "#BF5AF2", "#FF9F0A", "#64D2FF", "#FF375F")

    private val json = Json { encodeDefaults = true }

    // defaultRoutePlan() with no profile: the UH-60L's, as RoutePlan's defaults are.
    private val DEFAULT_PLAN: JsonObject = json.encodeToJsonElement(RoutePlan.serializer(), RoutePlan()).jsonObject

    // `{...route}` without each person's own fields.
    private fun withoutOwn(route: JsonElement?): JsonObject {
        val fields = Js.spread(route)
        OWN_ROUTE_FIELDS.forEach { fields.remove(it) }
        return JsonObject(fields)
    }

    // -- A route set with nothing in it --------------------------------------------------------------------------------------

    /**
     * What *Close here* is called on a pack's route set with nothing in it, which takes it out of the pack for everyone (the web's `CLOSING_EMPTY`, the owner's
     * call of 2026-12-06: an empty set is nobody's work).
     */
    public const val CLOSING_EMPTY: String = "Close and remove from pack"

    /** Whether a route set's [data] holds nothing: no route, FLOT or phase line, each counted as JavaScript counts a list (`holdsNothing`). */
    public fun holdsNothing(data: JsonElement?): Boolean {
        val doc = data as? JsonObject
        return lengthOf(doc?.get("routes")) == 0 && lengthOf(doc?.get("flots")) == 0 && lengthOf(doc?.get("phaseLines")) == 0
    }

    // -- A Library route set added into a set the pack has ---------------------------------------------------------------------

    /** The name a pack's control measures are made under (the web's `MEASURES_NAME`). */
    public const val MEASURES_NAME: String = "CONTROL MEASURES"

    /** A route set of a pack a Library set can join: its uuid, its name and how many routes it holds. */
    public data class RouteSetChoice(val uuid: String, val name: String, val routeCount: Int)

    // The elements of a list that are objects with an id (null included, as `id !== undefined`).
    private fun objectsWithIds(list: JsonElement?): List<JsonObject> =
        (list as? JsonArray).orEmpty().filterIsInstance<JsonObject>().filter { it.containsKey("id") }

    private fun lengthOf(list: JsonElement?): Int = (list as? JsonArray)?.size ?: 0

    // Whether a pack's item is its control measures (`isMeasuresItem`): a route item with no routes, holding lines or named for them.
    private fun isMeasuresItem(item: JsonObject): Boolean {
        if ((item["kind"] as? JsonPrimitive)?.takeIf { it.isString }?.content != "route") return false
        val data = item["data"] as? JsonObject
        val named = (item["name"] as? JsonPrimitive)?.takeIf { it.isString }?.content == MEASURES_NAME
        return lengthOf(data?.get("routes")) == 0 && (named || lengthOf(data?.get("flots")) + lengthOf(data?.get("phaseLines")) > 0)
    }

    /**
     * The route sets of a pack a Library set can be added into (`packRouteSetsOf`), [items] as the pack has them (`{uuid, kind, name,
     * data}`): every route set but its control measures, in order, each with its routes that are objects with an id.
     */
    public fun routeSetsOf(items: List<JsonObject>): List<RouteSetChoice> = items
        .filter { (it["kind"] as? JsonPrimitive)?.content == "route" && !isMeasuresItem(it) }
        .map { item ->
            RouteSetChoice(
                uuid = (item.getValue("uuid") as JsonPrimitive).content,
                name = (item["name"] as? JsonPrimitive)?.content.orEmpty(),
                routeCount = objectsWithIds((item["data"] as? JsonObject)?.get("routes")).size,
            )
        }

    /**
     * The operations that add a Library route set ([data], its saved document) into the pack's route set [into] in place of a set of its own
     * (`routesIntoSetOps`, the owner's request of 2026-12-06), held to describe.json. Its routes go after the set's own, in order, each under
     * `newId("sketch")` and without each person's own fields; its FLOTs and phase lines go to the pack's control measures, which are made for
     * them (`newId("rt")`) where it has none, each keeping its id unless that list holds it (`newId("flot")`, `newId("pl")`).
     */
    public fun routesIntoSetOps(
        data: JsonElement?,
        recordName: String?,
        into: RouteSetChoice,
        items: List<JsonObject>,
        actor: String?,
        newId: (String) -> String,
    ): List<JsonObject> {
        val doc = data as? JsonObject
        val routes = objectsWithIds(doc?.get("routes"))
        val flots = objectsWithIds(doc?.get("flots"))
        val phaseLines = objectsWithIds(doc?.get("phaseLines"))
        val target = items.firstOrNull { (it["uuid"] as? JsonPrimitive)?.content == into.uuid }
        val ops = mutableListOf<JsonObject>()
        val said = PackSentences.routesIntoSummary(actor, recordName, into.name)
        var after: JsonElement = objectsWithIds((target?.get("data") as? JsonObject)?.get("routes")).lastOrNull()?.get("id") ?: JsonNull
        routes.forEach { route ->
            val id = JsonPrimitive(newId("sketch"))
            ops += insertOp(into.uuid, "routes", after, JsonObject(withoutOwn(route).toMutableMap().apply { put("id", id) }), said)
            after = id
        }
        if (flots.isEmpty() && phaseLines.isEmpty()) return ops
        val measures = items.firstOrNull(::isMeasuresItem)
        if (measures == null) {
            val made = linkedMapOf<String, JsonElement>("version" to JsonPrimitive(1))
            if (flots.isNotEmpty()) made["flots"] = JsonArray(flots)
            if (phaseLines.isNotEmpty()) made["phaseLines"] = JsonArray(phaseLines)
            made["routes"] = JsonArray(emptyList())
            ops += JsonObject(
                linkedMapOf(
                    "type" to JsonPrimitive("item.create"),
                    "item" to JsonPrimitive(newId("rt")),
                    "kind" to JsonPrimitive("route"),
                    "name" to JsonPrimitive(MEASURES_NAME),
                    "data" to JsonObject(made),
                    "summary" to JsonPrimitive(PackSentences.measuresCreateSummary(actor, MEASURES_NAME)),
                ),
            )
            return ops
        }
        val measuresUuid = (measures.getValue("uuid") as JsonPrimitive).content
        val lineSaid = PackSentences.linesIntoSummary(actor, recordName, (measures["name"] as? JsonPrimitive)?.content.orEmpty())
        listOf(Triple("flots", flots, "flot"), Triple("phaseLines", phaseLines, "pl")).forEach { (key, lines, prefix) ->
            val held = objectsWithIds((measures["data"] as? JsonObject)?.get(key))
            val taken = held.mapTo(mutableSetOf()) { lineKey(it.getValue("id")) }
            var last: JsonElement = held.lastOrNull()?.get("id") ?: JsonNull
            lines.forEach { line ->
                val own = line.getValue("id")
                val id = if (lineKey(own) in taken) JsonPrimitive(newId(prefix)) else own
                taken += lineKey(id)
                ops += insertOp(measuresUuid, key, last, JsonObject(LinkedHashMap(line).apply { put("id", id) }), lineSaid)
                last = id
            }
        }
        return ops
    }

    // An id as `Set.has` tells ids apart: text and numbers by Js.idKey, anything else (null) by its JSON.
    private fun lineKey(id: JsonElement): String = runCatching { Js.idKey(id) }.getOrElse { "other:$id" }

    private fun insertOp(item: String, key: String, after: JsonElement, value: JsonObject, summary: String): JsonObject = JsonObject(
        linkedMapOf(
            "type" to JsonPrimitive("insert"),
            "item" to JsonPrimitive(item),
            "path" to JsonArray(listOf(JsonPrimitive(key))),
            "after" to after,
            "value" to value,
            "summary" to JsonPrimitive(summary),
        ),
    )

    /** A set of routes, as an editor keeps them, as its pack item has them (`routeSetData`): `{version: 1, routes}` without their own fields. */
    public fun routeSetData(routes: JsonElement?): JsonObject =
        JsonObject(linkedMapOf("version" to JsonPrimitive(1), "routes" to JsonArray((routes as? JsonArray).orEmpty().map(::withoutOwn))))

    /**
     * The shared part of a route item's raw data (`sharedRouteData`): when `routes` is a list, each element that is an object (or a list,
     * which becomes an object keyed by position, as JavaScript's spread makes it) loses its own fields, and anything else is kept as it is.
     * No data is an empty object; data that is not an object is given back as it is.
     */
    public fun sharedRouteData(data: JsonElement?): JsonElement {
        if (data == null || data is JsonNull) return JsonObject(emptyMap())
        if (data !is JsonObject) return data
        val routes = data["routes"] as? JsonArray ?: return data
        return JsonObject(LinkedHashMap(data).apply { put("routes", JsonArray(routes.map(::sharedRoute))) })
    }

    private fun sharedRoute(route: JsonElement): JsonElement = if (route is JsonObject || route is JsonArray) withoutOwn(route) else route

    /**
     * Today's shape of a route item's data: the document an editor here works on, in the item's form (the web's
     * `routeSetData(routesFromItem(item, setId))`, held to shared.json's `routeShape`). Each route that is an object with an `id` (null
     * too) is restored as the web's sketch restores a set's route ([restoreSketchRoute]), less its own fields.
     *
     * **Not like the web**, in the cases shared.json marks `webBug`, and the same for an editor's document and its shape, so a set that
     * holds such a thing sends nothing for it, ever:
     *  - a route that is not an object with an `id` (null, a number, text, true, a list, an object with no id) is kept where it stands, as
     *    [sharedRouteData] has it, where the web's shape leaves it out (and its editor keeps it, or fails on it);
     *  - the set's own fields and its version are kept as they were, where the web drops them and makes the version 1 (a set with no
     *    version is given 1, as the web gives it).
     */
    public fun routeShape(data: JsonElement?): JsonObject {
        val set = data as? JsonObject
        val routes = (set?.get("routes") as? JsonArray).orEmpty().map { route ->
            if (route is JsonObject && "id" in route) withoutOwn(restoreSketchRoute(route)) else sharedRoute(route)
        }
        val fields = LinkedHashMap<String, JsonElement>()
        fields["version"] = set?.get("version") ?: JsonPrimitive(1)
        set?.forEach { (key, value) -> if (key != "routes" && key != "version") fields[key] = value }
        fields["routes"] = JsonArray(routes)
        return JsonObject(fields)
    }

    /**
     * A set's route as the web's sketch restores it from saved data (useRouteSketch's `restoreSketchRoute` for a set's route, then
     * routeCalc's `ensureRoutePlan`): its id and every field it has kept; a missing or falsy `color` the colour of its id; missing or
     * falsy `elevations` `{}`; the default plan with the route's own plan spread over it as JavaScript spreads (a value given wins whole,
     * null too); and a TOT from before clocks were set on points moved onto its point. `visible` is set, as the sketch sets it, for the
     * caller to take out.
     */
    internal fun restoreSketchRoute(route: JsonObject): JsonObject {
        val restored = Js.spread(route)
        val id = route["id"]
        restored["color"] = route["color"]?.takeIf(Js::truthy) ?: JsonPrimitive(colorFor(id))
        restored["visible"] = JsonPrimitive(true)
        restored["elevations"] = route["elevations"]?.takeIf(Js::truthy) ?: JsonObject(emptyMap())
        restored["plan"] = ensuredPlan(route)
        return JsonObject(restored)
    }

    // routeCalc's ensureRoutePlan, on JSON.
    private fun ensuredPlan(route: JsonObject): JsonObject {
        val saved = route["plan"]
        val plan = LinkedHashMap<String, JsonElement>(DEFAULT_PLAN)
        if (Js.truthy(saved)) plan.putAll(Js.spread(saved))
        val tot = Js.prop(saved, "tot")
        val time = Js.prop(tot, "time")
        if (time != null && Js.truthy(time) && !hasAnyClock(plan["perPoint"])) {
            val date = Js.prop(tot, "date")
            if (date != null && Js.truthy(date)) plan["date"] = date
            val pointId = Js.prop(tot, "pointId")
            val anchor = if (Js.truthy(pointId)) pointId else planPoints(route).firstOrNull()?.let { Js.prop(it, "id") }
            if (Js.truthy(anchor)) {
                val key = Js.text(anchor)
                val perPoint = Js.spread(plan["perPoint"])
                val entry = Js.spread(Js.prop(plan["perPoint"], key))
                entry["clock"] = time
                perPoint[key] = JsonObject(entry)
                plan["perPoint"] = JsonObject(perPoint)
            }
        }
        plan.remove("tot")
        return JsonObject(plan)
    }

    // `Object.values(plan.perPoint || {}).some((o) => o?.clock)`.
    private fun hasAnyClock(perPoint: JsonElement?): Boolean =
        Js.truthy(perPoint) && Js.values(perPoint).any { Js.truthy(Js.prop(it, "clock")) }

    // routeCalc's planPoints: the points that are not shaping and have an id. Points that are not a list, or not objects, are none.
    private fun planPoints(route: JsonObject): List<JsonObject> = (route["points"] as? JsonArray).orEmpty()
        .filterIsInstance<JsonObject>()
        .filter { !Js.strictEquals(it["kind"], SHAPING) && Js.truthy(it["id"]) }

    private val SHAPING = JsonPrimitive("shaping")

    // The same colour for the same route on every screen: each character of String(id) (its first UTF-16 unit, for one outside the
    // basic plane) folded as h = (h * 31 + unit) mod 2^32.
    private fun colorFor(id: JsonElement?): String {
        val text = Js.text(id)
        var hash = 0L
        var i = 0
        while (i < text.length) {
            hash = (hash * 31 + text[i].code) % 4_294_967_296L
            i += if (Character.isHighSurrogate(text[i]) && i + 1 < text.length && Character.isLowSurrogate(text[i + 1])) 2 else 1
        }
        return COLORS[(hash % COLORS.size).toInt()]
    }

    // -- What a change was, in words, for the pack's history ----------------------------------------------------------------

    // `new Map(list.filter((e) => e && e.id !== undefined).map((e) => [e.id, e]))`.
    private fun byId(list: JsonElement?, unique: () -> String): LinkedHashMap<String, JsonElement> {
        val map = LinkedHashMap<String, JsonElement>()
        (list as? JsonArray).orEmpty().filter { Js.truthy(it) && Js.prop(it, "id") != null }.forEach { map[Js.mapKey(Js.prop(it, "id"), unique)] = it }
        return map
    }

    private fun named(value: JsonElement?, otherwise: String): String = if (Js.truthy(value)) Js.text(value) else otherwise

    /** A phase line as the history tells it: as the web draws it (`PL RED`), and "a phase line" where its name is not words. */
    private fun phaseLine(line: JsonElement?): String {
        val name = Js.prop(line, "name")
        val words = if (name is JsonPrimitive && name.isString) Js.trim(name.content) else ""
        return if (words.isNotEmpty()) "PL $words" else "a phase line"
    }

    /**
     * One sentence for the pack's history about a change to a route set ("Sam B. moved .RP on RED 1."): `describeRouteChange`, held to
     * describe.json's `routes` cases. [before] and [after] are the set's shared data; [name] is the set's. Cut to 300 UTF-16 units,
     * never through a character.
     */
    public fun describeRouteChange(before: JsonElement?, after: JsonElement?, name: String?, actor: String?): String {
        val set = name?.takeIf { it.isNotEmpty() } ?: "the routes"
        var refs = 0
        val unique = { (refs++).toString() }
        val phrases = ArrayList<String>()
        val was = byId(Js.prop(before, "routes"), unique)
        val now = byId(Js.prop(after, "routes"), unique)
        // A route that is gone, with its points now another route's, was not removed: it was joined onto that route (the web's
        // routeSetOps.combineRoutes), all of its points or all but the first, where the two met.
        val taken = LinkedHashMap<String, Pair<JsonElement, Set<String>>>()   // the route that grew -> the one joined onto it, and the ids that came over
        val joined = HashSet<String>()                                         // the routes joined onto another
        for ((goneId, gone) in was) {
            if (goneId in now) continue
            val goneIds = byId(Js.prop(gone, "points"), unique).keys.toList()
            if (goneIds.isEmpty()) continue
            for ((id, route) in now) {
                val old = was[id]
                if (old == null || id in taken) continue
                val oldPoints = byId(Js.prop(old, "points"), unique)
                val newPoints = byId(Js.prop(route, "points"), unique)
                val carried = goneIds.filter { it in newPoints && it !in oldPoints }
                if (carried.isNotEmpty() && carried.size >= goneIds.size - 1) {
                    taken[id] = gone to carried.toSet()
                    joined += goneId
                    break
                }
            }
        }
        for ((id, route) in now) {
            val label = named(Js.prop(route, "name"), "a route")
            val old = was[id]
            if (old == null) {
                phrases += "added the route $label to $set"
                continue
            }
            val onto = taken[id]
            if (onto != null) {
                val goneName = Js.prop(onto.first, "name")
                phrases += "combined ${if (Js.truthy(goneName)) "the route ${Js.text(goneName)}" else "a route"} into $label"
            }
            val oldName = Js.prop(old, "name")
            if (!Js.sameValue(oldName, Js.prop(route, "name"))) {
                phrases += if (Js.truthy(oldName)) "renamed the route ${Js.text(oldName)} to $label" else "named a route $label"
            }
            if (!Js.sameValue(Js.prop(old, "color"), Js.prop(route, "color"))) phrases += "changed the colour of $label"
            val oldPoints = byId(Js.prop(old, "points"), unique)
            val newPoints = byId(Js.prop(route, "points"), unique)
            for ((pointId, point) in newPoints) {
                val previous = oldPoints[pointId]
                val pointName = named(Js.prop(point, "name"), "a point")
                when {
                    previous == null -> if (onto == null || pointId !in onto.second) phrases += "added $pointName to $label"
                    !Js.sameValue(Js.prop(previous, "lat"), Js.prop(point, "lat")) || !Js.sameValue(Js.prop(previous, "lon"), Js.prop(point, "lon")) ->
                        phrases += "moved $pointName on $label"
                    !PackDiff.sameData(previous, point) -> phrases += "changed $pointName on $label"
                }
            }
            for ((pointId, point) in oldPoints) {
                if (pointId !in newPoints) phrases += "removed ${named(Js.prop(point, "name"), "a point")} from $label"
            }
            if (!PackDiff.sameData(Js.prop(old, "plan"), Js.prop(route, "plan"))) phrases += "changed the plan of $label"
            if (!PackDiff.sameData(Js.prop(old, "elevations"), Js.prop(route, "elevations"))) phrases += "updated the ground elevations of $label"
        }
        for ((id, route) in was) {
            if (id in now || id in joined) continue
            val routeName = Js.prop(route, "name")
            phrases += if (Js.truthy(routeName)) "removed the route ${Js.text(routeName)} from $set" else "removed a route from $set"
        }
        val flotsBefore = byId(Js.prop(before, "flots"), unique)
        val flotsAfter = byId(Js.prop(after, "flots"), unique)
        for ((id, flot) in flotsAfter) {
            val old = flotsBefore[id]
            when {
                old == null -> phrases += "added a FLOT to $set"
                Js.truthy(Js.prop(old, "flipped")) != Js.truthy(Js.prop(flot, "flipped")) -> phrases += "flipped a FLOT on $set"
                !PackDiff.sameData(Js.prop(old, "points"), Js.prop(flot, "points")) -> phrases += "moved a FLOT on $set"
            }
        }
        for (id in flotsBefore.keys) {
            if (id !in flotsAfter) phrases += "removed a FLOT from $set"
        }
        val linesBefore = byId(Js.prop(before, "phaseLines"), unique)
        val linesAfter = byId(Js.prop(after, "phaseLines"), unique)
        for ((id, line) in linesAfter) {
            val old = linesBefore[id]
            when {
                old == null -> phrases += "added ${phaseLine(line)} to $set"
                !Js.sameValue(Js.prop(old, "name"), Js.prop(line, "name")) -> phrases += "renamed ${phaseLine(old)} to ${phaseLine(line)} on $set"
                !PackDiff.sameData(Js.prop(old, "points"), Js.prop(line, "points")) -> phrases += "moved ${phaseLine(line)} on $set"
            }
        }
        for ((id, line) in linesBefore) {
            if (id !in linesAfter) phrases += "removed ${phaseLine(line)} from $set"
        }
        val what = phrases.firstOrNull() ?: "edited $set"
        return Js.cut("${actor?.takeIf { it.isNotEmpty() } ?: "Someone"} $what.", PackLz.MAX_SENTENCE)
    }
}
