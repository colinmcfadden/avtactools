import CoreGeo
import CoreModel
import CorePlanning
import Foundation

/// The FLOTs and phase lines on the map (docs/IOS_PLAN.md §1.4), as plain data: each line's places, how it is drawn and whether it is
/// held, and a line being drawn. The map draws them in screen space, since a FLOT's scallops are the screen's size at any zoom.
public struct MeasuresScene: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case flot, phaseLine }
        public var setId: String
        public var lineId: String
        public var kind: Kind
        public var points: [LatLon]
        public var flipped: Bool
        /// `FLOT` or `PL <NAME>`: text a person typed, drawn as text.
        public var label: String
        public var held: Bool

        public init(
            setId: String, lineId: String, kind: Kind, points: [LatLon], flipped: Bool, label: String, held: Bool
        ) {
            self.setId = setId
            self.lineId = lineId
            self.kind = kind
            self.points = points
            self.flipped = flipped
            self.label = label
            self.held = held
        }
    }

    public var lines: [Line]
    public var draft: [LatLon]
    public var draftKind: Line.Kind?

    public init(lines: [Line] = [], draft: [LatLon] = [], draftKind: Line.Kind? = nil) {
        self.lines = lines
        self.draft = draft
        self.draftKind = draftKind
    }

    /// The scallops of a FLOT drawn at `pixels`, clipped to `box`, as runs of screen points.
    public static func scallops(_ pixels: [CorePlanning.ScreenPoint], flipped: Bool, box: ScreenBox) -> [[CorePlanning.ScreenPoint]] {
        Flots.scallopRuns(pixels, flipped: flipped, within: box)
    }
}

/// Which line a tap on the map was on: the nearest within a finger's reach of any of its legs, a held one first.
public enum MeasuresHitTest {
    public static func pick(
        _ scene: MeasuresScene, at point: ScreenPoint, reach: Double, project: (LatLon) -> ScreenPoint?
    ) -> MeasuresScene.Line? {
        var best: (MeasuresScene.Line, Double)?
        for line in scene.lines {
            let pixels = line.points.compactMap(project)
            for (a, b) in zip(pixels, pixels.dropFirst()) {
                let d = distance(point, a, b) - (line.held ? 4 : 0)
                if d <= reach, d < (best?.1 ?? .infinity) { best = (line, d) }
            }
        }
        return best?.0
    }

    /// From `p` to the segment `a`–`b`.
    static func distance(_ p: ScreenPoint, _ a: ScreenPoint, _ b: ScreenPoint) -> Double {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let length = dx * dx + dy * dy
        let t = length == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

extension MeasuresScene {
    /// A label as the map places it: its words, the point it hangs from (already moved off the line by the web's gap), and how far its
    /// middle is from that point in halves of its own width and height (a phase line's end is on the label's edge, a FLOT's centred).
    public struct Label: Sendable {
        public var text: String
        public var at: CGPoint
        public var fx: Double
        public var fy: Double
        public var flot: Bool
    }

    /// One line in screen points: its path, a FLOT's scallops clipped to the view, and its labels.
    public struct Drawn: Sendable {
        public var line: Line
        public var path: [CGPoint]
        public var scallops: [[CGPoint]]
        public var labels: [Label]
    }

    /// The web's gaps: a FLOT's label 15 px off the line on its scallops' side, a phase line's 5 px beyond each end.
    static let flotLabelOffset = 15.0
    static let phaseLabelGap = 5.0

    /// Every line in screen points for a view of `size`, through `project`.
    public func drawn(size: CGSize, project: (LatLon) -> CGPoint?) -> [Drawn] {
        let box = ScreenBox(minX: -40, minY: -40, maxX: size.width + 40, maxY: size.height + 40)
        return lines.compactMap { line in
            let path = line.points.compactMap(project)
            guard path.count >= 2 else { return nil }
            let pixels = path.map { CorePlanning.ScreenPoint(x: $0.x, y: $0.y) }
            switch line.kind {
            case .flot:
                let runs = Self.scallops(pixels, flipped: line.flipped, box: box).map { $0.map { CGPoint(x: $0.x, y: $0.y) } }
                let label = Flots.labelSpot(pixels, flipped: line.flipped).map { spot in
                    Label(
                        text: line.label,
                        at: CGPoint(x: spot.x + spot.awayX * Self.flotLabelOffset, y: spot.y + spot.awayY * Self.flotLabelOffset),
                        fx: 0, fy: 0, flot: true)
                }
                return Drawn(line: line, path: path, scallops: runs, labels: label.map { [$0] } ?? [])
            case .phaseLine:
                let labels = PhaseLines.ends(pixels).map { end in
                    let shift = PhaseLines.labelShift(ux: end.ux, uy: end.uy)
                    return Label(
                        text: line.label,
                        at: CGPoint(x: end.x + end.ux * Self.phaseLabelGap, y: end.y + end.uy * Self.phaseLabelGap),
                        fx: shift.fx, fy: shift.fy, flot: false)
                }
                return Drawn(line: line, path: path, scallops: [], labels: labels)
            }
        }
    }
}
