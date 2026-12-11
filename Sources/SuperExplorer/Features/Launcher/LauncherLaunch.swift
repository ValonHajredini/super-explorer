import AppKit
import SuperExplorerCore

/// Opening a folder in an app, or running a command in it. Nothing here builds a shell line out of a path:
/// - an app gets the folder as a document (`NSWorkspace.open([folder], withApplicationAt:)`), exactly like dropping it on the app;
/// - a command is a one-line script of the user's own text, started in Terminal with the folder handed over as DATA in a sidecar
///   file (`LauncherCommand`), so a folder called `$(rm -rf ~)` or `it's "mine"` is just a name.
///
/// Under `SE_E2E=1` nothing is started: the request is recorded in `LauncherStore.launches` and a test reads it from the driver.
enum LauncherLaunch {
    /// Open `folder` with `item`. Returns false (and tells the user) when it could not be done.
    @MainActor @discardableResult
    static func run(_ item: LauncherItem, folder: URL, in window: NSWindow?) -> Bool {
        switch item.kind {
        case .app:
            guard let app = LauncherApps.shared.app(for: item) else {
                fail(
                    String(localized: "That app is not installed any more."),
                    detail: String(localized: "Choose the apps for this folder to remove it or pick another one."), in: window)
                return false
            }
            return open(folder, with: app, in: window)
        case .command(_, let command):
            return runCommand(command, label: item.commandTitle ?? "", folder: folder, in: window)
        }
    }

    // MARK: apps

    @MainActor
    private static func open(_ folder: URL, with app: LauncherApp, in window: NSWindow?) -> Bool {
        if AppServices.shared.environment.isE2E {
            LauncherStore.shared.recordLaunch(.init(folder: folder.path, target: .app(path: app.url.path)))
            return true
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([folder], withApplicationAt: app.url, configuration: configuration) { _, error in
            guard let error else { return }
            Task { @MainActor in
                fail(String(localized: "Could not open “\(folder.lastPathComponent)” in \(app.name)."), detail: error.localizedDescription, in: window)
            }
        }
        return true
    }

    // MARK: commands

    @MainActor
    private static func runCommand(_ command: String, label: String, folder: URL, in window: NSWindow?) -> Bool {
        if let problem = LauncherCommand.problem(with: command) {
            fail(String(localized: "That command cannot run."), detail: problem.message, in: window)
            return false
        }
        let script = LauncherCommand.script(for: command)
        if AppServices.shared.environment.isE2E {
            LauncherStore.shared.recordLaunch(.init(folder: folder.path, target: .command(command: command, script: script)))
            return true
        }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: LauncherDefaults.terminalID) else {
            fail(String(localized: "Terminal was not found."), detail: String(localized: "Commands run in Terminal."), in: window)
            return false
        }
        do {
            let file = try write(script: script, name: LauncherCommand.scriptName(label: label), folder: folder)
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                Task { @MainActor in fail(String(localized: "Could not start the command."), detail: error.localizedDescription, in: window) }
            }
            return true
        } catch {
            fail(String(localized: "Could not start the command."), detail: error.localizedDescription, in: window)
            return false
        }
    }

    /// `<tmp>/se-launcher-<uid>/<uuid>/<name>.command` (0700, in a 0700 folder of its own) and its `.folder` sidecar (0600).
    private static func write(script: String, name: String, folder: URL) throws -> URL {
        let fm = FileManager.default
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent(name)
        try Data(script.utf8).write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let sidecar = URL(fileURLWithPath: file.path + ".folder")
        try LauncherCommand.folderData(for: folder.path).write(to: sidecar, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sidecar.path)
        return file
    }

    private static var root: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-launcher-\(getuid())", isDirectory: true)
    }

    /// Scripts remove themselves when they start; one that never started (Terminal was closed first) is swept a day later.
    static func sweepLeftovers() {
        let root = self.root
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let runs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            let cutoff = Date().addingTimeInterval(-24 * 3600)
            for run in runs {
                let modified = (try? run.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if modified < cutoff { try? fm.removeItem(at: run) }
            }
        }
    }

    // MARK: failure

    @MainActor
    private static func fail(_ message: String, detail: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "OK"))
        if let window, AppServices.shared.environment.isE2E == false {
            alert.beginSheetModal(for: window)
        } else {
            NSLog("launcher: \(message) \(detail)")
        }
    }
}
