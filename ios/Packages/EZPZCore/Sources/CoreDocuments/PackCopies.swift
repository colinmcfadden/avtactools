import CoreJS
import CoreMissionPacks
import CoreNetwork
import CoreSync
import Foundation
import Observation

/// Between the person's Library and mission packs (Android's `PackCopyViewModel` and `PackItemCopyViewModel`): a copy of a Library item
/// into a pack, a pack's copy updated from its original, and a pack's item saved to the Library. One at a time, for the account it was
/// asked for; what it came to is said only to that account.
@MainActor
@Observable
public final class PackCopies {
    public struct Choice: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var meta: String
        public var usable: Bool
    }

    /// The dialog choosing the pack a copy goes into, and for a route set, whether it joins one the pack has.
    public struct Add: Identifiable, Equatable, Sendable {
        public var id: String { record }
        public var kind: RecordKind
        public var record: String
        public var name: String
        /// The item the copy is made as: kept through every try, so a try after a lost answer never makes a second.
        var item: String
        /// Nil while they are asked for.
        public var packs: [Choice]?
        public var chosen: String?
        public var listError: String?
        /// Asked for the open pack alone.
        public var only = false
        var sets: [PackRoutes.RouteSetChoice] = []
        var setsFor: String?
        public var into: String?
        public var sending = false
        public var error: String?

        public var asksWhere: Bool { kind == .route && chosen != nil }
        public var looking: Bool { asksWhere && setsFor != chosen }
        public var choices: [PackRoutes.RouteSetChoice] { asksWhere && setsFor == chosen ? sets : [] }
        var target: PackRoutes.RouteSetChoice? { choices.first { $0.uuid == into } }
        public var ready: Bool { chosen != nil && !sending && !looking }
    }

    /// Updating a copy from its Library original.
    public struct Update: Identifiable, Equatable, Sendable {
        public var id: Int
        public var pack: String
        public var packName: String
        public var item: String
        public var name: String
        var kind: RecordKind
        var original: String
        public var source: PackItemSource?
        public var loading = true
        public var sending = false
        public var error: String?
        var me: Int

        /// "Your Library version changed Oct 3 at 09:12. Updating replaces the pack copy with it."
        public func text(zone: TimeZone = .current, now: Date = Date()) -> String {
            guard let at = PackFacts.instant(source?.originalUpdatedAt) else {
                return "Updating replaces the pack copy with your Library version."
            }
            return
                "Your Library version changed \(PackFacts.dateAtTime(at, zone: zone, now: now)). Updating replaces the pack copy with it."
        }

        /// What the update replaces: the count, then the rest; nil while asked for or when nothing made in the pack is replaced.
        public var replaced: (String, String)? {
            guard let count = source?.packChanges else {
                return loading ? nil : ("", "Changes made to it in the pack will be replaced. The history keeps what was there.")
            }
            if count <= 0 { return nil }
            return (
                "\(PackPanelWords.count(count, "change")) made in the pack will be replaced",
                "\(Self.last(count, source?.lastPackChange, me)) The history keeps what was there."
            )
        }

        /// The last edit an update would replace (the web's `lastChangeWords`).
        static func last(_ count: Int, _ last: PackChange?, _ me: Int) -> String {
            var summary = Js.trim(last?.summary ?? "")
            if summary.hasSuffix(".") { summary.removeLast() }
            if count == 1 { return summary.isEmpty ? "." : ": \(summary)." }
            guard let actor = last?.actor else { return "." }
            let whose = actor.id == me ? "your" : "\(PackFacts.shortName(actor.name))’s"
            let what =
                !actor.name.isEmpty && summary.hasPrefix(actor.name + " ") ? String(summary.dropFirst(actor.name.count + 1)) : summary
            return what.isEmpty ? ", including \(whose) last." : ", including \(whose) last, “\(what)”."
        }
    }

    /// Saving a pack's item to the Library, under `name`.
    public struct Save: Identifiable, Equatable, Sendable {
        public var id: Int
        public var pack: String
        public var packName: String
        var item: String
        var kind: String
        public var name: String
        public var sending = false
        public var error: String?
    }

    public private(set) var add: Add?
    /// The Library record being added to the open pack now, for its row.
    public private(set) var adding: String?
    public private(set) var update: Update?
    public private(set) var save: Save?
    @ObservationIgnored public let toasts = Announcer<PackToast>()

    @ObservationIgnored private let api: any PackScreensApi
    @ObservationIgnored private let workspace: PackWorkspace
    @ObservationIgnored private let copier: LibraryToPack
    @ObservationIgnored private let keeper: any PackKeeper
    /// Asks for a sync: a copy saved here is a new record to send.
    @ObservationIgnored private let sync: () -> Void
    @ObservationIgnored private let clock: PackClock
    @ObservationIgnored private var user: Int?
    @ObservationIgnored private var pack: String?
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var asks = 0
    /// The item each Library record goes into the open pack as, kept until it is in.
    @ObservationIgnored private var openItems: [String: String] = [:]

    /// Has the server copy a pack's document to this person's Library; why not, in words, or nil once it has.
    @ObservationIgnored public var saveDocument: (_ pack: String, _ item: String, _ name: String) async -> String? = { _, _, _ in
        "Documents cannot be saved to the Library here."
    }

    public init(
        api: any PackScreensApi, workspace: PackWorkspace, copier: LibraryToPack, keeper: any PackKeeper, sync: @escaping () -> Void,
        clock: PackClock = .system
    ) {
        self.api = api
        self.workspace = workspace
        self.copier = copier
        self.keeper = keeper
        self.sync = sync
        self.clock = clock
        user = workspace.engine.me.value?.id
        workspace.engine.me.onChange { [weak self] in self?.account($0?.id) }
        workspace.engine.open.onChange { [weak self] in self?.opened($0?.uuid) }
    }

    private func account(_ now: Int?) {
        guard now != user else { return }
        user = now
        // Nothing asked for the last account stays, and a copy under way ends: it would go on as that account.
        working?.cancel()
        working = nil
        (add, adding, update, save, openItems) = (nil, nil, nil, nil, [:])
    }

    private func opened(_ now: String?) {
        guard now != pack else { return }
        pack = now
        // A question about one pack goes with it; one whose answer is still to come stays for it.
        if let asked = update, asked.pack != now, !asked.sending { update = nil }
        if let asked = save, asked.pack != now, !asked.sending { save = nil }
        if let asked = add, asked.only, asked.chosen != now, !asked.sending { add = nil }
    }

    private func say(_ user: Int, _ toast: PackToast) { if self.user == user { toasts.say(toast) } }
    private func newItem(_ kind: RecordKind) -> String {
        let kinds: [RecordKind: PackSentences.Kind] = [
            .lz: .lz, .route: .route, .pointSet: .pointset, .threatSet: .threatset, .document: .document,
        ]
        return PackSentences.packItemId(kinds[kind] ?? .lz, UUID().uuidString.lowercased())
    }

    // MARK: Into a pack

    /// Whether a record of this kind can go in a pack: an imported mission cannot.
    public static func canGo(_ kind: RecordKind) -> Bool { LibraryToPack.word(kind) != nil }

    /// Asks which pack a copy goes into.
    public func ask(_ kind: RecordKind, _ record: String, _ name: String) {
        guard user != nil, Self.canGo(kind), add?.sending != true else { return }
        add = Add(kind: kind, record: record, name: name, item: newItem(kind))
        loadPacks()
    }

    public func loadPacks() {
        guard let user, let asked = add, !asked.only else { return }
        loads += 1
        let number = loads
        add?.listError = nil
        Task {
            do {
                let choices = Self.choices(try await api.packs(user))
                guard number == loads, current(asked, user) else { return }
                add?.packs = choices
                if add?.chosen == nil || !choices.contains(where: { $0.id == add?.chosen && $0.usable }) {
                    add?.chosen = choices.first { $0.usable }?.id
                }
                lookSets()
            } catch {
                if number == loads, current(asked, user) { add?.listError = PackMessages.words(error) }
            }
        }
    }

    static func choices(_ packs: [PackSummary], zone: TimeZone = .current, now: Date = Date()) -> [Choice] {
        (packs.filter { !$0.isFinished } + packs.filter(\.isFinished)).map { pack in
            let viewer = pack.role == "viewer"
            let at = PackFacts.instant(pack.finishedAt).map { " " + PackFacts.shortDate($0, zone: zone, now: now) } ?? ""
            let meta =
                pack.isFinished
                ? "Finished\(at). Reopen it to add items."
                : "\(PackPanelWords.count(pack.audienceCount, "member")) · \(viewer ? "you can view only" : "you can edit")"
            return Choice(id: pack.uuid, name: pack.name, meta: meta, usable: !pack.isFinished && !viewer)
        }
    }

    /// Looks up the route sets of the pack chosen. One that cannot be had is no sets to join: a set of its own is still offered.
    private func lookSets() {
        guard let user, let asked = add, asked.looking, let pack = asked.chosen else { return }
        Task {
            let sets = (try? await copier.setsOf(pack, user: user)) ?? []
            guard current(asked, user), add?.chosen == pack else { return }
            add?.sets = sets
            add?.setsFor = pack
            if !sets.contains(where: { $0.uuid == add?.into }) { add?.into = nil }
        }
    }

    public func choose(_ pack: String) {
        guard let asked = add, !asked.sending, asked.packs?.contains(where: { $0.id == pack && $0.usable }) == true else { return }
        add?.error = nil
        if asked.chosen == pack { return }
        add?.chosen = pack
        add?.into = nil
        lookSets()
    }

    /// Where a route set's routes go: into the pack's set, or (nil) one of their own.
    public func chooseInto(_ set: String?) {
        guard let asked = add, !asked.sending, set == nil || asked.choices.contains(where: { $0.uuid == set }) else { return }
        add?.into = set
        add?.error = nil
    }

    /// Put away; a copy being made goes on, and what it came to is said in a toast.
    public func dismissAdd() { add = nil }

    private func current(_ asked: Add, _ user: Int) -> Bool { self.user == user && add?.item == asked.item }

    /// Makes the copy into the pack chosen.
    public func addCopy() {
        guard let user, let asked = add, asked.ready, let pack = asked.packs?.first(where: { $0.id == asked.chosen && $0.usable })
        else { return }
        if working != nil {
            add?.error = PackChecks.stillWorking
            return
        }
        add?.sending = true
        add?.error = nil
        let elsewhere = pack.id != self.pack ? pack.id : nil
        working = Task {
            defer { working = nil }
            if let target = asked.target {
                await addInto(asked, pack, target, user, elsewhere)
                return
            }
            let answer = await attempt(pack.id, asked.kind, asked.record, asked.item, user)
            guard self.user == user else { return }
            if answer.done {
                if current(asked, user) { add = nil }
                say(user, PackToast(answer.words(asked.name, pack.name), openPack: elsewhere))
            } else if current(asked, user) {
                add?.sending = false
                add?.error = answer.refusal
                if answer.spent { add?.item = newItem(asked.kind) }
            } else {
                say(user, PackToast("“\(asked.name)” was not added to \(pack.name). \(answer.refusal ?? "")"))
            }
        }
    }

    private func addInto(_ asked: Add, _ pack: Choice, _ set: PackRoutes.RouteSetChoice, _ user: Int, _ elsewhere: String?) async {
        var words: String
        var gone = false
        do {
            switch try await copier.addInto(pack.id, asked.record, set, user: user) {
            case .added:
                if current(asked, user) { add = nil }
                say(user, PackToast("Added the routes of “\(asked.name)” to \(set.name) in \(pack.name)", openPack: elsewhere))
                return
            case .nothingToAdd: words = "This save has no routes or lines to add."
            case .gone: words = PackMessages.words(PackFailure(status: 404, code: "source_not_found"))
            case .unsaved: words = Self.unsaved
            case .setGone:
                words = "\(set.name) is no longer in that pack. Choose again."
                gone = true
            case .refused(let reason): words = "The pack did not take them: \(PackPanelWords.why(reason))."
            }
        } catch { words = PackChecks.doneUnread(error) ? Self.lost : Self.failure(error) }
        guard current(asked, user) else {
            say(user, PackToast("The routes of “\(asked.name)” were not added to \(set.name). \(words)"))
            return
        }
        add?.sending = false
        add?.error = words
        if gone {
            add?.into = nil
            add?.setsFor = nil
            lookSets()
        }
    }

    /// Adds a copy to the pack open now (the Library's *Add to pack*). A route set that could join a set the pack has asks first where it
    /// goes, as on the web.
    public func addToOpen(_ kind: RecordKind, _ record: String, _ name: String) {
        guard let user, Self.canGo(kind), let state = workspace.state, add?.sending != true else { return }
        guard state.session != nil else { return say(user, PackToast("The pack is still opening. Try again in a moment.")) }
        if state.readOnly { return say(user, PackToast(PackMessages.words(PackFailure(status: 403, code: "pack_read_only")))) }
        if working != nil { return say(user, PackToast(PackChecks.stillWorking)) }
        let packName = PackFacts.name(state)
        if kind == .route {
            let sets = PackRoutes.routeSets(of: state.items)
            if !sets.isEmpty {
                let audience = state.session.map(PackFacts.audience) ?? 0
                add = Add(
                    kind: kind, record: record, name: name, item: newItem(kind),
                    packs: [
                        .init(
                            id: state.uuid, name: packName, meta: "\(PackPanelWords.count(audience, "member")) · you can edit", usable: true
                        )
                    ], chosen: state.uuid, only: true, sets: sets, setsFor: state.uuid)
                return
            }
        }
        func key() -> String { "\(state.uuid)|\(copier.currentId(record))" }
        let asked = key()
        let item = openItems[asked] ?? newItem(kind)
        openItems[asked] = item
        adding = record
        working = Task {
            defer {
                working = nil
                if adding == record { adding = nil }
            }
            let answer = await attempt(state.uuid, kind, record, item, user)
            guard self.user == user else { return }
            openItems[asked] = nil
            // Not in yet, and the item not spent: the next try finds it, under the uuid the record may have moved to.
            if !answer.done && !answer.spent { openItems[key()] = item }
            say(
                user,
                PackToast(
                    answer.done ? answer.words(name, packName) : "“\(name)” was not added. \(answer.refusal ?? "")"))
        }
    }

    private struct Answer {
        var done = false
        var again = false
        var refusal: String?
        /// The pack has the item id already (a copy since removed): the next try takes another.
        var spent = false

        func words(_ name: String, _ pack: String) -> String {
            again ? "“\(name)” was in \(pack) already, from an earlier try" : "Added a copy of “\(name)” to \(pack)"
        }
    }

    private func attempt(_ pack: String, _ kind: RecordKind, _ record: String, _ item: String, _ user: Int) async -> Answer {
        do {
            let outcome = try await copier.copyIn(pack, kind, record, item: item, user: user)
            if case .copied(_, let again) = outcome { return Answer(done: true, again: again) }
            return Answer(refusal: Self.refusal(outcome))
        } catch {
            if PackChecks.doneUnread(error) { return Answer(done: true) }
            return Answer(refusal: Self.failure(error), spent: (error as? ApiError)?.code == "item_exists")
        }
    }

    static let unsaved = "Its last change could not be saved, so it was not added. Try again."
    static let lost = "The answer did not come back. Try again: it is not added to the same pack twice."
    public static let noPacks = "You are not in a pack yet. Make one from the workspace switcher."
    public static let note =
        "A copy goes into the pack. Your Library item stays as it is, and you can update the copy from it later."
    public static let noteInto =
        "Its routes are copied into that set. Your Library item stays as it is, but routes added to a set are not updated from it later."

    static func refusal(_ outcome: CopyIn) -> String {
        switch outcome {
        case .copied: ""
        case .gone: PackMessages.words(PackFailure(status: 404, code: "source_not_found"))
        case .unsaved: unsaved
        case .conflicted: "It was changed on another device too. Settle that in the Library, then add it."
        case .refused: "The server would not take its last change, so it cannot go in a pack as it is."
        case .notUploaded(.offline, _): "Its last changes have not reached the server yet. Try again when you are back online."
        case .notUploaded(.sessionEnded, _): "Its last changes could not be sent: sign in again, then try again."
        case .notUploaded: "Its last changes have not reached the server yet. Try again in a moment."
        }
    }

    static func failure(_ error: any Error) -> String { PackChecks.lostAnswer(error) ? lost : PackMessages.words(error) }

    // MARK: Updated from the original

    /// Asks whether to update item `id` of the pack open from its Library original, and asks the server what that would replace.
    public func askUpdate(_ id: String) {
        guard let user, let state = workspace.state, let item = state.item(id), update?.sending != true,
            let original = item.info?["source"]?["uuid"]?.stringValue, let kind = LibraryPackKeeper.kinds[item.kind]
        else { return }
        asks += 1
        let ask = asks
        update = Update(
            id: ask, pack: state.uuid, packName: PackFacts.name(state), item: id, name: item.name, kind: kind, original: original, me: user)
        Task {
            let source = try? await api.source(state.uuid, id, user)
            guard update?.id == ask else { return }
            update?.source = source
            update?.loading = false
        }
    }

    public func dismissUpdate() { if update?.sending != true { update = nil } }

    /// Updates the copy asked about: this person's changes in the pack and the original's own last change go first (the call is not
    /// repeatable), then the server replaces the copy.
    public func confirmUpdate() {
        guard let user, let asked = update, !asked.sending else { return }
        if working != nil {
            update?.error = PackChecks.stillWorking
            return
        }
        update?.sending = true
        update?.error = nil
        working = Task {
            let refused = await updateOnce(asked, user)
            working = nil
            guard self.user == user else { return }
            guard let refused else {
                update = nil
                workspace.engine.refresh()
                return say(user, PackToast("Updated “\(asked.name)” from your Library"))
            }
            if pack != asked.pack {
                if update?.id == asked.id { update = nil }
                say(user, PackToast("“\(asked.name)” was not updated. \(refused)"))
            } else if update?.id == asked.id {
                update?.sending = false
                update?.error = refused
            }
        }
    }

    private func updateOnce(_ asked: Update, _ user: Int) async -> String? {
        do { try await workspace.flushOpen() } catch { return "The last change to it could not be saved, so it was not updated." }
        switch await workspace.settled(asked.pack, clock: clock) {
        case .elsewhere: return "\(asked.packName) is not open here now."
        case .waiting: return "Your last changes are still on their way to \(asked.packName). Update once they are sent."
        case .settled: break
        }
        if let why = await copier.readyOriginal(asked.kind, asked.original, user: user) {
            switch why {
            case .unsaved: return "The last change to your Library version could not be saved, so the copy was not updated. Try again."
            case .conflicted:
                return "Your Library version was changed on another device too. Settle that in the Library, then update the copy."
            case .refused:
                return "The server would not take the last change to your Library version, so the copy cannot be updated from it."
            default: return Self.refusal(why)
            }
        }
        do {
            try await api.updateFromOriginal(asked.pack, asked.item, user)
            return nil
        } catch {
            if PackChecks.doneUnread(error) { return nil }
            if PackChecks.lostAnswer(error) {
                workspace.engine.refresh()  // it may have been made: the pack shows whether
                return "The answer did not come back, so it may have been updated. Look at it before trying again."
            }
            return PackMessages.words(error)
        }
    }

    // MARK: Saved to the Library

    /// Asks what to call a copy of item `id` of the pack open, saved to this person's Library ("NAME copy" to start with).
    public func askSave(_ id: String) {
        guard user != nil, let state = workspace.state, let item = state.item(id), save?.sending != true else { return }
        asks += 1
        var name = PackChecks.cut(item.name, PackChecks.maxName - 5)
        while name.last == " " { name.removeLast() }
        save = Save(id: asks, pack: state.uuid, packName: PackFacts.name(state), item: id, kind: item.kind, name: "\(name) copy")
    }

    public func saveName(_ typed: String) {
        guard let asked = save, !asked.sending else { return }
        save?.name = PackChecks.typed(typed, over: asked.name)
        save?.error = nil
    }

    public func dismissSave() { if save?.sending != true { save = nil } }

    /// Saves the copy, made on this device from the item as this person sees it (a change the pack has not taken included), so it works
    /// with no signal. **Not like the web**, which has the server copy its own version.
    public func confirmSave() {
        guard let user, let asked = save, !asked.sending else { return }
        let name = Js.trim(asked.name)
        if let refused = PackChecks.refusal(name) {
            save?.error = refused
            return
        }
        if working != nil {
            save?.error = PackChecks.stillWorking
            return
        }
        save?.sending = true
        save?.error = nil
        working = Task {
            let refused = await saveOnce(asked, name)
            working = nil
            guard self.user == user else { return }
            guard let refused else {
                if save?.id == asked.id { save = nil }
                return say(user, PackToast("Saved “\(name)” to your Library", library: asked.kind))
            }
            if pack != asked.pack {
                if save?.id == asked.id { save = nil }
                say(user, PackToast("“\(name)” was not saved to your Library. \(refused)"))
            } else if save?.id == asked.id {
                save?.sending = false
                save?.error = refused
            }
        }
    }

    private func saveOnce(_ asked: Save, _ name: String) async -> String? {
        let cannot = "That item could not be saved to your Library."
        do { try await workspace.flushOpen() } catch { return "The last change to it could not be saved, so no copy was made." }
        guard workspace.state?.uuid == asked.pack else { return "\(asked.packName) is not open here now." }
        // A document's content is the server's to write, so it makes the copy, naming the same files.
        if asked.kind == "document" { return await saveDocument(asked.pack, asked.item, name) }
        guard let data = workspace.seenData(asked.item) else {
            return PackMessages.words(PackFailure(status: 404, code: "item_not_found"))
        }
        let version = KeptVersion(key: UUID().uuidString.lowercased(), kind: asked.kind, name: name, data: data, asIs: true)
        guard let kept = try? await keeper.keep(asked.pack, [version]).first else { return cannot }
        switch kept {
        case .saved:
            sync()
            return nil
        case .nothingToKeep(_, let reason):
            return reason == "empty_point_set" ? PackMessages.words(PackFailure(status: 400, code: reason)) : cannot
        }
    }
}
