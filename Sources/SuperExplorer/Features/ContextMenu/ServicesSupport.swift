import AppKit

/// Share ▸ and the Services, both the system's own — the app writes no sharing or service code.
///
/// **Share** is `NSSharingServicePicker.standardShareMenuItem` for the selected files: Mail, Messages, AirDrop, Notes… exactly as in
/// Finder. **Services** are not a line of ours at all: the app registers the pasteboard types it can hand over
/// (`NSApp.registerServicesMenuSendTypes`, in `ContextMenuFeature`), AppKit asks the responder chain who can supply them
/// (`validRequestor(forSendType:returnType:)`, answered by the window controller below) and then appends the services that apply to the
/// right-click menu itself — a few as lines of their own under a divider, many as a "Services ▸" submenu — and lists them in
/// App ▸ Services. That is how "Show in Finder", "New Terminal at Folder" or a user's Quick Actions get there. (A hand-made "Services ▸"
/// item pointed at `NSApp.servicesMenu` stays empty — measured with the real popup, `PopupProbe`.)
enum ServicesSupport {
    /// What the last probe got (see `probe`).
    private(set) static var probed: [String: [String]] = [:]
    private static var retainedPicker: NSSharingServicePicker?

    static func shareLine(for urls: [URL]) -> ContextMenuLine {
        let picker = NSSharingServicePicker(items: urls)
        retainedPicker = picker  // the item's submenu is filled from it while the menu is open
        SharePresenter.shared.noteContextOffer(urls)
        let item = picker.standardShareMenuItem
        if item.image == nil { item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil) }
        return ContextMenuLine(id: "contextmenu.share", title: item.title, native: item)
    }

    /// The pasteboard types a service may ask the file selection in.
    nonisolated static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    /// What the app offers services: file URLs, and the legacy list of paths many services still ask for (Finder's own "Show in Finder").
    nonisolated static let sendTypes: [NSPasteboard.PasteboardType] = [.fileURL, filenamesType]

    /// Put the selected files on `pasteboard` in the types asked for (the file URLs, or the legacy filenames list).
    nonisolated static func write(_ urls: [URL], to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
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
///
/// **`nonisolated`, on purpose.** AppKit calls these from Objective-C; a main-actor method gets an executor check in its `@objc`
/// thunk, which kills the app if AppKit ever asks from another thread (what happened to `isActive`). So they check the thread
/// themselves and touch the model only on the main thread: off it, `validRequestor` says "not us" (no service is offered rather than
/// a crash) and `writeSelection` hands the work to the main thread (a service waits for its data anyway).
extension BrowserWindowController: NSServicesMenuRequestor {
    override nonisolated func validRequestor(
        forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?
    ) -> Any? {
        guard Thread.isMainThread else { return nil }
        // (an `Any?` cannot leave the main actor as a result; it is handed out through this variable — it is read on this same thread)
        nonisolated(unsafe) var answer: Any?
        MainActor.assumeIsolated {
            if returnType == nil, let sendType, ServicesSupport.sendTypes.contains(sendType), suppliesSelectedFiles {
                answer = self
            } else {
                answer = super.validRequestor(forSendType: sendType, returnType: returnType)
            }
        }
        return answer
    }

    nonisolated func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let urls: [URL] = Thread.isMainThread ? MainActor.assumeIsolated { selectedURLs } : DispatchQueue.main.sync { selectedURLs }
        return ServicesSupport.write(urls, to: pboard, types: types)
    }

    nonisolated func readSelection(from pboard: NSPasteboard) -> Bool { false }

    /// Files are selected and no text is being edited: a service may have them.
    private var suppliesSelectedFiles: Bool {
        let ctx = context.commandContext()
        return !ctx.isEditingText && !ctx.selection.isEmpty
    }

    private var selectedURLs: [URL] { context.commandContext().selection.map(\.url) }
}
