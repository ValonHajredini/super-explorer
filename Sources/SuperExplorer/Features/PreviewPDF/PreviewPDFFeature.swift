import AppKit
import SuperExplorerCore

/// PDFs in the preview pane (P3): PDFKit's page view, a strip of thumbnails, "Page N of M", Find in PDF and zoom, in the spirit of Hap's
/// E4.8. Scores 20 like the image renderer (a file is never both); adds a "Pages" row under the preview and the menu lines for what the
/// pane's buttons do (Find in PDF, Find Next / Previous, Next / Previous Page — no key of their own for the pages: Page Up / Page Down are
/// the PDF's when it has the keyboard and the file list's otherwise).
final class PreviewPDFFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.previewRenderers.add(
            PreviewRendererContribution(
                id: "preview.pdf", order: 21,
                match: { entry in
                    !entry.isDirectoryOnDisk && PDFPreview.isPDF(contentType: entry.contentTypeIdentifier, ext: entry.ext) ? 20 : 0
                },
                make: { entry in PDFPreviewViewController(entry: entry) }))

        // "Pages  12" under the preview, once the document is open
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.pages", order: 25, label: String(localized: "Pages")) { entry in
                guard !entry.isDirectoryOnDisk, PDFPreview.isPDF(contentType: entry.contentTypeIdentifier, ext: entry.ext) else { return nil }
                return PDFPageCounts.shared.count(for: entry).map { .text("\($0)") }
            })

        // what the loader did, and how many PDF renderers are alive (the pane must let go of the ones the selection passed)
        app.testState.add(
            TestStateContribution(id: "preview-pdf") {
                let stats = PDFLoading.stats
                return [
                    "requests": stats.requests, "opened": stats.opened, "failed": stats.failed, "cancelled": stats.cancelled,
                    "inFlight": stats.inFlight, "peakInFlight": stats.peakInFlight, "liveRenderers": PDFPreviewViewController.live,
                ] as [String: Any]
            })

        func pdf(_ ctx: CommandContext) -> PDFPreviewViewController? {
            guard let pane = PreviewPanes.pane(for: ctx.window), pane.isShowing else { return nil }
            return pane.state.renderer as? PDFPreviewViewController
        }

        // what PDFKit does on its own queues while it looks for form fields on a page: it asks the view for its document
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "preview.pdf.test.read-document-off-main", order: 905, title: "E2E Read PDF Document Off Main",
                    run: { pdf($0)?.readDocumentOffMain() }))
        }

        // Edit ▸ Find in PDF (⌥⌘F — ⌘F is the folder search), Find Next (⌘G), Find Previous (no key: ⇧⌘G is Finder's Go to Folder, the owner's
        // decision in N1 / G1; ⇧Return in the field and the ▲ button do the same)
        app.commands.add(
            Command(
                id: "preview.pdf.find", order: 60, title: String(localized: "Find in PDF"), keys: KeyChord("cmd+opt+f"), menu: .edit(62, order: 1),
                symbol: "text.magnifyingglass", when: { pdf($0) != nil }, run: { pdf($0)?.focusFind() }))
        app.commands.add(
            Command(
                id: "preview.pdf.find-next", order: 61, title: String(localized: "Find Next in PDF"), keys: KeyChord("cmd+g"), menu: .edit(62, order: 2),
                when: { pdf($0)?.hasMatches == true }, run: { pdf($0)?.findNext() }))
        app.commands.add(
            Command(
                id: "preview.pdf.find-previous", order: 62, title: String(localized: "Find Previous in PDF"), menu: .edit(62, order: 3),
                when: { pdf($0)?.hasMatches == true }, run: { pdf($0)?.findPrevious() }))
        // View ▸ Hide / Show Page Thumbnails
        app.commands.add(
            Command(
                id: "preview.pdf.toggle-thumbnails", order: 65, title: String(localized: "Show Page Thumbnails"), menu: .view(38, order: 3),
                when: { pdf($0) != nil },
                menuTitle: { ctx in
                    pdf(ctx)?.thumbnailsAreShown == true ? String(localized: "Hide Page Thumbnails") : String(localized: "Show Page Thumbnails")
                },
                run: { pdf($0)?.toggleThumbnails() }))
        // View ▸ Next Page / Previous Page
        app.commands.add(
            Command(
                id: "preview.pdf.next-page", order: 63, title: String(localized: "Next Page"), menu: .view(38, order: 1),
                when: { ctx in pdf(ctx).map { $0.currentPageNumber < $0.pageTotal } ?? false }, run: { pdf($0)?.stepPage(1) }))
        app.commands.add(
            Command(
                id: "preview.pdf.previous-page", order: 64, title: String(localized: "Previous Page"), menu: .view(38, order: 2),
                when: { ctx in pdf(ctx).map { $0.currentPageNumber > 1 } ?? false }, run: { pdf($0)?.stepPage(-1) }))
    }
}
