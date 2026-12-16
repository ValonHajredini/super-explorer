import E2EKit
import Foundation
import Testing

/// ON1 — Welcome: the window the first run shows, five steps, and what it asks. Everything runs through the real app with fresh user data and
/// `SE_FIRST_RUN=1` (without it an e2e app never shows Welcome by itself). "Allow Access…" reads a fake (`e2e-welcome-access.json`), never
/// the real Desktop, Documents or Downloads; the login item, `NSFileViewer` and Finder are the fakes X7 / X8 already use.
@Suite("ON1 · Welcome")
struct ON1_WelcomeTests {
    static let tree: [String: Fixture.Node] = ["Alpha/a.txt": "a", "Beta/b.md": "# b", "notes.md": "# notes", "Invoice.pdf": "x"]
    static let firstRun = ["SE_FIRST_RUN": "1"]

    static func makeUserData() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-on1-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Wait for the Welcome window and hand back a handle on it.
    static func welcome(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.waitUntil("Welcome is open") { $0.feature("welcome")["isOpen"].bool == true }
        let number = try #require(try await app.state().feature("welcome")["windowNumber"].int)
        return app.overlay(number)
    }

    static func waitForStep(_ app: SuperExplorerApp, _ n: Int) async throws {
        try await app.waitUntil("Welcome shows step \(n)") { $0.feature("welcome")["step"].int == n }
    }

