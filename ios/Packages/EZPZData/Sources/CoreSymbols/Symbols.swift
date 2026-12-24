import CoreGraphics
import CoreJS
import Foundation
import JavaScriptCore
import SwiftDraw
import Synchronization

/// What to draw: a MIL-STD-2525C `sidc`, the two labels milsymbol puts round it (a unit's designation and the formation above it,
/// blank for none), and the symbol's `size`, which is what the web passes milsymbol: 32 for a marker on the map, 64 for the preview.
public struct SymbolSpec: Hashable, Sendable {
    /// The size the web draws a unit marker at, and the one the presets are pre-rendered at.
    public static let mapSize = 32

    public var sidc: String
    public var uniqueDesignation: String
    public var higherFormation: String
    public var size: Int

    public init(sidc: String, uniqueDesignation: String = "", higherFormation: String = "", size: Int = SymbolSpec.mapSize) {
        self.sidc = sidc
        self.uniqueDesignation = uniqueDesignation
        self.higherFormation = higherFormation
        self.size = size
    }

    public var hasLabels: Bool { !uniqueDesignation.isEmpty || !higherFormation.isEmpty }
}

/// A symbol as milsymbol draws it: an SVG whose frame is `width` by `height` (at the size asked for, the points the web draws), and
/// the anchor, the point in it that sits on the map position (the middle of the symbol's frame, not of the picture when labels are
/// drawn round it, nor when a headquarters stands on its staff).
public struct SymbolSvg: Hashable, Sendable {
    public var svg: String
    public var width: Double
    public var height: Double
    public var anchorX: Double
    public var anchorY: Double
}

/// What a source said of a symbol.
public enum SvgResult: Hashable, Sendable {
    case found(SymbolSvg)
    /// The source drew it, and it is not a symbol.
    case invalid
    /// The source cannot say (it does not have this one). Another may.
    case notHere
}

/// A symbol as pixels: `image` at `scale` pixels to the point, `width` by `height` points, and the anchor in points.
public struct RenderedSymbol: @unchecked Sendable {
    public let image: CGImage
    public let scale: Double
    public let width: Double
    public let height: Double
    public let anchorX: Double
    public let anchorY: Double
}

/// What asking for a symbol came to.
public enum SymbolOutcome: @unchecked Sendable {
    case drawn(RenderedSymbol)
    /// The code is not a symbol milsymbol knows how to draw.
    case invalid
    /// It could not be drawn now (milsymbol could not be loaded, or the picture would not draw). Never cached.
    case unavailable
}

/// Where the bundled files are: milsymbol, the script that asks it, and the pre-rendered presets.
enum SymbolFiles {
    static let directory: URL = Bundle.module.resourceURL!.appendingPathComponent("Symbols")
    static func text(_ name: String) -> String? { try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) }
}

/// The symbols that ship pre-rendered (Android's `PresetSymbols`): every unit preset in each of the four affiliations and the threat
/// presets, drawn by the web's milsymbol at size 32 (`contracts/fixtures/symbols`, copied here and held to it by a test). A symbol with
/// labels is never one: the labels are part of milsymbol's picture.
public struct PresetSymbols: Sendable {
    struct Entry: Sendable {
        var file: String
        var width, height, anchorX, anchorY: Double
    }

    let index: [String: Entry]
    /// Every preset SIDC, in the order the web lists them.
    public let sidcs: [String]

    public init() {
        var index: [String: Entry] = [:]
        var order: [String] = []
        if let text = SymbolFiles.text("presets.json"), let tree = try? JSONTree.parse(text),
            let symbols = tree["symbols"]?.arrayValue
        {
            for item in symbols {
                guard let sidc = item["sidc"]?.stringValue, let file = item["file"]?.stringValue,
                    let w = item["width"]?.numberValue?.value, let h = item["height"]?.numberValue?.value,
                    let x = item["anchorX"]?.numberValue?.value, let y = item["anchorY"]?.numberValue?.value
                else { continue }
                index[sidc] = Entry(file: file, width: w, height: h, anchorX: x, anchorY: y)
                order.append(sidc)
            }
        }
        self.index = index
        sidcs = order
    }

    public func has(_ sidc: String) -> Bool { index[sidc] != nil }

    /// The preset's SVG scaled to the size asked (a vector, so it scales as milsymbol would to within a hair).
    public func svg(_ spec: SymbolSpec) -> SvgResult {
        guard !spec.hasLabels, let entry = index[spec.sidc],
            let svg = SymbolFiles.text(entry.file)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return .notHere }
        let scale = Double(spec.size) / Double(SymbolSpec.mapSize)
        return .found(
            SymbolSvg(
                svg: svg, width: entry.width * scale, height: entry.height * scale, anchorX: entry.anchorX * scale,
                anchorY: entry.anchorY * scale))
    }
}

