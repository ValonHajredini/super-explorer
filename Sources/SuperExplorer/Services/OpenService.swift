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

    func reveal(_ url: URL) {
        if recordOnly { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// What was asked to be shown in Finder (several at once: one Finder window selects them all). Recorded, never done, under e2e.
    private(set) var revealed: [[String]] = []

    /// Show `urls` in Finder, all selected in one window (the preview pane's "Show in Finder").
    func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if recordOnly {
            revealed.append(urls.map(\.path))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }
}
