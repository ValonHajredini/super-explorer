import AppKit
import SuperExplorerCore

/// HTML in the preview pane (P4): the page drawn with its scripts running and the network off, and its source one click away — see
/// `HTMLPreviewViewController` for the walls around the web view.
final class PreviewHTMLFeature: Feature {
    override class func register(in app: AppRegistry) {
        // HTML by extension or type. Score 20, like an image: more specific than a text renderer's "this is code" (P2 scores HTML 8).
        app.previewRenderers.add(
            PreviewRendererContribution(
                id: "preview.html", order: 30,
                match: { entry in
                    !entry.isDirectoryOnDisk && !entry.isAlias && HTMLPreview.isHTML(ext: entry.ext, contentType: entry.contentTypeIdentifier) ? 20 : 0
                },
                make: { entry in HTMLPreviewViewController(entry: entry) }))

        // the Rendered / Source switch as commands (no menu line, no shortcut: the switch, the driver and the palette run them)
        func renderer(_ ctx: CommandContext) -> HTMLPreviewViewController? {
            guard let pane = PreviewPanes.pane(for: ctx.window), pane.isShowing else { return nil }
            return pane.state.renderer as? HTMLPreviewViewController
        }
        app.commands.add(
            Command(
                id: "preview.html.rendered", title: String(localized: "Show Rendered Page"),
                when: { renderer($0) != nil }, checked: { renderer($0)?.mode == .rendered }, run: { renderer($0)?.setMode(.rendered) }))
        app.commands.add(
            Command(
                id: "preview.html.source", title: String(localized: "Show Page Source"),
                when: { renderer($0) != nil }, checked: { renderer($0)?.mode == .source }, run: { renderer($0)?.setMode(.source) }))

        app.testState.add(
            TestStateContribution(id: "preview-html") {
                let stats = HTMLPreviewStats.shared
                return [
                    "liveRenderers": stats.liveRenderers, "liveWebViews": stats.liveWebViews, "webViewsMade": stats.webViewsMade,
                    "sourceReads": stats.sourceReads, "ruleList": HTMLRuleList.shared.state.rawValue,
                    "lastEndedProcess": Int(stats.lastEndedProcess),
                ] as [String: Any]
            })
    }
}
