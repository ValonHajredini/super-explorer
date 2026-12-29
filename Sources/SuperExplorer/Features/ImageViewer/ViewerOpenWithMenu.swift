import AppKit
import SuperExplorerCore

/// The viewer's **Open With ▸** menu (X18): the same list the right-click menu offers for the item on show — the default app first and
/// marked, a divider, the other apps that can open it, a divider, "Other…" — opened through `OpenService` (recorded, never launched,
/// under e2e). The menu is rebuilt every time it opens, for whatever is on show then (and so ends with
/// `NSMenu.showFirstItemOfPullDown`: its list is another one for every kind of file, it cannot keep its items).
final class ViewerOpenWithMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: String(localized: "Open With"))
    private let current: () -> URL?
    private let window: () -> NSWindow?

    init(current: @escaping () -> URL?, window: @escaping () -> NSWindow?) {
        self.current = current
        self.window = window
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let url = current() else { return }
        for entry in OpenWithApps.entries(for: OpenWithService.shared.list(for: [url])) {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .app(let app, let isDefault):
                let item = NSMenuItem(title: OpenWithApps.title(app, isDefault: isDefault), action: #selector(openWithApp(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = app.path
                item.image = AppServices.shared.icons.pathIcon(app.path, size: 16)
                menu.addItem(item)
            case .other:
                let item = NSMenuItem(title: String(localized: "Other…"), action: #selector(openWithOther(_:)), keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
        }
        // the toolbar's pull-down hides a NEW first item as its title: the default app was missing from the open menu
        menu.showFirstItemOfPullDown()
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        guard let url = current(), let path = sender.representedObject as? String else { return }
        AppServices.shared.opener.open([url], withApplicationAt: URL(fileURLWithPath: path))
    }

    @objc private func openWithOther(_ sender: NSMenuItem) {
        guard let url = current(), let window = window() else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Open")
        panel.message = String(localized: "Choose an application to open “\(url.lastPathComponent)”")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let app = panel.url else { return }
            AppServices.shared.opener.open([url], withApplicationAt: app)
        }
    }
}
