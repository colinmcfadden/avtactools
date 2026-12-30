import CoreJS
import CoreMissionPacks
import CoreNetwork
import Foundation
import Observation

/// The Pack panel's words, the web's (PackPanel.jsx, usePackWorkspace.jsx, time.js), with times in the person's zone.
public enum PackPanelWords {
    /// The headings items are grouped under, in the web's order; a kind this version does not know is left out.
    public static let groups = [
        ("lz", "LZ/PZ"), ("route", "Routes"), ("pointset", "Point sets"), ("threatset", "Threats"), ("document", "Documents"),
        ("maplayer", "Map layers"),
    ]

    private static let reasonWords = [
        "item_missing": "the item had already been removed", "target_missing": "what it changed had already been removed",
        "item_exists": "the same item had already been added", "element_exists": "the same thing had already been added",
        "not_an_array": "the item had changed shape under it", "not_an_object": "the item had changed shape under it",
    ]
    private static let refusedWords = [
        "read_only": "you can only look at this pack, so changes are not saved to it", "gone": "the pack is no longer available",
        "loading": "the pack is still opening", "closed": "no pack is open", "empty_point_set": "a point set needs at least one point",
        "mission_brief_off": "mission briefs are not turned on for your account",
        "threats_off": "saved threats are not turned on for your account", "paused": "sending to the pack is paused for now",
        "missing": "it is no longer in the pack", "not_kept": "this device could not keep it",
    ]
    private static let lostWords = [
        "pack_finished": "the pack was finished", "read_only": "you can only look at it now", "gone": "it is no longer available to you",
        "signed_out": "you signed out before they were sent", "item_too_large": "an item would be larger than a pack can hold (5 MB)",
    ]

