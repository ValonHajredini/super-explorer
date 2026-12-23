import Darwin
import Foundation

/// A running Super Explorer under test: spawns `dist/Super Explorer.app/Contents/MacOS/SuperExplorer` as a child process
/// with `SE_E2E=1` and a fresh socket, and drives it through the in-process test driver (JSON lines over a Unix socket).
/// The app never becomes the active app, never takes focus and needs no macOS permission.
///
///     try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
///         try await app.doubleClick(identifier: "entry:\(fx.path("Alpha"))")
///         try await app.waitUntil { $0.pane.folderName == "Alpha" }
///     }
public actor SuperExplorerApp {
    // MARK: launching

    /// Launch the app and run `body`; the app is always quit afterwards (its own PID is killed if it will not go).
    public static func withApp<T: Sendable>(
        startPath: String, home: String? = nil, userData: String? = nil, appearance: Appearance = .light,
        env: [String: String] = [:], appBundle: String? = nil, _ body: (SuperExplorerApp) async throws -> T
    ) async throws -> T {
        let app = try await launch(startPath: startPath, home: home, userData: userData, appearance: appearance, env: env, appBundle: appBundle)
        do {
            let result = try await body(app)
            await app.quit()
            return result
        } catch {
            // an app that died under the test explains more than "the connection closed": say so, with its last words. A crashing
            // app closes the connection while the system is still writing its crash report, so give it a moment to be gone.
            if case SocketClient.ClientError.closed = error { await app.waitForExit(seconds: 5) }
            let crash = await app.crashReport()
            await app.quit()
            if let crash { throw E2EError.appDied("\(error)\n\(crash)") }
            throw error
        }
    }

    /// Spawn the app. `home` is what Favorites treat as home — it defaults to a fresh fixture (Desktop, Documents,
    /// Downloads), so a test never shows the developer's real folders. `userData` defaults to a fresh temp folder.
    public static func launch(
        startPath: String, home: String? = nil, userData: String? = nil, appearance: Appearance = .light,
        env: [String: String] = [:], appBundle: String? = nil
    ) async throws -> SuperExplorerApp {
        // `appBundle`: launch THIS copy of the app (X19 updates a copy it was started from, in a fixture folder) instead of `dist/`
        let binary = appBundle.map { $0 + "/Contents/MacOS/SuperExplorer" } ?? Paths.appBinary
        guard FileManager.default.isExecutableFile(atPath: binary) else { throw E2EError.appNotBuilt(binary) }
        // A distribution bundle (`make release` / `make dmg`, R2) drops every SE_* variable: it would run as the user's own app, on the
        // real folders and the real defaults domain, and no driver would ever answer. Refuse it before anything starts.
        let infoPlist = URL(fileURLWithPath: binary).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoPlist),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            info["SEDistributionBuild"] as? Bool == true
        {
            throw E2EError.launchFailed("\(binary) is a distribution build (make release / make dmg): it ignores SE_E2E; test a `make app` bundle")
        }
        Cleanup.sweepOnce()

        let slot = try await SlotLock.acquire()
        var created: [URL] = []
        do {
            let homePath: String
            if let home { homePath = home } else {
                let fixture = try Fixture.makeHome()
                created.append(fixture.url)
                homePath = fixture.path
            }
            let userDataPath: String
            if let userData { userDataPath = userData } else {
                let url = URL(fileURLWithPath: "/private/tmp/se-ud-\(String(UUID().uuidString.lowercased().prefix(8)))")
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                created.append(url)
                userDataPath = url.path
            }
            // the Locations section lists a fixture "/Volumes", never the developer's real drives: an EMPTY folder is "only this
            // Mac", named Macintosh HD (no link to `/` in a temp folder that gets swept — a test that wants one makes its own)
            let volumesPath: String
            if let given = env["SE_VOLUMES_DIR"] { volumesPath = given } else {
                let fixture = try Fixture.make([:], prefix: "se-vol")
                created.append(fixture.url)
                volumesPath = fixture.path
            }
            // The driver's socket and the app's log live in a folder only this user can enter (0700, made here — `mkdir`
            // fails if the name is taken, so nobody can have put a link in its place): whoever reaches the socket can
            // drive the app. The app refuses to listen anywhere less private.
            let runID = String(UUID().uuidString.lowercased().prefix(8))
            let runDirectory = "/private/tmp/se-e2e-run-\(runID)"
            guard mkdir(runDirectory, 0o700) == 0 else { throw E2EError.launchFailed("cannot create \(runDirectory): \(String(cString: strerror(errno)))") }
            created.append(URL(fileURLWithPath: runDirectory, isDirectory: true))
            let socketPath = runDirectory + "/driver.sock"
            let logPath = runDirectory + "/app.log"

            var environment = ProcessInfo.processInfo.environment
            // nothing of the developer's environment may steer the app under test
            for key in environment.keys where key.hasPrefix("SE_") { environment[key] = nil }
            environment["SE_E2E"] = "1"
            environment["SE_E2E_SOCKET"] = socketPath
            environment["SE_START_PATH"] = startPath
            environment["SE_HOME"] = homePath
            environment["SE_USER_DATA"] = userDataPath
            environment["SE_VOLUMES_DIR"] = volumesPath
            environment["SE_APPEARANCE"] = appearance.rawValue
            // the app exits by itself if this test process dies (see E2EDriver.watchParent)
            environment["SE_E2E_PARENT_PID"] = String(getpid())
            environment["SE_LAUNCHER_DEFAULTS"] = "terminal"  // screenshots never show this Mac's own apps; `installed` = real detection
            environment["SE_NEW_TABS"] = "windows"  // a new tab stays in the test's folder; "" = the settings (the Desktop) decide (TB4)
            // (an `env` key that starts with "-" is a user default for this launch, not an environment variable — see below)
            for (k, v) in env where !k.hasPrefix("-") { environment[k] = v }

            FileManager.default.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o600])
            let log = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            // Every e2e app shares the real app's defaults domain (`app.superexplorer.SuperExplorer`): pin the window
            // state AppKit keeps there through the argument domain, so one test toggling View ▸ Show Tab Bar (or a hand run)
            // never changes what the next test sees, and nothing a test does reaches the developer's own preferences.
            // AppKit's window restoration is off in the app anyway (the session file is N2's); "Prefer tabs when opening
            // documents" (System Settings ▸ Desktop & Dock) must not decide what ⌘N does in a test either.
            // A test that is ABOUT one of these settings passes it in `env` with the leading dash of the argument domain:
            // `env: ["-AppleWindowTabbingMode": "always"]` (N2: saved windows come back as windows even then).
            var defaults = [
                "-NSWindowTabbingShoudShowTabBarKey-app.superexplorer.browser": "NO", "-ApplePersistenceIgnoreState": "YES",
                "-AppleWindowTabbingMode": "manual",
            ]
            for (k, v) in env where k.hasPrefix("-") { defaults[k] = v }
            process.arguments = defaults.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
            process.environment = environment
            process.standardOutput = log
            process.standardError = log
            try process.run()
            let pid = process.processIdentifier

            let client = SocketClient()
            let app = SuperExplorerApp(
                process: process, pid: pid, client: client, slot: slot, socketPath: socketPath, logPath: logPath,
                createdPaths: created)
            do {
                try await app.waitForDriver()
                // a window exists and every pane has finished its first listing: tests start from a settled app
                try await app.waitUntil(timeout: 20, "the first window to settle") { state in
                    !state.windows.isEmpty
                        && state.windows.allSatisfy { w in w.tabs.allSatisfy { t in t.panes.allSatisfy { $0.loadState != "loading" } } }
                }
                // the pane's view: the list, or (a folder that remembers its view) the icon grid or the columns
                _ = try await app.waitForElement(timeout: 10, "the list") {
                    $0.identifier == "list" || $0.identifier == "icon-grid" || $0.identifier == "column-view" || $0.identifier == "superdrop.map"
                }
            } catch {
                let tail = app.logTail()
                await app.quit()
                throw E2EError.launchFailed("\(error)\n--- app log ---\n\(tail)")
            }
            return app
        } catch {
            slot.release()
            for url in created { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    // MARK: state

    public nonisolated let pid: Int32
    /// Where this app's test driver listens: `<private 0700 folder>/driver.sock` (its log is `app.log` next to it).
    public nonisolated let socketPath: String
    private let process: Process
    private let client: SocketClient
    private let slot: SlotLock
    private let logPath: String
    private let createdPaths: [URL]
    private var quitDone = false

    private init(
        process: Process, pid: Int32, client: SocketClient, slot: SlotLock, socketPath: String, logPath: String,
        createdPaths: [URL]
    ) {
        self.process = process
        self.pid = pid
        self.client = client
        self.slot = slot
        self.socketPath = socketPath
        self.logPath = logPath
        self.createdPaths = createdPaths
    }

    private func waitForDriver() async throws {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if !process.isRunning { throw E2EError.launchFailed("the app exited with status \(process.terminationStatus)") }
            if FileManager.default.fileExists(atPath: socketPath) {
                do {
                    try client.connect(path: socketPath)
                    _ = try await client.request("ping")
                    return
                } catch {
                    // listening socket not ready yet
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw E2EError.timeout("the app's test driver (30 s)")
    }

    /// Waits until the app's process has ended, at most `seconds` (it returns at once when it already has). `true` = it has ended.
    @discardableResult
    public func waitForExit(seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        return !process.isRunning
    }

    /// `nil` while the app runs; else how it ended and the tail of its log (read BEFORE `quit()` removes the log).
    func crashReport() -> String? {
        guard !quitDone, !process.isRunning else { return nil }
        let how = process.terminationReason == .uncaughtSignal ? "signal \(process.terminationStatus)" : "exit status \(process.terminationStatus)"
        return "the app is no longer running (\(how)).\n--- app log ---\n\(logTail())"
    }

    /// The last lines the app wrote to stdout / stderr (crash reasons end up here).
    public nonisolated func logTail(lines: Int = 40) -> String {
        guard let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    // MARK: reading

    /// Windows → tabs → panes, plus each feature's `testState`.
    /// `light: true` leaves out every pane's `visibleNames` and `selection` paths (use `visibleCount` / `selectionCount`): for folders
    /// of 100,000 entries, where those lists are megabytes a poll.
    public func state(light: Bool = false) async throws -> AppState {
        AppState(json: try await client.request("state", light ? ["light": true] : [:]))
    }

    /// The accessibility tree of a window, flattened depth-first. `window` is an index into `state.windows` (default: the
    /// focused window); `tab` picks one of its tabs (default: the one that shows — only that one has a visible tree).
    ///
    /// `target` names a window that is not a browser window and that a feature registered for the driver (`"transfers"`: the transfers
    /// popover) — its tree is read instead; it throws while that window is not open.
    public func elements(window: Int? = nil, tab: Int? = nil, verbose: Bool = false, target: String? = nil) async throws -> [UIElement] {
        var params: [String: Any] = ["verbose": verbose]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        if let target { params["target"] = target }
        return try await client.request("elements", params).array.map(UIElement.init)
    }

    /// The first element with this identifier, if there is one right now.
    public func element(identifier: String) async throws -> UIElement? {
        try await elements().first { $0.identifier == identifier }
    }

    /// Every colour token resolved under the window's appearance (and its light / dark definition).
    public func tokens() async throws -> JSONValue { try await client.request("tokens") }

    // MARK: input

    public enum Button: String, Sendable {
        case left, right
        /// The mouse's extra buttons (3 and 4): Back and Forward.
        case back, forward
    }

    /// Click an element (by `identifier`, or `label` [+ `role`]) or a point (`x`, `y` in window coordinates). A real mouse
    /// event goes through the app's event queue at the element's centre. `target`: a feature's own window (`"transfers"`, the popover).
    public func click(
        identifier: String? = nil, label: String? = nil, role: String? = nil, x: Double? = nil, y: Double? = nil,
        count: Int = 1, modifiers: [Modifier] = [], button: Button = .left, index: Int = 0, hold: Int = 0, window: Int? = nil, tab: Int? = nil,
        target: String? = nil
    ) async throws {
        var params: [String: Any] = ["count": count, "modifiers": modifiers.map(\.rawValue), "button": button.rawValue, "index": index]
        if hold > 0 { params["hold"] = hold }  // keep the button down this many ms (a press-and-hold)
        if let identifier { params["identifier"] = identifier }
        if let label { params["label"] = label }
        if let role { params["role"] = role }
        if let x, let y { params["x"] = x; params["y"] = y }
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        if let target { params["target"] = target }
        _ = try await client.request("click", params)
    }

    /// A press and release of one of the mouse's extra buttons by NUMBER, over an element or a point: 3 and 4 are Back and
    /// Forward (`click(button: .back)`), 2 is the middle button, 5 / 6 what some mice number their side buttons (MS1).
    public func mouseButton(_ number: Int, identifier: String? = nil, x: Double? = nil, y: Double? = nil, window: Int? = nil) async throws {
        var params: [String: Any] = ["buttonNumber": number]
        if let identifier { params["identifier"] = identifier }
        if let x, let y { params["x"] = x; params["y"] = y }
        if let window { params["window"] = window }
        _ = try await client.request("click", params)
    }

    public enum SwipeDirection: String, Sendable { case left, right, up, down }

    /// The navigation-swipe gesture (`NSEvent.EventType.swipe`) over an element or a point: what a three-finger trackpad swipe
    /// makes and what a mouse driver (Logi Options+, Mac Mouse Fix…) posts for a mouse's Back (`.left`) / Forward (`.right`)
    /// buttons. Answers what was posted (`posted[i].isSwipe`, `.deltaX`).
    @discardableResult
    public func swipe(_ direction: SwipeDirection, identifier: String? = nil, x: Double? = nil, y: Double? = nil, window: Int? = nil) async throws -> JSONValue {
        var params: [String: Any] = ["direction": direction.rawValue]
        if let identifier { params["identifier"] = identifier }
        if let x, let y { params["x"] = x; params["y"] = y }
        if let window { params["window"] = window }
        return try await client.request("swipe", params)
    }

    /// The element's own accessibility **press** (what VoiceOver's activate does) — for a control a mouse click cannot reach,
    /// like a sidebar section's hover-only Hide / Show button. `label` [+ `role`] or `identifier`, `index` among the matches.
    public func press(identifier: String? = nil, label: String? = nil, role: String? = nil, index: Int = 0, window: Int? = nil) async throws {
        var params: [String: Any] = ["index": index]
        if let identifier { params["identifier"] = identifier }
        if let label { params["label"] = label }
        if let role { params["role"] = role }
        if let window { params["window"] = window }
        _ = try await client.request("press", params)
    }

    public func doubleClick(
        identifier: String? = nil, label: String? = nil, role: String? = nil, modifiers: [Modifier] = [], window: Int? = nil,
        tab: Int? = nil
    ) async throws {
        try await click(identifier: identifier, label: label, role: role, count: 2, modifiers: modifiers, window: window, tab: tab)
    }

    public func rightClick(identifier: String? = nil, label: String? = nil, role: String? = nil) async throws {
        try await click(identifier: identifier, label: label, role: role, button: .right)
    }

    /// A keystroke: `"cmd+down"`, `"return"`, `"cmd+shift+."`, `"a"`. Goes through the menu bar's key equivalents first,
    /// then the key router, then the first responder. Answers which of them took it.
    @discardableResult
    public func key(_ spec: String, window: Int? = nil, tab: Int? = nil) async throws -> String {
        var params: [String: Any] = ["key": spec]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        return try await client.request("key", params)["via"].string ?? ""
    }

    /// Type text into the first responder, one key event per character.
    public func type(_ text: String, window: Int? = nil, tab: Int? = nil) async throws {
        var params: [String: Any] = ["text": text]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        _ = try await client.request("type", params)
    }

    /// Find a real menu item (`["Go", "Enclosing Folder"]`), validate it and — unless `perform` is false — perform it.
    @discardableResult
    public func menu(_ path: [String], perform: Bool = true, window: Int? = nil, tab: Int? = nil) async throws -> MenuResult {
        var params: [String: Any] = ["path": path, "perform": perform]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        let r = try await client.request("menu", params)
        return MenuResult(
            found: r["found"].bool ?? false, enabled: r["enabled"].bool ?? false, performed: r["performed"].bool ?? false,
            title: r["title"].string ?? "", checked: r["checked"].bool ?? false,
            hidden: r["hidden"].bool ?? false)
    }

    /// The lines of the menu behind a toolbar item (the Back / Forward history), as AppKit builds them when it opens; with `pick`,
    /// also choose that line (a native menu cannot be clicked: its tracking is modal).
    @discardableResult
    public func toolbarMenu(_ item: String, pick index: Int? = nil, target: String? = nil) async throws -> [String] {
        var params: [String: Any] = ["item": item]
        if let index { params["index"] = index }
        if let target { params["target"] = target }  // an auxiliary window by name ("imageviewer")
        return try await client.request("toolbarMenu", params)["titles"].strings
    }

    /// The lines of the context menu a right-click on an element (or point) would open — never popped up (a native context menu is
    /// modal); with `pick`, also choose that line. Answers `nil` when nothing there has a context menu. Separators read `"-"`.
    @discardableResult
    public func contextMenu(
        identifier: String? = nil, label: String? = nil, role: String? = nil, x: Double? = nil, y: Double? = nil, pick index: Int? = nil
    ) async throws -> [String]? {
        var params: [String: Any] = [:]
        if let identifier { params["identifier"] = identifier }
        if let label { params["label"] = label }
        if let role { params["role"] = role }
        if let x, let y { params["x"] = x; params["y"] = y }
        if let index { params["pick"] = index }
        let r = try await client.request("contextMenu", params)
        return r["hasMenu"].bool == true ? r["titles"].strings : nil
    }

    /// Run a registered command by id (skipped when its `when` says it is disabled). Returns whether it ran.
    @discardableResult
    public func command(_ id: String, window: Int? = nil, tab: Int? = nil) async throws -> Bool {
        var params: [String: Any] = ["id": id]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        return try await client.request("command", params)["performed"].bool ?? false
    }

    /// Move / resize a window the way a user's drag would (the session notices). Screen coordinates, origin bottom-left.
    @discardableResult
    public func setFrame(_ frame: CGRect, window: Int? = nil, tab: Int? = nil) async throws -> CGRect {
        var params: [String: Any] = ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        let r = try await client.request("setFrame", params)
        return CGRect(x: r["x"].double ?? 0, y: r["y"].double ?? 0, width: r["width"].double ?? 0, height: r["height"].double ?? 0)
    }

    /// Make the focused window `height` points tall, its top-left corner staying where it is (the size a user drags it to). For a test
    /// that needs rows far down a long sidebar — or a long list — on screen: the sidebar scrolls once its sections (the Drop Stack card,
    /// Favorites, Locations, Tags…) are longer than the window, and a row that is scrolled out of view is not drawn, so `click`,
    /// `element` and `elements` do not find it either. Answers the frame the window has afterwards.
    @discardableResult
    public func setWindowHeight(_ height: Double) async throws -> CGRect {
        guard let window = try await state().focusedWindow else { throw E2EError.notFound("no window to resize") }
        // screen coordinates have their origin at the bottom-left: the top edge stays, the bottom edge moves
        return try await setFrame(CGRect(x: window.x, y: window.y + window.height - height, width: window.width, height: height))
    }

    /// Move a tab (default: the showing one) to position `to` of its window's tab bar, as dragging it within the bar would.
    public func moveTab(to position: Int, window: Int? = nil, tab: Int? = nil) async throws {
        var params: [String: Any] = ["to": position]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        _ = try await client.request("moveTab", params)
    }

    /// Send one driver command with raw parameters (for the extensions in `SuperExplorerApp+*.swift` that add commands).
    func driverRequest(_ cmd: String, _ params: sending [String: Any]) async throws -> JSONValue { try await client.request(cmd, params) }

    // MARK: screenshots

    public enum ScreenshotMethod: String, Sendable {
        /// The window as the system compositor draws it (`screencapture -l`): Liquid Glass, vibrancy, the real toolbar. The
        /// picture has the display's own scale.
        case compositor
        /// AppKit renders the window into a bitmap (`scale` x): no glass. The driver's fallback when the compositor capture fails.
        case inProcess = "in-process"
    }

    /// What the last `screenshot` was made with — a test that must show glass can check it.
    public private(set) var lastScreenshotMethod: ScreenshotMethod?
    /// Why the compositor capture fell back to the in-process render, when it did.
    public private(set) var lastScreenshotNote: String?

    /// For the extensions that take their own pictures (`SuperExplorerApp+Sheet.swift`).
    func setLastScreenshot(method: ScreenshotMethod?, note: String?) {
        lastScreenshotMethod = method
        lastScreenshotNote = note
    }

    /// Save the whole window (title bar, toolbar, sidebar, list, status bar) to `docs/screenshots/<name>.png` of the repo.
    /// Defaults to the compositor capture (the only picture with Liquid Glass); the driver falls back to the in-process
    /// render if that fails, and `lastScreenshotMethod` says which one you got. Returns the file.
    @discardableResult
    ///
    /// `target` names a window that is not a browser window and that a feature registered for the driver (`"transfers"`: the transfers
    /// popover) — the shot is of that window instead. It throws while that window is not open.
    public func screenshot(
        _ name: String, method: ScreenshotMethod = .compositor, scale: Int = 2, window: Int? = nil, tab: Int? = nil, target: String? = nil
    ) async throws -> URL {
        let url = Paths.repoRoot.appendingPathComponent("docs/screenshots/\(name).png")
        var params: [String: Any] = ["path": url.path, "scale": scale, "method": method.rawValue]
        if let window { params["window"] = window }
        if let tab { params["tab"] = tab }
        if let target { params["target"] = target }
        let answer = try await client.request("screenshot", params)
        lastScreenshotMethod = answer["method"].string.flatMap(ScreenshotMethod.init(rawValue:))
        lastScreenshotNote = answer["note"].string
        return url
    }

    /// What a driver command that took a picture on the way (a `drag` with `screenshotWhileDown`) said about it.
    func noteScreenshot(_ answer: JSONValue) {
        lastScreenshotMethod = answer["method"].string.flatMap(ScreenshotMethod.init(rawValue:))
        lastScreenshotNote = answer["note"].string
    }

    // MARK: waiting

    /// Poll the app's state until `predicate` holds (like Playwright's `expect.poll`). Throws a timeout carrying the last state.
    public func waitUntil(
        timeout: TimeInterval = 5, interval: TimeInterval = 0.05, light: Bool = false, _ description: String = "the condition",
        _ predicate: @Sendable (AppState) throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: AppState?
        while true {
            let current = try await state(light: light)
            last = current
            if try predicate(current) { return }
            if Date() > deadline { break }
            try await Task.sleep(for: .seconds(interval))
        }
        let pane = last?.pane
        throw E2EError.timeout(
            "\(description) (\(timeout)s). Last pane: path=\(pane?.path ?? "?") selection=\(pane?.selectedNames ?? []) names=\(pane?.visibleNames ?? [])")
    }

    /// Poll until an element satisfying `predicate` exists; returns it.
    @discardableResult
    public func waitForElement(
        timeout: TimeInterval = 5, _ description: String = "an element", _ predicate: @Sendable (UIElement) -> Bool
    ) async throws -> UIElement {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let found = try await elements().first(where: predicate) { return found }
            if Date() > deadline { throw E2EError.timeout("\(description) (\(timeout)s)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Poll until the elements, read as text, satisfy `predicate` (the status bar says "5 items").
    public func waitForText(identifier: String, timeout: TimeInterval = 5, equals expected: String) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last = "<none>"
        while true {
            if let e = try await element(identifier: identifier) {
                last = e.text
                if e.text == expected { return }
            }
            if Date() > deadline { throw E2EError.timeout("\(identifier) to read '\(expected)' (it reads '\(last)')") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: ending

    /// Ask the app to quit; kill ITS OWN process if it does not exit within 5 s. Releases the machine-wide slot.
    public func quit() async {
        guard !quitDone else { return }
        quitDone = true
        _ = try? await client.request("quit")
        client.close()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning {
            // only the PID this launch recorded — never a pattern
            kill(pid, SIGKILL)
            // …and not waited for for ever (FLK): an app stuck in the kernel (a capture on a sleeping display) can outlive even SIGKILL
            // for a while, and `waitUntilExit()` would hold the test — and the machine-wide slot below — until it lets go. The slot
            // is released either way; a process that is still there after 10 s is the app's own (its parent-pid watch ends it).
            let reaped = Date().addingTimeInterval(10)
            while process.isRunning, Date() < reaped { try? await Task.sleep(for: .milliseconds(50)) }
        }
        slot.release()
        try? FileManager.default.removeItem(atPath: socketPath)
        try? FileManager.default.removeItem(atPath: logPath)
        for url in createdPaths { try? FileManager.default.removeItem(at: url) }
    }
}

extension SuperExplorerApp {
    /// The `minos` and `sdk` versions stamped into the app binary (`LC_BUILD_VERSION`), e.g. `(26, 0)`. macOS runs an app linked against
    /// an SDK older than 26 in compatibility mode — without Liquid Glass — so a test can guard it. `nil` if `otool` cannot read it.
    public static func builtAgainstSDK() -> (major: Int, minor: Int)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        process.arguments = ["-l", Paths.appBinary]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8), let range = text.range(of: "LC_BUILD_VERSION") else { return nil }
        for line in text[range.upperBound...].split(separator: "\n").prefix(8) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 2, parts[0] == "sdk" {
                let numbers = parts[1].split(separator: ".").compactMap { Int($0) }
                if numbers.count >= 2 { return (numbers[0], numbers[1]) }
            }
        }
        return nil
    }
}

enum Paths {
    /// The repository root: this file is `<root>/Sources/E2EKit/SuperExplorerApp.swift`.
    static var repoRoot: URL {
        if let override = ProcessInfo.processInfo.environment["SE_REPO_ROOT"] { return URL(fileURLWithPath: override, isDirectory: true) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// `dist/Super Explorer.app/Contents/MacOS/SuperExplorer` (override with `SE_APP_PATH` = the .app bundle).
    static var appBinary: String {
        if let app = ProcessInfo.processInfo.environment["SE_APP_PATH"] { return app + "/Contents/MacOS/SuperExplorer" }
        return repoRoot.appendingPathComponent("dist/Super Explorer.app/Contents/MacOS/SuperExplorer").path
    }
}
