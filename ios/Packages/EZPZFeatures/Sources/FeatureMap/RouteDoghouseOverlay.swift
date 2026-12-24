import CorePlanning
import SwiftUI

/// A doghouse on each leg of the routes shown (the web's `RouteDoghouseLayer`, `RouteDoghouses` held to its fixture): turned to the
/// leg's true course, standing clear of the line on the right of the way it is flown, and drawn smaller where the leg is too short on
/// the screen to hold it, down to a floor, never put away. It takes no touch: the route's line and points under it keep theirs.
public struct RouteDoghouseOverlay: View {
    let store: MapStore

    public init(store: MapStore) { self.store = store }

    public var body: some View {
        let _ = store.drawn
        let bearing = store.camera?.bearingDegrees ?? 0
        // The fixture's zooms are Leaflet's: MapLibre's plus one.
        let zoom = store.zoom + 1
        ZStack(alignment: .topLeading) {
            if store.routeDoghousesShown {
                ForEach(store.routeDoghouses, id: \.key) { d in
                    if let p = store.near(.init(lat: d.lat, lon: d.lon)) {
                        RouteDoghouseBox(box: d.box)
                            .offset(x: d.offsetX, y: d.offsetY)
                            .rotationEffect(.degrees(d.rotation - bearing))
                            .scaleEffect(RouteDoghouses.scale(lengthPx0: d.lengthPx0, zoom: zoom, min: store.leastDoghouse))
                            .position(p)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The web's doghouse box (`doghouseBoxHtml`): the point the leg flies to in a black roof, then the leg's course, its time as
/// minutes+seconds, its length and its airspeed, black on white in every theme, 60 points wide.
struct RouteDoghouseBox: View {
    let box: RouteDoghouses.Box

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Roof().fill(.black).frame(width: 60, height: 20)
                Text(box.id).font(.system(size: 10, weight: .bold)).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
                    .frame(width: 40).padding(.top, 7)
            }
            VStack(spacing: 0) {
                row(Text("\(box.heading)°"))
                Divider().overlay(.black)
                row(Text("\(box.minutes)+\(box.seconds)"))
                Divider().overlay(.black)
                row(Text(box.distance) + Text(" km").font(.system(size: 10, weight: .bold, design: .monospaced)))
                Divider().overlay(.black)
                row(Text(box.airspeed) + Text(" kts").font(.system(size: 10, weight: .bold, design: .monospaced)))
            }
            .frame(width: 60)
            .background(.white)
            .overlay(Rectangle().strokeBorder(.black, lineWidth: 2))
        }
        .foregroundStyle(.black)
        .dynamicTypeSize(.large)
        .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
        .fixedSize()
    }

    private func row(_ text: Text) -> some View {
        text.font(.system(size: 12, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7).padding(.vertical, 2)
            .frame(maxWidth: .infinity)
    }

    private struct Roof: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.closeSubpath()
            return p
        }
    }
}