    /// "1 member", "1,234 points".
    public static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        var text = ""
        for (i, digit) in String(n).reversed().enumerated() { text = String(digit) + (i > 0 && i % 3 == 0 ? "," : "") + text }
        return "\(text) \(n == 1 ? one : many ?? one + "s")"
    }

    public static func subtitle(_ role: String?) -> String {
        "Mission Pack · you are \(["owner": "the owner", "editor": "an editor", "viewer": "a viewer"][role ?? ""] ?? "a member")"
    }

    /// When an item last changed: "just now", "4 min ago" within the hour, "13:21" earlier today, else "Oct 4". **Not like the web**,
    /// whose clock time can be yesterday's.
    public static func when(_ iso: String?, zone: TimeZone = .current, now: Date = Date()) -> String {
        guard let at = PackFacts.instant(iso) else { return "" }
        let minutes = Int((now.timeIntervalSince(at) / 60 + 0.5).rounded(.down))
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        return calendar(zone).isDate(at, inSameDayAs: now)
            ? PackFacts.clockTime(at, zone: zone) : PackFacts.shortDate(at, zone: zone, now: now)
    }

    /// The history's day headings.
    static func day(_ at: Date, zone: TimeZone, now: Date) -> String {
        let calendar = calendar(zone)
        if at > now || calendar.isDate(at, inSameDayAs: now) { return "Earlier today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(at, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return PackFacts.shortDate(at, zone: zone, now: now)
    }

    static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// What an item holds (the web's `itemDetail`): "2 routes", "1 FLOT · 2 phase lines", "1,234 points"; nothing for an LZ/PZ.
    public static func detail(_ item: PackItemView) -> String? {
        func size(_ key: String) -> Int { item.data[key]?.arrayValue?.count ?? 0 }
        switch item.kind {
        case "route":
            let (routes, flots, lines) = (size("routes"), size("flots"), size("phaseLines"))
            if routes == 0, flots + lines > 0 {
                return [flots > 0 ? count(flots, "FLOT") : nil, lines > 0 ? count(lines, "phase line") : nil].compactMap { $0 }
                    .joined(separator: " · ")
            }
            return count(routes, "route")
        case "pointset": return count(item.data.arrayValue?.count ?? 0, "point")
        case "threatset": return count(size("threats"), "threat")
        case "document": return DocumentInfo(item.data).flatMap { $0.detail.isEmpty ? nil : $0.detail }
        default: return nil
        }
    }

    public static func kind(_ kind: String) -> String {
        [
            "lz": "LZ/PZ", "route": "route set", "pointset": "point set", "threatset": "threat set", "document": "document",
            "maplayer": "map layer",
        ][kind] ?? "item"
    }

    /// The history's line for `event`: who first, then what; a skipped edit says why it changed nothing.
    static func line(_ event: PackEvent, _ itemName: String?) -> (lead: String, rest: String) {
        if event.status == "skipped" {
            let why = event.reason.flatMap { reasonWords[$0] } ?? "it no longer applied"
            let what = event.summary.isEmpty ? "" : " (\(event.summary.hasSuffix(".") ? String(event.summary.dropLast()) : event.summary))"
            return ("Edit skipped:", " \(why). \(PackFacts.shortName(event.actor.name))’s change was not applied\(what).")
        }
        let summary =
            event.summary.isEmpty ? "\(PackFacts.shortName(event.actor.name)) changed \(itemName ?? "the pack")." : event.summary
        let actor = event.actor.name
        if !actor.isEmpty, event.actor.id != nil, summary.hasPrefix(actor) { return (actor, String(summary.dropFirst(actor.count))) }
        return ("", summary)
    }

    /// Where a line of the history happened: the item's name, else the last name an operation of it gave the item, else "Removed item";
    /// "Members" or "Pack" for the pack's own.
    static func place(_ line: [PackEvent], _ itemName: String?) -> String {
        guard let event = line.last else { return "" }
        if event.item != nil { return itemName ?? line.compactMap { $0.op["name"]?.stringValue }.last ?? "Removed item" }
        return event.type.hasPrefix("member") || event.type.hasPrefix("invite") ? "Members" : "Pack"
    }

    static func why(_ reason: String) -> String { refusedWords[reason] ?? "the pack would not take it" }

    /// What a notice says, in a toast; nil for what is said elsewhere (a pack gone, or paused). `stillOpen`: that pack is still open and
    /// there, since an item also leaves the editor when its pack goes, which is not its removal.
    public static func notice(_ notice: PackNotice, pack name: String?, stillOpen: Bool = true) -> PackToast? {
        let pack = name ?? "the pack"
        switch notice {
        case .refused(_, _, let reason): return PackToast("That change was not saved to the pack: \(why(reason)).")
        case .itemRemoved(_, _, let item, let kept):
            if stillOpen {
                return PackToast(
                    "“\(item)” was removed from the pack."
                        + (kept.map { " Your changes to it are in your Library as “\($0.name)”." } ?? ""),
                    library: kept?.kind)
            }
            return kept.map { PackToast("Your changes to “\(item)” are in your Library as “\($0.name)”.", library: $0.kind) }
        case .kept(_, let packName, let saved, let reasons):
            let what = saved.count == 1 ? "A change" : "\(saved.count) changes"
            let why = reasons.sorted().compactMap { lostWords[$0] }.first ?? "the pack would not take them"
            let names = saved.map { "“\($0.name)”" }.joined(separator: ", ")
            let place =
                saved.isEmpty ? "" : saved.count == 1 ? " It is in your Library as \(names)." : " They are in your Library: \(names)."
            return PackToast("\(what) to \(packName ?? pack) could not be saved: \(why).\(place)", library: saved.first?.kind)
        case .dropped(_, let count, let reasons):
            let what = count == 1 ? "One of your changes was" : "\(count) of your changes were"
            let why = reasons.sorted().compactMap { lostWords[$0] }.first ?? "the pack would not take them"
            return PackToast(
                "\(what) not taken by \(pack): \(why). Keep your version from the Pack panel; it goes to your Library when you leave the pack anyway."
            )
        case .nothingToKeep(_, _, let reason):
            return PackToast("A change could not be kept: \(refusedWords[reason] ?? "there was nothing to keep").")
        case .ownSkipped(_, let count):
            return PackToast(
                (count == 1 ? "One of your changes" : "\(count) of your changes")
                    + " changed nothing, as what it changed was already gone. The history says which.")
        case .gone, .paused: return nil
        }
    }

    /// The notice over a pack's items for edits it would not take: the count, then why and what to do.
    public static func dropped(_ dropped: [OpenPackFacts.Dropped]) -> (String, String) {
        let reasons = Set(dropped.map(\.reason))
        let one = dropped.count == 1
        let what = one ? "One of your changes was not taken." : "\(dropped.count) of your changes were not taken."
        let why: String
        if reasons.contains("pack_finished") || reasons.contains("read_only") {
            why = "The pack was finished, or you can only view it now."
        } else if let words = reasons.sorted().compactMap({ lostWords[$0] }).first {
            why = words.prefix(1).uppercased() + words.dropFirst() + "."
        } else {
            why = "The pack would not take \(one ? "it" : "them")."
        }
        return (what, "\(why) Keep your version so the work is not lost.")
    }
}

