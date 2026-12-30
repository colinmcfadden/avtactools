import CoreNetwork
import Observation

/// The order of everything a person does, across documents: each step to undo takes the next place in it (the web's `nextStepSeq`),
/// so one Undo can take back the last thing done wherever it was (`UndoAcross`).
@MainActor
public enum StepOrder {
    private static var last = 0
    /// The next place in the order. Taken when the person acts.
    public static func next() -> Int {
        last += 1
        return last
    }
}

/// The step an undo or a redo would take: its words, its place in the order (`seq`), when it was undone (`undoneSeq`, a redo's), and
/// what ties it to a change made outside the document (`link`: a route moved to another set).
public struct StepMark: Hashable, Sendable {
    public var label: String
    public var seq: Int
    public var undoneSeq: Int?
    public var link: String?

    public init(label: String, seq: Int, undoneSeq: Int? = nil, link: String? = nil) {
        self.label = label
        self.seq = seq
        self.undoneSeq = undoneSeq
        self.link = link
    }
}

/// Where a `DocumentSession`'s document is read from and written to.
public struct DocumentStore<D: Sendable>: Sendable {
    /// The document of record `uuid`, or nil if there is none (deleted, or never here).
    public var open: @MainActor @Sendable (_ uuid: String) async throws -> D?
    /// Writes the document and returns it as it is now stored: the same one, unless its record was deleted meanwhile and the work was
    /// kept under a new identity, which the session then adopts.
    public var save: @MainActor @Sendable (_ document: D) async throws -> D
    /// The document of record `uuid` has been closed: anything held for it while it was open can go.
    public var release: @MainActor @Sendable (_ uuid: String) -> Void

    public init(
        open: @escaping @MainActor @Sendable (String) async throws -> D?,
        save: @escaping @MainActor @Sendable (D) async throws -> D,
        release: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.open = open
        self.save = save
        self.release = release
    }
}

/// The document that is open (an LZ/PZ diagram, a set of routes): held in memory while it is edited, written back after a pause,
/// and undoable. Android's `DocumentSession`, rule for rule.
///
/// A drag moves a graphic many times a second; writing each position would be slow and a flood of sync work, so edits change the
/// document in memory at once (what the map draws) and are saved once they have been still for `saveAfterStill`. A change is never
/// lost to that wait: `flush` writes now, and the app calls it when it goes to the back. Undo is per open document, 100 deep, and
/// lives only while it is open.
@MainActor
@Observable
public class DocumentSession<D: Equatable & Sendable> {
    public static var saveAfterStill: Duration { .milliseconds(600) }
    public static var maxUndo: Int { 100 }

    /// The open document, as the screens and the map should show it now (edits not yet saved included).
    public private(set) var active: D? {
        didSet { if oldValue.map(idOf) != active.map(idOf) { activeIdChanged.forEach { $0() } } }
    }
    /// True while the last write of the open document failed: its changes are still here, and the next save tries again.
    public private(set) var saveFailed = false
    public private(set) var undoDepth = 0
    public private(set) var redoDepth = 0
    /// The label of the edit an undo would take back, for the button's words.
    public var undoLabel: String? { undo.last?.label }
    /// The step an undo would take back, and the one a redo would make again.
    public private(set) var undoTop: StepMark?
    public private(set) var redoTop: StepMark?

    /// Told each time another document (or none) is the open one.
    @ObservationIgnored var activeIdChanged: [() -> Void] = []
    /// Why document `id` may not be changed (an item of a read-only mission pack), or nil. Every edit, undo and redo asks it before
    /// anything is changed; what is not an edit (`setQuietly`: a base map, someone else's change) does not.
    @ObservationIgnored public var refusal: @MainActor (_ id: String) -> String? = { _ in nil }
    /// Told why an edit was refused, for the person to hear.
    @ObservationIgnored public var refused: @MainActor (String) -> Void = { _ in }

    @ObservationIgnored private let store: DocumentStore<D>
    @ObservationIgnored private let idOf: (D) -> String
    @ObservationIgnored private let tidy: (D?, D) -> D
    @ObservationIgnored private let reidentify: (D, D) -> D
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void

    private struct Step {
        var label: String
        var before: D
        var after: D
        var key: AnyHashable?
        var seq: Int
        var undoneSeq: Int? = nil
        var link: String? = nil

        func with(_ before: D, _ after: D) -> Step {
            var copy = self
            copy.before = before
            copy.after = after
            return copy
        }

        var mark: StepMark { StepMark(label: label, seq: seq, undoneSeq: undoneSeq, link: link) }
    }

