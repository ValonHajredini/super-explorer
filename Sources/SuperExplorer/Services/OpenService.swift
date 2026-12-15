import AppKit

/// Opens files in their default app. Under `SE_E2E=1` nothing is launched (a test that double-clicks `Foo.app` must not
/// start an app, or open a document on the developer's machine): the request is recorded and the test reads it from
/// the driver's `state` (`opened`).
final class OpenService {
    private(set) var recorded: [String] = []
    /// What was asked to open with a chosen app (Open With ▸): `app` is the bundle's path. Recorded, never launched, under e2e.
    private(set) var recordedWith: [(app: String, paths: [String])] = []
    private let recordOnly: Bool

    init(recordOnly: Bool) { self.recordOnly = recordOnly }

    func open(_ url: URL) {
        // a folder handed to the system opens in Finder: that window is one we asked for (X8), not one to take over
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true, !isApplicationBundle(url) {
            FinderTakeover.shared.expectFinderWindows(opening: [url])
        }
        if recordOnly {
            recorded.append(url.path)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Open `urls` with the app at `appURL` (Open With ▸).
    func open(_ urls: [URL], withApplicationAt appURL: URL) {
        if recordOnly {
            recordedWith.append((appURL.path, urls.map(\.path)))
        } else {
            NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// The pictures set as a desktop picture (X18's Set Desktop Picture). Recorded, never done, under e2e: a test must not change the
    /// developer's wallpaper.
    private(set) var desktopPictures: [String] = []

    /// Make `url` the desktop picture of `screen` (the screen the viewer is on).
    func setDesktopPicture(_ url: URL, on screen: NSScreen?) throws {
        if recordOnly {
            desktopPictures.append(url.path)
            return
        }
        guard let screen else { return }
        try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
    }

    func reveal(_ url: URL) { reveal([url]) }

    private func isApplicationBundle(_ url: URL) -> Bool { url.pathExtension.lowercased() == "app" }

    /// What was asked to be shown in Finder (several at once: one Finder window selects them all). Recorded, never done, under e2e.
    private(set) var revealed: [[String]] = []

    /// How each of those was delivered, in order (`FinderReveal.Route.rawValue`). Recorded under e2e.
    private(set) var revealRoutes: [String] = []

    /// Show `urls` in Finder, all selected in one window (the preview pane's "Show in Finder"). It reaches FINDER, whoever the Mac's
    /// file viewer is: with X7's setting on, the system's own call would come straight back here (`FinderReveal`).
    func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        FinderTakeover.shared.expectFinderWindows(revealing: urls)   // X8: the window that comes is one we asked for
        let store = FileViewerStore.shared
        store.refresh()   // another app (or Terminal) may have changed the preference since the Settings box was drawn
        let route = FinderReveal.route(for: store.setting.owner)
        if recordOnly {
            revealed.append(urls.map(\.path))
            revealRoutes.append(route.rawValue)
            return
        }
        switch route {
        case .system: NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .finder: FinderReveal.reveal(urls)
        }
    }

    /// Web addresses handed to the default browser (a link clicked in a PDF preview). Recorded, never opened, under e2e.
    private(set) var links: [String] = []

    /// Open a web address in the default browser. The caller has already decided that it is one a click may open
    /// (`PDFPreview.webLink`): this is only the door to `NSWorkspace`, and the place a test reads what went through it.
    func openLink(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }  // this door is for web addresses only
        if recordOnly {
            links.append(url.absoluteString)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
