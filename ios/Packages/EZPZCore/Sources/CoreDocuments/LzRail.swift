/// What of the LZ/PZ's tool rail fits on the map's edge (Android's `railFits` and `railSplit`): the column where the room holds every tool;
/// else as many as fit, the last place a *More* button listing the rest, never hiding the tool whose mode is on; nothing where not even
/// one button fits.
public enum LzRail {
    /// How many buttons `size` tall, `gap` apart, stand in `room`.
    public static func fits(room: Double, size: Double, gap: Double) -> Int {
        guard room.isFinite, size > 0, room >= size else { return 0 }
        return Int(((room + gap) / (size + gap)).rounded(.down))
    }

    /// Which of `count` tools stand in the column and which are in *More*, by index. `on` is the tool whose mode is on.
    public static func split(count: Int, fits: Int, on: Int?) -> (shown: [Int], more: [Int]) {
        let all = Array(0..<count)
        if fits >= count { return (all, []) }
        if fits <= 0 { return ([], []) }
        var shown = Array(all.prefix(fits - 1))
        if let on, all.contains(on), !shown.contains(on), !shown.isEmpty {
            shown[shown.count - 1] = on
        }
        return (shown, all.filter { !shown.contains($0) })
    }
}
