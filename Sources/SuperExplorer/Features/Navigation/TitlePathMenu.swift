import AppKit
import SuperExplorerCore

/// The menu behind the window's title (right-click or ⌘-click it): the folder and every folder around it. AppKit's own menu
/// would open the chosen one in Finder; this one opens it in the window, as the title menu of a Finder window does.
extension BrowserWindowController {
    @objc func window(_ window: NSWindow, shouldPopUpDocumentPathMenu menu: NSMenu) -> Bool {
        menu.removeAllItems()  // AppKit's lines, which act through Finder (and its "this Mac" line, which we have no view for)
        guard let folder = window.representedURL else { return false }
        for url in Self.titleMenuFolders(from: folder) {
            let item = NSMenuItem(
                title: FileManager.default.displayName(atPath: url.path), action: #selector(openTitleMenuFolder(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        return true
    }

    /// The menu as a right-click on the title gets it (asked through the delegate, as AppKit does).
    func titleMenu() -> NSMenu? {
        guard let window else { return nil }
        let menu = NSMenu()
        return window.delegate?.window?(window, shouldPopUpDocumentPathMenu: menu) == true ? menu : nil
    }

    /// Choose the line `pick(count)` of that menu (the e2e's hand: the system's menu cannot be opened in-process).
    func chooseInTitleMenu(_ pick: (Int) -> Int) {
        guard let menu = titleMenu() else { return }
        let index = pick(menu.numberOfItems)
        if menu.items.indices.contains(index) { menu.performActionForItem(at: index) }
    }

    /// The folder first, then its parents up to the disk — for a mounted drive the drive is the last one (no "/Volumes").
    static func titleMenuFolders(from folder: URL) -> [URL] {
        var folders = [folder.fileNormalized]
        while let url = folders.last, url.pathComponents.count > 1 {
            if url.pathComponents.count == 3, url.pathComponents[1] == "Volumes" { break }
            folders.append(url.deletingLastPathComponent().fileNormalized)
        }
        return folders
    }

    /// Go there in the active pane (a terminal's title menu moves the files beside it), with the folder we came out of selected.
    @objc func openTitleMenuFolder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let menu = sender.menu else { return }
        let index = menu.index(of: sender)
        guard index > 0, let child = menu.item(at: index - 1)?.representedObject as? URL else { return }  // 0 = where we are
        context.model.navigate(context.model.activePane.id, to: url, select: [child])
    }
}
