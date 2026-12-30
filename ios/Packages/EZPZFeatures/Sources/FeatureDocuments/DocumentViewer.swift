import CoreDocuments
import CoreModel
import DesignSystem
import PDFKit
import QuickLook
import SwiftUI

/// A document read (docs/DOCUMENTS.md §8, docs/IOS_PLAN.md §1.5): its pages, *Find* over the text the server read, and what can be done
/// with its PDF. A cover over the frame on an iPhone, a window of its own on an iPad. One that is deleted, removed from its pack, or whose
/// pack is left closes, and says why.
public struct DocumentViewer: View {
    @State private var reader: DocumentReader
    /// Makes a copy of a kept file under a name of its own where the share sheet can hand it on.
    let export: (_ file: URL, _ name: String) -> URL?
    /// Closes the viewer: `why` when the document went.
    let close: (_ why: String?) -> Void
    /// Moves it to a window of its own; nil where it is in one, or there are none.
    let toWindow: (() -> Void)?
    /// Opens the plan, where only this window is open.
    let toPlan: (() -> Void)?
    @State private var finding = false
    @State private var showsPages = true
    @State private var thumbnails = PDFThumbnailView()
    @State private var sharing: Shared?
    @State private var saving: Shared?
    @State private var original: URL?
    @State private var busy = false
    @State private var note: String?
    @FocusState private var typing: Bool
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var width

    struct Shared: Identifiable {
        let url: URL
        var id: URL { url }
    }

    public init(
        _ documents: DocumentsWorkspace, _ key: DocumentKey, export: @escaping (_ file: URL, _ name: String) -> URL?,
        toWindow: (() -> Void)? = nil, toPlan: (() -> Void)? = nil, close: @escaping (_ why: String?) -> Void
    ) {
        _reader = State(initialValue: DocumentReader(documents, key))
        self.export = export
        self.close = close
        self.toWindow = toWindow
        self.toPlan = toPlan
    }

    private var shown: DocumentState.Shown? { reader.state.shown }
    private var wide: Bool { width == .regular }