/// One item of the pack in the panel.
public struct PackItemRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var name: String
    /// Someone else changed it since this person looked.
    public var isNew: Bool
    public var who: PackPersonFacts?
    /// "2 routes · Sam B. · 4 min ago".
    public var meta: String
    public var fromLibrary: Bool
    /// What became of the original: `changed`, `deleted`, or nil.
    public var original: String?
    public var openBy: String
    public var openHere: Bool
    public var canOpen: Bool
    /// Its *Close here* takes it out of the pack: a route set with nothing in it, for an editor.
    public var closingRemoves: Bool
}

public struct PackItemGroup: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var items: [PackItemRow]
}

/// One change of the history: `lead` stands out (who did it, or "Edit skipped:"), then `rest`; `meta` is when and on what.
public struct PackHistoryRow: Identifiable, Equatable, Sendable {
    public var id: Int
    public var who: PackPersonFacts?
    public var lead: String
    public var rest: String
    public var skipped: Bool
    public var meta: String
    public var fresh: Bool
}

public struct PackHistoryGroup: Identifiable, Equatable, Sendable {
    public var id: String { title }
    public var title: String
    public var fresh: Bool
    public var rows: [PackHistoryRow]
}

/// The Pack panel (Android's `PackPanelViewModel`; the web's PackPanel): the open pack's items by kind with what changed since this
/// person looked, and its history, newest first. What happens to the packs and the items open in the editors is said in `toasts`.
@MainActor
@Observable
public final class PackPanelModel {
    public enum Tab: Sendable { case items, history }
    public enum Kind: Sendable { case lz, routes, threats, point }

    public var tab: Tab = .items { didSet { if tab != oldValue { syncHistory() } } }
    /// The history's filters: a person's id, an item's uuid; nil for all.
    public var person: Int?
    public var item: String?
    /// Whether this person is looking at the panel now: only then does "seen" move.
    public var looking = false { didSet { if looking != oldValue { look() } } }
    /// Their version of what the pack would not take is being saved.
    public private(set) var keeping = false
    public private(set) var loading = false
    public private(set) var failed = false
    private var events: [PackEvent] = []
    /// Where "new" is measured from: how far they had looked when they started looking.
    public private(set) var since: Int?
    @ObservationIgnored public let toasts = Announcer<PackToast>()

    @ObservationIgnored private let api: any PackScreensApi
    @ObservationIgnored private let workspace: PackWorkspace
    @ObservationIgnored private let home: PackHome
    @ObservationIgnored private let clock: PackClock
    @ObservationIgnored private var pack: String?
    @ObservationIgnored private var user: Int?
    @ObservationIgnored private var head = 0
    @ObservationIgnored private var seen: Int?
    @ObservationIgnored private var marking: Task<Void, Never>?
    @ObservationIgnored private var fetchedTo: Int?
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var acting = false
    @ObservationIgnored private var listening: Task<Void, Never>?

    /// Reads a document of the pack in the viewer; the app sets it.
    @ObservationIgnored public var read: (DocumentKey) -> Void = { _ in }

    static let page = 500
    static let seenDelay = 1_500

