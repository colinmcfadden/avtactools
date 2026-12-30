import DesignSystem
import PDFKit
import SwiftUI

/// The pages, in PDFKit's own view over the file in place: one under another, pinch and double tap to zoom. Static, as every viewer is:
/// PDFKit runs no script, a link is not followed, and a form's fields cannot be typed in.
struct PagesView: UIViewRepresentable {
    let pdf: PDFDocument
    let thumbnails: PDFThumbnailView?
    let background: Color
    @Binding var page: Int
    @Binding var goTo: DocumentReader.PageAsked?

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.pageShadowsEnabled = false
        view.pageBreakMargins = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "document-pages"
        context.coordinator.watch(view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.page = $page
        view.backgroundColor = UIColor(background)
        if view.document !== pdf {
            view.document = pdf
            view.autoScales = true
            // A new version opens where the old one was read, as near as it goes.
            if page > 1, let start = pdf.page(at: min(page, pdf.pageCount) - 1) { view.go(to: start) }
            context.coordinator.lockForms(view)
        }
        if thumbnails?.pdfView !== view { thumbnails?.pdfView = view }
        if let asked = goTo {
            if let to = pdf.page(at: asked.page - 1) { view.go(to: to) }
            Task { if goTo == asked { goTo = nil } }
        }
    }

    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        coordinator.stop()
        view.document = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: $page) }

    @MainActor final class Coordinator: NSObject, @preconcurrency PDFViewDelegate {
        var page: Binding<Int>
        private var watching: [any NSObjectProtocol] = []

        init(page: Binding<Int>) { self.page = page }

        func watch(_ view: PDFView) {
            let center = NotificationCenter.default
            watching = [
                center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
                    MainActor.assumeIsolated {
                        guard let self, let view, let current = view.currentPage, let index = view.document?.index(for: current) else {
                            return
                        }
                        // After this update of the views, which may be what moved it.
                        Task { @MainActor in if self.page.wrappedValue != index + 1 { self.page.wrappedValue = index + 1 } }
                    }
                },
                center.addObserver(forName: .PDFViewVisiblePagesChanged, object: view, queue: .main) { [weak self, weak view] _ in
                    MainActor.assumeIsolated { if let view { self?.lockForms(view) } }
                },
            ]
        }

        func stop() {
            watching.forEach(NotificationCenter.default.removeObserver)
            watching = []
        }

        /// The fields of the pages in sight made read only, a page at a time: a document of hundreds of pages is not gone through first.
        func lockForms(_ view: PDFView) {
            for page in view.visiblePages {
                for annotation in page.annotations where annotation.type == "Widget" && !annotation.isReadOnly {
                    annotation.isReadOnly = true
                }
            }
        }

        /// A web link in a document goes nowhere: what is read here opens nothing and fetches nothing.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
    }
}

/// The pages small, down the side of an iPad's viewer; a tap goes to one.
struct Thumbnails: UIViewRepresentable {
    let view: PDFThumbnailView
    let background: Color

    func makeUIView(context: Context) -> PDFThumbnailView {
        view.layoutMode = .vertical
        view.thumbnailSize = CGSize(width: 76, height: 100)
        return view
    }

    func updateUIView(_ view: PDFThumbnailView, context: Context) { view.backgroundColor = UIColor(background) }
}

/// The system's *Save to Files* over a file: a copy goes where the person says.
struct SaveToFiles: UIViewControllerRepresentable {
    let url: URL
    let done: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: (Bool) -> Void
        init(_ done: @escaping (Bool) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(false) }
    }
}
