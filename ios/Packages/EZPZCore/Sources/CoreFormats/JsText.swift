import CoreJS

// What the web's `.LPS` and `.ths` readers do with a value out of a SQLite row (Android's `JsText`). Its trim is CoreJS's `Js.trim`
// and its `Number()` CoreJS's `JsNumber`; what is here is how those meet a SQLite value.
enum JsText {
    /// `Number(value)` for a value read from a SQLite row: a number is itself, text is read whole as JavaScript reads it (so `"12"`
    /// is 12, `"12 ft"` is NaN and blank text is 0). NULL and blobs are NaN: the caller decides what to do about a value that is not
    /// there.
    ///
    /// Android's reads text by a decimal pattern of its own, so `"0x22"` is NaN there and 34 here, as it is on the web.
    static func number(_ value: SqlValue) -> Double {
        switch value {
        case .integer(let i): Double(i)
        case .real(let d): d
        case .text(let s): JsNumber.parse(s)
        case .null, .blob: .nan
        }
    }

    /// A value used where the web writes `(value || fallback).trim()`. Text is itself; a number is shown as JavaScript shows it,
    /// except that zero is falsy there and so counts as missing; NULL and blobs are missing. (On the web a non-zero number there would
    /// be an error, since a number has no `trim`; a person's file should open instead.)
    static func text(_ value: SqlValue) -> String? {
        switch value {
        case .text(let s): s
        case .integer(let i): i == 0 ? nil : String(i)
        case .real(let d): d == 0 || d.isNaN ? nil : JsNumber.toText(d)
        case .null, .blob: nil
        }
    }

    /// `(value || fallback)` for text: an empty or missing value takes the fallback.
    static func text(_ value: SqlValue, or fallback: String) -> String {
        guard let text = text(value), !text.isEmpty else { return fallback }
        return text
    }
}

// Kotlin's `Double.toInt()` and `toLong()`, which Android's readers and exporter use: toward zero, NaN as 0, and a value past the range
// as its end, where Swift's `Int(_:)` would end the app.
enum KotlinNumbers {
    static func toInt(_ value: Double) -> Int {
        if value.isNaN { return 0 }
        if value >= Double(Int32.max) { return Int(Int32.max) }
        if value <= Double(Int32.min) { return Int(Int32.min) }
        return Int(value)
    }

    static func toLong(_ value: Double) -> Int64 {
        if value.isNaN { return 0 }
        if value >= 9_223_372_036_854_775_807.0 { return .max }
        if value <= -9_223_372_036_854_775_808.0 { return .min }
        return Int64(value)
    }
}
