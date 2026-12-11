import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

/// An app the launcher can open a folder in, as the system knows it right now.
struct LauncherApp: Equatable {
    let url: URL
    /// What Finder calls it ("Visual Studio Code").
    let name: String
    let bundleID: String?
}

/// Finds the apps of launcher items — by the path that was saved, else by bundle identifier (an app that was moved or updated in
/// place is still found) — and draws them with their real icons. Nothing here names a path: the default apps are looked up by
/// bundle identifier through Launch Services.
final class LauncherApps {
    static let shared = LauncherApps()

    private var byPath: [String: LauncherApp] = [:]
    /// Apps that were looked for and not found (`path|bundleID`): the bar, the ⌥N menu lines and their validation ask on every
    /// selection change and key press, and a Launch Services query each time would be main-thread work for nothing. Forgotten when
    /// the app comes forward (`forgetMissing`), which is when a newly installed app can have appeared.
    private var missing = Set<String>()

    /// The app an item stands for, or nil when it is not installed any more (the bar leaves it out; the sheet says so).
    func app(for item: LauncherItem) -> LauncherApp? {
        guard case .app(let path, let bundleID) = item.kind else { return nil }
        return app(path: path, bundleID: bundleID)
    }

    func app(path: String, bundleID: String?) -> LauncherApp? {
        if let cached = byPath[path], FileManager.default.fileExists(atPath: path) { return cached }
        let key = path + "|" + (bundleID ?? "")
        if missing.contains(key) { return nil }
        if let app = read(URL(fileURLWithPath: path, isDirectory: true)) { return app }
        // gone from where it was: the system may know where it went
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID), let app = read(url) { return app }
        missing.insert(key)
        return nil
    }

    /// Look for missing apps again next time (the app came forward: something may have been installed meanwhile).
    func forgetMissing() { missing.removeAll() }

    /// An app at `url` (a bundle somebody picked).
    func app(at url: URL) -> LauncherApp? {
        guard let app = read(url) else { return nil }
        missing = missing.filter { !$0.hasPrefix(app.url.path + "|") }
        return app
    }

    private func read(_ url: URL) -> LauncherApp? {
        let path = url.path
        guard path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path) else {
            byPath[path] = nil
            return nil
        }
        if let cached = byPath[path] { return cached }
        let bundleID = Bundle(url: url)?.bundleIdentifier
        var name = FileManager.default.displayName(atPath: path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        let app = LauncherApp(url: url, name: name, bundleID: bundleID)
        byPath[path] = app
        return app
    }

    /// Where a known app (by bundle identifier) is installed, as Launch Services says.
    func installedPath(for candidate: LauncherAppCandidate) -> (path: String, bundleID: String)? {
        for id in candidate.bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), let app = read(url) {
                return (app.url.path, id)
            }
        }
        return nil
    }

    /// The app's real icon, at `size` points.
    func icon(for app: LauncherApp, size: CGFloat) -> NSImage {
        AppServices.shared.icons.pathIcon(app.url.path, size: size)
    }

    /// A new item for a picked app: where it fits comes from what it is (Xcode where there is a project…).
    func item(for app: LauncherApp) -> LauncherItem {
        .app(path: app.url.path, bundleID: app.bundleID, showWhen: LauncherDefaults.suggestedFit(forBundleID: app.bundleID))
    }
}

/// "Choose an app": the system's open panel, showing applications only. Under `SE_E2E=1` a test answers through a file instead
/// (the panel runs in another process, so the driver cannot press it): `<SE_USER_DATA>/e2e-launcher-pick.json` = `{"path": "…"}`
/// is read once and removed; without it the call reports "cancelled".
enum LauncherAppPicker {
    @MainActor
    static func pick(from window: NSWindow?, completion: @escaping @MainActor (URL?) -> Void) {
        let env = AppServices.shared.environment
        if env.isE2E {
            let file = env.userData.appendingPathComponent("e2e-launcher-pick.json")
            var chosen: URL?
            if let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                let path = json["path"]
            {
                chosen = URL(fileURLWithPath: path, isDirectory: true)
            }
            try? FileManager.default.removeItem(at: file)
            completion(chosen)
            return
        }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose an App")
        panel.message = String(localized: "Choose an app to add to the Open here bar.")
        panel.prompt = String(localized: "Add")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            completion(response == .OK ? panel.url : nil)
        }
        if let window {
            panel.beginSheetModal(for: window) { response in MainActor.assumeIsolated { finish(response) } }
        } else {
            finish(panel.runModal())
        }
    }
}
