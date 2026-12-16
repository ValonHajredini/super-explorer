import Foundation

/// The swap, done at quit and never before (X19): the running app goes to the Trash, the staged copy is renamed to its place (the same
/// folder, so the rename is atomic) — if that fails the old one is moved back — and the new version is opened once this process is gone.
public enum UpdateSwap {
    public enum Relaunch: Sendable {
        case none
        /// Open the app once the process `pid` has ended.
        case after(pid: Int32)
    }

    public enum Result: Equatable, Sendable {
        case replaced
        /// Nothing is staged any more (the copy vanished): the old app stays.
        case nothingToDo
        case failed(String)
    }

    /// `testRecord`: a test run never launches anything — it writes `{"path", "pid"}` there instead (a relaunched app without `SE_E2E` would
    /// run on the developer's real folders and defaults).
    @discardableResult
    public static func perform(staged: URL, running bundle: URL, trasher: Trasher, relaunch: Relaunch, testRecord: URL?) -> Result {
        let fm = FileManager.default
        guard fm.fileExists(atPath: staged.path) else { return .nothingToDo }
        let trashed: URL?
        do { trashed = try trasher.trash(bundle) } catch {
            // the old app could not be moved away: nothing is replaced, and the hidden copy goes (it would be a leftover otherwise)
            try? fm.removeItem(at: staged)
            return .failed(error.localizedDescription)
        }
        do {
            try fm.moveItem(at: staged, to: bundle)
        } catch {
            // put the old one back
            if let trashed, (try? fm.moveItem(at: trashed, to: bundle)) != nil {
                try? fm.removeItem(at: staged)
            }
            // the Trash did not say where the old app went, or it cannot be moved back: the hidden new copy is then the only app left, so
            // it is NOT removed (the next launch of a run that is over would remove it, but a user can still find it by hand)
            return .failed(error.localizedDescription)
        }
        if case .after(let pid) = relaunch {
            if let testRecord {
                try? UpdateRelaunch.record(path: bundle.path, pid: pid).write(to: testRecord, options: .atomic)
            } else {
                launchAfterExit(of: pid, opening: bundle)
            }
        }
        return .replaced
    }

    /// `/bin/sh` waits for this process to end, then `open`s the app BY ITS PATH (never by bundle identifier: that could hand the launch to
    /// another copy). The path and the pid are positional arguments of a constant script (Core `UpdateRelaunch`).
    private static func launchAfterExit(of pid: Int32, opening app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = UpdateRelaunch.shellArguments(pid: pid, path: app.path)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