    public var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.surfaceContainer)
                .navigationTitle(shown?.name ?? "Document")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { bar }
                .safeAreaInset(edge: .top, spacing: 0) { if finding, !wide { findPanel.frame(maxHeight: 300) } }
        }
        .tint(palette.accent)
        .task(id: shown?.info) { if let shown { await reader.open(shown) } }
        .onChange(of: reader.state, initial: true) { _, state in if case .gone(let why) = state { close(why) } }
        .sheet(item: $sharing) { ShareFile(url: $0.url).presentationDetents([.medium, .large]) }
        .sheet(item: $saving) { shared in
            SaveToFiles(url: shared.url) { saved in
                saving = nil
                if saved { say("Saved \(shared.url.lastPathComponent).") }
            }
        }
        .quickLookPreview($original)
        .overlay(alignment: .bottom) {
            if let note {
                Text(note).font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(palette.surfaceContainerHigh, in: Capsule()).foregroundStyle(palette.onSurface).padding(.bottom, 24)
                    .transition(.opacity).accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.default, value: note)
    }

    // MARK: The pages

    @ViewBuilder private var content: some View {
        switch reader.stage {
        case .opening: waiting("Opening the document…")
        case .failed(let why):
            ContentUnavailableView {
                Label("The document is not open", systemImage: "doc.questionmark")
            } description: {
                Text(why)
            } actions: {
                Button("Try again") { if let shown { Task { await reader.open(shown, again: true) } } }.buttonStyle(.borderedProminent)
            }
        case .shown(let pdf):
            HStack(spacing: 0) {
                if wide, showsPages, reader.pages > 1 {
                    Thumbnails(view: thumbnails, background: palette.surfaceContainerHigh).frame(width: 104).overlay { veil }
                    Divider()
                }
                ZStack(alignment: .bottomTrailing) {
                    PagesView(
                        pdf: pdf, thumbnails: wide ? thumbnails : nil, background: palette.surfaceContainer, page: $reader.page,
                        goTo: $reader.goTo
                    )
                    .ignoresSafeArea(edges: .bottom)
                    .overlay { veil.ignoresSafeArea(edges: .bottom) }
                    Text("Page \(reader.page) of \(reader.pages)")
                        .font(.footnote.weight(.semibold)).monospacedDigit().padding(.horizontal, 12).padding(.vertical, 7)
                        .mapGlass(interactive: false).padding(16)
                }
                if wide, finding {
                    Divider()
                    findPanel.frame(width: 320)
                }
            }
        }
    }

    /// At night the paper is seen through a red veil, so it is never the brightest thing on a night screen: Android's idea, lighter than
    /// its own colour, through which black type has a contrast of only 1.9 to 1 (2.9 here).
    @ViewBuilder private var veil: some View {
        if palette.mode == .night {
            Color(red: 0x96 / 255, green: 0x36 / 255, blue: 0x24 / 255).blendMode(.multiply).allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func waiting(_ words: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(words).font(.callout).foregroundStyle(palette.onSurfaceVariant)
        }
    }

    // MARK: The bar

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button("Close", systemImage: "xmark") { close(nil) }.accessibilityLabel("Close the document")
            if wide, reader.pages > 1 {
                Button("Pages", systemImage: "sidebar.left") { showsPages.toggle() }
                    .accessibilityLabel(showsPages ? "Hide the pages at the side" : "Show the pages at the side")
            }
        }
        // The system draws a title in plain white at night.
        ToolbarItem(placement: .principal) {
            Text(shown?.name ?? "Document").font(.headline).foregroundStyle(palette.onSurface).lineLimit(1)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let toPlan { Button("Open the plan", systemImage: "map", action: toPlan) }
            if let toWindow {
                Button("Open in a window", systemImage: "macwindow.badge.plus", action: toWindow)
                    .accessibilityHint("Beside the plan, in a window of its own")
            }
            Button("Find", systemImage: "magnifyingglass") {
                finding.toggle()
                if finding { typing = true } else { reader.query = "" }
            }
            .keyboardShortcut("f")
            .accessibilityLabel(finding ? "Close find" : "Find in the document")
            .disabled(reader.pages == 0)
            Menu {
                if let shown { actions(shown) }
            } label: {
                if busy { ProgressView() } else { Label("More", systemImage: "ellipsis.circle") }
            }
            .accessibilityLabel("More actions for \(shown?.name ?? "the document")")
            .disabled(shown == nil || busy)
        }
    }

    @ViewBuilder private func actions(_ shown: DocumentState.Shown) -> some View {
        let documents = reader.documents
        Button("Send to ForeFlight…", systemImage: "airplane") { hand(shown) { sharing = Shared(url: $0) } }
        Button("Share PDF…", systemImage: "square.and.arrow.up") { hand(shown) { sharing = Shared(url: $0) } }
        Button("Save to Files…", systemImage: "folder") { hand(shown) { saving = Shared(url: $0) } }
        if shown.info.original != nil {
            Button("\(DocumentWords.original(shown.info.sourceType))…", systemImage: "doc") { openOriginal(shown) }
        }
        Divider()
        let kept = documents.isPinned(shown.info)
        Toggle(
            isOn: Binding(
                get: { kept },
                set: { on in
                    Task {
                        await documents.pin(shown.info, on)
                        say(on ? "Kept on this device, to read offline." : "No longer kept: it may be let go of when room is needed.")
                    }
                })
        ) {
            Label("Keep on this device", systemImage: "arrow.down.circle")
            Text("To read offline, whatever else is opened")
        }
    }

    /// A copy of the PDF named for the document, for another app.
    private func hand(_ shown: DocumentState.Shown, _ then: @escaping (URL) -> Void) {
        busy = true
        Task {
            defer { busy = false }
            guard let file = try? await reader.documents.files.pdf(shown.info, at: shown.at),
                let copy = export(file, DocumentFileName.of(shown.name, "pdf"))
            else { return say("The PDF could not be made ready to send.") }
            then(copy)
        }
    }

    private func openOriginal(_ shown: DocumentState.Shown) {
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let file = try await reader.documents.files.original(shown.info, at: shown.at),
                    let copy = export(file, DocumentFileName.of(shown.name, DocumentWords.originalExtension(shown.info.sourceType)))
                else { return say("The original could not be opened.") }
                original = copy
            } catch { say(DocumentsWorkspace.words(error)) }
        }
    }

    private func say(_ words: String) {
        note = words
        AccessibilityNotification.Announcement(words).post()
        Task {
            try? await Task.sleep(for: .seconds(3))
            if note == words { note = nil }
        }
    }

    // MARK: Find

    private var findPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.onSurfaceVariant).accessibilityHidden(true)
                TextField("Find in the document", text: $reader.query).focused($typing).autocorrectionDisabled()
                    .textInputAutocapitalization(.never).submitLabel(.search).onSubmit { reader.step(1) }
                if !reader.query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { reader.query = "" }.labelStyle(.iconOnly)
                        .foregroundStyle(palette.onSurfaceVariant)
                }
            }
            .padding(10)
            .background(palette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text(reader.countWords).font(.caption).foregroundStyle(palette.onSurfaceVariant).monospacedDigit()
                Spacer()
                Button("Previous match", systemImage: "chevron.up") { reader.step(-1) }.frame(width: 44, height: 36)
                Button("Next match", systemImage: "chevron.down") { reader.step(1) }.frame(width: 44, height: 36)
            }
            .labelStyle(.iconOnly)
            .disabled(reader.hits.hits.isEmpty)
            findWords
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(reader.hits.hits.enumerated()), id: \.offset) { index, hit in hitRow(index, hit) }
                    if reader.hits.more {
                        Text("Only the first \(reader.hits.hits.count) are listed.").font(.caption)
                            .foregroundStyle(palette.onSurfaceVariant).padding(.vertical, 8)
                    }
                }
            }
        }
        .padding(12)
        .background(palette.surface)
    }

    @ViewBuilder private var findWords: some View {
        switch reader.text {
        case .scan: Text("This document is a scan: it has no text to search.").font(.callout)
        case .failed(let why): Text(why).font(.callout)
        default: EmptyView()
        }
    }

    private func hitRow(_ index: Int, _ hit: DocumentHit) -> some View {
        Button {
            typing = false
            reader.go(to: index)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("p. \(hit.page)").font(.caption.weight(.semibold)).foregroundStyle(palette.onSurfaceVariant).monospacedDigit()
                    .frame(minWidth: 40, alignment: .leading)
                Text(
                    "\(Text(hit.cutBefore ? "…" : ""))\(Text(hit.before))\(Text(hit.match).bold().foregroundStyle(palette.accent))\(Text(hit.after))\(Text(hit.cutAfter ? "…" : ""))"
                )
                .font(.callout).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8).padding(.horizontal, 6)
            .frame(minHeight: Metrics.touchTarget)
            .background(reader.at == index ? palette.surfaceContainerHigh : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Goes to page \(hit.page)")
        .accessibilityAddTraits(reader.at == index ? .isSelected : [])
    }
}

/// The system's share sheet over one file.
private struct ShareFile: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
