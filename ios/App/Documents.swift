import CoreDocuments
import CoreMissionPacks
import CoreModel
import CoreNetwork
import DesignSystem
import FeatureDocuments
import FeatureMap
import FeaturePacks
import FeatureWorkspace
import SwiftUI

extension AppServices {
    /// `Application Support/documents/`, which `DocumentFiles` keeps out of backups: not `Caches/`, which the system empties when room is
    /// short, since a document kept for a flight with no signal must still be there.
    static func documentsFolder() -> URL {
        let support =
            (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return support.appending(path: "documents", directoryHint: .isDirectory)
    }

    /// Joins the documents to the packs, the import review and the ForeFlight pack.
    func joinDocuments(_ map: MapStore) {
        let documents = documents
        let packs = packs
        documents.glance = { packs.workspace.glance }
        documents.packUser = { packs.workspace.user?.id }
        documents.refreshPack = { packs.workspace.engine.refresh() }
        packs.copies.saveDocument = { pack, item, name in await documents.saveToLibrary(pack, item: item, name: name).refusal }
        imports.documentRules = {
            let glance = packs.workspace.glance
            let refuses: String? =
                glance.map { g in !g.loaded ? "The pack is still opening." : g.readOnly ? "This pack is read-only for you." : nil } ?? nil
            return DocumentRules(
                on: documents.offered, saves: documents.saves, converts: documents.converts,
                pack: refuses == nil ? glance?.name : nil, packRefuses: refuses)
        }
        imports.bringDocument = { fileName, bytes, name, destination, identity in
            let file = DocumentFile(name: fileName, bytes: bytes)
            guard destination == .pack else { return await documents.upload(file, name: name, uuid: identity).refusal }
            guard let pack = packs.workspace.glance?.uuid else { return "The pack is no longer open." }
            return await documents.upload(file, name: name, to: pack, item: "doc-\(identity)").refusal
        }
        foreFlight.openPack = {
            packs.workspace.glance.map { glance in
                .init(
                    name: glance.name,
                    items: glance.items.compactMap { item in
                        packs.workspace.seenData(item.uuid).map {
                            .init(id: PackRef.localId(glance.uuid, item.uuid), kind: item.kind, name: item.name, data: $0)
                        }
                    })
            }
        }
        foreFlight.documents = {
            guard documents.offered || packs.workspace.glance != nil else { return [] }
            if let glance = packs.workspace.glance {
                return glance.items.filter { $0.kind == "document" }.compactMap { item in
                    DocumentInfo(item.data).map { .init(id: .pack(glance.uuid, item: item.uuid), name: item.name, detail: $0.detail) }
                }
            }
            return documents.library.compactMap { record in
                DocumentInfo(.object(record.data)).map { .init(id: .library(uuid: record.uuid), name: record.name, detail: $0.detail) }
            }
        }
        foreFlight.documentPdf = { key in
            guard let shown = documents.state(key).shown else { throw DocumentFileError("It is no longer there.") }
            let file = try await documents.files.pdf(shown.info, at: shown.at)
            return try await Task.detached { try Data(contentsOf: file, options: .mappedIfSafe) }.value
        }
    }

    /// Whose documents these are, and what that account may do with them.
    func documentsAllowed() async {
        guard let user = shell.auth.user else { return }
        await documents.allowed(documents: user.hasFeature("documents"), cloudSave: user.hasFeature("cloud_save"))
    }

    var documentFeatures: [Bool] {
        shell.auth.user.map { [$0.hasFeature("documents"), $0.hasFeature("cloud_save")] } ?? []
    }

    /// What an editor with documents can do with the open pack's; nil for anyone else.
    func packDocuments(_ map: MapStore, upload: @escaping () -> Void) -> PackDocumentActions? {
        guard documents.offered, let glance = packs.workspace.glance, glance.loaded, !glance.readOnly else { return nil }
        return PackDocumentActions(
            types: DocumentTypes.offered(converts: documents.converts),
            newVersion: { [documents] item, name, url in
                Task {
                    do {
                        let file = try await PickedDocument.read(url)
                        map.say(Toast("Sending the new version of “\(name)”…"))
                        let why = await documents.newVersion(of: item, in: glance.uuid, file).refusal
                        map.say(Toast(why ?? "“\(name)” is now the version from \(file.name)."))
                    } catch let refused as PickedDocument.Refused { map.say(Toast(refused.words)) } catch {}
                }
            }, upload: upload)
    }
}

/// The viewer over the frame, on an iPhone and where an iPad's plan has the whole screen (a button there moves it to a window): whatever is up when a document is asked for (the
/// Library's page) stays under it as it was.
struct DocumentCover: ViewModifier {
    @Bindable var frame: FrameState
    let map: MapStore
    /// Whether this is the page over the frame that presents it now.
    let presents: Bool
    let night: Bool
    @Environment(AppServices.self) private var services
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var several

