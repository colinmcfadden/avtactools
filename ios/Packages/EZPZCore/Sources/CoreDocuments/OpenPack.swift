import CoreJS
import CoreMissionPacks
import CoreModel
import Foundation

/// The open pack is read-only (finished by its owner, or this person a viewer in it), and why, in words for each place that says it
/// (Android's `PackLock`): nothing in it may be changed, so the editors offer nothing that would change one of its items, and refuse what
/// is asked anyway with `reason`. Its briefs are the exception: a brief is open to every member in every state of the pack.
public struct PackLock: Equatable, Sendable {
    public var pack: String
    public var name: String
    /// "OP DK is finished: nothing in it can be changed.", or "You can view OP DK but not change it."
    public var reason: String
    /// A tool's line where it is off.
    public var short: String
    public var finished: Bool
    /// The pack's brief items, which the lock lets through.
    public var briefs: Set<String> = []

    /// What was under way when it turned read-only is said to have stopped after this.
    public var stopped: String { finished ? "\(name) was finished" : "You can only view \(name) now" }
    /// A plan's line under its title.
    public var pane: String { finished ? "Read-only · \(name) is finished" : "Read-only · you can view \(name)" }

    /// Why `documentId` cannot be changed: it is an item of this pack. Nil for the person's own, another pack's, and this pack's briefs.
    public func reason(for documentId: String?) -> String? {
        guard let ref = documentId.flatMap(PackRef.parse), ref.pack == pack, !briefs.contains(ref.item) else { return nil }
        return reason
    }

    /// The lock of `state`, or nil while its pack can be changed (or before the device holds it, when nothing is known: edits wait then,
    /// never lost).
    public static func of(_ state: PackState) -> PackLock? {
        guard state.readOnly else { return nil }
        let finished = PackFacts.finished(state)
        let name = PackFacts.name(state)
        return PackLock(
            pack: state.uuid, name: name,
            reason: finished ? "\(name) is finished: nothing in it can be changed." : "You can view \(name) but not change it.",
            short: finished ? "Off in a finished pack" : "Off: you can view this pack, not change it", finished: finished,
            briefs: Set(state.items.filter { $0.kind == "brief" }.map(\.uuid)))
    }
}

/// The open pack as the LZ/PZ and Routes panels draw it (Android's `PackGlance`): its name and how it stands, its items, which of them
/// wait for the pack to take a change of this person's, and who else has each open. Nothing that moves with a pointer, so two states that
/// differ only in where someone is pointing are the same glance. Items are compared by their data's instance, never their contents.
public struct PackGlance: Equatable, Sendable {
    public var uuid: String
    /// The pack's name; "the pack" before the device holds it.
    public var name: String
    /// The device holds the pack: false while it opens for the first time, or cannot be reached (`status` says which).
    public var loaded: Bool
    public var status: PackStatus
    public var readOnly: Bool
    /// "live", "live · view only", "finished · read-only", "paused" (`PackFacts.standing`).
    public var standing: String
    /// "Saved to OP DK as you work. 4 members can see it."
    public var savedLine: String
    public var lock: PackLock?
    /// The open item's foot while it is read-only.
    public var lockedLine: String?
    /// What a panel says at its foot while the pack is read-only.
    public var lockedHint: String?
    public var items: [PackItemView]
    var pending: Set<String>
    var openBy: [String: [String]]

    /// The item `localId` names, or nil when it is not one of this pack's or is no longer there.
    public func item(of localId: String?) -> PackItemView? {
        guard let ref = localId.flatMap(PackRef.parse), ref.pack == uuid else { return nil }
        return items.first { $0.uuid == ref.item }
    }

    public func localId(_ item: PackItemView) -> String { PackRef.localId(uuid, item.uuid) }

    /// The pack has not yet taken a change of this person's to `item`.
    public func waiting(_ item: PackItemView) -> Bool { item.pendingCreate || pending.contains(item.uuid) }

    /// The others who have `item` open now, by their short names.
    public func withItOpen(_ item: String) -> [String] { openBy[item] ?? [] }

    public static func == (a: PackGlance, b: PackGlance) -> Bool {
        a.uuid == b.uuid && a.name == b.name && a.loaded == b.loaded && a.status == b.status && a.readOnly == b.readOnly
            && a.standing == b.standing && a.savedLine == b.savedLine && a.lock == b.lock && a.lockedLine == b.lockedLine
            && a.lockedHint == b.lockedHint && a.pending == b.pending && a.openBy == b.openBy && a.items.count == b.items.count
            && zip(a.items, b.items).allSatisfy { $0.isIdentical(to: $1) }
    }

