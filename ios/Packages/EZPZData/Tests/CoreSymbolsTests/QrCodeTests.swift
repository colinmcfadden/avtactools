import CoreGraphics
import CoreImage
import Foundation
import Testing
import Vision

@testable import CoreSymbols

/// The codes read back by the system's own reader (Vision): what a phone's camera would read.
@Suite struct QrCodeTests {
    private func read(_ image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    @Test(arguments: [
        "LZ HAWK\n16S GC 28864 55349\n34.54568° N, 84.12346° W\nhttps://ezpztac.app/#grid=16SGC2886455349&name=LZ%20HAWK",
        "16S GC 28864 55349",
        // A name in another script: no ECI header says it is UTF-8, and it reads all the same.
        "ПОСАДКА 鷹 LZ\n16S GC 28864 55349\nhttps://ezpztac.app/#grid=16SGC2886455349",
    ])
    func whatIsDrawnReadsBack(_ text: String) throws {
        let image = try #require(QrCode.image(text, pixels: 600))
        #expect(image.width >= 600)
        #expect(image.width == image.height)
        #expect(try read(image) == [text])
    }

    @Test func aTextTooLongForACodeIsNone() {
        #expect(QrCode.image(String(repeating: "a", count: 5_000), pixels: 600) == nil)
    }
}