    public init(api: any PackScreensApi, workspace: PackWorkspace, home: PackHome, clock: PackClock = .system) {
        self.api = api
        self.workspace = workspace
        self.home = home
        self.clock = clock
        workspace.engine.open.onChange { [weak self] _ in self?.changed() }
        workspace.engine.me.onChange { [weak self] _ in self?.changed() }
        let notices = workspace.notices.values()
        listening = Task { [weak self] in for await notice in notices { self?.say(notice) } }
        changed()
    }

    deinit { listening?.cancel() }

    private func say(_ notice: PackNotice) {
        let open = home.open
        let ours = open?.uuid == notice.pack && open?.status != .gone
        if let toast = PackPanelWords.notice(notice, pack: ours ? open?.name : nil, stillOpen: ours) { toasts.say(toast) }
    }

    private func changed() {
        let open = home.open
        let me = workspace.engine.me.value?.id
        if open?.uuid != pack || me != user {
            (pack, user) = (open?.uuid, me)
            (tab, person, item, head) = (.items, nil, nil, 0)
            (seen, since) = (open?.seen, open?.seen)
            marking?.cancel()
            forgetHistory()
        }
        guard let open else { return }
        // The server knowing more (another device) moves the marker; the first it says is where "new" starts.
        if let server = open.seen, server > seen ?? -1 {
            seen = server
            since = since ?? server
            mark()
        }
        if open.head != head {
            head = open.head
            mark()
            syncHistory()
        }
    }

    // MARK: How far they have looked

    private func look() {
        // "New" is measured from where they were when they started looking, so the dots do not go as the marker moves.
        if looking, let seen { since = seen }
        mark()
    }

    /// While they look, the marker moves to the newest event after a moment; a failure is tried again at the next change.
    private func mark() {
        marking?.cancel()
        guard looking, let pack, let user, let seen, head > seen else { return }
        let head = head
        marking = Task { [weak self, clock, api] in
            guard (try? await clock.sleep(Self.seenDelay)) != nil, !Task.isCancelled else { return }
            guard let answer = try? await api.markSeen(pack, head, user), let self, self.pack == pack, self.user == user else { return }
            self.seen = max(self.seen ?? 0, answer)
        }
    }

    // MARK: The items

    private func isNew(_ item: PackItemView) -> Bool {
        guard let since, let seq = item.info?["seq"]?.numberValue, Int(seq.value) > since else { return false }
        return item.info?["updated_by"]?["id"]?.numberValue.map { Int($0.value) } != me
    }

    private var me: Int? { workspace.engine.open.value?.session?.me ?? user }

    /// How many items someone else changed since this person looked: a dot on History while it is not shown.
    public var newCount: Int { (workspace.glance?.items ?? []).count(where: isNew) }

    /// The pack's items by kind, as of `now`.
    public func groups(zone: TimeZone = .current, now: Date = Date()) -> [PackItemGroup] {
        guard let glance = workspace.glance else { return [] }
        return PackPanelWords.groups.compactMap { kind, title in
            let items = glance.items.filter { $0.kind == kind }
            return items.isEmpty ? nil : PackItemGroup(id: kind, title: title, items: items.map { row($0, glance, zone, now) })
        }
    }

    private func row(_ item: PackItemView, _ glance: PackGlance, _ zone: TimeZone, _ now: Date) -> PackItemRow {
        let who = item.info?["updated_by"]?.objectValue ?? item.info?["created_by"]?.objectValue
        let name = who?["name"]?.stringValue
        let id = who?["id"]?.numberValue.map { Int($0.value) }
        let at = item.info?["updated_at"]?.stringValue ?? item.info?["created_at"]?.stringValue
        let when = PackPanelWords.when(at, zone: zone, now: now)
        let by = item.pendingCreate ? "Sending…" : name.map(PackFacts.shortName)
        return PackItemRow(
            id: item.uuid, kind: item.kind, name: item.name, isNew: isNew(item),
            who: name.map { .init(user: id, name: $0, me: id != nil && id == me) },
            meta: [PackPanelWords.detail(item), by, when.isEmpty ? nil : when].compactMap { $0 }.joined(separator: " · "),
            fromLibrary: PackFacts.fromLibrary(item), original: PackFacts.original(item),
            openBy: PackFacts.hasItOpen(glance.withItOpen(item.uuid)), openHere: workspace.openItems.contains(item.uuid),
            canOpen: ["lz", "route", "threatset", "document"].contains(item.kind), closingRemoves: workspace.closingRemoves(item))
    }