    /// The glance at `state`; dates in `zone`, a year said only when it is not `now`'s.
    public static func of(_ state: PackState, zone: TimeZone = .current, now: Date = Date()) -> PackGlance {
        let loaded = state.session != nil
        var openBy: [String: [String]] = [:]
        for item in state.items {
            let names = PackFacts.withItOpen(state, item.uuid)
            if !names.isEmpty { openBy[item.uuid] = names }
        }
        return PackGlance(
            uuid: state.uuid, name: loaded ? PackFacts.name(state) : "the pack", loaded: loaded, status: state.status,
            readOnly: state.readOnly, standing: PackFacts.standing(state),
            savedLine: loaded ? PackFacts.savedLine(state) : "Saved to the pack as you work.", lock: PackLock.of(state),
            lockedLine: PackFacts.lockedLine(state, zone: zone, now: now), lockedHint: PackFacts.lockedHint(state), items: state.items,
            pending: Set((state.session?.pending ?? []).compactMap { $0.op["item"]?.stringValue }), openBy: openBy)
    }
}

/// What a row of the LZ/PZ or Routes panel says of a pack's item, beside its name: never *Synced*, which most would say.
public struct PackRowFacts: Equatable, Sendable {
    /// "Original changed", "From Library", "Waiting to send": the first two never both.
    public var chips: [String]
    /// "Sam B. has it open", or empty.
    public var openBy: String

    init(_ glance: PackGlance, _ item: PackItemView) {
        var chips: [String] = []
        if PackFacts.original(item) == "changed" {
            chips.append("Original changed")
        } else if PackFacts.fromLibrary(item) {
            chips.append("From Library")
        }
        if glance.waiting(item) { chips.append("Waiting to send") }
        self.chips = chips
        openBy = PackFacts.hasItOpen(glance.withItOpen(item.uuid))
    }
}

/// What the panels say of an open pack and its items, read from the engine's state (the web's words, usePackWorkspace.jsx and the panels;
/// Android's `PackFacts`).
public enum PackFacts {
    /// The pack's name, or "Mission Pack" before it has one.
    public static func name(_ state: PackState) -> String { state.session?.name ?? "Mission Pack" }

    /// Who can see the pack: its members, and with a team the team's too, never fewer than its members.
    public static func audience(_ session: PackSession) -> Int {
        let own = session.members.count
        guard Js.truthy(session.pack["team"]) else { return own }
        return max(own, session.pack["audience_count"]?.numberValue.flatMap { Int(exactly: $0.value) } ?? 0)
    }

    /// Where the item was copied from, if it was.
    public static func fromLibrary(_ item: PackItemView) -> Bool { item.info?["source"]?.objectValue != nil }

    /// What became of the original it was copied from: `changed`, `deleted`, or nil (told only to whoever copied it in).
    public static func original(_ item: PackItemView) -> String? { item.info?["source"]?["original"]?.stringValue }

    /// The others who have `item` open now (the live service's `focus.item`), each once, by their short names.
    public static func withItOpen(_ state: PackState, _ item: String) -> [String] {
        let me = state.session?.me
        var names: [String] = []
        for person in state.people where person["user_id"]?.numberValue.map({ Int($0.value) }) != me {
            guard person["focus"]?["item"]?.stringValue == item, let name = person["name"]?.stringValue else { continue }
            let short = shortName(name)
            if !names.contains(short) { names.append(short) }
        }
        return names
    }

    /// "Sam Bell" is "Sam B."; one word stays whole; nothing is "Someone" (Avatar.jsx's `shortName`).
    public static func shortName(_ name: String?) -> String {
        let words = (name ?? "").split { $0.unicodeScalars.allSatisfy(Js.isSpace) }
        guard words.count > 1, let last = words.last?.first else { return words.first.map(String.init) ?? "Someone" }
        return "\(words[0]) \(last)."
    }

