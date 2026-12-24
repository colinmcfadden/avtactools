import CoreGeo
import CoreModel
import CoreSymbols
import DesignSystem
import SwiftUI
import UIKit

/// A grid being shared: where it is, and what it is called when it has a name.
public struct SharedGrid: Equatable, Sendable, Identifiable {
    public let at: LatLon
    public let label: String?
    public var id: String { "\(at.lat),\(at.lon),\(label ?? "")" }

    public init(at: LatLon, label: String? = nil) {
        self.at = at
        self.label = label
    }
}

/// A grid sent to someone (docs/GRID_SHARING.md, Android's `GridShareDialog`): the same lines whatever carries them, by the system's share
/// sheet (AirDrop and Messages among it), as a copy, or as a QR code of the whole text, so a phone with no signal still reads the grid. At
/// night the code waits behind its button: a white square is the brightest thing on a night screen.
public struct GridShareSheet: View {
    let store: MapStore
    let grid: SharedGrid
    @State private var asked = false
    @State private var code: CGImage?
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    public init(store: MapStore, grid: SharedGrid) {
        self.store = store
        self.grid = grid
    }

    private var mgrs: String? { MgrsConverter.toMgrs(grid.at.lat, grid.at.lon)?.format() }

    public var body: some View {
        NavigationStack {
            ScrollView {
                if let mgrs {
                    let text = GridShare.shareText(mgrs, grid.at.lat, grid.at.lon, label: grid.label)
                    VStack(spacing: 16) {
                        Text(text).font(.callout.monospaced()).foregroundStyle(palette.onSurface).textSelection(.enabled).frame(
                            maxWidth: .infinity, alignment: .leading
                        )
                        .padding(14).background(palette.surfaceContainer, in: RoundedRectangle(cornerRadius: 14))
                        if palette.mode == .night && !asked {
                            Button("Show QR code", systemImage: "qrcode") { asked = true }.buttonStyle(.bordered)
                        } else if let code {
                            Image(decorative: code, scale: 1).resizable().interpolation(.none).scaledToFit()
                                .frame(maxWidth: 300)
                                .accessibilityElement()
                                .accessibilityLabel("QR code of \(mgrs)")
                        }
                        ShareLink(item: text) {
                            Label("Share…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.borderedProminent)
                        HStack(spacing: 8) {
                            copy("Copy", text)
                            copy("Copy link", GridShare.gridLink(mgrs, label: grid.label))
                        }
                    }
                    .padding(16)
                    .task { code = QrCode.image(text, pixels: 900) }
                } else {
                    Text("This place has no MGRS grid to share.").foregroundStyle(palette.onSurfaceVariant).padding(16)
                }
            }
            .navigationTitle("Share grid")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func copy(_ title: String, _ text: String) -> some View {
        Button {
            UIPasteboard.general.string = text
            store.toast = "Copied"
            dismiss()
        } label: {
            Label(title, systemImage: "doc.on.doc").lineLimit(1).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
    }
}
