import CoreDocuments
import CoreMap
import DesignSystem
import SwiftUI

/// The parts the pack screens repeat.

extension PackStanding {
    /// A shape of its own for each state, never colour alone.
    var symbol: String {
        switch self {
        case .synced: "checkmark.icloud"
        case .saving: "icloud.and.arrow.up"
        case .offline: "icloud.slash"
        case .opening: "hourglass"
        case .paused: "pause.fill"
        case .unreachable: "exclamationmark.icloud"
        case .gone: "xmark.icloud"
        case .finished: "person.2"
        }
    }

    func color(_ palette: Palette) -> Color {
        switch self {
        case .synced: palette.success
        case .saving, .offline, .opening, .paused: palette.warning
        case .unreachable, .gone: palette.error
        case .finished: palette.onSurfaceVariant
        }
    }
}

/// A person's letters on their colour (the web's Avatar); a dot when they have the pack open.
struct Face: View {
    let person: PackPersonFacts
    var size: CGFloat = 28

    var body: some View {
        Text(PersonColors.initials(person.name))
            .font(.system(size: size * 0.4, weight: .bold))
            .foregroundStyle(Color(argb: 0xFF0F_1216))
            .frame(width: size, height: size)
            .background(Color(argb: 0xFF00_0000 | PersonColors.of(user: person.user, name: person.name)), in: Circle())
            .overlay(alignment: .bottomTrailing) { if person.here { HereDot() } }
            .accessibilityHidden(true)
    }
}

private struct HereDot: View {
    @Environment(\.palette) private var palette
    var body: some View {
        Circle().fill(palette.success).frame(width: 9, height: 9).overlay(Circle().stroke(palette.surface, lineWidth: 1.5))
    }
}

struct Faces: View {
    let people: [PackPersonFacts]
    var most = 4
    var size: CGFloat = 28
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: -size * 0.25) {
            ForEach(people.prefix(most)) { Face(person: $0, size: size) }
            if people.count > most {
                Text("+\(people.count - most)").font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(palette.onSurface)
                    .frame(width: size, height: size).background(palette.surfaceContainerHigh, in: Circle())
            }
        }
        .accessibilityHidden(true)
    }
}

/// A line that says what went wrong, with a way to try again.
struct Trouble: View {
    let words: String
    var again: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(words, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(palette.error)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let again { Button("Try again", action: again).buttonStyle(.bordered) }
        }
    }
}

/// A line of small words under a field: what is wrong with it, else what it is for.
struct FieldFoot: View {
    let error: String?
    let hint: String?
    @Environment(\.palette) private var palette

    var body: some View {
        if let words = error ?? hint {
            Text(words).foregroundStyle(error == nil ? palette.onSurfaceVariant : palette.error)
        }
    }
}

struct PackHeading: View {
    let text: String
    @Environment(\.palette) private var palette
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.caption.weight(.bold)).foregroundStyle(palette.onSurfaceVariant).accessibilityAddTraits(.isHeader)
    }
}

func packSymbol(_ kind: String) -> String {
    switch kind {
    case "lz": "scope"
    case "route": "point.topleft.down.to.point.bottomright.curvepath"
    case "pointset": "mappin.and.ellipse"
    case "threatset": "exclamationmark.triangle"
    case "document": "doc.richtext"
    case "maplayer": "square.3.layers.3d"
    default: "doc"
    }
}

extension View {
    /// Words over the map stand on an opaque card, the panel itself being glass.
    func packCard(tint: Color = .clear) -> some View { modifier(PackCard(tint: tint)) }
}

private struct PackCard: ViewModifier {
    let tint: Color
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(tint, in: RoundedRectangle(cornerRadius: 16))
            .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 16))
    }
}
