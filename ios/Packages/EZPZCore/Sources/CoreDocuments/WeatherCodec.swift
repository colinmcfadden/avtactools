import CoreJS
import CoreModel

/// The last weather for each diagram, as the JSON a device keeps between launches (Android's `WeatherCodec`, the same format). Written by
/// hand, so what is on disk is a format of its own a later release can read, and a file that is damaged or from another release costs the
/// entries it cannot read and nothing more.
public enum WeatherCodec {
    static let version = 1

    public static func encode(_ snapshots: [String: WeatherSnapshot]) -> String {
        let entries = snapshots.sorted { $0.key < $1.key }.map { ($0.key, snapshot($0.value)) }
        return JSONTree.object(JSONObject([("version", .number(Double(version))), ("entries", .object(JSONObject(entries)))])).serialized
    }

    /// The snapshots in `text`; empty for text that is not this format. An entry that cannot be read is left out, the others are kept.
    public static func decode(_ text: String) -> [String: WeatherSnapshot] {
        guard let root = try? JSONTree.parse(text), root.objectValue != nil, number(root["version"]) == Double(version),
            let entries = root["entries"]?.objectValue
        else { return [:] }
        var read: [String: WeatherSnapshot] = [:]
        for entry in entries {
            if let snapshot = readSnapshot(entry.value) { read[entry.key] = snapshot }
        }
        return read
    }

    private static func snapshot(_ s: WeatherSnapshot) -> JSONTree {
        .object(
            JSONObject([
                ("lat", .number(s.at.lat)), ("lon", .number(s.at.lon)), ("fetchedAt", .number(Double(s.fetchedAtMillis))),
                ("observation", s.observation.map(observation) ?? .null), ("notams", notams(s.notams)),
            ]))
    }

    private static func observation(_ o: WeatherObservation) -> JSONTree {
        .object(
            JSONObject([
                ("stationId", .string(o.stationId)), ("stationName", .string(o.stationName)), ("distanceMiles", .number(o.distanceMiles)),
                ("windFrom", num(o.windFromDegrees.map(Double.init))), ("windVariable", .bool(o.windVariable)),
                ("windSpeedKt", num(o.windSpeedKt)),
                ("windGustKt", num(o.windGustKt)), ("tempC", num(o.tempC)), ("dewpointC", num(o.dewpointC)),
                ("altimeterInHg", num(o.altimeterInHg)), ("visibility", text(o.visibility)), ("flightCategory", text(o.flightCategory)),
                ("raw", text(o.rawReport)),
            ]))
    }

    private static func notams(_ n: Notams) -> JSONTree {
        switch n {
        case .clear: return .object(JSONObject([("kind", .string("clear"))]))
        case .unavailable: return .object(JSONObject([("kind", .string("unavailable"))]))
        case .listed(let groups):
            let list = groups.map { g in
                JSONTree.object(JSONObject([("title", .string(g.title)), ("texts", .array(g.texts.map { JSONTree.string($0) }))]))
            }
            return .object(JSONObject([("kind", .string("listed")), ("groups", .array(list))]))
        }
    }

    private static func readSnapshot(_ o: JSONTree) -> WeatherSnapshot? {
        guard o.objectValue != nil, let lat = number(o["lat"]), let lon = number(o["lon"]),
            let fetched = number(o["fetchedAt"]).flatMap({ Int64(exactly: $0) }), let notams = readNotams(o["notams"])
        else { return nil }
        var observation: WeatherObservation?
        if let element = o["observation"], element.objectValue != nil {
            guard let read = readObservation(element) else { return nil }
            observation = read
        }
        return WeatherSnapshot(at: LatLon(lat: lat, lon: lon), fetchedAtMillis: fetched, observation: observation, notams: notams)
    }

    private static func readObservation(_ o: JSONTree) -> WeatherObservation? {
        guard let stationId = o["stationId"]?.stringValue, let stationName = o["stationName"]?.stringValue else { return nil }
        return WeatherObservation(
            stationId: stationId, stationName: stationName, distanceMiles: number(o["distanceMiles"]) ?? 0,
            windFromDegrees: number(o["windFrom"]).flatMap { Int(exactly: $0) }, windVariable: o["windVariable"]?.boolValue ?? false,
            windSpeedKt: number(o["windSpeedKt"]), windGustKt: number(o["windGustKt"]), tempC: number(o["tempC"]),
            dewpointC: number(o["dewpointC"]), altimeterInHg: number(o["altimeterInHg"]), visibility: o["visibility"]?.stringValue,
            flightCategory: o["flightCategory"]?.stringValue, rawReport: o["raw"]?.stringValue)
    }

    private static func readNotams(_ o: JSONTree?) -> Notams? {
        switch o?["kind"]?.stringValue {
        case "clear": return .clear
        case "unavailable": return .unavailable
        case "listed":
            let groups = (o?["groups"]?.arrayValue?.elements ?? []).compactMap { g -> NotamGroup? in
                guard let title = g["title"]?.stringValue else { return nil }
                let texts = (g["texts"]?.arrayValue?.elements ?? []).compactMap(\.stringValue)
                return texts.isEmpty ? nil : NotamGroup(title: title, texts: texts)
            }
            return groups.isEmpty ? nil : .listed(groups)
        default: return nil
        }
    }

    private static func num(_ v: Double?) -> JSONTree { v.map { .number($0) } ?? .null }
    private static func text(_ v: String?) -> JSONTree { v.map { .string($0) } ?? .null }
    private static func number(_ v: JSONTree?) -> Double? {
        guard let n = v?.numberValue?.value, n.isFinite else { return nil }
        return n
    }
}
