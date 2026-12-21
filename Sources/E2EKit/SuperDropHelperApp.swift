import Darwin
import Foundation

/// NB3b — the login helper of Super Drop ("Super Drop.app" inside the app bundle) under test: spawned from the built bundle with `SE_E2E=1`,
/// a fresh socket and the **same user data, home and shared "network" folder as the app it belongs to**, driven through the helper's own
/// small test seam (JSON lines over a Unix socket, like the app's driver). It takes a machine-wide e2e slot like an app, and it is ended
/// by its own PID only.
///
///     let helper = try await SuperDropHelperApp.launch(userData: ud, home: home, networkDir: net, name: "Studio Mac", hardwareID: "hw-1")
///     try await helper.waitUntil("it announces") { $0["announcing"].bool == true }
public actor SuperDropHelperApp {
    public nonisolated let pid: Int32
    public nonisolated let socketPath: String
    private let process: Process
    private let client: SocketClient
    private let slot: SlotLock
    private let logPath: String
    private let createdPaths: [URL]
    private var quitDone = false

    /// The helper inside a built app (`SE_APP_PATH`, else `dist/Super Explorer.app`).
    public static func helperBinary(appBundle: String? = nil) -> String {
        let app = appBundle ?? ProcessInfo.processInfo.environment["SE_APP_PATH"] ?? Paths.repoRoot.appendingPathComponent("dist/Super Explorer.app").path
        return app + "/Contents/Library/LoginItems/Super Drop.app/Contents/MacOS/SuperDropHelper"
    }

    public static func launch(
        userData: String, home: String, networkDir: String? = nil, name: String? = nil, hardwareID: String? = nil,
        env: [String: String] = [:], appBundle: String? = nil, waitForSeam: Bool = true
    ) async throws -> SuperDropHelperApp {
        let binary = helperBinary(appBundle: appBundle)
        guard FileManager.default.isExecutableFile(atPath: binary) else { throw E2EError.appNotBuilt(binary) }
        let infoPlist = URL(fileURLWithPath: binary).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoPlist),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            info["SEDistributionBuild"] as? Bool == true
        {
            throw E2EError.launchFailed("\(binary) is a distribution build: it ignores SE_E2E; test a `make app` bundle")
        }
        Cleanup.sweepOnce()
        let slot = try await SlotLock.acquire()
        var created: [URL] = []
        do {
            let runID = String(UUID().uuidString.lowercased().prefix(8))
            let runDirectory = "/private/tmp/se-e2e-run-\(runID)"
            guard mkdir(runDirectory, 0o700) == 0 else { throw E2EError.launchFailed("cannot create \(runDirectory): \(String(cString: strerror(errno)))") }
            created.append(URL(fileURLWithPath: runDirectory, isDirectory: true))
            let socketPath = runDirectory + "/driver.sock"
            let logPath = runDirectory + "/helper.log"

            var environment = ProcessInfo.processInfo.environment
            for key in environment.keys where key.hasPrefix("SE_") { environment[key] = nil }
            environment["SE_E2E"] = "1"
            environment["SE_E2E_SOCKET"] = socketPath
            environment["SE_HOME"] = home
            environment["SE_USER_DATA"] = userData
            environment["SE_E2E_PARENT_PID"] = String(getpid())
            if let networkDir { environment["SE_SUPERDROP_NETWORK_DIR"] = networkDir }
            if let name { environment["SE_SUPERDROP_NAME"] = name }
            if let hardwareID { environment["SE_SUPERDROP_HARDWARE_ID"] = hardwareID }
            for (k, v) in env { environment[k] = v }

            FileManager.default.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o600])
            let log = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.environment = environment
            process.standardOutput = log
            process.standardError = log
            try process.run()
            let helper = SuperDropHelperApp(
                process: process, pid: process.processIdentifier, client: SocketClient(), slot: slot, socketPath: socketPath, logPath: logPath,
                createdPaths: created)
            if waitForSeam {
                do { try await helper.waitForSeam() } catch {
                    let tail = helper.logTail()
                    await helper.quit()
                    throw E2EError.launchFailed("\(error)\n--- helper log ---\n\(tail)")
                }
            }
            return helper
        } catch {
            slot.release()
            for url in created { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    private init(process: Process, pid: Int32, client: SocketClient, slot: SlotLock, socketPath: String, logPath: String, createdPaths: [URL]) {
        self.process = process
        self.pid = pid
        self.client = client
        self.slot = slot
        self.socketPath = socketPath
        self.logPath = logPath
        self.createdPaths = createdPaths
    }

    private func waitForSeam() async throws {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if !process.isRunning { throw E2EError.launchFailed("the helper exited with status \(process.terminationStatus)") }
            if FileManager.default.fileExists(atPath: socketPath) {
                do {
                    try client.connect(path: socketPath)
                    _ = try await client.request("ping")
                    return
                } catch {}
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw E2EError.timeout("the helper's test seam (30 s)")
    }

    public nonisolated func logTail(lines: Int = 40) -> String {
        guard let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    public var isRunning: Bool { process.isRunning }

    @discardableResult
    public func waitForExit(seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        return !process.isRunning
    }

    // MARK: reading and answering

    public func state() async throws -> JSONValue { try await client.request("state") }

    /// Ask the helper to look at its switch, the app's lock and its bundle now (it also does every half second by itself).
    public func look() async throws -> JSONValue { try await client.request("look") }

    /// Poll `state` until `condition` holds. The failure message carries the last state.
    @discardableResult
    public func waitUntil(
        timeout: Double = 15, _ what: String, _ condition: @Sendable (JSONValue) -> Bool
    ) async throws -> JSONValue {
        let deadline = Date().addingTimeInterval(timeout)
        var last = JSONValue.null
        while Date() < deadline {
            if !process.isRunning { throw E2EError.appDied("the helper ended while waiting for \(what)\n\(logTail())") }
            if let now = try? await state() {
                last = now
                if condition(now) { return now }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw E2EError.timeout("\(what) (\(timeout) s) — last helper state: \(last)")
    }

    /// Answer a question (`accept` | `decline`) — what a click in the menu or a notification does. `true` = it counted.
    public func answer(transferID: String, _ answer: String) async throws -> JSONValue {
        try await client.request("answer", ["transferID": transferID, "answer": answer])
    }

    /// Press an action of a notification the helper's stand-in center holds (`accept` | `decline` | `show` | `tap`).
    public func pressNotification(id: String, _ action: String) async throws {
        _ = try await client.request("notification", ["id": id, "action": action])
    }

    /// A click on a line of the status item's menu (`helper.accept:<transferID>`, `helper.decline:<id>`, `helper.open-app`, `helper.open-settings`, `helper.turn-off`).
    public func pressMenu(_ identifier: String) async throws -> JSONValue {
        try await client.request("menu", ["identifier": identifier])
    }

    /// NB15: the Mac goes to sleep (`true`) or wakes (`false`): a test cannot close a lid. Nothing is sent or heard while the helper believes the Mac sleeps.
    @discardableResult
    public func sleep(_ asleep: Bool) async throws -> JSONValue { try await client.request("sleep", ["asleep": asleep]) }

    /// Pretend the bundle on disk was replaced by another version (what an update does): the helper leaves at its next look.
    public func pretendUpdated() async throws { _ = try await client.request("bundle.pretend-updated") }

    /// Ask the helper to quit and wait for its process (killing its own PID after 5 s); frees the slot.
    public func quit() async {
        guard !quitDone else { return }
        quitDone = true
        if process.isRunning { _ = try? await client.request("quit") }
        client.close()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning {
            kill(pid, SIGKILL)  // only the PID this launch recorded — never a pattern
            let reaped = Date().addingTimeInterval(10)
            while process.isRunning, Date() < reaped { try? await Task.sleep(for: .milliseconds(50)) }
        }
        slot.release()
        try? FileManager.default.removeItem(atPath: socketPath)
        try? FileManager.default.removeItem(atPath: logPath)
        for url in createdPaths { try? FileManager.default.removeItem(at: url) }
    }
}
