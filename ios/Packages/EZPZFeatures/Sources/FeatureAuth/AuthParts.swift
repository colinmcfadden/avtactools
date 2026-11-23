import DesignSystem
import SwiftUI

/// A screen of the sign-in: a column no wider than a form wants, scrolled when the keyboard or large text needs it, on the palette's
/// background.
struct AuthPage<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background.ignoresSafeArea())
    }
}

struct ScreenHeader: View {
    let title: String
    var eyebrow: String?
    var subtitle: String?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let eyebrow {
                Text(eyebrow).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(palette.accent)
            }
            Text(title).font(.largeTitle.weight(.bold)).foregroundStyle(palette.onSurface)
                .accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(.body).foregroundStyle(palette.onSurfaceVariant) }
        }
        .padding(.bottom, 6)
    }
}

/// Words under a header, in the quieter colour.
struct Explanation: View {
    let text: String
    @Environment(\.palette) private var palette
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.body).foregroundStyle(palette.onSurfaceVariant).fixedSize(horizontal: false, vertical: true)
    }
}

enum FieldKind { case email, name, password, newPassword, code }

/// A labelled field. A password is never kept by the flows: it lives in the screen's state and goes with it.
struct AuthField: View {
    let label: String
    @Binding var text: String
    let kind: FieldKind
    var submit: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(palette.onSurfaceVariant)
            Group {
                switch kind {
                case .password, .newPassword: SecureField("", text: $text)
                default: TextField("", text: $text)
                }
            }
            .textContentType(contentType)
            .keyboardType(kind == .email ? .emailAddress : .default)
            .textInputAutocapitalization(kind == .name ? .words : (kind == .code ? .characters : .never))
            .autocorrectionDisabled(kind != .name)
            .submitLabel(submit == nil ? .next : .go)
            .onSubmit { submit?() }
            .font(.body)
            .foregroundStyle(palette.onSurface)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.outlineVariant))
            .accessibilityLabel(label)
        }
    }

    private var contentType: UITextContentType? {
        switch kind {
        case .email: .username
        case .name: .name
        case .password: .password
        case .newPassword: .newPassword
        case .code: .oneTimeCode
        }
    }
}

/// The screen's main action: full width, at least 48 pt tall (gloves), a spinner in place of its words while a request is out, and no
/// second tap meanwhile.
struct PrimaryButton: View {
    let title: String
    var busyTitle: String?
    var busy = false
    var enabled = true
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if busy { ProgressView().tint(palette.onPrimary) }
                Text(busy ? (busyTitle ?? title) : title).font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(palette.onPrimary)
            .background(palette.primary.opacity(enabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy || !enabled)
        .accessibilityValue(busy ? "In progress" : "")
    }
}

struct SecondaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(palette.onSurface.opacity(enabled ? 1 : 0.4))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.outline))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// A line that leads elsewhere ("Need an account? Create account").
struct LinkRow: View {
    var prompt: String?
    let title: String
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 6) {
            if let prompt { Text(prompt).foregroundStyle(palette.onSurfaceVariant) }
            Button(title, action: action).fontWeight(.semibold).foregroundStyle(palette.accent).frame(minHeight: 44)
        }
        .font(.subheadline)
    }
}

public enum BannerKind: Sendable { case info, success, warning, error }

/// The redesign's tinted notice: a symbol and words, the symbol saying the kind as well as the colour.
public struct Banner: View {
    let text: String
    let kind: BannerKind
    var detail: String?
    var action: (title: String, run: () -> Void)?
    @Environment(\.palette) private var palette

    public init(_ text: String, kind: BannerKind, detail: String? = nil, action: (title: String, run: () -> Void)? = nil) {
        self.text = text
        self.kind = kind
        self.detail = detail
        self.action = action
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.subheadline).foregroundStyle(palette.onSurface).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.caption.monospaced()).foregroundStyle(palette.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let action {
                Button(action.title, action: action.run).font(.subheadline.weight(.semibold)).foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
            }
        }
        .padding(14)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.45)))
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch kind {
        case .info: palette.primary
        case .success: palette.success
        case .warning: palette.warning
        case .error: palette.error
        }
    }
}

/// Where the data-handling notice and a debug build's server go: the foot of every sign-in screen.
struct AuthFoot: View {
    let server: String?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Data-handling notice. Use this system only for authorized purposes. Do not upload or process classified information.")
                .font(.footnote).foregroundStyle(palette.onSurfaceVariant)
            if let server { Text(server).font(.caption.monospaced()).foregroundStyle(palette.onSurfaceVariant) }
        }
        .padding(.top, 12)
    }
}
