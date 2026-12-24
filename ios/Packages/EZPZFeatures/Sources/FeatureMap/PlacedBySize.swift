import SwiftUI

/// Its content's middle, `fx` and `fy` halves of its own size from a place. It is laid out in one pass (a picture drawn once has no
/// second) and never larger than what it was offered: words placed off the edge by an alignment guide widened everything drawn over the
/// map, and the picture of it was then centred, every symbol and FLOT hundreds of points off its place.
struct PlacedBySize: Layout {
    let at: CGPoint
    let fx: Double
    let fy: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            let middle = CGPoint(x: bounds.minX + at.x + fx * size.width / 2, y: bounds.minY + at.y + fy * size.height / 2)
            view.place(at: middle, anchor: .center, proposal: .unspecified)
        }
    }
}
