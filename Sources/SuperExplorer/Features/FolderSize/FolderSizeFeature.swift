import AppKit
import SuperExplorerCore
import SwiftUI

/// Folder sizes (FS1): a folder's size is measured in the background and kept current, and shown in four places —
/// the status bar ("1 selected (3.2 GB)"), the sidebar disk card ("Selected folder · Documents · 3.2 GB" and a light slice of its
/// bar), the list's Size column while View ▸ Show Folder Sizes (⌥⌘S) is on, and the preview pane's "Size" row of a folder.
///
/// - `FolderSizeStore`: the one service. Which folders to measure and when is `FolderSizeScheduler` (Core, pure, unit-tested); the
///   walks are `FolderSize.measure` (Get Info's walker) on a background task; answers are watched (`FolderSizeWatcher`).
/// - `FolderSizeDemandController`: one hidden controller per window that says what the window wants measured.
/// - `FolderSizeCoordinator`: redraws the Size cells, re-sorts a list sorted by Size and tells the status bar.
final class FolderSizeFeature: Feature {
    override class func register(in app: AppRegistry) {
        let settings = FolderSizeSettings.shared
        let store = FolderSizeStore.shared

        app.commands.add(
            Command(
                id: "view.show-folder-sizes", title: String(localized: "Show Folder Sizes"), keys: KeyChord("cmd+alt+s"),
                menu: .view(30, order: 2),
                checked: { _ in FolderSizeSettings.shared.showInList },
                run: { _ in
                    let on = !FolderSizeSettings.shared.showInList
                    FolderSizeSettings.shared.setShowInList(on)
                    // the cells change, and a list sorted by Size sorts by what it now knows (or by what the listing says)
                    ListViewHooks.shared.invalidateRowStyles()
                    NotificationCenter.default.post(name: PaneEntries.folderSizesDidChange, object: nil)
                }))

        // the list's Size column: a folder row says "Calculating…", then its size
        ListViewHooks.shared.rowStyles.add(
            ListRowStyleContribution(
                id: "folder-size.cell", order: 50,
                style: { entry in
                    guard let text = cellText(for: entry) else { return nil }
                    return ListRowStyle(columnText: [.size: text])
                }))

        // the status bar counts the folders it has measured; the store answers off the main thread
        StatusBarSeams.shared.folderSizes = store.published

        // the sidebar disk card: the bar with the folder's slice, and the folder's row under the caption
        DiskCardSeams.shared.bar = { context, volume in AnyView(FolderSizeDiskBar(context: context, volume: volume)) }
        DiskCardSeams.shared.footer = { context, volume in AnyView(FolderSizeCardFooter(context: context, volume: volume)) }

        // the preview pane (P1): a folder's "Size" row. The pane's own row says "--"; this one, of a higher priority, takes its place.
        // The folder the pane describes is the one selected in the active pane (or the pane's own), which its window already wants measured.
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "folder-size.preview-row", order: 40, label: String(localized: "Size"), priority: 10) { entry in
                previewText(for: entry).map { .text($0) }
            })

        // a list sorted by Size sorts folders by their measured size (unmeasured ones last, in both directions)
        PaneEntries.folderSizesForSort = { pane in
            guard FolderSizeSettings.shared.showInList, pane.viewMode == "list", pane.sort.key == .size else { return nil }
            return FolderSizeStore.shared.published.snapshot()
        }

        app.overlays.add(OverlayContribution(id: "folder-size.demand", make: { FolderSizeDemandController(context: $0) }))
        _ = FolderSizeCoordinator.shared

        app.testState.add(TestStateContribution(id: "folder-size") { FolderSizeProbe.state() })
        if AppServices.shared.environment.isE2E { registerTestSeams(in: app) }
        _ = settings
    }

    /// The text of a folder row's Size cell while Show Folder Sizes is on, nil = the list's own ("--").
    @MainActor static func cellText(for entry: FileEntry) -> String? {
        guard FolderSizeSettings.shared.showInList, entry.hasMeasurableSize else { return nil }
        let store = FolderSizeStore.shared
        if let result = store.result(of: entry.url) { return FolderSizeText.listCell(result) }
        // a volume's root is not measured on its own: it keeps "--"
        if FolderSizeStore.isManualOnly(entry.url) { return nil }
        return FolderSizeText.calculating
    }

    /// The preview pane's Size row for a folder, nil = the pane's own "--". Evaluated inside the pane's SwiftUI body: what it reads from the
    /// store (`version`, `progress`) is observed, so the row follows the walk and every later change of the folder.
    @MainActor static func previewText(for entry: FileEntry) -> String? {
        guard entry.isDirectoryOnDisk else { return nil }
        let store = FolderSizeStore.shared
        _ = store.version
        let result = store.result(of: entry.url)
        // a link to a folder keeps "--" — unless it is the folder the pane is in, which the disk card has measured through the link
        if entry.isSymlink, result == nil { return nil }
        return FolderSizeText.previewRow(
            result, isManualOnly: result == nil && FolderSizeStore.isManualOnly(entry.url), soFar: store.progressBytes(of: entry.url))
    }

    /// e2e only:
    ///   `folder-size.test.hold-walks` / `release-walks`   keep walks from starting (to look at "Calculating…", count how many run at
    ///   once and see one cancelled when its row scrolls away)
    private static func registerTestSeams(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "folder-size.test.hold-walks", order: 900, title: "Folder sizes: hold walks (test)",
                run: { _ in FolderSizeWalkGate.shared.hold() }))
        app.commands.add(
            Command(
                id: "folder-size.test.release-walks", order: 901, title: "Folder sizes: release walks (test)",
                run: { _ in FolderSizeWalkGate.shared.release() }))
    }
}
