import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A text as a QR code, from Core Image (Android's `GridQr` is ZXing's): error correction M and a two-module quiet zone, as the web's.
/// The bytes are UTF-8 with no ECI header saying so, which Core Image cannot write, as the web's are.
public enum QrCode {
    static let quiet = 2

    /// Black on white, a whole number of pixels to the module so no edge is blurred, at least `pixels` across; nil for a text too long to fit.
    public static func image(_ text: String, pixels: Int) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage, code.extent.width > 0,
            let modules = CIContext().createCGImage(code, from: code.extent)
        else { return nil }
        // Core Image puts a one-module margin of its own round the code.
        let across = modules.width + 2 * (quiet - 1)
        let scale = max(1, (pixels + across - 1) / across)
        let side = across * scale
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .none
        let inset = (quiet - 1) * scale
        context.draw(modules, in: CGRect(x: inset, y: inset, width: modules.width * scale, height: modules.height * scale))
        return context.makeImage()
    }
}
