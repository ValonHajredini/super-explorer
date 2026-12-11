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

    /// `<user temp>/se-launcher-<uid>/<uuid>/<name>.command` (0700) and its `.folder` sidecar (0600), in a 0700 folder of their own
    /// inside a 0700 root that must be ours. Terminal runs whatever file sits at that path, so nobody else may be able to put one there
    /// or swap it before Terminal reads it:
    /// - the root lives in the per-user temp folder (`confstr(_CS_DARWIN_USER_TEMP_DIR)`, `/var/folders/…/T/`, 0700 — never `$TMPDIR`,
    ///   which may point at the shared `/tmp`), and is used only when `lstat` says it is a real directory of ours that only we can enter;
    /// - the run folder is made with `mkdir` (fails if anything is there), each file with `O_CREAT | O_EXCL | O_NOFOLLOW` and its final
    ///   mode from the first byte (`fchmod` on the open descriptor, whatever the umask) — no rename, no chmod by path afterwards.
    /// Leftovers (Terminal never started it, the app quit in between) are swept a day later; they hold only the folder path and the
    /// user's own command.
    private static func write(script: String, name: String, folder: URL) throws -> URL {
        let root = try ensurePrivateRoot()
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard mkdir(dir.path, 0o700) == 0 else { throw posixError("mkdir", dir.path) }
        let file = dir.appendingPathComponent(name)
        try create(file.path, contents: Data(script.utf8), mode: 0o700)
        try create(file.path + ".folder", contents: LauncherCommand.folderData(for: folder.path), mode: 0o600)
        return file
    }

    /// The root folder, made 0700 if it is not there, refused if it is anything but a directory of ours closed to everyone else.
    private static func ensurePrivateRoot() throws -> URL {
        let root = self.root
        if mkdir(root.path, 0o700) != 0, errno != EEXIST { throw posixError("mkdir", root.path) }
        var info = stat()
        guard lstat(root.path, &info) == 0 else { throw posixError("lstat", root.path) }
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(), (info.st_mode & 0o077) == 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain, code: Int(EPERM),
                userInfo: [NSLocalizedDescriptionKey: String(localized: "The folder for launcher scripts is not private: \(root.path)")])
        }
        return root
    }

    /// A new file with exactly `contents` and `mode`; fails if anything (a file, a link) already has the name.
    private static func create(_ path: String, contents: Data, mode: mode_t) throws {
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw posixError("open", path) }
        defer { Darwin.close(fd) }
        guard fchmod(fd, mode) == 0 else { throw posixError("fchmod", path) }
        try contents.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw posixError("write", path)
                }
                offset += written
            }
        }
    }

    private static func posixError(_ call: String, _ path: String) -> NSError {
        let code = errno
        return NSError(
            domain: NSPOSIXErrorDomain, code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: "\(call) \(path): \(String(cString: strerror(code)))"])
    }

    /// `<per-user temp folder>/se-launcher-<uid>`. The per-user temp folder comes from the system, not from `$TMPDIR`.
    private static var root: URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let base =
            length > 0 && length <= buffer.count
            ? String(decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self) : NSTemporaryDirectory()
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("se-launcher-\(getuid())", isDirectory: true)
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
