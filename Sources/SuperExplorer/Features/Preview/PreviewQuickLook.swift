import AppKit
import QuickLookUI

/// "Open Full Size" in the pane's corner: the selection in the system's Quick Look panel. This is the stand-in until Q1 (Space opens
/// Quick Look, ← / → step through files): when a command `quicklook.show` is registered, the button runs that instead, so the pane
/// never has two Quick Looks. Under `SE_E2E` no panel opens (a real window on the developer's screen); the request is recorded.
@MainActor
enum PreviewQuickLook {
    /// The commands Q1 may register for this button to run (first found wins).
    static let commandIDs = ["quicklook.show", "quicklook.toggle"]

    /// What was asked for, one entry per press (the e2e reads it from `features.preview.quickLook`).
    private(set) static var requests: [[String]] = []

    static func show(_ urls: [URL], in ctx: CommandContext) {
        guard !urls.isEmpty else { return }
        requests.append(urls.map(\.path))
        if let id = commandIDs.first(where: { ctx.registry.command($0) != nil }), let command = ctx.registry.command(id) {
            if command.when?(ctx) ?? true { command.run(ctx) }
            return
        }
        if AppServices.shared.environment.isE2E { return }
        let source = Source.shared
        source.urls = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = source
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    private final class Source: NSObject, QLPreviewPanelDataSource {
        static let shared = Source()
        var urls: [URL] = []
        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { urls[index] as NSURL }
    }
}
