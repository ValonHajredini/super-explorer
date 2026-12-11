import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

/// "Other…" in Open With ▸: a stock open panel as a sheet on the window, in /Applications, choosing an app; the files then open with it.
final class OpenWithPicker {
    static let shared = OpenWithPicker()

    /// What the panel on screen was asked for (the test driver reads it: it cannot click a panel).
    private(set) var current: (directory: String, files: [String])?
    private var panel: NSOpenPanel?

    func present(for urls: [URL], in ctx: CommandContext) {
        guard let window = ctx.window.window, panel == nil else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = String(localized: "Open")
        panel.message = urls.count == 1
            ? String(localized: "Choose an application to open “\(urls[0].lastPathComponent)”")
            : String(localized: "Choose an application to open these \(urls.count) items")
        self.panel = panel
        current = ("/Applications", urls.map(\.path))
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.panel = nil
            self?.current = nil
            guard response == .OK, let app = panel.url else { return }
            ctx.services.opener.open(urls, withApplicationAt: app)
        }
    }

    /// Cancel the panel (the test seam: a driver cannot press a sheet's buttons).
    func cancel() {
        panel?.cancel(nil)
    }
}
