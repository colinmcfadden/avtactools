import Observation

/// One history of the documents that can be undone: what its newest step is, what a redo would make again, and how to do each.
@MainActor
public struct UndoSource {
    public var undoTop: () -> StepMark?
    public var redoTop: () -> StepMark?
    public var undo: () -> Void
    public var redo: () -> Void

    public init(
        undoTop: @escaping () -> StepMark?, redoTop: @escaping () -> StepMark?, undo: @escaping () -> Void, redo: @escaping () -> Void
    ) {
        self.undoTop = undoTop
        self.redoTop = redoTop
        self.undo = undo
        self.redo = redo
    }
}

/// A drawing under way: while there is one, undo takes back its last point and nothing else.
@MainActor
public struct UndoDraft {
    public var points: Int
    public var removeLast: () -> Void

    public init(points: Int, removeLast: @escaping () -> Void) {
        self.points = points
        self.removeLast = removeLast
    }
}

/// One Undo for what is on the map (the web's `useUndo`): each document keeps its own history (the LZ/PZ open, the set of routes
/// open), and Undo takes the newest step among them, so it is "the last thing I did" wherever that was, and never changes a document
/// that is not open. Redo makes again the step undone last, while nothing has been done since.
@MainActor
@Observable
public final class UndoAcross {
    /// What the last undo or redo did, in words, for a toast; the screen puts it away.
    public var notice: String?
    @ObservationIgnored private let sources: () -> [UndoSource]
    @ObservationIgnored private let draft: () -> UndoDraft?

    /// - Parameters:
    ///   - sources: the histories, read each time (an observable source makes a screen that reads this follow it).
    ///   - draft: the drawing under way, if any.
    public init(sources: @escaping () -> [UndoSource], draft: @escaping () -> UndoDraft? = { nil }) {
        self.sources = sources
        self.draft = draft
    }

    /// The source whose newest step is the newest of all.
    func undoTarget() -> (source: UndoSource, step: StepMark)? {
        var best: (source: UndoSource, step: StepMark)?
        for source in sources() {
            guard let step = source.undoTop() else { continue }
            if best == nil || step.seq > best!.step.seq { best = (source, step) }
        }
        return best
    }

    /// The source holding the step undone last, while nothing has been done since anywhere.
    func redoTarget() -> (source: UndoSource, step: StepMark)? {
        var best: (source: UndoSource, step: StepMark)?
        var newest = 0
        for source in sources() {
            if let step = source.redoTop(), let undone = step.undoneSeq, best == nil || undone > (best!.step.undoneSeq ?? 0) {
                best = (source, step)
            }
            newest = max(newest, source.undoTop()?.seq ?? 0)
        }
        guard let best, let undone = best.step.undoneSeq, newest < undone else { return nil }
        return best
    }

    public var canUndo: Bool {
        if let draft = draft() { return draft.points > 0 }
        return undoTarget() != nil
    }

    public var canRedo: Bool { draft() == nil && redoTarget() != nil }

    /// What an undo would take back, in words: "Move helicopter", or nil with nothing to take back.
    public var undoLabel: String? {
        if let draft = draft() { return draft.points > 0 ? "Remove last point" : nil }
        return undoTarget()?.step.label
    }

    public var redoLabel: String? { draft() == nil ? redoTarget()?.step.label : nil }

    /// Takes back the last thing done, wherever it was. What was undone, in words ("Undid: Move helicopter"), or nil with nothing.
    @discardableResult
    public func undo() -> String? {
        if let draft = draft() {
            guard draft.points > 0 else { return nil }
            draft.removeLast()
            return nil
        }
        guard let target = undoTarget() else { return nil }
        target.source.undo()
        notice = "Undid: \(target.step.label)"
        return notice
    }

    /// Makes again the step undone last. What was redone, in words, or nil with nothing.
    @discardableResult
    public func redo() -> String? {
        guard draft() == nil, let target = redoTarget() else { return nil }
        target.source.redo()
        notice = "Redid: \(target.step.label)"
        return notice
    }
}
