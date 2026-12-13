import AppKit
import SuperExplorerCore

/// Another renderer that shows the text preview inside itself (the HTML preview's Source): Find in Preview looks in there too.
@MainActor
protocol PreviewTextHosting {
    /// The text on screen; nil while something else is shown.
    var shownText: TextPreviewViewController? { get }
}

/// Text, source code and Markdown in the preview pane (P2): a selectable text view with syntax colours and line numbers for code,
/// plain text for logs and notes, Markdown rendered with a Rendered / Source switch. Registered like the image renderer, with a
/// higher score than the info card and a lower one than the picture: the first renderer that scores for an entry wins.
final class PreviewTextFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.previewRenderers.add(
            PreviewRendererContribution(
                id: "preview.text", order: 30,
                match: { entry in
                    // a folder, a package and a Finder alias are never text; everything else is the tables' call (`TextKinds`)
                    entry.isDirectoryOnDisk || entry.isAlias
                        ? 0 : TextKinds.score(name: entry.name, ext: entry.ext, contentType: entry.contentTypeIdentifier)
                },
                make: { entry in TextPreviewViewController(entry: entry) }))

        // what the loader did, and how many text renderers are alive
        app.testState.add(
            TestStateContribution(id: "preview-text") {
                let stats = TextLoader.stats
                return [
                    "requests": stats.requests, "loaded": stats.loaded, "cancelled": stats.cancelled, "inFlight": stats.inFlight,
                    "peakInFlight": stats.peakInFlight, "liveRenderers": TextPreviewViewController.live,
                ] as [String: Any]
            })

        // what the read found out about the file: how long it is, and its encoding when that is not UTF-8
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.text.lines", order: 25, label: String(localized: "Lines")) { entry in
                TextFacts.shared.facts(for: entry)?.lines.map { .text($0) }
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.text.encoding", order: 26, label: String(localized: "Encoding")) { entry in
                TextFacts.shared.facts(for: entry)?.encoding.map { .text($0) }
            })

        // View ▸ Show Markdown Source / Show Rendered Markdown: the Rendered / Source switch of the preview, from the menu bar
        func markdown(_ ctx: CommandContext) -> TextPreviewViewController? {
            guard let pane = PreviewPanes.pane(for: ctx.window), pane.isShowing else { return nil }
            let controller = pane.state.renderer as? TextPreviewViewController
            return controller?.isMarkdown == true ? controller : nil
        }
        // Edit ▸ Find in Preview: what ⌘F does while the text has the keyboard (`PreviewTextView.performKeyEquivalent`). The menu
        // line has no key of its own: ⌘F belongs to "find files in this folder" and ⌥⌘F to Find in PDF (a second line with the same
        // key would never get it — the first, dimmed one swallows it).
        func text(_ ctx: CommandContext) -> TextPreviewViewController? {
            guard let pane = PreviewPanes.pane(for: ctx.window), pane.isShowing else { return nil }
            let renderer = pane.state.renderer
            let controller = renderer as? TextPreviewViewController ?? (renderer as? PreviewTextHosting)?.shownText
            return controller?.phase == .ready ? controller : nil
        }
        app.commands.add(
            Command(
                id: "preview.text.find", order: 66, title: String(localized: "Find in Preview"), menu: .edit(62, order: 4),
                symbol: "text.magnifyingglass",
                when: { text($0) != nil }, run: { text($0)?.showFind() }))
        app.commands.add(
            Command(
                id: "preview.text.toggle-markdown", order: 50, title: String(localized: "Show Markdown Source"), menu: .view(39, order: 1),
                when: { markdown($0)?.phase == .ready },
                menuTitle: { ctx in
                    markdown(ctx)?.mode == .source ? String(localized: "Show Rendered Markdown") : String(localized: "Show Markdown Source")
                },
                run: { markdown($0)?.toggleMarkdownMode() }))
    }
}
