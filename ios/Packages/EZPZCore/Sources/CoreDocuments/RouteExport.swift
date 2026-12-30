import CoreFormats
import CoreModel
import CorePlanning
import Foundation

/// A file made for the person to share: its name and bytes.
public struct ExportFile: Equatable, Sendable, Identifiable {
    public var fileName: String
    public var bytes: Data
    /// Something to know about the file before it is sent (an airframe that opens in AMPS as a UH-60L).
    public var warning: String?
    public var id: String { fileName }

    public init(fileName: String, bytes: Data, warning: String? = nil) {
        self.fileName = fileName
        self.bytes = bytes
        self.warning = warning
    }
}

/// The two route files other apps take: GPX (ATAK, Garmin Pilot, most map apps, ForeFlight) and the Garmin flight plan.
public enum HandoffFormat: Sendable { case gpx, fpl }

/// Exporting routes as an AMPS mission (Android's `RouteExport`, the web's `buildSketchMsnx`): every route, as planned, on the bundled
/// UH-60L mission, the file named for the routes. A route planned for another airframe still opens in AMPS as a UH-60L (its vehicle
/// model is AMPS's own and cannot be made here), and the person is told.
public enum RouteExport {
    /// The mission for `routes`, or why not, in words.
    public static func build(_ routes: [SketchRoute], template: Data?, today: LocalDate = .today()) -> Result<ExportFile, FormatError> {
        if routes.isEmpty { return .failure(FormatError("There is no route to export.")) }
        if let short = routes.first(where: { RouteCalc.planPoints($0.points).count < 2 }) {
            return .failure(FormatError("\(short.name) needs at least two named points before it can be exported."))
        }
        guard let template else { return .failure(FormatError("The mission template is missing from this build.")) }
        do {
            let bytes = try MsnxWriter.build(
                template: template, routes: routes, missionName: routes.map(\.name).joined(separator: "_"), today: today)
            return .success(ExportFile(fileName: fileName(routes), bytes: bytes, warning: warning(routes)))
        } catch {
            return .failure(FormatError("The mission could not be built: \(error.message)"))
        }
    }

    /// `NAME_NAME.msnx`: the routes' names joined, made safe for a file system and a chat app.
    public static func fileName(_ routes: [SketchRoute]) -> String {
        ExportNames.stem(routes.map(\.name).joined(separator: "_"), fallback: "ROUTES") + ".msnx"
    }

    static func warning(_ routes: [SketchRoute]) -> String? {
        guard let other = routes.first(where: { $0.plan.aircraftProfile.lowercased() != "uh60l" }) else { return nil }
        let name = other.plan.aircraft.trimmingCharacters(in: .whitespaces)
        let notA = name.isEmpty ? "the selected aircraft" : "a \(name)"
        let trueFile = name.isEmpty ? "a file for the selected aircraft" : "a true \(name) file"
        return "This mission will open in AMPS as a UH-60L, not \(notA). Planned speeds, altitudes, and winds still export correctly. "
            + "To get \(trueFile), an administrator needs to attach that airframe's AMPS package to the profile."
    }
}

/// The names exported files are given (Android's `ExportNames`).
enum ExportNames {
    /// `name` made safe as the start of a file name: anything a file system or a chat app trips over an underscore, never empty.
    static func stem(_ name: String, fallback: String) -> String {
        var s = String(name.map { $0.isLetter || $0.isNumber || " -_.".contains($0) ? $0 : "_" })
        while let r = s.range(of: "..") {
            var end = r.upperBound
            while end < s.endIndex, s[end] == "." { end = s.index(after: end) }
            s.replaceSubrange(r.lowerBound..<end, with: "_")
        }
        func trimmed(_ t: String) -> String { t.trimmingCharacters(in: CharacterSet(charactersIn: " ._")) }
        let base = trimmed(String(trimmed(s).prefix(80)))
        return base.isEmpty ? fallback : base
    }
}