    @ObservationIgnored private var undo: [Step] = []
    @ObservationIgnored private var redo: [Step] = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private let writing = AsyncLock()
    /// Held while the open document changes (open, close, a change to one not open), so none of them sees another half done.
    @ObservationIgnored private let switching = AsyncLock()

    /// - Parameters:
    ///   - tidy: brings a document into line with itself after a change, given the one before (nil on open): a diagram's flight data
    ///     follows its doghouses. Applied to each version a change is applied to, so undo takes back what followed an edit.
    ///   - reidentify: the document under the identity the store gave it when it kept the work under a new record.
    ///   - wait: the pause before a write (a test passes one it controls).
    public init(
        store: DocumentStore<D>, idOf: @escaping (D) -> String, tidy: @escaping (D?, D) -> D = { $1 },
        reidentify: @escaping (D, D) -> D,
        wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.idOf = idOf
        self.tidy = tidy
        self.reidentify = reidentify
        self.wait = wait
    }

    /// The id of the open document.
    public var activeId: String? { active.map(idOf) }

    /// Why the open document may not be changed now, or nil.
    public var lockedReason: String? { activeId.flatMap(refusal) }

    private var locked: Bool {
        guard let why = lockedReason else { return false }
        refused(why)
        return true
    }

    /// Opens a document, saving whatever was open first. False if it is not there.
    @discardableResult
    public func open(_ uuid: String) async throws -> Bool {
        try await switching.run {
            try await flush()
            guard let stored = try await store.open(uuid) else { return false }
            undo = []
            redo = []
            publishDepths()
            active = tidy(nil, stored)
            unsaved = false
            return true
        }
    }

    /// Closes the open document, saving it first. Closed even if the save fails (the failure still reaches the caller): this runs at
    /// sign-out and at a delete, and a document that would not close would stay on screen for the next account.
    public func close() async throws {
        try await switching.run { try await closeOpen() }
    }

    /// Closes document `id` as `close` does, if it is the one open once nothing else is opening or closing; false if it is not.
    @discardableResult
    public func closeIfOpen(_ id: String) async throws -> Bool {
        try await switching.run {
            guard activeId == id else { return false }
            try await closeOpen()
            return true
        }
    }

    private func closeOpen() async throws {
        let closing = activeId
        defer {
            if let closing { store.release(closing) }
            pending?.cancel()
            undo = []
            redo = []
            publishDepths()
            active = nil
            unsaved = false
            saveFailed = false
        }
        try await flush()
    }

    /// Document `id`: the open one as the screens see it, if it is that one; else as its store has it, or nil.
    public func document(_ id: String) async throws -> D? {
        if let active, idOf(active) == id { return active }
        return try await store.open(id)
    }

    /// A change to document `id` that is not the person's own edit (an analysis just come back): it belongs to the document it was
    /// asked for, whichever is open now. The open one is changed quietly (`setQuietly`); one not open has its stored record changed.
    /// False when there is no such document any more.
    @discardableResult
    public func update(_ id: String, _ change: @escaping (D) -> D) async throws -> Bool {
        try await switching.run {
            if activeId == id {
                setQuietly(change)
                return true
            }
            guard let stored = try await store.open(id) else { return false }
            let changed = settled(change)(stored)
            if changed != stored { _ = try await store.save(changed) }
            return true
        }
    }

    /// Applies `change` to the open document; `label` names it for undo ("Move helicopter"). A change that leaves the document as it
    /// was is not an edit. Edits made with the same `coalesce` key one after another are one step to undo (a drag); each must say
    /// where the thing now is, and one that brings it back to the start takes the step away.
    ///
    /// `link` ties the step to a change made outside this document (a route moved into another set): whoever made it takes that back
    /// and makes it again with the step (`undoTop`, `redoTop`).
    public func edit(_ label: String, coalesce: AnyHashable? = nil, link: String? = nil, _ change: (D) -> D) {
        guard let before = active else { return }
        let after = tidy(before, change(before))
        if after == before || locked { return }
        let seq = StepOrder.next()
        if let coalesce, let last = undo.last, last.key == coalesce {
            if after == last.before {
                undo.removeLast()
            } else {
                var merged = last.with(last.before, after)
                merged.seq = seq
                undo[undo.count - 1] = merged
            }
        } else {
            undo.append(Step(label: label, before: before, after: after, key: coalesce, seq: seq, link: link))
            if undo.count > Self.maxUndo { undo.removeFirst(undo.count - Self.maxUndo) }
        }
        redo = []
        apply(after)
    }

