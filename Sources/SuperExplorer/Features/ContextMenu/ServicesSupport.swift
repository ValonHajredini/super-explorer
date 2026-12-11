import AppKit

/// Share ▸ and Services ▸ at the bottom of the menu, both the system's own — the app writes no sharing or service code.
///
/// **Share** is `NSSharingServicePicker.standardShareMenuItem` for the selected files: Mail, Messages, AirDrop, Notes… exactly as in
/// Finder. **Services** is a submenu that AppKit fills for us: while the menu is open `NSApp.servicesMenu` points at it, and AppKit asks
/// the responder chain who can supply the selected files (`validRequestor(forSendType:returnType:)`, answered by the window controller,
/// see `BrowserWindowController` below) — which is how "Reveal in Finder", "New Terminal at Folder" or a user's Quick Actions get there.
enum ServicesSupport {
    /// What the last probe got (see `probe`).
    private(set) static var probed: [String: [String]] = [:]
    private static var retainedPicker: NSSharingServicePicker?

    static func shareLine(for urls: [URL]) -> ContextMenuLine {
        let picker = NSSharingServicePicker(items: urls)
        retainedPicker = picker  // the item's submenu is filled from it while the menu is open
        let item = picker.standardShareMenuItem
        if item.image == nil { item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil) }
        return ContextMenuLine(id: "contextmenu.share", title: item.title, native: item)
    }

    static func servicesLine() -> ContextMenuLine {
        let submenu = NSMenu(title: String(localized: "Services"))
        let item = NSMenuItem(title: String(localized: "Services"), action: nil, keyEquivalent: "")
        item.submenu = submenu
        var previous: NSMenu?
        return ContextMenuLine(
            id: "contextmenu.services", title: item.title, native: item,
            menuWillOpen: {
                previous = NSApp.servicesMenu
                NSApp.servicesMenu = submenu
            },
            menuDidClose: {
                if let previous { NSApp.servicesMenu = previous }
            })
    }

    /// The pasteboard types a service may ask the file selection in.
    static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    /// Put the selected files on `pasteboard` in the types asked for (the file URLs, or the legacy filenames list).
    static func write(_ urls: [URL], to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard !urls.isEmpty else { return false }
        var wrote = false
        pasteboard.clearContents()
        if types.contains(.fileURL) { wrote = pasteboard.writeObjects(urls as [NSURL]) || wrote }
        if types.contains(filenamesType) { wrote = pasteboard.setPropertyList(urls.map(\.path), forType: filenamesType) || wrote }
        return wrote
    }

    /// Test seam: ask for the selection the way a service does — `validRequestor` finds who answers, `writeSelection` fills a private
    /// pasteboard — and record what arrived in both types.
    static func probe(_ ctx: CommandContext) {
        guard let controller = ctx.window.controller,
            let requestor = controller.validRequestor(forSendType: .fileURL, returnType: nil) as? NSServicesMenuRequestor
        else {
            probed = [:]
            return
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("se.test.services.\(ProcessInfo.processInfo.processIdentifier)"))
        _ = requestor.writeSelection?(to: pasteboard, types: [.fileURL, filenamesType])
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
        let names = (pasteboard.propertyList(forType: filenamesType) as? [String]) ?? []
        probed = ["fileURL": urls, "filenames": names]
        pasteboard.releaseGlobally()
    }
}

/// The window controller answers Services for the file selection: AppKit walks the responder chain asking who can supply a
/// `public.file-url` (or the legacy filenames list) and nothing to read back — we can, whenever files are selected and no text is
/// being edited (a text field answers for its own text).
extension BrowserWindowController: NSServicesMenuRequestor {
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        let fileTypes: [NSPasteboard.PasteboardType] = [.fileURL, ServicesSupport.filenamesType]
        if returnType == nil, let sendType, fileTypes.contains(sendType) {
            let ctx = context.commandContext()
            if !ctx.isEditingText, !ctx.selection.isEmpty { return self }
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        ServicesSupport.write(context.commandContext().selection.map(\.url), to: pboard, types: types)
    }

    func readSelection(from pboard: NSPasteboard) -> Bool { false }
}
