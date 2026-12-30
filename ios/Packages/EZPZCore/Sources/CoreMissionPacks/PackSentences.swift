import CoreJS

/// The fixed sentences a client sends for a mission pack's history, and how a new item and a kept version of one are named: the web's
/// `packSentences.js`, held to `contracts/fixtures/packs/describe.json` (`summaries`) and `shared.json` (`myEditsName`). Every client
/// writes the same words, so a pack's history reads the same whoever made each change.
///
/// An actor is who did it, as `actorName` names them; nil or empty is "Someone".
public enum PackSentences {
    /// The kinds this client names items of. A document's or map layer's item is made by the server, from the file it checked, so it has
    /// no default name nor sentence of its own; the client still names the item, so an upload asked again after a lost answer is the same item.
    public enum Kind: String, Sendable, CaseIterable {
        case lz, route, pointset, threatset, document, maplayer

        var prefix: String {
            switch self {
            case .lz: "lz"
            case .route: "rt"
            case .pointset: "ps"
            case .threatset: "ts"
            case .document: "doc"
            case .maplayer: "layer"
            }
        }

        var word: String {
            switch self {
            case .lz: "LZ/PZ"
            case .route: "route set"
            case .pointset: "point set"
            case .threatset: "threat set"
            case .document: "document"
            case .maplayer: "map layer"
            }
        }
    }

    /// The longest name a kept version is saved under, in UTF-16 units as the web counts them.
    public static let maxKeptName = 100

    static func who(_ actor: String?) -> String { Js.filled(actor) ?? "Someone" }

    /// Who a person is in the history: their name, else their sign-in address, else "Someone".
    public static func actorName(name: String?, email: String?) -> String { Js.filled(name) ?? Js.filled(email) ?? "Someone" }

    /// A new item's uuid in a pack: its kind's prefix and an id the client chose.
    public static func packItemId(_ kind: Kind, _ id: String) -> String { "\(kind.prefix)-\(id)" }

    /// What a new item is called: `name` trimmed as JavaScript trims (never upper-cased), or when that is blank its kind's default,
    /// numbered one more than the `count` of items of that kind the pack has.
    public static func newItemName(_ kind: Kind, name: String?, count: Int) -> String {
        let trimmed = Js.trim(name ?? "")
        if !trimmed.isEmpty { return trimmed }
        return switch kind {
        case .lz: "LZ/PZ \(count + 1)"
        case .route: "ROUTES \(count + 1)"
        case .pointset: "LOCAL POINTS"
        case .threatset: count != 0 ? "THREATS \(count + 1)" : "THREATS"
        case .document, .maplayer: kind.word.uppercased()
        }
    }

    /// The history's sentence for an item made in the pack; a point set's says how many points it has, a threat set's how many
    /// threats (`count`).
    public static func createSummary(_ actor: String?, _ kind: Kind, name: String, count: Int = 0) -> String {
        let counted = kind == .threatset ? "threat" : "point"
        let tail = kind == .pointset || kind == .threatset ? " (\(grouped(count)) \(counted)\(count == 1 ? "" : "s"))" : ""
        return "\(who(actor)) added the \(kind.word) \"\(name)\"\(tail)."
    }

    /// The `item.create` that makes `item` with `data`, named as `newItemName` says, with its sentence.
    public static func newItemOp(
        _ kind: Kind, item: String, name: String?, count: Int, data: JSONTree, actor: String?
    ) -> JSONObject {
        let label = newItemName(kind, name: name, count: count)
        let inside =
            switch kind {
            case .pointset: data.arrayValue?.count ?? 0
            case .threatset: data["threats"]?.arrayValue?.count ?? 0
            default: 0
            }
        return JSONObject([
            ("type", .string("item.create")), ("item", .string(item)), ("kind", .string(kind.rawValue)), ("name", .string(label)),
            ("data", data), ("summary", .string(createSummary(actor, kind, name: label, count: inside))),
        ])
    }

    /// The history's sentence for the pack's control measures made: a route set's document with no routes, made when the first FLOT or
    /// phase line is drawn in a pack, so it is not called a route set.
    public static func measuresCreateSummary(_ actor: String?, name: String) -> String {
        "\(who(actor)) started the pack's control measures (\"\(name)\")."
    }

    /// The history's sentence for a route set removed because it holds nothing: a move took its last route, or it was closed so.
    public static func emptySetSummary(_ actor: String?, name: String) -> String {
        "\(who(actor)) removed the empty route set \"\(name)\"."
    }

    /// The `item.delete` of a route set that holds nothing, with its sentence.
    public static func emptySetOp(_ uuid: String, name: String, actor: String?) -> JSONObject {
        delete(uuid, emptySetSummary(actor, name: name))
    }

    /// The history's sentence for a Library set's routes added into one of the pack's route sets.
    public static func routesIntoSummary(_ actor: String?, record: String?, set: String) -> String {
        "\(who(actor)) added the routes of \"\(Js.filled(record) ?? "ROUTE SET")\" to \"\(set)\" (a copy from their library)."
    }

    /// The history's sentence for a Library set's lines added into the pack's control measures.
    public static func linesIntoSummary(_ actor: String?, record: String?, set: String) -> String {
        "\(who(actor)) added the lines of \"\(Js.filled(record) ?? "ROUTE SET")\" to \"\(set)\" (a copy from their library)."
    }

    public static func renameSummary(_ actor: String?, _ from: String, _ to: String) -> String {
        "\(who(actor)) renamed \"\(from)\" to \"\(to)\"."
    }

    public static func deleteSummary(_ actor: String?, name: String) -> String { "\(who(actor)) removed \"\(name)\"." }

    /// The history's sentence for a library record copied in; one with no name is called by its kind.
    public static func copySummary(_ actor: String?, _ kind: Kind, record: String?) -> String {
        "\(who(actor)) added \"\(Js.filled(record) ?? kind.word.uppercased())\" (a copy from their library)."
    }

    /// The history's sentence for an item updated from the original in the library of whoever copied it in.
    public static func updateFromOriginalSummary(_ actor: String?, name: String) -> String {
        "\(who(actor)) updated \"\(name)\" from their library."
    }

    /// The `item.delete` that removes item `uuid`, with its sentence.
    public static func deleteItemOp(_ uuid: String, name: String, actor: String?) -> JSONObject {
        delete(uuid, deleteSummary(actor, name: name))
    }

    private static func delete(_ uuid: String, _ summary: String) -> JSONObject {
        JSONObject([("type", .string("item.delete")), ("item", .string(uuid)), ("summary", .string(summary))])
    }

    /// The name a person's own version of an item is saved to their library under when the pack would not take their edits. **Not like
    /// the web**, which can cut an emoji in half: the server cannot store the half it leaves, and the whole character goes instead.
    public static func myEditsName(_ name: String) -> String { Js.cut("\(name) (my edits)", maxKeptName) }

    // A count with a comma between every three digits, without the device's locale, whose digits may not be ASCII.
    static func grouped(_ count: Int) -> String {
        var out = ""
        let digits = String(count.magnitude)
        for (i, digit) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(digit)
        }
        return count < 0 ? "-" + out : out
    }
}
