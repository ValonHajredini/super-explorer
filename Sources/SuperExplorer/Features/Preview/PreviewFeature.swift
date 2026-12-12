import AppKit
import SuperExplorerCore
import SwiftUI

/// The preview pane (⇧⌘P): a native inspector at the right edge of every window that shows what the active pane has selected —
/// a folder card, several items, or the info card with the large icon, name, kind, size, created / modified and where — and
/// the actions of Finder's own preview pane (Open, More…). Renderers for richer kinds (images, text, PDF…) plug into
/// `previewRenderers`; rows and buttons plug into `previewInfoRows` / `previewActions` (see CLAUDE.md "The preview pane").
final class PreviewFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.inspectors.add(InspectorContribution(id: "preview.pane", order: 10) { ctx in PreviewPaneViewController(context: ctx) })

        // View ▸ Show Preview / Hide Preview (⇧⌘P — Finder's own), and the toolbar button over the pane
        app.commands.add(
            Command(
                id: "preview.toggle", title: String(localized: "Show Preview"), keys: KeyChord("cmd+shift+p"), menu: .view(20, order: 1),
                symbol: "sidebar.trailing",
                menuTitle: { ctx in PreviewPanes.pane(for: ctx.window)?.state.userWants == true ? String(localized: "Hide Preview") : String(localized: "Show Preview") },
                run: { ctx in PreviewPanes.pane(for: ctx.window)?.toggle() }))
        app.toolbarItems.add(
            ToolbarItemContribution(
                id: "preview.toggle", order: 10, placement: .inspector, label: String(localized: "Preview"),
                make: { _ in ToolbarItems.commandButton(commandID: "preview.toggle", symbol: "sidebar.trailing", label: String(localized: "Preview")) },
                refresh: { item, ctx in
                    let on = PreviewPanes.pane(for: ctx)?.state.userWants == true
                    item.toolTip = on ? String(localized: "Hide Preview") : String(localized: "Show Preview")
                }))

        // View ▸ Zoom In / Out / to Fit / Actual Size act on the renderer the pane shows (an image; later PDF, text…)
        func zoomable(_ ctx: CommandContext) -> PreviewZoomable? {
            guard let pane = PreviewPanes.pane(for: ctx.window), pane.isShowing else { return nil }
            return pane.state.renderer as? PreviewZoomable
        }
        app.commands.add(
            Command(
                id: "preview.zoom-in", order: 10, title: String(localized: "Zoom In"), keys: KeyChord("cmd++"), menu: .view(30, order: 1),
                when: { zoomable($0)?.canZoomIn == true }, run: { zoomable($0)?.zoomIn() }))
        app.commands.add(
            Command(
                id: "preview.zoom-out", order: 20, title: String(localized: "Zoom Out"), keys: KeyChord("cmd+-"), menu: .view(30, order: 2),
                when: { zoomable($0)?.canZoomOut == true }, run: { zoomable($0)?.zoomOut() }))
        app.commands.add(
            Command(
                id: "preview.zoom-fit", order: 30, title: String(localized: "Zoom to Fit"), keys: KeyChord("cmd+9"), menu: .view(30, order: 3),
                when: { zoomable($0)?.canZoomToFit == true }, run: { zoomable($0)?.zoomToFit() }))
        app.commands.add(
            Command(
                id: "preview.zoom-actual", order: 40, title: String(localized: "Actual Size"), keys: KeyChord("cmd+0"), menu: .view(30, order: 4),
                when: { zoomable($0)?.canActualSize == true }, run: { zoomable($0)?.actualSize() }))

        // the information rows every entry gets (a feature adds its own: Dimensions, Duration, Tags…)
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.created", order: 10, label: String(localized: "Created")) { entry in
                entry.created.map { .text(Formatting.formatDate($0)) }
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.modified", order: 20, label: String(localized: "Modified")) { entry in
                entry.modified.map { .text(Formatting.formatDate($0)) }
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.where", order: 30, label: String(localized: "Where")) { entry in
                entry.url.isFilesystemRoot ? nil : .folder(entry.url.parentFolder)
            })
        // Finder tags (dots + names); T1's richer row replaces it by priority
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.tags", order: 50, label: String(localized: "Tags")) { entry in
                guard let tags = TagReader.shared.tags(for: entry), !tags.isEmpty else { return nil }
                return .tags(tags)
            })
        // a folder's (or package's) size needs a walk — FS1 adds a "Size" row of a higher priority that replaces this "—"
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.size", order: 40, label: String(localized: "Size")) { entry in
                entry.isDirectoryOnDisk ? .text(Formatting.folderSizePlaceholder) : nil
            })

        // LB1's launcher: which apps the folder the pane describes uses, and a link to set apps just for it (P1 owns the card's words)
        app.previewSections.add(
            PreviewSectionContribution(id: "preview.launcher", order: 10, when: { $0.isDirectory }) { ctx, entry in
                AnyView(PreviewLauncherSection(context: ctx, entry: entry))
            })

        // Finder's preview pane: Open · Open With, then a More… menu (Add to Drop Stack · Copy Path · Show in Finder).
        // Orders leave room: DS1 adds "Add to Drop Stack" at 30, a later story anything else.
        app.previewActions.add(
            PreviewActionContribution(
                id: "preview.open", order: 10, placement: .button, title: String(localized: "Open"),
                when: { !$0.selection.isEmpty }, run: { Opening.open($0.selection, in: $0) }))
        app.previewActions.add(
            PreviewActionContribution(
                id: "preview.open-with", order: 20, placement: .button, title: String(localized: "Open With"),
                when: { !$0.selection.isEmpty }, menu: { PreviewOpenWith.entries(for: $0.selection.map(\.url), in: $0) }))
        // Copy Path = Edit ▸ Copy as Pathname (C1's ⌥⌘C): the app's pasteboard (`SE_PASTEBOARD` under e2e, never the developer's
        // clipboard), one path per line, and a cut that was waiting is no longer on the clipboard
        app.previewActions.add(
            PreviewActionContribution(
                id: "preview.more.copy-path", order: 40, placement: .more, title: String(localized: "Copy Path"),
                when: { !$0.selection.isEmpty },
                run: { ctx in CommandDispatcher.shared.run(commandID: "edit.copy-pathname", in: ctx) }))
        app.previewActions.add(
            PreviewActionContribution(
                id: "preview.more.reveal", order: 50, placement: .more, title: String(localized: "Show in Finder"),
                when: { !$0.selection.isEmpty },
                // Finder selects them all in one window, like Finder's own ⌘R (recorded, not done, under e2e)
                run: { ctx in ctx.services.opener.reveal(ctx.selection.map(\.url)) }))
        // the icon in the pane's top-right corner (the design's "Open full size"): it runs Q1's `quicklook.toggle`, so the button, ⌘Y and
        // Space never differ (the selection, or the pane's folder when nothing is selected, as in Finder)
        app.previewActions.add(
            PreviewActionContribution(
                id: "preview.fullsize", order: 10, placement: .header, title: String(localized: "Open Full Size"),
                symbol: "arrow.up.left.and.arrow.down.right",
                when: { $0.registry.command("quicklook.toggle") != nil },
                run: { ctx in CommandDispatcher.shared.run(commandID: "quicklook.toggle", in: ctx) }))

        PreviewProbeViewController.register(in: app)  // e2e only, and only when a test asks for it

        app.testState.add(
            TestStateContribution(id: "preview") {
                var windows: [[String: Any]] = []
                for controller in AppServices.shared.windows.controllers {
                    if let pane = PreviewPanes.pane(for: controller.context) { windows.append(pane.testState()) }
                }
                // the focused window's pane first-class, the others by index
                let focused = AppServices.shared.windows.focused.flatMap { PreviewPanes.pane(for: $0.context) }
                var result = focused?.testState() ?? [:]
                result["windows"] = windows
                return result
            })
    }
}
