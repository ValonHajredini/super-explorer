import AppKit
import SuperExplorerCore
import SwiftUI

/// **Drop Stack (DS1; Hap's E8).** A card at the top of the sidebar that collects files from many folders — drag them in (from a Hap pane or
/// from Finder), right-click ▸ Add to Drop Stack, File ▸ Add to Drop Stack, the preview pane's More… ▸ Add to Drop Stack — and then moves them together: drag the whole stack out, or
/// "Move all to…" / "Copy all to…" into a folder you pick. Collecting never touches a file.
///
/// Seams other features use: the command `dropstack.add` (adds the focused pane's selection — P1's preview pane button runs it) and
/// `DropStackStore.shared.add(_ urls:)` for code that already holds the URLs.
final class DropStackFeature: Feature {
    override class func register(in app: AppRegistry) {
        DropStackStore.shared.start()
        // moves, renames and trashes made in the app (an undo's too) reach the stack through U1's seam
        FollowMoves.shared.register("dropstack", onMoves: { DropStackStore.shared.followJournalMoves($0) })
        FollowMoves.shared.register("dropstack", onTrashed: { DropStackStore.shared.followTrashed($0) })

        // the card: the first thing in the sidebar (Favorites is 10, Groups 20, Locations 30, Tags 40)
        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "dropstack", order: 1, title: nil, content: .view { context in AnyView(DropStackCardView(context: context)) },
                isOff: { DropStackVisibility.shared.isHidden }))

        // View ▸ Hide Drop Stack / Show Drop Stack (DS2); the card's right-click has the same "Hide Drop Stack"
        app.commands.add(
            Command(
                id: "view.toggle-drop-stack", title: String(localized: "Hide Drop Stack"), menu: .view(40, order: 11),
                menuTitle: { _ in DropStackVisibility.shared.isHidden ? String(localized: "Show Drop Stack") : String(localized: "Hide Drop Stack") },
                run: { _ in DropStackVisibility.shared.toggle() }))

        // File ▸ Add to Drop Stack — the selection; right-click ▸ Add to Drop Stack — the same
        app.commands.add(
            Command(
                id: "dropstack.add", order: 110, title: String(localized: "Add to Drop Stack"), menu: .file(42, order: 1),
                symbol: "square.stack.3d.down.right",
                when: { DropStackActions.canAdd($0) }, menuHidden: { _ in DropStackVisibility.shared.isHidden },
                run: { DropStackActions.addSelection($0) }))
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "dropstack.add", order: 40, group: 40, title: { _ in String(localized: "Add to Drop Stack") },
                when: { DropStackActions.canAdd($0) }, run: { DropStackActions.addSelection($0) }))

        // the preview pane (P1): More… ▸ Add to Drop Stack — first of its lines, before Copy Path, and offered like the right-click line
        // (not for what the stack already holds; the pane re-reads it as the stack changes)
        app.previewActions.add(
            PreviewActionContribution(
                id: "dropstack.preview.add", order: 30, placement: .more, title: String(localized: "Add to Drop Stack"),
                when: { DropStackActions.canAdd($0) }, run: { DropStackActions.addSelection($0) }))

        // the rest of the File menu's Drop Stack group is there only while the Drop Stack is on and holds something
        let showing: @MainActor (CommandContext) -> Bool = { _ in !DropStackVisibility.shared.isHidden && !DropStackStore.shared.isEmpty }
        let hidden: @MainActor (CommandContext) -> Bool = { ctx in !showing(ctx) }
        let canTransfer: @MainActor (CommandContext) -> Bool = { ctx in
            showing(ctx) && !DropStackStore.shared.available.isEmpty && !DropStackStore.shared.busy
        }
        app.commands.add(
            Command(
                id: "dropstack.move-all", order: 111, title: String(localized: "Move Drop Stack to…"), menu: .file(42, order: 2),
                symbol: "folder", when: canTransfer, menuHidden: hidden,
                run: { DropStackActions.chooseAndTransfer(.move, in: $0.window) }))
        app.commands.add(
            Command(
                id: "dropstack.copy-all", order: 112, title: String(localized: "Copy Drop Stack to…"), menu: .file(42, order: 3),
                symbol: "doc.on.doc", when: canTransfer, menuHidden: hidden,
                run: { DropStackActions.chooseAndTransfer(.copy, in: $0.window) }))
        app.commands.add(
            Command(
                id: "dropstack.clear", order: 113, title: String(localized: "Clear Drop Stack"), menu: .file(42, order: 4),
                when: { ctx in showing(ctx) && !DropStackStore.shared.busy }, menuHidden: hidden,
                run: { _ in DropStackStore.shared.clear() }))
        app.commands.add(
            Command(
                id: "dropstack.keep", order: 114, title: String(localized: "Keep Drop Stack After Moving"), menu: .file(42, order: 5),
                when: showing, checked: { _ in DropStackStore.shared.keepAfterMove }, menuHidden: hidden,
                run: { _ in DropStackStore.shared.setKeepAfterMove(!DropStackStore.shared.keepAfterMove) }))

        app.testState.add(TestStateContribution(id: "dropstack") { DropStackProbe.snapshot() })

        // e2e only: a drag session a test starts never ends (the window server owns the pointer), so this is AppKit's "the drag of the stack
        // ended, and nobody took it" — what a cancelled drag (Esc, a release over nothing) tells the source
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "dropstack.e2e-drag-cancelled", order: 990, title: "End the Drop Stack drag with no drop",
                    run: { _ in DropStackStore.shared.stackDragEnded(operation: []) }))
        }
    }
}

/// What the Drop Stack tells the test driver (`features.dropstack`).
@MainActor
enum DropStackProbe {
    static func snapshot() -> [String: Any] {
        let store = DropStackStore.shared
        let summary = store.summary
        let items: [[String: Any]] = store.paths.map { path in
            let probe = store.probes[path]
            return [
                "path": path, "name": (path as NSString).lastPathComponent, "source": DropStack.sourceFolderName(of: path),
                "state": (probe?.status ?? .present).rawValue, "vanishing": store.isVanishing(path),
                "reason": store.reasons[path] ?? "", "isFolder": probe?.facts.isDirectoryOnDisk ?? false,
            ]
        }
        var notice: Any = NSNull()
        if let current = store.notice { notice = ["text": current.text, "problem": current.isProblem] as [String: Any] }
        return [
            "items": items, "count": store.count, "folders": summary.folders, "summary": summary.text, "bytes": summary.bytes,
            "keep": store.keepAfterMove, "expanded": store.expanded, "busy": store.busy, "notice": notice,
            "hidden": DropStackVisibility.shared.isHidden, "saved": store.hasSavedFile, "watched": store.watchedFolderCount, "checks": store.checkCount, "leftOut": store.leftOut,
            "available": store.available.count, "roots": store.roots, "lastAsk": DropStackActions.lastAsk,
        ]
    }
}