/// What `ezpzRenderSymbol` answers: one JSON string, `{valid: false}` or `{valid: true, svg, width, height, anchorX, anchorY}`.
/// `contracts/fixtures/symbols/script.json` carries real answers to read it against.
public enum ScriptAnswer {
    /// The SVG the script drew, `.invalid` when it said so, or nil when the answer is not one the script gives.
    public static func parse(_ answer: String) -> SvgResult? {
        guard let tree = try? JSONTree.parse(answer), case .object(let o) = tree else { return nil }
        guard o["valid"]?.boolValue == true else { return o["valid"]?.boolValue == false ? .invalid : nil }
        func number(_ key: String) -> Double? { o[key]?.numberValue.flatMap { $0.value.isFinite ? $0.value : nil } }
        guard let svg = o["svg"]?.stringValue, !svg.trimmingCharacters(in: .whitespaces).isEmpty,
            let width = number("width"), let height = number("height"), let anchorX = number("anchorX"),
            let anchorY = number("anchorY"), width > 0, height > 0
        else { return nil }
        return .found(SymbolSvg(svg: svg, width: width, height: height, anchorX: anchorX, anchorY: anchorY))
    }
}

/// milsymbol itself, run in JavaScriptCore in the process (docs/IOS_PLAN.md §4: no sandbox to be missing, no binder limit), for every
/// symbol that is not a preset. The context is made on first use and kept; it is used by one call at a time.
public actor ScriptSymbols {
    private var context: JSContext?
    private var failed = false

    public init() {}

    /// The script's own answer, as text, for `sidc` with `options` (the JSON the web passes milsymbol): what `script.json` records.
    public func answer(_ sidc: String, optionsJson: String) -> String? {
        guard let context = load(), let render = context.objectForKeyedSubscript("ezpzRenderSymbol") else { return nil }
        let result = render.call(withArguments: [sidc, optionsJson])
        guard let result, result.isString else { return nil }
        return result.toString()
    }

    public func svg(_ spec: SymbolSpec) -> SvgResult {
        var options: [(String, JSONTree)] = [("size", .number(Double(spec.size)))]
        if !spec.uniqueDesignation.isEmpty { options.append(("uniqueDesignation", .string(spec.uniqueDesignation))) }
        if !spec.higherFormation.isEmpty { options.append(("higherFormation", .string(spec.higherFormation))) }
        guard let text = answer(spec.sidc, optionsJson: JSONTree.object(JSONObject(options)).serialized),
            let parsed = ScriptAnswer.parse(text)
        else { return .notHere }
        return parsed
    }

    private func load() -> JSContext? {
        if let context { return context }
        if failed { return nil }
        guard let milsymbol = SymbolFiles.text("milsymbol.js"), let script = SymbolFiles.text("ezpz-render.js"),
            let made = JSContext()
        else {
            failed = true
            return nil
        }
        made.evaluateScript(milsymbol)
        made.evaluateScript(script)
        guard made.exception == nil, made.objectForKeyedSubscript("ezpzRenderSymbol")?.isObject == true else {
            failed = true
            return nil
        }
        context = made
        return made
    }
}

/// Draws an SVG with SwiftDraw into pixels, `scale` to the point.
public enum SymbolRasterizer {
    public static func render(_ symbol: SymbolSvg, scale: Double) -> RenderedSymbol? {
        guard let svg = SVG(xml: symbol.svg) else { return nil }
        let pixelsWide = max(1, Int((symbol.width * scale).rounded(.up)))
        let pixelsHigh = max(1, Int((symbol.height * scale).rounded(.up)))
        guard pixelsWide <= 1024, pixelsHigh <= 1024,
            let context = CGContext(
                data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Core Graphics counts up from the bottom; an SVG down from the top.
        context.translateBy(x: 0, y: CGFloat(pixelsHigh))
        context.scaleBy(x: 1, y: -1)
        context.draw(svg, in: CGRect(x: 0, y: 0, width: symbol.width * scale, height: symbol.height * scale))
        guard let image = context.makeImage() else { return nil }
        return RenderedSymbol(
            image: image, scale: scale, width: symbol.width, height: symbol.height, anchorX: symbol.anchorX, anchorY: symbol.anchorY)
    }
}

/// Symbols as pixels (Android's `DefaultSymbolRenderer`): the presets first, then milsymbol in JavaScriptCore; kept in a cache of the
/// most recent few hundred, so the map asks once for each. What could not be drawn now is never kept.
public actor SymbolRenderer {
    public static let shared = SymbolRenderer()

    private let presets = PresetSymbols()
    private let script = ScriptSymbols()
    private var cache: [Key: SymbolOutcome] = [:]
    private var order: [Key] = []
    private let limit = 256

    struct Key: Hashable {
        var spec: SymbolSpec
        var scale: Double
    }

    public init() {}

    public func render(_ spec: SymbolSpec, scale: Double) async -> SymbolOutcome {
        let key = Key(spec: spec, scale: scale)
        if let known = cache[key] { return known }
        var result = presets.svg(spec)
        if case .notHere = result { result = await script.svg(spec) }
        let outcome: SymbolOutcome
        switch result {
        case .found(let svg): outcome = SymbolRasterizer.render(svg, scale: scale).map { .drawn($0) } ?? .unavailable
        case .invalid: outcome = .invalid
        case .notHere: outcome = .unavailable
        }
        if case .unavailable = outcome { return outcome }
        cache[key] = outcome
        order.append(key)
        if order.count > limit { cache[order.removeFirst()] = nil }
        return outcome
    }
}
