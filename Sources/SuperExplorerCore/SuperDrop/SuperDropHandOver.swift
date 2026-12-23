import Darwin
import Foundation

// NB3b — receive files while Super Explorer is closed. Two processes share one identity and one network name: the app, and the login helper
// that stays in the menu bar. Only one of them announces this computer at a time, and the one that does not must be out of the way within
// about a second. They agree through three lock files in `<user data>/superdrop/`, taken with `flock`: **the kernel drops a lock when its
// process dies, however it dies**, so a crashed app or helper never leaves the other waiting for a flag nobody will clear.
//
//   app.lock        held by the app for as long as it runs. The helper tries it about twice a second: if it gets it (and lets go at once)
//                   no app is running and the helper is the one that answers; if it does not, the app is.
//   announcing.lock held by whoever announces this computer on the network (the app, or the helper while it is the one). The one that
//                   wants to start waits for it; the one that is going quiet stops its transport FIRST (the shared-folder record of a test
//                   is named by the ID, so two writers would clobber each other) and releases it AFTER.
//   helper.lock     held by the helper for its whole life: a second helper (the login item started again, a test's) leaves at once.

/// One lock file. `tryLock()` never waits.
public final class SuperDropLockFile: @unchecked Sendable {
    public let url: URL
    private var descriptor: Int32 = -1

    public init(url: URL) { self.url = url }

    deinit { unlock() }

    /// Take the lock without waiting. `true` = held now (also when this object already holds it).
    @discardableResult
    public func tryLock() -> Bool {
        if descriptor >= 0 { return true }
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        descriptor = fd
        return true
    }

    /// Take the lock, trying every 10 ms for up to `seconds` (the helper looks at `app.lock` for an instant; the app must not fail on that).
    @discardableResult
    public func lock(waitingUpTo seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            if tryLock() { return true }
            if Date() >= deadline { return false }
            usleep(10_000)
        }
    }

    public var isHeld: Bool { descriptor >= 0 }

    public func unlock() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    /// Is somebody else holding it right now? (Takes it and lets it go at once when nobody does — never changes who holds it otherwise.)
    public func isHeldByAnother() -> Bool {
        if descriptor >= 0 { return false }
        let probe = SuperDropLockFile(url: url)
        if probe.tryLock() {
            probe.unlock()
            return false
        }
        return true
    }
}

/// The three lock files of one user-data folder.
public struct SuperDropLocks: Sendable {
    public let folder: URL
    public init(userData: URL) { folder = userData.appendingPathComponent("superdrop", isDirectory: true) }

    public func app() -> SuperDropLockFile { SuperDropLockFile(url: folder.appendingPathComponent("app.lock")) }
    public func announcing() -> SuperDropLockFile { SuperDropLockFile(url: folder.appendingPathComponent("announcing.lock")) }
    public func helper() -> SuperDropLockFile { SuperDropLockFile(url: folder.appendingPathComponent("helper.lock")) }
}

/// Settings namespace `superdrop-background`: the one switch. The app writes it (on and off); **the helper only ever writes `false`**
/// ("Turn Off" in its menu), so the person's wish is never turned on by a background process. A file of its own, written atomically
/// (`SettingsStore.set`), so the helper reading it never sees half of it.
public struct SuperDropBackgroundSettings: Codable, Equatable, Sendable {
    public static let namespace = "superdrop-background"

    /// "Receive when closed": the login helper is registered and keeps this computer reachable while the app is not running.
    public var receiveWhenClosed = false

    public init(receiveWhenClosed: Bool = false) { self.receiveWhenClosed = receiveWhenClosed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        receiveWhenClosed = (try? c.decodeIfPresent(Bool.self, forKey: .receiveWhenClosed)) ?? false
    }

    public static func read(_ store: SettingsStore) -> SuperDropBackgroundSettings {
        store.get(namespace, as: SuperDropBackgroundSettings.self, fallback: SuperDropBackgroundSettings())
    }
}

/// What the helper does at each look (about twice a second). Pure, so the hand-over is unit-tested without a process.
public enum SuperDropHandOverRules {
    /// How often the helper looks at the app's lock and the switch.
    public static let pollSeconds = 0.5
    /// How long the app waits for the helper to leave the network before it announces anyway (the helper's own look is at most `pollSeconds`
    /// away, and a post from the app tells it at once).
    public static let appWaitSeconds = 3.0
    /// The helper's own check that it still is the bundle on disk (after an update swapped it).
    public static let bundleCheckSeconds = 5.0

    public enum Role: String, Sendable, Equatable {
        /// Announces and takes new questions.
        case active
        /// The app is running: the helper stays out of the way (finishing what it was already doing).
        case idle
        /// The switch is off (or the bundle was replaced): leave.
        case quit
    }

    /// - Parameters:
    ///   - switchOn: `SuperDropBackgroundSettings.receiveWhenClosed`
    ///   - appRunning: the app's lock is held by another process
    ///   - bundleIsCurrent: the helper's bundle at its path is still the one that is running (an update swaps it)
    public static func role(switchOn: Bool, appRunning: Bool, bundleIsCurrent: Bool = true) -> Role {
        guard switchOn, bundleIsCurrent else { return .quit }
        return appRunning ? .idle : .active
    }

    /// The app, at launch: may it start announcing, or must it wait for the helper to go quiet first?
    public static func appMustWait(helperAnnouncing: Bool, waited: Double) -> Bool { helperAnnouncing && waited < appWaitSeconds }
}

/// The same-user notification the app posts so the helper reacts at once instead of at its next look. A hint only: the helper always
/// decides from the locks and the setting file, never from what a notification says.
public enum SuperDropHandOverSignal {
    public static let appChanged = Notification.Name("app.superexplorer.superdrop.app-changed")
    public static let settingChanged = Notification.Name("app.superexplorer.superdrop.setting-changed")
    /// The helper's "Super Drop Settings…": the app shows its Settings on the Super Drop pane (the marker file `<user data>/superdrop/open-settings`).
    public static let openSettings = Notification.Name("app.superexplorer.superdrop.open-settings")
    /// NB7: the trusted / blocked lists changed (the helper reads them fresh at every look anyway; a hint only).
    public static let trustChanged = Notification.Name("app.superexplorer.superdrop.trust-changed")
}

/// Where the helper lives in the app bundle, and who it is.
public enum SuperDropHelperBundle {
    public static let identifier = "app.superexplorer.SuperExplorer.superdrop-helper"
    public static let bundleName = "Super Drop.app"
    public static let executableName = "SuperDropHelper"

    /// `<app>/Contents/Library/LoginItems/Super Drop.app`
    public static func helperURL(inApp app: URL) -> URL {
        app.appendingPathComponent("Contents/Library/LoginItems/\(bundleName)", isDirectory: true)
    }

    /// The helper's executable (what the Keychain item's access list names).
    public static func executableURL(inApp app: URL) -> URL {
        helperURL(inApp: app).appendingPathComponent("Contents/MacOS/\(executableName)")
    }

    /// The app a helper bundle is in (`…/Super Explorer.app/Contents/Library/LoginItems/Super Drop.app`), `nil` when it is not inside one.
    public static func appURL(containing helper: URL) -> URL? {
        let app = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", helper.deletingLastPathComponent().lastPathComponent == "LoginItems" else { return nil }
        return app
    }

    /// Is the running helper still the bundle that is on disk at its path? An update swaps the whole app: the helper of the old bundle must
    /// not linger (it would answer for a version that is gone). `nil` for the disk's version = the bundle is gone.
    public static func isCurrent(running: String, onDisk: String?) -> Bool { onDisk == running }
}
