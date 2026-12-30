import CoreDocuments
import CoreSync
import DesignSystem
import SwiftUI

/// What these panels offer of mission packs, handed in by the app since a feature never imports another: a Library item copied into a
/// pack, and a pack's item saved to the Library. Nil where packs do not run.
public struct PackLinks {
    public typealias Copy = (_ kind: RecordKind, _ record: String, _ name: String) -> Void
    /// The open pack's name, while this person can change it.
    let openPack: String?
    /// The record being added to the open pack now.
    let adding: String?
    let ask: Copy
    let addToOpen: Copy?
    let saveCopy: (_ item: String) -> Void

    public init(openPack: String?, adding: String?, ask: @escaping Copy, addToOpen: Copy?, saveCopy: @escaping (_ item: String) -> Void) {
        self.openPack = openPack
        self.adding = adding
        self.ask = ask
        self.addToOpen = addToOpen
        self.saveCopy = saveCopy
    }
}

extension EnvironmentValues {
    /// The open pack, for the panels; nil in the Library.
    @Entry public var pack: PackGlance?
    @Entry public var packLinks: PackLinks?
}

/// The menu's *Add to Mission Pack…* for one of the person's own Library items, and into the open pack in one tap.
struct AddToPackItems: View {
    let kind: RecordKind
    let record: String
    let name: String
    @Environment(\.packLinks) private var links

    var body: some View {
        if let links, PackCopies.canGo(kind) {
            if let open = links.openPack, let add = links.addToOpen {
                Button("Add to \(open)", systemImage: "person.2.badge.plus") { add(kind, record, name) }.disabled(links.adding != nil)
            }
            Button("Add to Mission Pack…", systemImage: "person.2") { links.ask(kind, record, name) }
        }
    }
}

/// The menu's half for an item of the open pack: a copy of one's own, and closing it here, which takes a route set with nothing in it out
/// of the pack and says so.
struct PackItemItems: View {
    let id: String
    let close: () -> Void
    @Environment(\.pack) private var pack
    @Environment(\.packLinks) private var links

    var body: some View {
        if let item = pack?.item(of: id) {
            Button("Save a copy to Library…", systemImage: "books.vertical") { links?.saveCopy(item.uuid) }
            Divider()
            Button("Close here", systemImage: "xmark", action: close)
        }
    }
}

/// The head of a panel's list in a pack: "In OP DK · 3", and how the pack stands.
struct PackListHead: View {
    let count: Int
    @Environment(\.pack) private var pack
    @Environment(\.palette) private var palette

    var body: some View {
        if let pack {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel(pack.loaded ? "In \(pack.name) · \(count)" : "In \(pack.name)")
                Spacer(minLength: 8)
                Text(pack.standing).font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
        }
    }
}

/// What is said in place of a pack's items before the device holds it, and at a panel's foot while it is read-only.
struct PackNote: View {
    let empty: String?
    @Environment(\.pack) private var pack
    @Environment(\.palette) private var palette

    var body: some View {
        if let pack {
            let words =
                !pack.loaded
                ? (pack.status == .error ? "The pack could not be opened. It is tried again by itself." : "Opening the pack…")
                : [empty, pack.lockedHint].compactMap { $0 }.joined(separator: " ")
            if !words.isEmpty {
                Text(words).font(.callout).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Under the open item's name in a pack: who can see it, or that it is read-only and why.
struct PackSavedLine: View {
    let id: String
    @Environment(\.pack) private var pack
    @Environment(\.palette) private var palette

    var body: some View {
        if let pack, let item = pack.item(of: id) {
            VStack(alignment: .leading, spacing: 4) {
                if let locked = pack.lockedLine {
                    Label(locked, systemImage: "lock.fill")
                } else {
                    Label(pack.savedLine, systemImage: "person.2")
                }
                if let others = PackFacts.alsoHere(pack.withItOpen(item.uuid)) {
                    Label(others, systemImage: "circle.fill").foregroundStyle(palette.success)
                }
            }
            .font(.caption).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What a pack's row says beside its name: *From Library*, *Original changed*, *Waiting to send*, and who else has it open.
struct PackRowNotes: View {
    let facts: PackRowFacts?
    @Environment(\.palette) private var palette

    var body: some View {
        if let facts {
            if !facts.chips.isEmpty {
                Text(facts.chips.joined(separator: " · ")).font(.caption2.weight(.semibold)).foregroundStyle(palette.accent)
            }
            if !facts.openBy.isEmpty { Text(facts.openBy).font(.caption2.weight(.semibold)).foregroundStyle(palette.success) }
        }
    }
}

extension PackGlance {
    /// Why `id` cannot be changed here, or nil.
    func locks(_ id: String?) -> String? { lock?.reason(for: id) }
}
