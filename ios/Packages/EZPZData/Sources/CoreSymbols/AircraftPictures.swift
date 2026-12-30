import CoreGraphics
import Foundation

/// The UH-60's top view (Android's `uh60.svg`, byte for byte: the original EZ/PZ helicopter redrawn to the UH-60L/M's published
/// dimensions, in decimetres with the mast at the middle), drawn with SwiftDraw in the helicopter's colours: black with `#64F338`, or
/// `#FF3B30` in its place for an aircraft too close to another.
public enum AircraftPictures {
    /// The SVG's square viewBox across, and its rotor's diameter in it: the profile's rotor diameter scales the whole picture, which is
    /// this many rotor diameters wide, centred on the mast.
    public static let uh60Side = 236.6
    public static let uh60Rotor = 163.6
    public static var uh60WidthPerRotorDiameter: Double { uh60Side / uh60Rotor }

    static let normal = "#64F338"
    static let violation = "#FF3B30"

    static let uh60Svg: String? = try? String(
        contentsOf: SymbolFiles.directory.appendingPathComponent("aircraft/uh60.svg"), encoding: .utf8)

    nonisolated(unsafe) private static var cache: [Key: CGImage] = [:]
    private static let lock = NSLock()

    struct Key: Hashable {
        let violating: Bool
        let pixels: Int
    }

    /// The UH-60 at least `pixels` across, square, in its state's colours; nil if it could not be drawn. Drawn in steps of 32 pixels
    /// up to 1,024 and kept, so a zoom does not draw it again at every size.
    public static func uh60(violating: Bool, pixels: Double) -> CGImage? {
        guard pixels.isFinite, pixels > 0 else { return nil }
        let size = min(1024, max(32, Int((pixels / 32).rounded(.up)) * 32))
        let key = Key(violating: violating, pixels: size)
        lock.lock()
        defer { lock.unlock() }
        if let kept = cache[key] { return kept }
        guard var svg = uh60Svg else { return nil }
        if violating { svg = svg.replacingOccurrences(of: normal, with: violation, options: .caseInsensitive) }
        let side = Double(size)
        guard
            let image = SymbolRasterizer.render(
                SymbolSvg(svg: svg, width: side, height: side, anchorX: side / 2, anchorY: side / 2), scale: 1)?.image
        else { return nil }
        cache[key] = image
        return image
    }
}
