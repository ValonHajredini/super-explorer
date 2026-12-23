import Foundation
import Testing

@testable import SuperExplorerCore

/// NB3b — the hand-over between the app and the login helper: the locks (flock; the kernel drops them with the process), the helper's role
/// at each look, the switch's own settings file, the fake login item and where the helper lives in the bundle.
@Suite("NB3b · Super Drop hand-over")
struct SuperDropHandOverTests {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-nb3b-core-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: locks

    @Test("A lock is held by one object at a time; another one sees it held, and gets it the moment it is let go")
    func lockExcludes() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let locks = SuperDropLocks(userData: ud)
        let first = locks.app()
        let second = locks.app()
        #expect(first.tryLock())
        #expect(first.tryLock(), "holding it already is still holding it")
        #expect(!second.tryLock())
        #expect(second.isHeldByAnother())
        #expect(!first.isHeldByAnother(), "the holder does not see itself as another")
        first.unlock()
        #expect(!first.isHeld)
        #expect(!second.isHeldByAnother(), "looking never keeps the lock")
        #expect(second.tryLock())
        second.unlock()
    }

    @Test("The three locks are three files in a private folder; a lock does not hold another's")
    func locksAreIndependent() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let locks = SuperDropLocks(userData: ud)
        let app = locks.app(), announcing = locks.announcing(), helper = locks.helper()
        #expect(app.tryLock() && announcing.tryLock() && helper.tryLock())
        #expect(Set([app.url, announcing.url, helper.url].map(\.lastPathComponent)) == ["app.lock", "announcing.lock", "helper.lock"])
        let mode = try FileManager.default.attributesOfItem(atPath: locks.folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        app.unlock()
        #expect(locks.app().tryLock())
        #expect(announcing.isHeld, "letting go of one leaves the others")
    }

    @Test("lock(waitingUpTo:) gets the lock when the holder lets go in time, and gives up when it does not")
    func lockWaits() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let locks = SuperDropLocks(userData: ud)
        let holder = locks.announcing()
        #expect(holder.tryLock())
        let waiter = locks.announcing()
        let start = Date()
        #expect(!waiter.lock(waitingUpTo: 0.2))
        #expect(Date().timeIntervalSince(start) >= 0.19)
        // The holder lets go from a thread of its own, never from the cooperative pool: `lock(waitingUpTo:)` blocks this
        // test's pool thread, and with Swift Testing's parallel suites filling the pool a detached task could be scheduled
        // after the 2 s (it failed ~1 run in 8 of the whole unit suite; CLAUDE.md, FLK: no second thread on a clock).
        let released = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.15)
            holder.unlock()
            released.signal()
        }
        #expect(waiter.lock(waitingUpTo: 2))
        released.wait()
    }

    @Test("A lock dies with the process that held it: a child that exits without unlocking leaves it free")
    func lockDiesWithTheProcess() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let locks = SuperDropLocks(userData: ud)
        try FileManager.default.createDirectory(at: locks.folder, withIntermediateDirectories: true)
        let path = locks.app().url.path
        // a child that takes the lock (python's flock) and then ends without letting go
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-c", "import fcntl,os,sys;f=open(sys.argv[1],'a');fcntl.flock(f,fcntl.LOCK_EX);print('held',flush=True);os._exit(0)", path]
        let out = Pipe()
        child.standardOutput = out
        try child.run()
        _ = out.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        #expect(locks.app().tryLock(), "the kernel dropped it with the process")
    }

    // MARK: roles

    @Test("The helper's role: switch off or a replaced bundle = quit; app running = idle; otherwise active")
    func roles() {
        typealias R = SuperDropHandOverRules
        #expect(R.role(switchOn: false, appRunning: false) == .quit)
        #expect(R.role(switchOn: false, appRunning: true) == .quit)
        #expect(R.role(switchOn: true, appRunning: false, bundleIsCurrent: false) == .quit)
        #expect(R.role(switchOn: true, appRunning: true) == .idle)
        #expect(R.role(switchOn: true, appRunning: false) == .active)
    }

    @Test("The app waits for a helper that announces, for at most 3 seconds")
    func appWaits() {
        typealias R = SuperDropHandOverRules
        #expect(R.appMustWait(helperAnnouncing: true, waited: 0))
        #expect(R.appMustWait(helperAnnouncing: true, waited: 2.9))
        #expect(!R.appMustWait(helperAnnouncing: true, waited: 3.0))
        #expect(!R.appMustWait(helperAnnouncing: false, waited: 0))
        #expect(R.pollSeconds <= 0.5 && R.appWaitSeconds >= 2 * R.pollSeconds, "the helper looks at least twice within the app's wait")
    }

    // MARK: the switch

    @Test("The switch is its own settings file, off by default and for a damaged file")
    func switchFile() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let store = SettingsStore(userData: ud)
        #expect(SuperDropBackgroundSettings.read(store).receiveWhenClosed == false)
        try store.set(SuperDropBackgroundSettings.namespace, SuperDropBackgroundSettings(receiveWhenClosed: true))
        #expect(SuperDropBackgroundSettings.read(SettingsStore(userData: ud)).receiveWhenClosed == true)
        #expect(FileManager.default.fileExists(atPath: ud.appendingPathComponent("settings/superdrop-background.json").path))
        try Data("{ not json".utf8).write(to: ud.appendingPathComponent("settings/superdrop-background.json"))
        #expect(SuperDropBackgroundSettings.read(SettingsStore(userData: ud)).receiveWhenClosed == false, "a damaged file never turns it on")
        try Data("{\"receiveWhenClosed\": \"yes\"}".utf8).write(to: ud.appendingPathComponent("settings/superdrop-background.json"))
        #expect(SuperDropBackgroundSettings.read(SettingsStore(userData: ud)).receiveWhenClosed == false)
    }

    // MARK: the helper in the bundle

    @Test("Where the helper lives and which app a helper belongs to")
    func bundlePaths() {
        let app = URL(fileURLWithPath: "/Applications/Super Explorer.app")
        let helper = SuperDropHelperBundle.helperURL(inApp: app)
        #expect(helper.path == "/Applications/Super Explorer.app/Contents/Library/LoginItems/Super Drop.app")
        #expect(SuperDropHelperBundle.executableURL(inApp: app).path == helper.path + "/Contents/MacOS/SuperDropHelper")
        #expect(SuperDropHelperBundle.appURL(containing: helper)?.path == app.path)
        #expect(SuperDropHelperBundle.appURL(containing: URL(fileURLWithPath: "/tmp/Super Drop.app")) == nil)
        #expect(SuperDropHelperBundle.appURL(containing: URL(fileURLWithPath: "/a/b/c/LoginItems/Super Drop.app")) == nil, "not inside an .app")
    }

    @Test("A running helper is current only while the bundle on disk is the same version; a missing bundle is not current")
    func currentBundle() {
        #expect(SuperDropHelperBundle.isCurrent(running: "0.9.18", onDisk: "0.9.18"))
        #expect(!SuperDropHelperBundle.isCurrent(running: "0.9.18", onDisk: "0.9.19"))
        #expect(!SuperDropHelperBundle.isCurrent(running: "0.9.18", onDisk: nil))
    }

    // MARK: the fake login item

    @Test("The recording login item: register, unregister, a next answer of needsApproval, a refusal once, and Login Items opened")
    func fakeLoginItem() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let item = SuperDropFileLoginItem(userData: ud)
        #expect(item.status == .off && item.kind == "file")
        try item.register()
        #expect(item.status == .on && item.record.registers == 1)
        try item.unregister()
        #expect(item.status == .off && item.record.unregisters == 1)
        try Data("{\"status\":\"off\",\"nextRegister\":\"needsApproval\"}".utf8).write(to: ud.appendingPathComponent("superdrop/e2e-login-item.json"))
        try item.register()
        #expect(item.status == .needsApproval)
        item.openSystemSettings()
        #expect(item.record.settingsOpened == 1)
        try Data("{\"status\":\"off\",\"failNext\":true}".utf8).write(to: ud.appendingPathComponent("superdrop/e2e-login-item.json"))
        #expect(throws: (any Error).self) { try item.register() }
        #expect(item.status == .off)
        try item.register()
        #expect(item.status == .on, "a refusal happens once")
    }
}
