import CoreMap
import DesignSystem
import SwiftUI

/// Everyone else's pointers over the map (Android's `PointersLayer`): an arrow in the person's colour with its tip on the place, and their
/// name on a pill below and to its right. It takes no touches: what is under a pointer is still tapped.
public struct PointersOverlay: View {
    let store: MapStore
    let pointers: [MapPointer]

    public init(store: MapStore, pointers: [MapPointer]) {
        self.store = store
        self.pointers = pointers
    }

    public var body: some View {
        let _ = store.drawn
        ZStack(alignment: .topLeading) {
            ForEach(pointers) { pointer in
                if let p = store.near(pointer.at) { mark(pointer).offset(x: p.x, y: p.y) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A place on the map is from its left edge, whatever the language.
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
    }

    private func mark(_ pointer: MapPointer) -> some View {
        let color = Color(argb: 0xFF00_0000 | pointer.color)
        return ZStack(alignment: .topLeading) {
            Arrow().fill(color)
            Arrow().stroke(Self.outline, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
            Text(pointer.label).font(.system(size: 11, weight: .bold)).foregroundStyle(Self.ink).lineLimit(1).fixedSize()
                .padding(.horizontal, 10).frame(minHeight: 19).background(color, in: Capsule())
                .offset(x: 12, y: 16)
        }
        .frame(width: 14, height: 21, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pointer.label)'s pointer")
    }

    /// The design's near-black, the same in every theme: the pill is the person's bright colour.
    private static let outline = Color(argb: 0xFF0D_1013)
    private static let ink = Color(argb: 0xFF0F_1216)

    /// The design's arrow, its tip at the place.
    private struct Arrow: Shape {
        func path(in _: CGRect) -> Path {
            Path { p in
                p.move(to: .zero)
                for (x, y) in [(0, 17), (4.4, 13), (7.4, 20), (10, 18.9), (7.1, 12.2), (12.6, 12.2)] {
                    p.addLine(to: CGPoint(x: x, y: y))
                }
                p.closeSubpath()
            }
        }
    }
}