    /// Opens `id` in its editor: which panel it is in, or nil when it was not opened (said in a toast).
    public func open(_ id: String) async -> Kind? {
        guard let item = workspace.state?.item(id) else { return nil }
        let later = ["pointset": "Point sets", "maplayer": "Map layers"]
        if let kind = later[item.kind] {
            toasts.say(PackToast("\(kind) from a pack do not open in this app yet."))
            return nil
        }
        if item.kind == "document" {
            read(.pack(workspace.state?.uuid ?? "", item: id))
            return nil
        }
        guard await workspace.openItem(id) else {
            toasts.say(PackToast("“\(item.name)” could not be opened."))
            return nil
        }
        return ["lz": .lz, "route": .routes, "threatset": .threats][item.kind]
    }

    /// Closes `id` here; a route set with nothing in it then leaves the pack.
    public func closeHere(_ id: String) async { await workspace.closeHere(id) }

    /// Renames `id` for everyone; why it will not do, for the field, or nil once it is on its way.
    public func rename(_ id: String, to name: String) async -> String? { await workspace.renameItem(id, to: name) }

    /// Removes `id` from the pack, for everyone in it.
    public func remove(_ id: String) async {
        if let why = await workspace.removeItem(id) { toasts.say(PackToast(why)) }
    }

    // MARK: The edits the pack would not take

    /// Keeps in this person's Library their version of what the open pack would not take, and lets those edits go.
    public func keepDropped() async {
        guard let open = home.open, !open.dropped.isEmpty, !keeping else { return }
        let user = user
        keeping = true
        let told = await workspace.engine.keepDropped(open.uuid)
        keeping = false
        guard self.user == user else { return }
        let still = home.open?.uuid == open.uuid ? home.open : nil
        guard let told else {
            if still != nil { toasts.say(PackToast("Your version could not be saved to your Library. Try again.")) }
            return
        }
        let saved = told.flatMap { notice -> [KeptOutcome.Saved] in if case .kept(_, _, let saved, _) = notice { saved } else { [] } }
        if !saved.isEmpty {
            toasts.say(
                PackToast("Saved \(saved.map { "“\($0.name)”" }.joined(separator: ", ")) to your Library", library: saved[0].kind))
        }
        for case .nothingToKeep(let pack, let key, let reason) in told {
            if let toast = PackPanelWords.notice(.nothingToKeep(pack: pack, key: key, reason: reason), pack: nil) { toasts.say(toast) }
        }
        if told.isEmpty {
            toasts.say(PackToast("There was nothing of those changes left to keep: what they changed is no longer in the pack."))
        } else if still?.dropped.isEmpty == false {
            toasts.say(PackToast("The rest could not be saved to your Library. Try again."))
        }
    }

    /// Lets go of the edits `ids` names (those the person was shown and asked about), without keeping them.
    public func discardDropped(_ pack: String, _ ids: Set<String>) async {
        guard home.open?.uuid == pack, !ids.isEmpty else { return }
        let gone = (try? await workspace.engine.discardDropped(pack, ids)) ?? 0
        toasts.say(
            PackToast(
                gone > 0
                    ? "Your changes the pack did not take were discarded."
                    : "Those changes were no longer waiting, so nothing was discarded."))
    }

    // MARK: The history

    private func forgetHistory() { (events, fetchedTo, loading, failed) = ([], nil, false, false) }

    /// Brings the history up to the pack's newest event: a page that says there is more is followed by the newest 500, never the oldest;
    /// then what came since. Leaving the tab lets it all go, as the web's does.
    private func syncHistory() {
        guard tab == .history else { return forgetHistory() }
        if syncing {
            again = true
            return
        }
        syncing = true
        Task {
            repeat {
                again = false
                await fetchHistory()
            } while again
            syncing = false
        }
    }