    func body(content: Content) -> some View {
        content.fullScreenCover(
            item: Binding(get: { presents ? frame.document : nil }, set: { if $0 == nil, presents { frame.document = nil } })
        ) { shown in
            DocumentViewer(
                services.documents, shown.key, export: SharedFiles.copy,
                toWindow: several && UIDevice.current.userInterfaceIdiom == .pad
                    ? {
                        frame.library = nil
                        frame.document = nil
                        openWindow(value: shown.key)
                    } : nil
            ) { why in
                frame.document = nil
                if let why { map.say(Toast(why)) }
            }
            .appTheme(night: night)
        }
    }
}

/// The document asked for, as the cover's item.
struct DocumentShown: Identifiable, Equatable {
    let key: DocumentKey
    var id: DocumentKey { key }
}

/// On an iPad whose plan is in a window smaller than the screen, there is room beside it: a document opens in a window of its own
/// (docs/IOS_PLAN.md §1.5). The system does not say whether windows can be sized, so the plan's size is what tells.
struct DocumentWindows: ViewModifier {
    let frame: FrameState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var several

    func body(content: Content) -> some View {
        content.onChange(of: frame.asked) { _, asked in
            guard let asked else { return }
            frame.asked = nil
            if UIDevice.current.userInterfaceIdiom == .pad, several, Self.sized {
                // The Library's page has done what it was opened for.
                frame.library = nil
                openWindow(value: asked)
            } else {
                frame.hidden = false
                frame.document = DocumentShown(key: asked)
            }
        }
    }

    private static var sized: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.contains { scene in
            guard let window = scene.keyWindow ?? scene.windows.first else { return false }
            let (mine, screen) = (window.bounds.size, scene.screen.bounds.size)
            return mine.width < screen.width - 1 || mine.height < screen.height - 1
        }
    }
}

/// A document's own window. It is the account's: once nobody is signed in it goes. The system may bring it back at a launch without the
/// plan's, so it can open that.
struct DocumentWindow: View {
    let key: DocumentKey
    let map: MapStore
    @Environment(AppServices.self) private var services
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.palette) private var palette

    var body: some View {
        if case .ready = services.shell.gate {
            DocumentViewer(
                services.documents, key, export: SharedFiles.copy,
                toPlan: services.planningWindow == nil ? { openWindow(id: "plan") } : nil
            ) { why in
                // The last window: closed with nothing else open, the app would only vanish.
                if services.planningWindow == nil { openWindow(id: "plan") }
                dismissWindow(value: key)
                if let why { map.say(Toast(why)) }
            }
            // The plan reads the Library as it opens; with only this window, this does.
            .task { if !services.documents.loaded { await services.documentsAllowed() } }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.background)
                .onChange(of: services.shell.gate == .starting, initial: true) { _, starting in
                    guard !starting else { return }
                    if services.planningWindow == nil { openWindow(id: "plan") }
                    dismissWindow(value: key)
                }
        }
    }
}

/// One planning window (docs/IOS_PLAN.md §7.4): the map, the open documents and their undo are one of each, so a second window of the plan
/// says where the first is, and becomes the plan if that one is closed.
struct PlanningWindow<Plan: View>: View {
    @ViewBuilder let plan: Plan
    @State private var id = UUID()
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if services.planningWindow == id {
                plan
            } else {
                ContentUnavailableView {
                    Label("EZ/PZ is open in another window", systemImage: "macwindow.on.rectangle")
                } description: {
                    Text("The plan has one window. A document you read opens in a window of its own.")
                } actions: {
                    Button("Close this window") { dismiss() }.buttonStyle(.borderedProminent)
                }
                .background(palette.background)
            }
        }
        .onChange(of: services.planningWindow, initial: true) { _, now in if now == nil { services.planningWindow = id } }
        .onDisappear { if services.planningWindow == id { services.planningWindow = nil } }
    }
}
