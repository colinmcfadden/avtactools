import Foundation

/// Heavy server work goes first. The server runs on one Python interpreter, so while an analysis, a viewshed or an export is in
/// flight, background requests (sync pulls, prefetching) wait and the heavy work gets the server: the web's `requestPriority.js` and
/// Android's `PriorityGate`, for the same measured reason (an LZ analysis took 31.7 s instead of 11.6 s with tiles streaming beside it).
public actor PriorityGate {
    /// Heavy work under way, by ticket.
    private var open: Set<Int> = []
    private var next = 0
    private var idle: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// True while heavy work is in flight.
    public var isBusy: Bool { !open.isEmpty }

    /// Marks heavy work as started. End the ticket when it ends; ending it twice does nothing.
    public func begin() -> Ticket {
        next += 1
        open.insert(next)
        return Ticket(id: next)
    }

    public func end(_ ticket: Ticket) {
        guard open.remove(ticket.id) != nil, open.isEmpty else { return }
        let waiting = idle
        idle = []
        for continuation in waiting { continuation.resume() }
    }

    /// Returns at once when nothing heavy is running, otherwise when it ends.
    public func whenIdle() async {
        if open.isEmpty { return }
        await withCheckedContinuation { idle.append($0) }
    }

    public struct Ticket: Sendable, Hashable {
        let id: Int
    }
}

/// The paths that make the server work hard enough to notice competition (the web's `PRIORITY_PATHS`).
public enum PriorityPaths {
    static let heavy = [
        "/analyze-field",  // SAM
        "/terrain-analysis",  // slope from the DEMs
        "/threat-mask",  // viewshed
        "/export-package",
        "/generate-excel",
        "/brief/pdf",
        "/overlay-image",  // a mission overlay cut into tiles (web only so far)
    ]

    /// Whether a request to `url` (a path, or a whole URL) is heavy. A query string is ignored.
    public static func isHeavy(_ url: String) -> Bool {
        let path = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
        return heavy.contains { path.hasSuffix($0) }
    }
}
