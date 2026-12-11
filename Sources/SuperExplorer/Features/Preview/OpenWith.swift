import AppKit
import SuperExplorerCore

/// The applications that can open a selection — the lines of the pane's "Open With" menu (NSWorkspace's own answer, the default
/// application first and marked, like Finder). Under `SE_E2E` nothing is launched: the request is recorded.
@MainActor
enum OpenWith {
    struct App: Equatable {
        var url: URL
        var name: String
        var isDefault: Bool
    }

    /// What was opened with which application (e2e only; the real thing launches the application).
    private(set) static var recorded: [(files: [String], app: String)] = []

    /// Applications able to open EVERY file of `urls`, the default one first, then by name.
    static func applications(for urls: [URL]) -> [App] {
        let workspace = NSWorkspace.shared
        guard let first = urls.first else { return [] }
        var common = Set(workspace.urlsForApplications(toOpen: first).map(\.standardizedFileURL))
        for url in urls.dropFirst() { common.formIntersection(workspace.urlsForApplications(toOpen: url).map(\.standardizedFileURL)) }
        let defaultApp = workspace.urlForApplication(toOpen: first)?.standardizedFileURL
        let apps = common.map { app in
            App(url: app, name: FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""), isDefault: app == defaultApp)
        }
        return apps.sorted { a, b in
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func entries(for urls: [URL]) -> [PreviewMenuEntry] {
        let apps = applications(for: urls)
        if apps.isEmpty { return [PreviewMenuEntry(title: String(localized: "No Applications"), enabled: false, run: {})] }
        return apps.map { app in
            let icon = NSWorkspace.shared.icon(forFile: app.url.path)
            icon.size = NSSize(width: 16, height: 16)
            let title = app.isDefault ? String(localized: "\(app.name) (default)") : app.name
            return PreviewMenuEntry(title: title, icon: icon) { open(urls, with: app) }
        }
    }

    static func open(_ urls: [URL], with app: App) {
        if AppServices.shared.environment.isE2E {
            recorded.append((urls.map(\.path), app.name))
            return
        }
        NSWorkspace.shared.open(urls, withApplicationAt: app.url, configuration: NSWorkspace.OpenConfiguration())
    }
}
