import E2EKit
import Foundation
import Testing

/// R1 — Feels at home: folders handed over from outside open as tabs, a folder you may not read says so in plain words, and a folder
/// deleted or renamed under a pane steps the pane away. Every test launches the real `dist/Super Explorer.app`.
///
/// What a test cannot do and a human checks by hand: a real Dock drop, `open -a`, Finder ▸ Open With (the delivery below is what
/// `application(_:open:)` receives, handed over by the `open-from-outside.e2e-deliver` command), and the real macOS privacy prompt
/// (`SE_FAKE_EPERM` makes listing a folder fail with the `EPERM` the prompt's "Don't Allow" leaves behind).
@Suite("R1 · Feels at home: open from outside, permissions, a folder that vanishes", .serialized)
struct R1_AtHomeTests {
    static let tree: [String: Fixture.Node] = [
        "Alpha/a1.txt": "a1", "Beta/b.txt": "b", "Gamma": .folder, "notes.md": "# notes",
        "Projects/app/main.swift": "print()", "Projects/lib/lib.swift": "//", "Reports/q1.txt": "q1",
    ]

    static func entry(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    static func makeUserData() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-r1-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Hand `paths` to the app the way `application(_:open:)` receives them.
    static func deliver(_ app: SuperExplorerApp, _ userData: URL, _ paths: [String]) async throws {
        try JSONEncoder().encode(paths).write(to: userData.appendingPathComponent("e2e-open-urls.json"))
        #expect(try await app.command("open-from-outside.e2e-deliver"))
    }

    static func tabs(_ state: AppState) -> [TabSnapshot] { state.focusedWindow?.tabs ?? [] }
    static func tabPaths(_ state: AppState) -> [String] { tabs(state).compactMap { $0.activePane?.path } }

    static func screens(_ state: AppState) -> [JSONValue] { state.feature("access")["screens"].array }

    /// Wait until the pane shows an empty state of this kind; returns it.
    @discardableResult
    static func waitForEmptyState(_ app: SuperExplorerApp, kind: String, timeout: TimeInterval = 8) async throws -> JSONValue {
        try await app.waitUntil(timeout: timeout, "an empty state of kind \(kind)") { s in Self.screens(s).contains { $0["kind"].string == kind } }
        return try await app.state().feature("access")["screens"].array.first { $0["kind"].string == kind }!
    }

    // MARK: open from outside

    @Test("a folder handed over opens as a new tab of the front window, and shows")
    func aFolderOpensAsATab() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await Self.deliver(app, userData, [fx.path("Beta")])
            try await app.waitUntil("a second tab on Beta, showing") { s in
                s.windows.count == 1 && Self.tabPaths(s) == [fx.path, fx.path("Beta")] && s.focusedWindow?.activeTab?.index == 1
            }
            let state = try await app.state()
            #expect(state.windows[0].tabs.map(\.isActive) == [false, true])
            #expect(state.pane.visibleNames == ["b.txt"], "the new tab lists the folder")
            let batch = state.feature("openFromOutside")["batches"][0]
            #expect(batch["targets"][0]["folder"].string == fx.path("Beta") && batch["queued"].bool == false)
        }
    }

    @Test("a file opens its folder with the file selected")
    func aFileOpensItsFolderSelected() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await Self.deliver(app, userData, [fx.path("Projects/app/main.swift")])
            try await app.waitUntil("a tab in app with main.swift selected") {
                Self.tabPaths($0) == [fx.path, fx.path("Projects/app")] && $0.pane.selectedNames == ["main.swift"]
            }
            // a package is a file too: its folder opens with it selected
            try FileManager.default.createDirectory(atPath: fx.path("Projects/Tool.app"), withIntermediateDirectories: true)
            try await Self.deliver(app, userData, [fx.path("Projects/Tool.app")])
            try await app.waitUntil("Projects opens with Tool.app selected") {
                $0.pane.path == fx.path("Projects") && $0.pane.selectedNames == ["Tool.app"]
            }
        }
    }

    @Test("several paths open several tabs in order, the last one showing; missing paths and repeats are skipped")
    func severalPathsSeveralTabs() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await Self.deliver(
                app, userData, [fx.path("Gamma"), fx.path("does-not-exist"), fx.path("Alpha"), fx.path("Gamma"), fx.path("Beta")])
            try await app.waitUntil("three new tabs in the order given") {
                Self.tabPaths($0) == [fx.path, fx.path("Gamma"), fx.path("Alpha"), fx.path("Beta")]
            }
            let window = try #require(try await app.state().focusedWindow)
            #expect(window.tabs.map(\.isActive) == [false, false, false, true], "the last one shows")
            #expect(window.tabBarVisible)
        }
    }

    @Test("more than thirty folders open only thirty tabs")
    func moreThanThirtyAreCapped() async throws {
        var tree: [String: Fixture.Node] = [:]
        for i in 0..<34 { tree[String(format: "f%02d", i)] = .folder }
        let fx = try Fixture.make(tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await Self.deliver(app, userData, (0..<34).map { fx.path(String(format: "f%02d", $0)) })
            try await app.waitUntil(timeout: 30, "thirty new tabs") { Self.tabs($0).count == 31 }
            let paths = Self.tabPaths(try await app.state())
            #expect(paths.last == fx.path("f29"), "the first thirty won: \(paths.suffix(2))")
            try await Task.sleep(for: .seconds(1))
            #expect(Self.tabs(try await app.state()).count == 31)
        }
    }

    @Test("with no window open, a window opens for what was handed over")
    func noWindowOpensOne() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await app.key("cmd+w")
            try await app.waitUntil("no window is left") { $0.windows.isEmpty }
            try await Self.deliver(app, userData, [fx.path("Alpha"), fx.path("Beta")])
            try await app.waitUntil("one window with the two folders as tabs, the last showing") {
                $0.windows.count == 1 && Self.tabPaths($0) == [fx.path("Alpha"), fx.path("Beta")] && $0.windows[0].activeTab?.index == 1
            }
        }
    }

    @Test("folders that arrive while the app is still launching wait for the session, then open after it")
    func deliveryDuringLaunch() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }

        // a first run leaves a window with two tabs behind
        let first = try await SuperExplorerApp.launch(startPath: fx.path, home: home.path, userData: userData.path)
        do {
            try await first.key("cmd+t")
            try await first.waitUntil("two tabs") { Self.tabs($0).count == 2 }
            try await first.doubleClick(identifier: Self.entry(fx, "Alpha"))
            try await first.waitUntil("the second tab is in Alpha") { Self.tabPaths($0) == [fx.path, fx.path("Alpha")] }
            try await N2_TabsAndWindowsTests.waitForSession(userData, "two tabs saved") {
                N2_TabsAndWindowsTests.sessionWindows($0).first.map { N2_TabsAndWindowsTests.sessionTabs($0).count } == 2
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        // the second launch is handed Beta before its first window exists
        let paths = try String(decoding: JSONEncoder().encode([fx.path("Beta")]), as: UTF8.self)
        try await SuperExplorerApp.withApp(
            startPath: fx.path, home: home.path, userData: userData.path, env: ["SE_E2E_OPEN_ON_LAUNCH": paths]
        ) { app in
            try await app.waitUntil("the session is back, with Beta as a new tab after it") {
                Self.tabPaths($0) == [fx.path, fx.path("Alpha"), fx.path("Beta")] && $0.windows.count == 1
            }
            let state = try await app.state()
            #expect(state.windows[0].activeTab?.index == 2, "the new tab shows")
            let launch = state.feature("openFromOutside")
            #expect(launch["batches"][0]["queued"].bool == true, "it arrived before the session was back")
            #expect(launch["ready"].bool == true && launch["pending"].int == 0)
        }
    }

    // MARK: a folder you may not read

    @Test("macOS says no: the pane explains it, offers Open Privacy Settings, and every view says the same")
    func protectedFolder() async throws {
        let home = try Fixture.makeHome(["Documents/Taxes.pdf": "x"])
        defer { home.delete() }
        let documents = home.path("Documents")

        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, env: ["SE_FAKE_EPERM": documents]) { app in
            try await app.doubleClick(identifier: "entry:\(documents)")
            let screen = try await Self.waitForEmptyState(app, kind: "protected")
            #expect(screen["message"].string == "Super Explorer can’t open “Documents” because macOS hasn’t given it access.")
            #expect(screen["privacy"].string == "filesAndFolders")
            #expect(screen["hint"].string?.contains("Files & Folders") == true)
            #expect(screen["path"].string == documents)

            // what is on screen is the system's empty state: the sentence and the button are real accessibility elements
            let els = try await app.waitForElement(timeout: 5, "the message") { $0.identifier == "access.message" }
            #expect(els.text == "Super Explorer can’t open “Documents” because macOS hasn’t given it access.")
            let button = try await app.waitForElement(timeout: 5, "the Open Privacy Settings button") { $0.identifier == "access.open-privacy-settings" }
            #expect(button.role == "AXButton" && button.label == "Open Privacy Settings")
            #expect(try await app.element(identifier: "list") == nil, "the list is not on screen: the empty state replaced it")

            // the button opens System Settings ▸ Privacy & Security ▸ Files & Folders (recorded, never opened, under e2e)
            try await app.click(identifier: "access.open-privacy-settings")
            try await app.waitUntil("System Settings was asked for") {
                $0.feature("access")["privacyOpened"].strings == ["x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"]
            }

            // every view of the pane says the same
            for (command, mode) in [("view.as-icons", "icon"), ("view.as-columns", "column"), ("view.as-gallery", "gallery"), ("view.as-list", "list")] {
                #expect(try await app.command(command))
                try await app.waitUntil("\(mode) view with the empty state") { s in
                    s.pane.viewMode == mode && Self.screens(s).contains { $0["message"].string?.contains("“Documents”") == true }
                }
                #expect(try await app.element(identifier: "access.open-privacy-settings") != nil, "\(mode): the button")
            }

            // Back: the folder it came from, with its list again
            try await app.key("cmd+[")
            try await app.waitUntil("back in the home folder") { $0.pane.path == home.path && Self.screens($0).isEmpty }
            _ = try await app.waitForElement(timeout: 5, "the list is back") { $0.identifier == "list" }
        }
    }

    @Test("macOS says no outside the guarded folders: the button goes to Full Disk Access")
    func protectedFolderElsewhere() async throws {
        let fx = try Fixture.make(["Library/Mail/m.txt": "m", "ok.txt": "ok"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, env: ["SE_FAKE_EPERM": fx.path("Library")]) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Library"))
            let screen = try await Self.waitForEmptyState(app, kind: "protected")
            #expect(screen["message"].string == "Super Explorer can’t open “Library” because macOS hasn’t given it access.")
            #expect(screen["privacy"].string == "fullDiskAccess")
            #expect(screen["hint"].string?.contains("Full Disk Access") == true)
            try await app.click(identifier: "access.open-privacy-settings")
            try await app.waitUntil("Full Disk Access was asked for") {
                $0.feature("access")["privacyOpened"].strings == ["x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]
            }
            // ⌘↑ leaves it: the folder above lists normally again
            try await app.key("cmd+up")
            try await app.waitUntil("the listing is back") { $0.pane.path == fx.path && Self.screens($0).isEmpty && $0.pane.visibleNames.contains("ok.txt") }
        }
    }

    @Test("the folder's own permissions say no: plain words, no privacy button")
    func deniedFolder() async throws {
        let fx = try Fixture.make(["Secret/s.txt": "s", "ok.txt": "ok"])
        let home = try Fixture.makeHome()
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fx.path("Secret"))
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fx.path("Secret"))
            fx.delete(); home.delete()
        }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Secret"))
            let screen = try await Self.waitForEmptyState(app, kind: "denied")
            #expect(screen["message"].string == "You don’t have permission to see the contents of “Secret”.")
            #expect(screen["privacy"].isNull)
            #expect(try await app.element(identifier: "access.open-privacy-settings") == nil)
            // and the folder works again the moment it may be read
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fx.path("Secret"))
            try await app.waitUntil(timeout: 8, "the list is back") { $0.pane.visibleNames == ["s.txt"] && Self.screens($0).isEmpty }
        }
    }

    @Test("access given in System Settings: the folder lists by itself when the app comes forward again")
    func accessGivenWhileAway() async throws {
        let home = try Fixture.makeHome(["Documents/Taxes.pdf": "x"])
        let userData = try Self.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let documents = home.path("Documents")

        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: ["SE_FAKE_EPERM": documents]) { app in
            try await app.doubleClick(identifier: "entry:\(documents)")
            _ = try await Self.waitForEmptyState(app, kind: "protected")
            // the user turns the switch on in System Settings: nothing on disk changes, so nothing tells the pane
            try Data().write(to: userData.appendingPathComponent("e2e-fake-eperm-lifted"))
            try await Task.sleep(for: .seconds(1))
            #expect(Self.screens(try await app.state()).contains { $0["kind"].string == "protected" }, "no watcher reports a privacy switch")
            // … and comes back to Super Explorer
            #expect(try await app.command("access.e2e-app-activated"))
            try await app.waitUntil(timeout: 8, "Documents lists") { $0.pane.path == documents && $0.pane.visibleNames == ["Taxes.pdf"] && Self.screens($0).isEmpty }
            #expect(try await app.state().feature("access")["rechecks"].int == 1)
            _ = try await app.waitForElement(timeout: 5, "the list is back") { $0.identifier == "list" }
        }
    }

    // MARK: a folder that vanishes

    @Test("a folder deleted from outside shows “no longer exists” while it waits")
    func goneFolderSaysSo() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path, env: ["SE_VANISHED_SETTLE_MS": "60000"]) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Projects/app"))
            try await app.waitUntil("app is open") { $0.pane.path == fx.path("Projects/app") && $0.pane.visibleNames == ["main.swift"] }
            try fx.remove("Projects/app")
            let screen = try await Self.waitForEmptyState(app, kind: "gone")
            #expect(screen["message"].string == "“app” no longer exists.")
            #expect(screen["privacy"].isNull)
            let state = try await app.state()
            #expect(state.pane.path == fx.path("Projects/app"), "it waits before it moves")
            #expect(state.feature("vanished")["settling"].strings == [fx.path("Projects/app")])
        }
    }

    @Test("a folder deleted from outside: the pane steps back to the nearest folder that exists, with a notice, history replaced")
    func deletedFolderStepsBack() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            for folder in ["Projects", "Projects/app"] {
                try await app.doubleClick(identifier: Self.entry(fx, folder))
                try await app.waitUntil("\(folder) is open") { $0.pane.path == fx.path(folder) && $0.pane.loadState == "loaded" }
            }
            try fx.remove("Projects/app")
            try await app.waitUntil(timeout: 8, "the pane is back in Projects") { $0.pane.path == fx.path("Projects") && Self.screens($0).isEmpty }
            let state = try await app.state()
            #expect(state.pane.visibleNames == ["lib"], "Projects lists what is left: \(state.pane.visibleNames)")
            // the dead entry is gone, and the pane is not in Projects twice in a row (Back would be a step that goes nowhere)
            #expect(state.pane.history == [fx.path, fx.path("Projects")] && state.pane.historyIndex == 1, "\(state.pane.history)")
            #expect(state.pane.canGoForward == false)
            #expect(state.feature("vanished")["notices"].strings == ["“app” was moved or deleted"])
            #expect(state.feature("vanished")["steps"].int == 1)
            _ = try await app.waitForElement(timeout: 3, "the notice") { $0.identifier == "vanished.notice" }

            // Back goes to where the pane was before Projects, not into the dead folder and not to Projects again
            try await app.key("cmd+[")
            try await app.waitUntil("back in the folder before") { $0.pane.path == fx.path && Self.screens($0).isEmpty }
        }
    }

    @Test("a folder deleted together with its parents goes to the nearest folder that survives")
    func deletedWithItsParents() async throws {
        let fx = try Fixture.make(["Deep/a/b/c/f.txt": "f", "Keep/k.txt": "k"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path("Deep/a/b/c"), home: home.path) { app in
            try fx.remove("Deep/a")
            try await app.waitUntil(timeout: 8, "the pane is in Deep") { $0.pane.path == fx.path("Deep") && Self.screens($0).isEmpty }
        }
    }

    @Test("column view: a folder above the pane vanishes — the columns keep their root, and the notice names the folder that went")
    func columnsKeepTheirRoot() async throws {
        let fx = try Fixture.make(["Projects/api-server/src/auth/jwt.ts": "x", "Projects/mobile-app/m.txt": "m", "notes.md": "n"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.key("cmd+3")
            try await app.waitUntil("the column view") { $0.pane.viewMode == "column" && $0.columns.folders.count == 1 }
            for folder in ["Projects", "Projects/api-server", "Projects/api-server/src", "Projects/api-server/src/auth"] {
                try await app.click(identifier: Self.entry(fx, folder))
                try await app.waitUntil("\(folder) open") { $0.columns.folders.last == p(folder) }
            }
            try fx.remove("Projects/api-server")
            // the pane's own folder lists as gone first: the empty state replaces the columns while it settles, then the pane steps
            // up — and the column view that comes back is still rooted at the first folder, not at where the pane landed
            try await app.waitUntil(timeout: 10, "the pane stepped to Projects with its columns") {
                $0.pane.path == p("Projects") && $0.columns.folders == [fx.path, p("Projects")] && Self.screens($0).isEmpty
            }
            // (the column shows the folder's cached listing until the fresh one is in, some 40 ms: X28)
            try await app.waitUntil("the column lists what is left") { $0.columns.names(1) == ["mobile-app"] }
            let state = try await app.state()
            #expect(state.feature("vanished")["notices"].strings == ["“api-server” was moved or deleted"], "the folder that went, not the one the pane was in")
            // every folder of the dead tree left the history with it: Back never walks into one
            #expect(state.pane.history == [fx.path, p("Projects")], "\(state.pane.history)")
        }
    }

    @Test("column view: the pane's own folder renamed from outside is followed, its columns with it")
    func columnsFollowARename() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.key("cmd+3")
            try await app.waitUntil("the column view") { $0.pane.viewMode == "column" && $0.columns.folders.count == 1 }
            // a folder that is selected is only a column; the pane is inside it once something in it is selected
            try await app.click(identifier: Self.entry(fx, "Reports"))
            try await app.waitUntil("Reports has its column") { $0.columns.folders == [fx.path, p("Reports")] }
            try await app.click(identifier: Self.entry(fx, "Reports/q1.txt"))
            try await app.waitUntil("the pane is inside Reports, which is known") {
                $0.pane.path == p("Reports") && $0.pane.selectedNames == ["q1.txt"]
                    && $0.feature("vanished")["identified"].strings.contains(p("Reports"))
            }
            try fx.rename("Reports", to: "Reports 2026")
            try await app.waitUntil(timeout: 10, "the pane follows, with its columns") {
                $0.pane.path == p("Reports 2026") && $0.columns.folders == [fx.path, p("Reports 2026")] && Self.screens($0).isEmpty
            }
            let state = try await app.state()
            #expect(state.feature("vanished")["notices"].strings == ["Followed “Reports” to “Reports 2026”"])
            #expect(state.pane.history == [fx.path, p("Reports 2026")], "the same folder under its new name: \(state.pane.history)")
            #expect(state.columns.names(1) == ["q1.txt"])
        }
    }

    @Test("a folder renamed from outside is followed to its new name")
    func renamedFolderIsFollowed() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            for folder in ["Projects", "Projects/app"] {
                try await app.doubleClick(identifier: Self.entry(fx, folder))
                try await app.waitUntil("\(folder) is open") { $0.pane.path == fx.path(folder) && $0.pane.loadState == "loaded" }
            }
            // back in Projects: Forward leads into app, inside the folder that is about to be renamed
            try await app.key("cmd+[")
            try await app.waitUntil("Projects is open and known") {
                $0.pane.path == fx.path("Projects") && $0.pane.visibleNames == ["app", "lib"] && $0.pane.canGoForward
                    && $0.feature("vanished")["identified"].strings.contains(fx.path("Projects"))
            }
            try fx.rename("Projects", to: "Projects 2026")
            try await app.waitUntil(timeout: 8, "the pane follows") {
                $0.pane.path == fx.path("Projects 2026") && $0.pane.visibleNames == ["app", "lib"] && Self.screens($0).isEmpty
            }
            let state = try await app.state()
            #expect(state.feature("vanished")["notices"].strings == ["Followed “Projects” to “Projects 2026”"])
            // the same folder under another name: the whole history points at it, as after a rename in the app (U1)
            #expect(
                state.pane.history == [fx.path, fx.path("Projects 2026"), fx.path("Projects 2026/app")] && state.pane.historyIndex == 1,
                "\(state.pane.history)")
            try await app.key("cmd+]")
            try await app.waitUntil("Forward still leads into app, under its new path") {
                $0.pane.path == fx.path("Projects 2026/app") && $0.pane.visibleNames == ["main.swift"] && Self.screens($0).isEmpty
            }
        }
    }

    /// X28 — a project's folder gets another name in a terminal while tabs are deep inside it. They were thrown out to the folder above it
    /// ("moved or deleted", no way Back), and what the app remembers of the folder stayed at the old name.
    @Test("a folder above the panes' is renamed from outside: every tab goes along, and so does all that is remembered of it")
    func everythingFollowsARenameFromOutside() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }
        let settings = userData.appendingPathComponent("settings")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        func save(_ name: String, _ json: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: json).write(to: settings.appendingPathComponent("\(name).json"))
        }
        // the apps of Projects, the folder new tabs open in, a terminal setup that was saved there
        try save("launcher", ["sets": [fx.path("Projects"): ["inherit": true, "items": [LauncherWorld.item("calc", LauncherWorld.calculator)]] as [String: Any]]])
        try save("preferences", ["newWindows": "folder", "folder": fx.path("Projects/lib")])
        let panes: [[String: Any]] = [["path": fx.path("Projects/app"), "viewMode": "list"], ["path": fx.path("Projects/app"), "viewMode": "terminal", "partner": 0]]
        try save("terminal-setups", ["version": 1, "items": [["id": "one", "name": "app", "tab": ["layout": "right", "activePane": 0, "panes": panes] as [String: Any]] as [String: Any]]])

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            for folder in ["Projects", "Projects/app"] {
                try await app.doubleClick(identifier: Self.entry(fx, folder))
                try await app.waitUntil("\(folder) is open") { $0.pane.path == fx.path(folder) && $0.pane.loadState == "loaded" }
            }
            try await app.chooseView("Icons")  // …and the view this folder has from now on
            try await app.waitUntil("app shows icons") { $0.pane.viewMode == "icon" }
            #expect(try await app.state().feature("launcher")["bar"]["setFolder"].string == fx.path("Projects"))
            try await app.key("cmd+t")
            try await app.waitUntil("both tabs are known") { state in
                Self.tabPaths(state) == [fx.path("Projects/app"), fx.path("Projects/lib")]
                    && [fx.path("Projects/app"), fx.path("Projects/lib")].allSatisfy(state.feature("vanished")["identified"].strings.contains)
            }

            try fx.rename("Projects", to: "Work")
            try await app.waitUntil(timeout: 10, "both tabs go along") {
                Self.tabPaths($0) == [fx.path("Work/app"), fx.path("Work/lib")] && $0.pane.visibleNames == ["lib.swift"] && Self.screens($0).isEmpty
            }
            #expect(Set(try await app.state().feature("vanished")["notices"].strings) == ["Followed “Projects” to “Work”"])
            try await app.key("ctrl+tab")
            try await app.waitUntil("the first tab, with its history and its apps") {
                $0.pane.path == fx.path("Work/app") && $0.pane.history == [fx.path, fx.path("Work"), fx.path("Work/app")]
                    && $0.feature("launcher")["bar"]["setFolder"].string == fx.path("Work")
            }
            #expect(try await app.state().feature("settings")["folder"].string == fx.path("Work/lib"), "new windows and tabs open where the folder is now")
            let setups = try String(contentsOf: settings.appendingPathComponent("terminal-setups.json"), encoding: .utf8).replacingOccurrences(of: "\\/", with: "/")
            #expect(setups.contains(fx.path("Work/app")) && !setups.contains(fx.path("Projects/app")), "\(setups)")

            // out to a folder that is shown as a list, and in again: it has its own view
            try await app.key("cmd+up")
            try await app.waitUntil("Work") { $0.pane.path == fx.path("Work") && $0.pane.selectedNames == ["app"] }
            try await app.key("cmd+up")
            try await app.waitUntil("out of it") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Work"] }
            try await app.chooseView("List")
            for (folder, view) in [("Work", "list"), ("Work/app", "icon")] {
                try await app.doubleClick(identifier: Self.entry(fx, folder))
                try await app.waitUntil("\(folder) as \(view)") { $0.pane.path == fx.path(folder) && $0.pane.viewMode == view }
            }
        }
    }

    @Test("every tab on the dead folder moves, each with its own history")
    func everyPaneOnTheDeadFolderMoves() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Projects/app"))
            try await app.waitUntil("app is open") { $0.pane.path == fx.path("Projects/app") }
            try await app.key("cmd+t")  // a second tab on the same folder
            try await app.waitUntil("two tabs on app") { Self.tabPaths($0) == [fx.path("Projects/app"), fx.path("Projects/app")] }
            try fx.remove("Projects/app")
            try await app.waitUntil(timeout: 10, "both tabs are in Projects") { Self.tabPaths($0) == [fx.path("Projects"), fx.path("Projects")] }
        }
    }

    @Test("a pane the app itself already moved is left alone")
    func aPaneThatLeftIsNotMovedAgain() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path, env: ["SE_VANISHED_SETTLE_MS": "1500"]) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Projects/app"))
            try await app.waitUntil("app is open") { $0.pane.path == fx.path("Projects/app") && $0.pane.visibleNames == ["main.swift"] }
            try fx.remove("Projects/app")
            _ = try await Self.waitForEmptyState(app, kind: "gone")
            // the user (or the journal's follow) takes the pane elsewhere before the settle is over
            try await app.key("cmd+up")
            try await app.waitUntil("up in Projects") { $0.pane.path == fx.path("Projects") && Self.screens($0).isEmpty }
            let history = try await app.state().pane.history
            try await Task.sleep(for: .seconds(2.5))  // the settle ends
            let state = try await app.state()
            #expect(state.pane.path == fx.path("Projects") && state.pane.history == history, "nothing moved again: \(state.pane.history)")
            #expect(state.feature("vanished")["notices"].strings.isEmpty, "and nothing was announced")
            #expect(state.feature("vanished")["steps"].int == 0)
        }
    }

    @Test("a folder the app itself renames is U1's business: the other tab follows at once, and nothing here moves or says anything")
    func theAppsOwnRenameIsLeftToFollowMoves() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path) { app in
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab") { $0.focusedWindow?.tabs.count == 2 && $0.focusedWindow?.activeTab?.index == 1 }
            try await app.doubleClick(identifier: Self.entry(fx, "Reports"))
            try await app.waitUntil("tab 1 is inside Reports") { $0.pane.path == fx.path("Reports") && $0.pane.visibleNames == ["q1.txt"] }
            try await app.key("cmd+shift+[")
            try await app.waitUntil("tab 0 shows") { $0.focusedWindow?.activeTab?.index == 0 }

            try await app.click(identifier: Self.entry(fx, "Reports"))
            try await app.waitUntil("Reports is selected") { $0.pane.selectedNames == ["Reports"] }
            try await app.key("return")
            try await app.waitUntil("the rename field is up") { $0.feature("fileops")["rename"]["path"].string != nil }
            try await app.type("Reports 2026")
            try await app.key("return")
            try await app.waitUntil("tab 1 followed the rename") { $0.focusedWindow?.tabs[1].activePane?.path == fx.path("Reports 2026") }

            // well past the settle: the vanished feature never stepped, announced nothing, and tab 1 is where the journal put it
            try await Task.sleep(for: .seconds(1.5))
            let state = try await app.state()
            #expect(state.focusedWindow?.tabs[1].activePane?.path == fx.path("Reports 2026"))
            #expect(state.feature("vanished")["steps"].int == 0 && state.feature("vanished")["notices"].strings.isEmpty)
        }
    }

    @Test("a folder that comes back before the settle ends stays where it is")
    func aFolderThatComesBack() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path, env: ["SE_VANISHED_SETTLE_MS": "1500"]) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Projects/app"))
            try await app.waitUntil("app is open") { $0.pane.path == fx.path("Projects/app") && $0.pane.visibleNames == ["main.swift"] }
            try await app.waitUntil("app is known") { $0.feature("vanished")["identified"].strings.contains(fx.path("Projects/app")) }
            let reads = try await app.state().feature("vanished")["identityReads"].int ?? 0
            try fx.remove("Projects/app")
            _ = try await Self.waitForEmptyState(app, kind: "gone")
            try fx.write("Projects/app/again.txt", "back")  // an editor's atomic save, `git checkout`: delete + recreate
            try await Task.sleep(for: .seconds(2.5))
            try await app.waitUntil(timeout: 8, "the folder lists again, in place") {
                $0.pane.path == fx.path("Projects/app") && $0.pane.visibleNames == ["again.txt"] && Self.screens($0).isEmpty
            }
            #expect(try await app.state().feature("vanished")["steps"].int == 0)

            // the folder at the path is ANOTHER folder now (a new inode): it is asked about again, so a rename of it is still followed
            try await app.waitUntil(timeout: 8, "the new folder is known") {
                ($0.feature("vanished")["identityReads"].int ?? 0) > reads
                    && $0.feature("vanished")["identified"].strings.contains(fx.path("Projects/app"))
            }
            try fx.rename("Projects/app", to: "Projects/app-renamed")
            try await app.waitUntil(timeout: 12, "the pane follows the new folder") {
                $0.pane.path == fx.path("Projects/app-renamed") && $0.pane.visibleNames == ["again.txt"]
            }
            #expect(try await app.state().feature("vanished")["notices"].strings == ["Followed “app” to “app-renamed”"])
        }
    }

    @Test("a folder replaced twice in a row lists again both times")
    func aFolderReplacedTwice() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path, env: ["SE_VANISHED_SETTLE_MS": "1200"]) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Projects/app"))
            try await app.waitUntil("app is open") { $0.pane.path == fx.path("Projects/app") && $0.pane.visibleNames == ["main.swift"] }
            // a build that wipes its output folder and makes it again, twice in a row: the pane never ends up saying "no longer
            // exists" beside a folder that is there, and is never stepped away. (The folder's own watch reports the new folder, so
            // this does not prove the host's own re-read — the fallback for a watch that stays quiet; it proves the two never fight.)
            for round in 1...2 {
                try fx.remove("Projects/app")
                _ = try await Self.waitForEmptyState(app, kind: "gone")
                try FileManager.default.createDirectory(atPath: fx.path("Projects/app"), withIntermediateDirectories: true)
                try await app.waitUntil(timeout: 20, "the folder lists again, in place (round \(round))") {
                    $0.pane.path == fx.path("Projects/app") && $0.pane.loadState == "loaded" && $0.pane.visibleNames.isEmpty && Self.screens($0).isEmpty
                }
            }
            let state = try await app.state()
            #expect(state.feature("vanished")["steps"].int == 0 && state.feature("vanished")["notices"].strings.isEmpty)
        }
    }

    @Test("the app's own move to another disk is never stepped away from: the pane waits for the journal")
    func theAppsOwnMoveToAnotherDiskIsWaitedFor() async throws {
        let volume = try TestVolume.mount()
        defer { volume.unmount() }
        // the disk's own spelling of the mount point (`/private/tmp/…`): what a pane on it says
        let disk = try #require(realpath(volume.path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        let fx = try Fixture.make(["Projects/app/main.swift": "x", "Projects/lib/lib.swift": "x", "big.bin": .sized(2 * 1024 * 1024)])
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }
        // 2 MiB at 256 KiB a step, 600 ms a step: the move runs for about five seconds
        let env = ["SE_COPY_THROTTLE_MS": "600", "SE_PASTEBOARD": "se.test.\(UUID().uuidString.prefix(8))"]

        try await SuperExplorerApp.withApp(startPath: fx.path("Projects/app"), home: home.path, userData: userData.path, env: env) { app in
            try await app.waitUntil("app is known") { $0.feature("vanished")["identified"].strings.contains(fx.path("Projects/app")) }
            // tab 1: the fixture, big.bin copied; tab 2: the other disk, Move Item Here
            try await Self.deliver(app, userData, [fx.path])
            try await app.waitUntil("a tab on the fixture") { Self.tabPaths($0).last == fx.path && $0.focusedWindow?.activeTab?.index == 1 }
            try await app.click(identifier: Self.entry(fx, "big.bin"))
            try await app.waitUntil("big.bin is selected") { $0.pane.selectedNames == ["big.bin"] }
            try await app.key("cmd+c")
            try await Self.deliver(app, userData, [volume.path])
            try await app.waitUntil("a tab on the other disk") { Self.tabPaths($0).last == disk && $0.focusedWindow?.activeTab?.index == 2 }
            #expect(try await app.command("file.move-here"))
            try await app.waitUntil("the move runs") { $0.feature("transfers")["transfers"].array.contains { $0["kind"].string == "move" } }

            // meanwhile the folder of tab 0 goes: while the app is moving files nobody steps away from anything
            try fx.remove("Projects/app")
            try await app.waitUntil(timeout: 8, "the step was put off") { ($0.feature("vanished")["heldForMoves"].int ?? 0) >= 1 }
            var state = try await app.state()
            #expect(state.feature("transfers")["transfers"].array.contains { $0["kind"].string == "move" }, "the move is still running")
            #expect(Self.tabPaths(state)[0] == fx.path("Projects/app") && state.feature("vanished")["steps"].int == 0, "tab 0 waits: \(Self.tabPaths(state))")

            // the move is over (its journal entry said nothing about this folder): now the pane steps
            try await app.waitUntil(timeout: 30, "the move is over and tab 0 stepped to Projects") {
                $0.feature("transfers")["transfers"].array.isEmpty && Self.tabPaths($0)[0] == fx.path("Projects")
            }
            state = try await app.state()
            #expect(state.feature("vanished")["notices"].strings == ["“app” was moved or deleted"])
            #expect(FileManager.default.fileExists(atPath: disk + "/big.bin") && !FileManager.default.fileExists(atPath: fx.path("big.bin")))
        }
    }

    @Test("the notice is one line in the middle of the file area, beside the preview pane, whatever the folder is called")
    func theNoticeFitsTheFileArea() async throws {
        let long = "A folder with a very long name " + String(repeating: "that goes on and on ", count: 8) + "to the end"
        let fx = try Fixture.make(["Projects/\(long)/f.txt": "x", "Projects/lib/lib.swift": "x"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }

        try await SuperExplorerApp.withApp(startPath: fx.path("Projects/\(long)"), home: home.path) { app in
            try await app.waitUntil("the preview pane shows") { $0.feature("preview")["shown"].bool == true }
            try fx.remove("Projects/\(long)")
            try await app.waitUntil(timeout: 8, "the pane is back in Projects") { $0.pane.path == fx.path("Projects") && Self.screens($0).isEmpty }
            let notice = try await app.waitForElement(timeout: 3, "the notice") { $0.identifier == "vanished.notice" }
            // the file area is what the sidebar and the preview pane leave; the status bar is at its foot
            let sidebar = try #require(try await app.element(identifier: "sidebar")).frame
            let preview = try #require(try await app.element(identifier: "preview.pane")).frame
            let statusText = try #require(try await app.element(identifier: "status.item-count")).frame
            #expect(notice.frame.height < 22, "one line, the middle of the name cut out: \(notice.frame)")
            #expect(notice.frame.minX >= sidebar.maxX + 16 && notice.frame.maxX <= preview.minX - 16, "beside the sidebar and the preview pane: \(notice.frame)")
            #expect(abs(notice.frame.midX - (sidebar.maxX + preview.minX) / 2) < 12, "in the middle of the file area: \(notice.frame)")
            #expect(notice.frame.maxY < statusText.minY, "above the status bar: \(notice.frame)")
            #expect(notice.text.hasPrefix("“A folder with a very long name") && notice.text.hasSuffix("was moved or deleted"))
        }
    }

    // MARK: pictures

    @Test("Pictures: the empty states and the notice, light and dark", .needsAwakeDisplay, arguments: [Appearance.light, Appearance.dark])
    func pictures(appearance: Appearance) async throws {
        let suffix = appearance == .dark ? "-dark" : ""
        let home = try Fixture.makeHome(["Documents/Taxes.pdf": "x"])
        let fx = try Fixture.make(["Secret/s.txt": "s", "Projects/app/main.swift": "x", "Projects/lib/lib.swift": "x", "Reports/q1.txt": "q"])
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fx.path("Secret"))
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fx.path("Secret"))
            home.delete(); fx.delete()
        }

        func shot(_ app: SuperExplorerApp, _ name: String) async throws {
            try await app.screenshot(name)
            let method = await app.lastScreenshotMethod
            #expect(method == .compositor || Display.flatScreenshotsAllowed, "the picture has no Liquid Glass in it")
        }

        // macOS says no (the Documents prompt was declined)
        try await SuperExplorerApp.withApp(
            startPath: home.path, home: home.path, appearance: appearance, env: ["SE_FAKE_EPERM": home.path("Documents")]
        ) { app in
            try await app.doubleClick(identifier: "entry:\(home.path("Documents"))")
            _ = try await Self.waitForEmptyState(app, kind: "protected")
            _ = try await app.waitForElement(timeout: 5, "the button") { $0.identifier == "access.open-privacy-settings" }
            try await shot(app, "R1-no-access\(suffix)")
        }
        // the folder's own permissions
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Secret"))
            _ = try await Self.waitForEmptyState(app, kind: "denied")
            _ = try await app.waitForElement(timeout: 5, "the message") { $0.identifier == "access.message" }
            try await shot(app, "R1-no-permission\(suffix)")
        }
        // the folder is gone, and then the pane steps back with a notice
        try await SuperExplorerApp.withApp(
            startPath: fx.path("Projects"), home: home.path, appearance: appearance, env: ["SE_VANISHED_SETTLE_MS": "4000"]
        ) { app in
            try await app.doubleClick(identifier: Self.entry(fx, "Projects/app"))
            try await app.waitUntil("app is open") { $0.pane.path == fx.path("Projects/app") && $0.pane.visibleNames == ["main.swift"] }
            try fx.remove("Projects/app")
            _ = try await Self.waitForEmptyState(app, kind: "gone")
            _ = try await app.waitForElement(timeout: 5, "the message") { $0.identifier == "access.message" }
            try await shot(app, "R1-folder-gone\(suffix)")
            try await app.waitUntil(timeout: 10, "the pane stepped back") { $0.pane.path == fx.path("Projects") }
            _ = try await app.waitForElement(timeout: 3, "the notice") { $0.identifier == "vanished.notice" }
            try await shot(app, "R1-notice\(suffix)")
        }
    }

    // MARK: split panes (SP1)

    @Test("a split tab: a rename of the folder one pane shows takes the pane deeper inside it along")
    func aSplitTabFollowsARenameTogether() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await SplitViewTests.waitForLayout(app, "right", panes: 2)
            // pane 1 goes deeper (its turn comes first), pane 2 stops at the folder that will be renamed
            try await SplitViewTests.click(app, fx.path("Projects"), inPane: 1, count: 2)
            try await app.waitUntil("pane 1 is in Projects") { $0.focusedWindow!.activeTab!.panes[0].path == fx.path("Projects") }
            try await SplitViewTests.click(app, fx.path("Projects/app"), inPane: 1, count: 2)
            try await SplitViewTests.click(app, fx.path("Projects"), inPane: 2, count: 2)
            try await app.waitUntil("both folders are open and known") { s in
                s.focusedWindow!.activeTab!.panes.map(\.path) == [fx.path("Projects/app"), fx.path("Projects")]
                    && s.feature("vanished")["identified"].strings.contains(fx.path("Projects/app"))
                    && s.feature("vanished")["identified"].strings.contains(fx.path("Projects"))
            }

            // pane 2 shows a search's results, so its listing never says "gone": only the deeper pane steps, and it has to learn
            // from its neighbour that the folder above it was renamed (without this the two race, and the deeper one can win)
            try await app.searchFor("lib")
            #expect(try await SplitViewTests.activeNumber(app) == 2)

            try FileManager.default.moveItem(atPath: fx.path("Projects"), toPath: fx.path("Work"))
            try await app.waitUntil("both panes followed") {
                $0.focusedWindow!.activeTab!.panes.map(\.path) == [fx.path("Work/app"), fx.path("Work")]
            }
            let vanished = try await app.state().feature("vanished")
            #expect(vanished["notices"].strings == ["Followed “Projects” to “Work”"], "said once")
            #expect(vanished["steps"].int == 2)
        }
    }

    @Test("a split tab: Tab takes the keyboard into a pane that cannot be read and out of it again")
    func tabWalksThroughAPaneThatCannotBeRead() async throws {
        let home = try Fixture.makeHome(["Documents/Taxes.pdf": "x", "notes.txt": "n"])
        let userData = try Self.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let documents = home.path("Documents")

        try await SuperExplorerApp.withApp(
            startPath: home.path, home: home.path, userData: userData.path, env: ["SE_FAKE_EPERM": documents]
        ) { app in
            try await app.key("ctrl+cmd+2")
            try await SplitViewTests.waitForLayout(app, "right", panes: 2)
            try await SplitViewTests.click(app, documents, inPane: 2, count: 2)
            try await Self.waitForEmptyState(app, kind: "protected")
            // the list that had the keyboard is gone: the empty state holds it for its pane
            try await app.waitUntil("pane 2 keeps the keyboard") { $0.feature("split")["keyboardPane"].int == 2 }

            for expected in [1, 2, 1, 2] {
                #expect(try await app.key("tab") == "router")
                try await app.waitUntil("Tab went to pane \(expected), with the keyboard") {
                    $0.feature("split")["active"].int == expected && $0.feature("split")["keyboardPane"].int == expected
                }
            }

            // a folder handed over now opens in a tab of its own: the split tab stays as it is
            try await Self.deliver(app, userData, [home.path])
            try await app.waitUntil("a new tab with one pane") {
                Self.tabs($0).count == 2 && $0.focusedWindow?.activeTab?.panes.count == 1 && $0.pane.path == home.path
            }
            #expect(try await Self.tabs(app.state())[0].panes.map(\.path) == [home.path, documents])
        }
    }

    @Test("four panes in a small window: the button that gives access is inside the pane")
    func theEmptyStateFitsASmallPane() async throws {
        let home = try Fixture.makeHome(["Documents/Taxes.pdf": "x"])
        defer { home.delete() }
        let documents = home.path("Documents")

        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, env: ["SE_FAKE_EPERM": documents]) { app in
            let screen = try #require(try await app.state().screens.first)
            try await app.key("ctrl+cmd+4")
            try await SplitViewTests.waitForLayout(app, "quad", panes: 4)
            // smaller than the panes' minimum: the window settles at what four panes need
            _ = try await app.setFrame(CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 660, height: 440))
            try await SplitViewTests.click(app, documents, inPane: 1, count: 2)
            try await Self.waitForEmptyState(app, kind: "protected")

            try await app.waitUntil("the window has settled") { ($0.focusedWindow?.width ?? 0) >= 690 }
            let pane = try await SplitViewTests.paneFrame(app, 1)
            let button = try await app.waitForElement("the button") { $0.identifier == "access.open-privacy-settings" }
            #expect(pane.insetBy(dx: -1, dy: -1).contains(button.frame), "button \(button.frame) in pane \(pane)")
            let message = try await app.waitForElement("the sentence") { $0.identifier == "access.message" }
            #expect(pane.insetBy(dx: -1, dy: -1).contains(message.frame), "message \(message.frame) in pane \(pane)")
        }
    }
}