    /// A change that is not an edit to take back (the base map looked at): applied to the open document and to every undo and redo
    /// step, so undoing a real edit never brings an old one back. Saved with the document like any other.
    public func setQuietly(_ change: @escaping (D) -> D) {
        guard let before = active else { return }
        let change = settled(change)
        let after = change(before)
        if after == before { return }
        undo = undo.map { $0.with(change($0.before), change($0.after)) }
        redo = redo.map { $0.with(change($0.before), change($0.after)) }
        apply(after)
    }

    /// A change that undo never brings back (a route moved to another set, which would then be in both): applied to the open document
    /// and to every version undo and redo hold, the steps it empties going with it.
    public func changeForGood(_ change: @escaping (D) -> D) {
        guard let before = active else { return }
        let change = settled(change)
        func kept(_ steps: [Step]) -> [Step] {
            steps.map { $0.with(change($0.before), change($0.after)) }.filter { $0.before != $0.after }
        }
        undo = kept(undo)
        redo = kept(redo)
        let after = change(before)
        if after != before { apply(after) } else { publishDepths() }
    }

    private func settled(_ change: @escaping (D) -> D) -> (D) -> D {
        let tidy = self.tidy
        return { d in tidy(d, change(d)) }
    }

    /// Takes back what was done under `coalesce` as if it had never been done (a tool's mode cancelled): its steps leave the history,
    /// undone or not, and `remove` is applied to the document and every other version, so neither undo nor redo brings it back.
    public func retract(_ coalesce: AnyHashable, _ remove: @escaping (D) -> D) {
        guard let before = active else { return }
        let change = settled(remove)
        let after = change(before)
        func kept(_ steps: [Step]) -> [Step] {
            steps.filter { $0.key != coalesce }.map { $0.with(change($0.before), change($0.after)) }
                .filter { $0.before != $0.after }
        }
        undo = kept(undo)
        redo = kept(redo)
        if after != before { apply(after) } else { publishDepths() }
    }

    /// Undoes the last edit; its label, or nil if there was nothing.
    @discardableResult
    public func undoLast() -> String? {
        if undo.isEmpty || locked { return nil }
        guard var step = undo.popLast() else { return nil }
        step.undoneSeq = StepOrder.next()
        step.key = nil
        redo.append(step)
        apply(step.before)
        return step.label
    }

    @discardableResult
    public func redoLast() -> String? {
        if redo.isEmpty || locked { return nil }
        guard var step = redo.popLast() else { return nil }
        step.undoneSeq = nil
        undo.append(step)
        apply(step.after)
        return step.label
    }

    private func apply(_ document: D) {
        active = document
        publishDepths()
        unsaved = true
        pending?.cancel()
        schedule()
    }

    /// The open document is owed a save although no edit changed it (a change `tidy` made as it opened, a save that failed). Saved
    /// after the usual pause; a save already waiting is not put off.
    public func owe() {
        guard active != nil else { return }
        unsaved = true
        if pending == nil || pending!.isCancelled { schedule() }
    }

    private func schedule() {
        let wait = self.wait
        pending = Task { [weak self] in
            do { try await wait(Self.saveAfterStill) } catch { return }
            if Task.isCancelled { return }
            self?.pending = nil  // over: a change owed after this waits anew
            // A write of its own, which a later edit's cancelling this wait never cuts off half way. Nothing may escape: the change
            // stays owed (`saveFailed`), and the next flush or edit tries again.
            Task { try? await self?.write() }
        }
    }

    private func publishDepths() {
        if undoDepth != undo.count { undoDepth = undo.count }
        if redoDepth != redo.count { redoDepth = redo.count }
        if undoTop != undo.last?.mark { undoTop = undo.last?.mark }
        if redoTop != redo.last?.mark { redoTop = redo.last?.mark }
    }

    /// Writes the open document now, if it has changes its store does not: before it closes, another opens, or the app goes to the back.
    public func flush() async throws {
        pending?.cancel()
        pending = nil
        try await write()
    }

    private func write() async throws {
        try await writing.run {
            guard unsaved, let document = active else { return }
            unsaved = false
            do {
                let saved = try await store.save(document)
                saveFailed = false
                if idOf(saved) != idOf(document) { adopt(idOf(document), saved) }
            } catch {
                unsaved = true
                saveFailed = true
                throw error
            }
        }
    }

    /// The record was made anew under another id: the open document, and every step that can be undone to, take it.
    private func adopt(_ oldId: String, _ saved: D) {
        guard activeId == oldId else { return }
        let reidentify = self.reidentify
        undo = undo.map { $0.with(reidentify($0.before, saved), reidentify($0.after, saved)) }
        redo = redo.map { $0.with(reidentify($0.before, saved), reidentify($0.after, saved)) }
        active = active.map { reidentify($0, saved) }
    }
}
