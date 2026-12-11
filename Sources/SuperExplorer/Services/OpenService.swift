import AppKit

/// Opens files in their default app. Under `SE_E2E=1` nothing is launched (a test that double-clicks `Foo.app` must not
/// start an app, or open a document on the developer's machine): the request is recorded and the test reads it from
/// the driver's `state` (`opened`).
final class OpenService {
    private(set) var recorded: [String] = []
    private let recordOnly: Bool

    init(recordOnly: Bool) { self.recordOnly = recordOnly }

    func open(_ url: URL) {
        if recordOnly {
            recorded.append(url.path)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func reveal(_ url: URL) {
        if recordOnly { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
