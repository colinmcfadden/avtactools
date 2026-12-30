import CoreJS
import CoreNetwork

/// A pack's history as people read it: one line for each change. The web's `packHistory.js`, held to `packs/history.json`.
///
/// A change goes to the pack as one operation or several (a doghouse turned is its heading and the landing or takeoff heading it gives),
/// each with the change's one sentence, and the pack logs every operation as an event of its own. Events that follow one another in the
/// log, by one person, on one item, with one sentence and one outcome, are one line.
public enum PackHistory {
    /// `events`, the log oldest first, as the history's lines, oldest first. A line never holds events on both sides of `since` (where
    /// "new since you looked" starts), so nothing new is folded into what was seen.
    public static func lines(_ events: [PackEvent], since: Int? = nil) -> [[PackEvent]] {
        var lines: [[PackEvent]] = []
        for event in events {
            if let previous = lines.last?.last, !(since.map { previous.seq <= $0 && event.seq > $0 } ?? false), sameLine(previous, event) {
                lines[lines.count - 1].append(event)
            } else {
                lines.append([event])
            }
        }
        return lines
    }

    private static func sameLine(_ previous: PackEvent, _ event: PackEvent) -> Bool {
        event.seq == previous.seq + 1 && event.actor == previous.actor && Js.same(event.item, previous.item)
            && Js.same(event.summary, previous.summary) && event.status == previous.status && event.reason == previous.reason
    }
}