    private func fetchHistory() async {
        guard let pack, let user, home.open?.loaded == true else { return }
        if fetchedTo == nil { loading = true }
        func still() -> Bool { tab == .history && self.pack == pack && self.user == user }
        while still() {
            if let fetchedTo, head <= fetchedTo { break }
            let from = fetchedTo ?? max(0, head - Self.page)
            do {
                var page = try await api.events(pack, since: from, limit: Self.page, user)
                if page.hasMore {
                    page = try await api.events(pack, since: max(from, page.headSeq - Self.page), limit: Self.page, user)
                }
                guard still() else { return }
                var bySeq = Dictionary(events.map { ($0.seq, $0) }, uniquingKeysWith: { $1 })
                for event in page.events { bySeq[event.seq] = event }
                events = bySeq.values.sorted { $0.seq < $1.seq }.suffix(Self.page)
                fetchedTo = max(from, page.cursor, page.events.map(\.seq).max() ?? from)
                (loading, failed) = (false, false)
                if page.events.isEmpty { break }  // nothing more to be had: never ask without end
            } catch {
                if still() { (loading, failed) = (false, true) }
                return
            }
        }
        if still() { loading = false }
    }

    static let historyFailed = "The history could not be loaded. It is tried again when the pack changes."

    /// What the history says when there is nothing in it, or over an old list a load failed to renew.
    public func historyNote(empty: Bool) -> String? {
        if failed { return Self.historyFailed }
        return empty ? (loading ? "Loading the history…" : "Nothing matches.") : nil
    }

    /// The names of the pack's items, for the filter.
    public var itemNames: [(id: String, name: String)] { (workspace.glance?.items ?? []).map { ($0.uuid, $0.name) } }

    /// The history's lines, one for each change however many operations it went as, newest first: what is new since this person looked,
    /// then by day.
    public func history(zone: TimeZone = .current, now: Date = Date()) -> [PackHistoryGroup] {
        let names = Dictionary(itemNames.map { ($0.id, $0.name) }, uniquingKeysWith: { $1 })
        // A filter whose person or item has gone keeps nothing back.
        let asked = person
        let person = home.open?.members.contains(where: { $0.user == asked }) == true ? asked : nil
        let item = item.flatMap { names[$0] == nil ? nil : $0 }
        let lines = PackHistory.lines(events, since: since)
            .filter { person == nil || $0[0].actor.id == person }
            .filter { item == nil || $0[0].item == item }
            .reversed()
        func row(_ line: [PackEvent], _ fresh: Bool) -> PackHistoryRow {
            let event = line.last!
            let name = event.item.flatMap { names[$0] }
            let (lead, rest) = PackPanelWords.line(event, name)
            let clock = PackFacts.instant(event.createdAt).map { PackFacts.clockTime($0, zone: zone) }
            return PackHistoryRow(
                id: line[0].seq, who: event.actor.id.map { .init(user: $0, name: event.actor.name, me: $0 == me) }, lead: lead, rest: rest,
                skipped: event.status == "skipped",
                meta: [clock, PackPanelWords.place(line, name)].compactMap { $0 }.joined(separator: " · "), fresh: fresh)
        }
        var fresh: [PackHistoryRow] = []
        var groups: [PackHistoryGroup] = []
        for line in lines {
            let event = line.last!
            if let since, event.seq > since, event.actor.id != me {
                fresh.append(row(line, true))
                continue
            }
            let title = PackFacts.instant(event.createdAt).map { PackPanelWords.day($0, zone: zone, now: now) } ?? "Earlier"
            if let i = groups.firstIndex(where: { $0.title == title }) {
                groups[i].rows.append(row(line, false))
            } else {
                groups.append(.init(title: title, fresh: false, rows: [row(line, false)]))
            }
        }
        return (fresh.isEmpty ? [] : [.init(title: "New since you looked · \(fresh.count)", fresh: true, rows: fresh)]) + groups
    }
}