    /// "Sam B. has it open", "Sam B. and Jess R. have it open"; empty for nobody.
    public static func hasItOpen(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: "\(names[0]) has it open"
        default: names.dropLast().joined(separator: ", ") + " and \(names.last!) have it open"
        }
    }

    /// "Sam B. is also here", "Sam B. and 2 more are also here" (the web's ActiveCard); nil when nobody else is.
    public static func alsoHere(_ names: [String]) -> String? {
        switch names.count {
        case 0: nil
        case 1: "\(names[0]) is also here"
        default: "\(names[0]) and \(names.count - 1) more are also here"
        }
    }

    /// How the pack stands, for a panel's head.
    public static func standing(_ state: PackState) -> String {
        if state.status == .gone { return "no longer available" }
        if state.session == nil { return state.status == .error ? "cannot be reached" : "opening" }
        if state.status == .paused { return "paused" }
        if finished(state) { return "finished · read-only" }
        return state.readOnly ? "live · view only" : "live"
    }

    /// The pack has been finished by its owner: read-only for everyone until it is reopened.
    public static func finished(_ state: PackState) -> Bool { state.session?.pack["status"]?.stringValue == "finished" }

    /// The line under *Close and remove from pack* on a pack's route set with nothing in it.
    public static let emptySetLeaves = "Nothing is in it, so it leaves the pack for everyone"

    /// Said when something new is asked for in a read-only pack (the web's words).
    public static let nothingNew = "This pack is read-only, so nothing new can be added to it."

    /// The open item's foot while the pack is read-only: "Finished by Colin M. on Oct 5 at 14:20", or "In OP DK. You can view it but not
    /// change it."; nil while it can be changed.
    public static func lockedLine(_ state: PackState, zone: TimeZone, now: Date) -> String? {
        guard state.readOnly else { return nil }
        guard finished(state) else { return "In \(name(state)). You can view it but not change it." }
        let pack = state.session?.pack
        let named = pack?["finished_by"]?["name"]?.stringValue ?? ""
        let by = Js.trim(named).isEmpty ? "the owner" : shortName(named)
        let at = instant(pack?["finished_at"]?.stringValue)
        return "Finished by \(by)" + (at.map { " on \(dateAtTime($0, zone: zone, now: now))" } ?? "")
    }

    /// What the panels say at their foot while the pack is read-only (the web's hint).
    public static func lockedHint(_ state: PackState) -> String? {
        if !state.readOnly { return nil }
        return finished(state)
            ? "This pack is finished: you can look at everything in it and export it, but nothing can be changed."
            : "You are a viewer in this pack: you can look at everything in it, but not change it. Its owner can make you an editor."
    }

    /// A server time: with its offset, or without as UTC (the API writes naive UTC times); nil for none or one that cannot be read.
    public static func instant(_ iso: String?) -> Date? {
        guard let iso, !iso.isEmpty else { return nil }
        var text = iso
        if text.wholeMatch(of: /.*(?:[zZ]|[+\-][0-9][0-9]:?[0-9][0-9])/) == nil { text += "Z" }
        let plain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? plain.parse(text))
    }

    /// "13:42", the clock in `zone`; 24-hour, as crews read it.
    public static func clockTime(_ at: Date, zone: TimeZone) -> String {
        let c = calendar(zone).dateComponents([.hour, .minute], from: at)
        func pad(_ n: Int?) -> String { (n ?? 0) < 10 ? "0\(n ?? 0)" : "\(n ?? 0)" }
        return "\(pad(c.hour)):\(pad(c.minute))"
    }

    /// "Oct 4", or "Oct 4, 2025" in another year.
    public static func shortDate(_ at: Date, zone: TimeZone, now: Date) -> String {
        let c = calendar(zone).dateComponents([.year, .month, .day], from: at)
        let day = "\(months[(c.month ?? 1) - 1]) \(c.day ?? 1)"
        return c.year == calendar(zone).component(.year, from: now) ? day : "\(day), \(c.year ?? 0)"
    }

    /// "Oct 5 at 14:20", or "Oct 5, 2025 at 14:20" in another year.
    public static func dateAtTime(_ at: Date, zone: TimeZone, now: Date) -> String {
        "\(shortDate(at, zone: zone, now: now)) at \(clockTime(at, zone: zone))"
    }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Saved to OP DK as you work. 4 members can see it."
    public static func savedLine(_ state: PackState) -> String {
        let members = state.session.map(audience) ?? 0
        return "Saved to \(name(state)) as you work. \(members) \(members == 1 ? "member" : "members") can see it."
    }
}
