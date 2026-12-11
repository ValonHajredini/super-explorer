import AppKit
import SuperExplorerCore

/// The top block of Finder's right-click menu — Open, Open With ▸, Open in New Tab / Window, Show Package Contents, Show Original — and
/// what makes them work: the apps macOS lists for the selection (default first, then the others, then Other…), links that open their
/// original, packages that open like files and are entered only by Show Package Contents (Hap's E16.1 / Q2.1 / Q2.11).
final class OpenWithFeature: Feature {
    private static let maxNewTabs = 20

    override class func register(in app: AppRegistry) {
        let typing: @MainActor (CommandContext) -> Bool = { !$0.isEditingText }

        // MARK: commands (ids are stable: tests, the palette and N2 use them)

        app.commands.add(
            Command(
                id: "file.open-in-new-tab", order: 80, title: String(localized: "Open in New Tab"), symbol: "plus.square.on.square",
                when: { typing($0) && WindowOpening.newTab != nil && ContextMenuRules.showsOpenInNewTab($0.selection) },
                run: { ctx in
                    guard let open = WindowOpening.newTab else { return }
                    for entry in ctx.selection.prefix(maxNewTabs) { open(ctx.window, entry.url) }
                }))
        app.commands.add(
            Command(
                id: "file.open-in-new-window", order: 81, title: String(localized: "Open in New Window"), symbol: "macwindow.badge.plus",
                when: { typing($0) && WindowOpening.newWindow != nil && ContextMenuRules.showsOpenInNewTab($0.selection) },
                run: { ctx in
                    guard let open = WindowOpening.newWindow else { return }
                    for entry in ctx.selection.prefix(8) { open(ctx.window, entry.url) }
                }))
        // a package is a file everywhere but here: this goes inside it
        app.commands.add(
            Command(
                id: "file.show-package-contents", order: 82, title: String(localized: "Show Package Contents"), symbol: "shippingbox",
                when: { typing($0) && ContextMenuRules.showsShowPackageContents($0.selection) },
                run: { ctx in
                    guard let package = ctx.selection.first else { return }
                    ctx.model.navigate(ctx.paneID, to: package.url)
                }))
        // Finder's File ▸ Show Original (⌘R): from an alias to the thing it points at
        app.commands.add(
            Command(
                id: "file.show-original", order: 83, title: String(localized: "Show Original"), keys: KeyChord("cmd+r"), menu: .file(30, order: 1),
                symbol: "arrow.turn.up.left", when: { typing($0) && ContextMenuRules.showsShowOriginal($0.selection) },
                run: { ctx in
                    guard let link = ctx.selection.first else { return }
                    LinkOpening.showOriginal(of: link, in: ctx)
                }))
        app.commands.add(
            Command(
                id: "openwith.picker.cancel", order: 910, title: "Cancel the Other… panel", when: { _ in OpenWithPicker.shared.current != nil },
                run: { _ in OpenWithPicker.shared.cancel() }))

        // MARK: the right-click menu — Finder's top block (group 1), Move to Trash follows in group 6

        let group = ContextMenuGroup.open
        app.contextMenuItems.add(
            .forCommand(
                "file.open", id: "openwith.ctx.open", order: 1, group: group, symbol: "arrow.up.forward.app",
                title: { _ in String(localized: "Open") }, when: { !$0.selection.isEmpty }))

        app.contextMenuItems.add(
            .lines(id: "openwith.ctx.open-with", order: 2, group: group, when: { ContextMenuRules.showsOpenWith($0.selection) }) { ctx in
                [openWithLine(ctx)]
            })

        app.contextMenuItems.add(
            .forCommand(
                "file.open-in-new-tab", id: "openwith.ctx.new-tab", order: 3, group: group, symbol: "plus.square.on.square",
                title: { ContextMenuTitles.openInNewTab(count: $0.selection.count) },
                when: { WindowOpening.newTab != nil && ContextMenuRules.showsOpenInNewTab($0.selection) }))
        app.contextMenuItems.add(
            .forCommand(
                "file.open-in-new-window", id: "openwith.ctx.new-window", order: 4, group: group, symbol: "macwindow.badge.plus",
                title: { ContextMenuTitles.openInNewWindow(count: $0.selection.count) },
                when: { WindowOpening.newWindow != nil && ContextMenuRules.showsOpenInNewTab($0.selection) }))
        app.contextMenuItems.add(
            .forCommand(
                "file.show-package-contents", id: "openwith.ctx.package-contents", order: 5, group: group, symbol: "shippingbox",
                title: { _ in String(localized: "Show Package Contents") }, when: { ContextMenuRules.showsShowPackageContents($0.selection) }))
        app.contextMenuItems.add(
            .forCommand(
                "file.show-original", id: "openwith.ctx.show-original", order: 6, group: group, symbol: "arrow.turn.up.left",
                title: { _ in String(localized: "Show Original") }, when: { ContextMenuRules.showsShowOriginal($0.selection) }))

        // MARK: test seam

        // N2 plugs the real tabs / windows into `WindowOpening`; until then (and in e2e only) this stands in for them and records what was asked
        app.commands.add(
            Command(
                id: "openwith.seam.install-recorder", order: 930, title: "Install a recorder for Open in New Tab / Window",
                when: { _ in AppServices.shared.environment.isE2E && WindowOpening.newTab == nil && WindowOpening.newWindow == nil },
                run: { _ in
                    WindowOpening.newTab = { _, url in WindowOpening.recorded.append(("tab", url.path)) }
                    WindowOpening.newWindow = { _, url in WindowOpening.recorded.append(("window", url.path)) }
                }))

        app.testState.add(
            TestStateContribution(id: "openwith") {
                [
                    "opened": AppServices.shared.opener.recordedWith.map { ["app": $0.app, "paths": $0.paths] as [String: Any] },
                    "picker": OpenWithPicker.shared.current.map { ["directory": $0.directory, "files": $0.files] as [String: Any] } ?? NSNull(),
                    "newTabSeam": WindowOpening.newTab != nil, "newWindowSeam": WindowOpening.newWindow != nil,
                    "newTabRequests": WindowOpening.recorded.map { ["kind": $0.kind, "path": $0.path] },
                ] as [String: Any]
            })
    }

    /// "Open With ▸": the default app first ("Preview (default)"), a divider, the other apps, a divider, "Other…". Each opens the whole
    /// selection with that app.
    @MainActor
    private static func openWithLine(_ ctx: CommandContext) -> ContextMenuLine {
        let urls = ctx.selection.map(\.url)
        let list = OpenWithService.shared.list(for: urls)
        var lines: [ContextMenuLine] = []
        for entry in OpenWithApps.entries(for: list) {
            switch entry {
            case .separator:
                lines.append(.separator(id: "openwith.sep.\(lines.count)"))
            case .app(let app, let isDefault):
                lines.append(
                    ContextMenuLine(
                        id: "openwith.app:\(app.path)", title: OpenWithApps.title(app, isDefault: isDefault),
                        image: AppServices.shared.icons.pathIcon(app.path, size: 16),
                        run: { ctx.services.opener.open(urls, withApplicationAt: URL(fileURLWithPath: app.path)) }))
            case .other:
                lines.append(ContextMenuLine(id: "openwith.other", title: String(localized: "Other…"), run: { OpenWithPicker.shared.present(for: urls, in: ctx) }))
            }
        }
        return ContextMenuLine(id: "openwith.menu", title: String(localized: "Open With"), symbol: "arrow.up.forward.square", submenu: lines)
    }
}