    static func waitClosed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("Welcome is closed") { $0.feature("welcome")["isOpen"].bool == false }
    }

    static func goToStep(_ app: SuperExplorerApp, _ w: SuperExplorerApp.OverlayWindow, _ n: Int) async throws {
        while try await app.state().feature("welcome")["step"].int ?? 0 < n {
            let before = try await app.state().feature("welcome")["step"].int ?? 0
            try await w.click(identifier: "welcome.continue")
            try await waitForStep(app, before + 1)
        }
    }

    /// `<userData>/settings/<ns>.json`.
    static func settingsFile(_ userData: URL, _ ns: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: userData.appendingPathComponent("settings/\(ns).json")) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func setAccessAnswers(_ userData: URL, _ answers: [String: String]) throws {
        try JSONSerialization.data(withJSONObject: answers).write(to: userData.appendingPathComponent("e2e-welcome-access.json"))
    }

    static func text(_ w: SuperExplorerApp.OverlayWindow, _ identifier: String) async throws -> String? {
        try await w.element(identifier: identifier)?.text
    }

    // MARK: pictures

    @Test func screenshots() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        for appearance in [Appearance.light, .dark] {
            let userData = try Self.makeUserData()
            defer { try? FileManager.default.removeItem(at: userData) }
            try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, appearance: appearance, env: Self.firstRun) { app in
                let w = try await Self.welcome(app)
                let suffix = appearance == .dark ? "-dark" : ""
                for n in 1...5 {
                    try await Self.waitForStep(app, n)
                    if true { try await w.screenshot("ON1-welcome-\(n)\(suffix)") }
                    if n < 5 { try await w.click(identifier: "welcome.continue") }
                }
            }
        }
    }

    // MARK: the first run

    @Test func firstRunShowsItInFront() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            let welcome = try await app.state().feature("welcome")
            #expect(welcome["decision"].string == "show" && welcome["firstRunPresentation"].bool == true)
            // the record is written when the window SHOWS (not when it is finished)
            #expect(Self.settingsFile(userData, "welcome")?["origin"] as? String == "first-run")
            // a real window of 680 × 620, centred over the first browser window, and not in the session
            let state = try await app.state()
            let browser = try #require(state.focusedWindow).frame
            let frame = CGRect(
                x: welcome["frame"]["x"].double ?? 0, y: welcome["frame"]["y"].double ?? 0, width: welcome["frame"]["width"].double ?? 0,
                height: welcome["frame"]["height"].double ?? 0)
            #expect(frame.size == CGSize(width: 680, height: 620))
            #expect(abs(frame.midX - browser.midX) < 2 && abs(frame.midY - browser.midY) < 2, "welcome \(frame) browser \(browser)")
            #expect(state.otherWindows.contains("Welcome to Super Explorer"))
            // it is the KEY window and stays so: the browser window does not take the keyboard back a moment later (Return works at once)
            #expect(welcome["isKey"].bool == true)
            try await Task.sleep(for: .seconds(2.5))
            #expect(try await app.state().feature("welcome")["isKey"].bool == true, "still key after the first seconds")
            #expect(try await w.element(identifier: "welcome.icon") == nil, "the hero picture is the picture: no app icon under it")
            // the same size on every step: nothing jumps when Continue is pressed
            for n in 1...5 {
                try await Self.waitForStep(app, n)
                let size = try await app.state().feature("welcome")["frame"]
                #expect(size["width"].double == 680 && size["height"].double == 620, "step \(n)")
                #expect(try await Self.text(w, "welcome.title") != nil)
                if n < 5 { try await w.click(identifier: "welcome.continue") }
            }
            try await w.click(identifier: "welcome.start")
            try await Self.waitClosed(app)
            // not a tab, not a window of the session
            #expect(try await app.state().windows.count == 1)
        }
    }

    /// The user's own click in the browser window, in the first two seconds of a first launch, ends the key guard for good: from then on
    /// nothing is taken back and Welcome never comes forward by itself. What this proves is the wiring (the click, as a real mouse event through
    /// the app's event queue, reaches the guard); the rule itself (also a key press, a menu, leaving the app, the deadline, an inactive app)
    /// is `WelcomeKeyGuardTests` in CoreTests. Not provable here: a test app's browser windows are ordered front without the keyboard, so
    /// "a browser window became key and Welcome did not take it back" cannot be provoked; and the driver's key presses go straight to a
    /// window, past the monitor that sees a real key press.
    @Test func theUsersFirstClickEndsTheKeyGuard() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            _ = try await Self.welcome(app)
            let first = try await app.state().feature("welcome")
            #expect(first["keyGuardActive"].bool == true, "the click comes while the guard is up (the first two seconds): \(first)")
            try await app.click(identifier: "entry:" + fx.path("Alpha"))
            let reclaims = try await app.state().feature("welcome")["keyReclaims"].int ?? -1
            #expect(try await app.state().feature("welcome")["keyGuardActive"].bool == false, "the click ended the guard")
            try await Task.sleep(for: .seconds(2.5))
            let after = try await app.state().feature("welcome")
            #expect(after["keyReclaims"].int == reclaims, "nothing was asked for after the click: \(after)")
            #expect(after["isOpen"].bool == true)
        }
    }

    @Test func theGuardEndsByItselfAfterTwoSeconds() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            _ = try await Self.welcome(app)
            try await app.waitUntil(timeout: 5, "the guard is down") { $0.feature("welcome")["keyGuardActive"].bool == false }
            #expect(try await app.state().feature("welcome")["isKey"].bool == true)
        }
    }

    @Test func theStepsSayWhatTheyPromise() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            #expect(try await Self.text(w, "welcome.title") == "Welcome to Super Explorer")
            #expect(try await Self.text(w, "welcome.subtitle") == "A file explorer that feels like Finder and does more in one window.")
            for n in 1...3 { #expect(try await w.element(identifier: "welcome.promise.\(n)") != nil) }
            try await w.click(identifier: "welcome.continue")
            try await Self.waitForStep(app, 2)
            // the shortcuts come from the registered commands
            let rows = try await w.elements()
            let said = rows.map { $0.label + " " + $0.value }.joined(separator: "\n")
            for cap in ["⌘L", "⌘F", "⌘K"] { #expect(said.contains(cap), "\(cap) in \(said)") }
            #expect(try await w.element(identifier: "welcome.picture") != nil)
            // the title and the first row sit at the same place on steps 2, 3 and 4: only the content changes when Continue is pressed
            var places: [[CGRect]] = []
            func place() async throws {
                let title = try #require(try await w.element(identifier: "welcome.title")).frame
                let row = try #require(try await w.element(identifier: "welcome.row.1")).frame
                places.append([title, row])
            }
            try await place()
            try await w.click(identifier: "welcome.continue")
            try await Self.waitForStep(app, 3)
            try await place()
            let step3 = try await w.elements().map { $0.label + " " + $0.value }.joined(separator: "\n")
            for cap in ["⇧⌘P", "Space", "⌘1 – ⌘4"] { #expect(step3.contains(cap), "\(cap) in \(step3)") }
            try await w.click(identifier: "welcome.continue")
            try await Self.waitForStep(app, 4)
            let step4 = try await w.elements().map { $0.label + " " + $0.value }.joined(separator: "\n")
            for cap in ["⌃⌘1 – ⌃⌘4", "⌥1 – ⌥9"] { #expect(step4.contains(cap), "\(cap) in \(step4)") }
            try await place()
            for (i, p) in places.enumerated() {
                #expect(abs(p[0].midY - places[0][0].midY) < 0.5 && abs(p[1].minY - places[0][1].minY) < 0.5,
                    "step \(i + 2): title \(p[0]) and first row \(p[1]) are where they are on step 2 (\(places[0]))")
            }
            try await w.click(identifier: "welcome.continue")
            try await Self.waitForStep(app, 5)
            #expect(try await Self.text(w, "welcome.subtitle") == "All of it can be changed later.")
        }
    }

    // MARK: keys and buttons

    @Test func continueBackKeysAndClosing() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            var w = try await Self.welcome(app)
            // Return continues, Continue and Back are buttons, ← and → step
            try await w.key("return")
            try await Self.waitForStep(app, 2)
            try await w.click(identifier: "welcome.continue")
            try await Self.waitForStep(app, 3)
            try await w.click(identifier: "welcome.back")
            try await Self.waitForStep(app, 2)
            try await w.key("right")
            try await Self.waitForStep(app, 3)
            try await w.key("left")
            try await Self.waitForStep(app, 2)
            try await w.key("left")
            try await Self.waitForStep(app, 1)
            try await w.key("left")  // the first step has no step before it
            #expect(try await app.state().feature("welcome")["step"].int == 1)
            #expect(try await w.element(identifier: "welcome.back") == nil)
            // Esc closes, and so does ⌘W, and Skip
            try await w.key("escape")
            try await Self.waitClosed(app)
            for how in ["cmd+w", "skip"] {
                #expect(try await app.menu(["Help", "Welcome to Super Explorer"]).performed)
                w = try await Self.welcome(app)
                #expect(try await app.state().feature("welcome")["step"].int == 1, "it starts at the first step again")
                if how == "skip" { try await w.click(identifier: "welcome.skip") } else { try await w.key(how) }
                try await Self.waitClosed(app)
            }
            // the last step: Return is "Start Exploring", and there is no Skip
            #expect(try await app.menu(["Help", "Welcome to Super Explorer"]).performed)
            w = try await Self.welcome(app)
            try await Self.goToStep(app, w, 5)
            #expect(try await w.element(identifier: "welcome.skip") == nil)
            try await w.key("return")
            try await Self.waitClosed(app)
        }
    }

    // MARK: once

    @Test func notAgainAfterSkipAndRelaunch() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            try await w.click(identifier: "welcome.skip")
            try await Self.waitClosed(app)
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            let welcome = try await app.state().feature("welcome")
            #expect(welcome["decision"].string == "nothing" && welcome["isOpen"].bool == false)
            #expect(try await app.state().feature("folder-size")["holds"].strings.isEmpty)
        }
    }

    @Test func notAgainAfterAKillHalfWay() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        let first = try await SuperExplorerApp.launch(startPath: fx.path, userData: userData.path, env: Self.firstRun)
        let w = try await Self.welcome(first)
        try await w.click(identifier: "welcome.continue")
        try await Self.waitForStep(first, 2)
        // the app dies with the window open on step 2: no quit, nothing saved at the end (our own process, our own pid)
        let pid = try await first.state().pid
        #expect(pid > 0)
        kill(pid_t(pid), SIGKILL)
        _ = await first.waitForExit(seconds: 5)
        await first.quit()
        // the record was written when the window showed
        #expect(Self.settingsFile(userData, "welcome")?["origin"] as? String == "first-run")
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            #expect(try await app.state().feature("welcome")["decision"].string == "nothing")
            #expect(try await app.state().feature("welcome")["isOpen"].bool == false)
        }
    }

    @Test func anExistingUserSeesNothing() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        // the app was used before onboarding existed: this run leaves a session behind and no welcome record (no SE_FIRST_RUN: no rule)
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            #expect(try await app.state().feature("welcome")["decision"].string == "nothing")
            try await app.waitUntil("the session is written") { _ in Self.settingsFile(userData, "session") != nil }
        }
        #expect(Self.settingsFile(userData, "welcome") == nil, "a test run that does not ask for the rule writes no record")
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            let welcome = try await app.state().feature("welcome")
            #expect(welcome["decision"].string == "record-existing-user" && welcome["isOpen"].bool == false)
            #expect(welcome["record"].string == "existing-user")
            #expect(try await app.state().feature("folder-size")["holds"].strings.isEmpty)
        }
        #expect(Self.settingsFile(userData, "welcome")?["origin"] as? String == "existing-user")
    }

    @Test func aTestRunNeverShowsItByItself() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            #expect(try await app.state().feature("welcome")["isOpen"].bool == false)
            #expect(try await app.state().feature("welcome")["decision"].string == "nothing")
        }
    }

    // MARK: Help

    @Test func helpOpensItAlsoWithNoWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            let help = try #require(try await app.state().mainMenu.first { $0.title == "Help" })
            #expect(help.items.contains { $0.title == "Welcome to Super Explorer" })
            #expect(try await app.state().helpMenuIsSystemOne)
            // with a window: over it
            #expect(try await app.menu(["Help", "Welcome to Super Explorer"]).performed)
            var w = try await Self.welcome(app)
            let withWindow = try await app.state().feature("welcome")
            #expect(withWindow["firstRunPresentation"].bool == false && withWindow["holdingWalks"].bool == false)
            try await w.click(identifier: "welcome.skip")
            try await Self.waitClosed(app)
            // with no window open: the command still runs
            try await app.key("cmd+shift+w")
            try await app.waitUntil("no window is open") { $0.windows.isEmpty }
            #expect(try await app.menu(["Help", "Welcome to Super Explorer"]).performed)
            w = try await Self.welcome(app)
            #expect(try await Self.text(w, "welcome.title") == "Welcome to Super Explorer")
            // it is the command the palette lists, too
            #expect(try await app.state().commandIDs.contains("welcome.show"))
        }
    }

    // MARK: step 5 — the switches are the real stores

    @Test func theSwitchesChangeTheRealStores() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            try await Self.goToStep(app, w, 5)

            func isOn(_ id: String) async throws -> Bool {
                let element = try #require(try await w.elements().first { $0.identifier == id && $0.role == "AXCheckBox" }, "no switch \(id)")
                return element.value == "1"
            }
            // everything is off for a new user
            #expect(try await isOn("welcome.switch.file-viewer") == false)
            #expect(try await isOn("welcome.switch.finder-takeover") == false)
            #expect(try await isOn("welcome.switch.login") == false)

            // "Show in Finder": the same NSFileViewer stand-in X7 reads
            try await w.click(identifier: "welcome.switch.file-viewer")
            try await app.waitUntil("Show in Finder is ours") { $0.feature("fileViewer")["owner"].string == "us" }
            // the Desktop / Finder takeover: the same preference Settings ▸ General shows
            try await w.click(identifier: "welcome.switch.finder-takeover")
            try await app.waitUntil("the takeover runs") { $0.feature("finderTakeover")["enabled"].bool == true }
            #expect(Self.settingsFile(userData, "preferences")?["takesOverFinderFolders"] as? Bool == true)
            // open at login: the fake login item
            try await w.click(identifier: "welcome.switch.login")
            try await app.waitUntil("the login item is on") { $0.feature("finderTakeover")["loginItem"].string == "on" }
            let a = try await isOn("welcome.switch.file-viewer"), b = try await isOn("welcome.switch.finder-takeover"), c = try await isOn("welcome.switch.login")
            #expect(a && b && c)

            // and back off
            for id in ["file-viewer", "finder-takeover", "login"] { try await w.click(identifier: "welcome.switch.\(id)") }
            try await app.waitUntil("all three are off") {
                $0.feature("fileViewer")["owner"].string == "finder" && $0.feature("finderTakeover")["enabled"].bool == false
                    && $0.feature("finderTakeover")["loginItem"].string == "off"
            }

            // there is no "Default view" here: it stays in Settings ▸ General
            #expect(try await w.element(identifier: "welcome.default-view") == nil)
        }
    }

    @Test func loginApprovalShowsItsLine() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            try await Self.goToStep(app, w, 5)
            try JSONSerialization.data(withJSONObject: [["op": "login-next", "value": "needsApproval"]])
                .write(to: userData.appendingPathComponent("e2e-finder.json"))
            _ = try await app.command("finder-takeover.e2e")
            try await w.click(identifier: "welcome.switch.login")
            try await w.waitForElement(identifier: "welcome.login.approval")
            try await w.waitForElement(identifier: "welcome.login.open-settings")
            try await w.click(identifier: "welcome.login.open-settings")
            try await app.waitUntil("Login Items Settings was asked for") { $0.feature("finderTakeover")["loginSettingsOpened"].int == 1 }
        }
    }

    // MARK: step 5 — Allow Access…

    @Test func allowAccessAsksTheThreeFoldersOneAfterTheOther() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            try await Self.goToStep(app, w, 5)
            // nothing touched them before the button
            #expect(try await app.state().feature("welcome")["accessReads"].strings.isEmpty)
            #expect(try await w.element(identifier: "welcome.access.Desktop") == nil)
            try await w.click(identifier: "welcome.allow-access")
            try await app.waitUntil("the three questions are done") { $0.feature("welcome")["asksDone"].int == 1 }
            let welcome = try await app.state().feature("welcome")
            #expect(welcome["accessReads"].strings == ["Desktop", "Documents", "Downloads"])
            #expect(welcome["access"]["Desktop"].string == "allowed" && welcome["access"]["Downloads"].string == "allowed")
            #expect(try await Self.text(w, "welcome.access.Desktop") == "Desktop — Allowed")
            #expect(try await Self.text(w, "welcome.access.Documents") == "Documents — Allowed")
            #expect(try await Self.text(w, "welcome.access.Downloads") == "Downloads — Allowed")
            #expect(try await w.element(identifier: "welcome.open-privacy") == nil)
            try await w.screenshot("ON1-welcome-5-allowed")
        }
    }

    @Test func aRefusedFolderOffersPrivacySettings() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try Self.setAccessAnswers(userData, ["Documents": "refused"])
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            try await Self.goToStep(app, w, 5)
            // every line the step can show at once: refused folders and the login approval
            try JSONSerialization.data(withJSONObject: [["op": "login-next", "value": "needsApproval"]])
                .write(to: userData.appendingPathComponent("e2e-finder.json"))
            _ = try await app.command("finder-takeover.e2e")
            try await w.click(identifier: "welcome.switch.login")
            try await w.waitForElement(identifier: "welcome.login.approval")
            try await w.click(identifier: "welcome.allow-access")
            try await app.waitUntil("the three questions are done") { $0.feature("welcome")["asksDone"].int == 1 }
            #expect(try await Self.text(w, "welcome.access.Desktop") == "Desktop — Allowed")
            #expect(try await Self.text(w, "welcome.access.Documents") == "Documents — Not allowed")
            #expect(try await Self.text(w, "welcome.access.Downloads") == "Downloads — Allowed")
            let privacy = try await w.waitForElement(identifier: "welcome.open-privacy")
            // nothing is cut off or overlapping at this size: every row of the window sits inside it, above the bar at the bottom
            let all = try await w.elements()
            let bottom = try #require(all.with(identifier: "welcome.start")).frame
            for id in ["welcome.allow-access", "welcome.open-privacy", "welcome.login.approval", "welcome.switch.login"] {
                let frame = try #require(all.with(identifier: id), "no \(id)").frame
                #expect(frame.maxY <= bottom.minY - 8 && frame.minX >= 0 && frame.maxX <= 680, "\(id) \(frame) is inside the window")
            }
            #expect(privacy.frame.maxY < bottom.minY)
            try await w.screenshot("ON1-welcome-5-refused")
            try await w.click(identifier: "welcome.open-privacy")
            try await app.waitUntil("Privacy Settings was asked for") {
                $0.feature("access")["privacyOpened"].strings.contains { $0.hasSuffix("Privacy_FilesAndFolders") }
            }
        }
    }

    @Test func aFolderThatIsNotThereGetsNoLine() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try Self.setAccessAnswers(userData, ["Downloads": "missing"])
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            try await Self.goToStep(app, w, 5)
            try await w.click(identifier: "welcome.allow-access")
            try await app.waitUntil("the three questions are done") { $0.feature("welcome")["asksDone"].int == 1 }
            #expect(try await Self.text(w, "welcome.access.Desktop") == "Desktop — Allowed")
            #expect(try await Self.text(w, "welcome.access.Documents") == "Documents — Allowed")
            let all = try await w.elements()
            #expect(all.with(identifier: "welcome.access.Downloads") == nil, "nothing is claimed about a folder that is not there")
            #expect(all.with(identifier: "welcome.open-privacy") == nil, "and it is not a refusal")
        }
    }

    @Test func panesThatSaidNoAccessListAgain() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(
            startPath: fx.path, userData: userData.path, env: Self.firstRun.merging(["SE_FAKE_EPERM": fx.path("Alpha")]) { $1 }
        ) { app in
            let w = try await Self.welcome(app)
            try await app.doubleClick(identifier: "entry:\(fx.path)/Alpha")
            try await app.waitUntil("the pane says no access") { !$0.feature("access")["screens"].array.isEmpty }
            // the user allows the folders in macOS's question: the folder reads again, and Welcome's button makes the panes look
            FileManager.default.createFile(atPath: userData.appendingPathComponent("e2e-fake-eperm-lifted").path, contents: Data())
            try await Self.goToStep(app, w, 5)
            try await w.click(identifier: "welcome.allow-access")
            try await app.waitUntil("the pane lists its folder again") { $0.feature("access")["screens"].array.isEmpty && !$0.pane.visibleNames.isEmpty }
            #expect(try await app.state().feature("access")["rechecks"].int ?? 0 >= 1)
        }
    }

    // MARK: while it is open

    @Test func nothingWalksTheHomeFolderWhileItIsOpen() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            // the window asks for sizes (selected folder, the disk card): they wait at the gate, nothing is measured
            try await app.click(identifier: "entry:\(fx.path)/Alpha")
            try await app.waitUntil("the walk is waiting") { $0.feature("folder-size")["walks"]["waitingAtGate"].int ?? 0 >= 1 }
            let held = try await app.state().feature("folder-size")
            #expect(held["holds"].strings == ["welcome"] && held["held"].bool == true)
            #expect(held["results"].int == 0 && held["walks"]["finished"].int == 0)
            try await Task.sleep(for: .milliseconds(700))
            let later = try await app.state().feature("folder-size")
            #expect(later["results"].int == 0 && later["walks"]["finished"].int == 0, "still nothing measured")
            // Skip: the hold goes and the walks run
            try await w.click(identifier: "welcome.skip")
            try await Self.waitClosed(app)
            try await app.waitUntil("sizes are measured") { $0.feature("folder-size")["results"].int ?? 0 >= 1 }
            #expect(try await app.state().feature("folder-size")["holds"].strings.isEmpty)
        }
    }

    /// A first launch at Home lists Desktop, Documents and Downloads; Quick Look reads a folder to draw its paper sheet, so while Welcome is
    /// open those three keep the plain icon (nothing asks Quick Look about them), and they get Quick Look's icon once it is closed.
    @Test func quickLookIsNotAskedAboutTheThreeFoldersWhileItIsOpen() async throws {
        let home = try Fixture.makeHome(["Desktop/a.txt": "a", "Documents/b.txt": "b", "Downloads/c.txt": "c"])
        defer { home.delete() }
        let userData = try Self.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: Self.firstRun) { app in
            let w = try await Self.welcome(app)
            try await Task.sleep(for: .milliseconds(1500))
            @Sendable func rows(_ state: JSONValue) -> [(name: String, source: String)] {
                state["icons"].array.compactMap { row in
                    guard let path = row["path"].string, let name = ["Desktop", "Documents", "Downloads"].first(where: { path == home.path + "/" + $0 }) else { return nil }
                    return (name, row["source"].string ?? "")
                }
            }
            let held = try await app.state().feature("folderIcons")
            #expect(held["holdsPrivacyGuarded"].bool == true)
            let before = rows(held)
            #expect(before.count == 3 && before.allSatisfy { $0.source != "quicklook" }, "plain icons while Welcome is open: \(before)")
            try await w.click(identifier: "welcome.skip")
            try await Self.waitClosed(app)
            #expect(try await app.state().feature("folderIcons")["holdsPrivacyGuarded"].bool == false)
            try await app.waitUntil("the three folders get Quick Look's icon") { state in
                let now = rows(state.feature("folderIcons"))
                return now.count == 3 && now.allSatisfy { $0.source == "quicklook" }
            }
        }
    }
}
