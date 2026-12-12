import AppKit
import SuperExplorerCore

/// The lines of the pane's "Open With" menu: the SAME list as the right-click menu's Open With ▸ (C1's `OpenWithService` +
/// `OpenWithApps`: the default app first and marked, a divider, the others, a divider, "Other…"), opened through the same
/// `OpenService` (recorded, never launched, under e2e — `features.openwith.opened`) and the same "Other…" panel.
@MainActor
enum PreviewOpenWith {
    /// The apps that can open every file of `urls`, the default first (what the menu lists, for the driver's `state`).
    static func applicationNames(for urls: [URL]) -> [String] {
        let list = OpenWithService.shared.list(for: urls)
        return ([list.defaultApp].compactMap { $0 } + list.apps).map(\.name)
    }

    static func entries(for urls: [URL], in ctx: CommandContext) -> [PreviewMenuEntry] {
        guard !urls.isEmpty else { return [] }
        let list = OpenWithService.shared.list(for: urls)
        return OpenWithApps.entries(for: list).map { entry in
            switch entry {
            case .separator:
                return .separator
            case .app(let app, let isDefault):
                return PreviewMenuEntry(
                    title: OpenWithApps.title(app, isDefault: isDefault), icon: AppServices.shared.icons.pathIcon(app.path, size: 16)
                ) { ctx.services.opener.open(urls, withApplicationAt: URL(fileURLWithPath: app.path)) }
            case .other:
                return PreviewMenuEntry(title: String(localized: "Other…")) { OpenWithPicker.shared.present(for: urls, in: ctx) }
            }
        }
    }
}
