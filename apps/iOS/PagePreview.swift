import PDFKit
import SwiftUI
import ZirconiaCore

struct PagePreview: View {
    let url: URL
    let path: String
    let target: MediaTarget
    @State private var pdf: PDFDocument?
    @State private var page = 1
    @State private var failed = false
    var body: some View {
        ZStack {
            if let pdf {
                Pages(pdf: pdf, initial: requestedPage, current: $page)
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 12) {
                            Text("\(page) / \(pdf.pageCount)").monospacedDigit()
                                .accessibilityLabel("Page \(page) of \(pdf.pageCount)")
                                .accessibilityIdentifier("pdf.page")
                            CopyPosition(title: "Copy Page Link", path: path) { "page=\(page)" }
                        }.padding(.horizontal).frame(height: 42).font(.subheadline).glassEffect().padding(10)
                    }
            } else if failed {
                FilePreview(url: url)
            } else {
                ProgressView("Opening PDF…")
            }
        }.task(id: url) {
            let document = try? await DispatchQueue.documents.perform { PDFDocument(url: url) }
            guard !Task.isCancelled else { return }
            guard let document, document.pageCount > 0, !document.isLocked else {
                failed = true
                return
            }
            page = min(document.pageCount, requestedPage)
            pdf = document
        }
    }
    private var requestedPage: Int {
        guard target.fragment.hasPrefix("page="), let n = Int(target.fragment.dropFirst(5)), n > 0 else { return 1 }
        return n
    }
}

private struct Pages: UIViewRepresentable {
    let pdf: PDFDocument
    let initial: Int
    @Binding var current: Int

    final class Tracker {
        var observer: NSObjectProtocol?
        var initial: Int?
        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
    func makeCoordinator() -> Tracker { Tracker() }
    func makeUIView(context: Context) -> PDFView {
        let viewer = PDFView()
        viewer.autoScales = true
        viewer.backgroundColor = .subtle
        viewer.displayMode = .singlePage
        viewer.usePageViewController(true, withViewOptions: nil)
        viewer.displayDirection = .horizontal
        viewer.document = pdf
        let selected = $current
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged, object: viewer, queue: .main
        ) { [weak viewer] _ in
            DispatchQueue.main.async {
                if let document = viewer?.document, let page = viewer?.currentPage {
                    let index = document.index(for: page)
                    if index < document.pageCount { selected.wrappedValue = index + 1 }
                }
            }
        }
        return viewer
    }
    func updateUIView(_ viewer: PDFView, context: Context) {
        guard context.coordinator.initial != initial else { return }
        context.coordinator.initial = initial
        DispatchQueue.main.async {
            viewer.layoutIfNeeded()
            viewer.autoScales = true
            if let page = pdf.page(at: min(initial, pdf.pageCount) - 1) { viewer.go(to: page) }
        }
    }
}
