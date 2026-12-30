import CoreGraphics
import CoreTesting
import Foundation
import Testing

@testable import CoreSymbols

/// The UH-60's picture: Android's file, byte for byte, cut out as Android cuts it, and drawn in both states.
@Suite struct AircraftPictureTests {
    @Test func theUh60IsTheFileAndroidShips() throws {
        let ours = try Data(contentsOf: SymbolFiles.directory.appendingPathComponent("aircraft/uh60.svg"))
        #expect(ours == (try Fixtures.repositoryBytes("android/feature-map/src/main/assets/aircraft/uh60.svg")))
        // Its frame is its viewBox, centred on the mast, and its rotor the disc's diameter (Android's `UH60_FRAME`).
        let svg = try #require(AircraftPictures.uh60Svg)
        #expect(svg.contains(#"viewBox="-118.3 -118.3 236.6 236.6""#))
        #expect(svg.contains(#"r="81.8""#))
        #expect(AircraftPictures.uh60Rotor == 2 * 81.8)
    }

    @Test func isDrawnInStepsAndInEachStatesColour() throws {
        let normal = try #require(AircraftPictures.uh60(violating: false, pixels: 70))
        #expect(normal.width == 96 && normal.height == 96)
        let red = try #require(AircraftPictures.uh60(violating: true, pixels: 70))
        // On the rotor's ring above the mast (81.8 of 236.6 across 96 pixels): green, and red in its place.
        let green = pixel(normal, 48, 48 - 33)
        let alarm = pixel(red, 48, 48 - 33)
        #expect(green[1] > 200 && green[0] < 150)
        #expect(alarm[0] > 200 && alarm[1] < 100)
        #expect(AircraftPictures.uh60(violating: false, pixels: 5000)?.width == 1024)
        #expect(AircraftPictures.uh60(violating: false, pixels: .nan) == nil)
    }

    /// The RGBA at (x, y), counted from the top.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return bytes
    }
}
