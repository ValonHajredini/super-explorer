import E2EKit
import Foundation
import Testing

/// X8 — Double-click a folder on the Desktop and it opens in Super Explorer. The real Finder is never touched: under `SE_E2E=1` the
/// bridge to Finder is a fake the test drives with `<userData>/e2e-finder.json` (command `finder-takeover.e2e`), and the login item is
/// a fake too. What only a hand check covers: the real Desktop double-click, the system's Automation question, ⌥ on a real keyboard and
/// the real "Super Explorer in front" (measured by hand, see CLAUDE.md).
@Suite("X8 · Open folders from the Desktop and Finder in Super Explorer", .serialized)
struct X8_DesktopTakeoverTests {
    static let tree: [String: Fixture.Node] = ["Alpha/a.txt": "a", "Beta/b.txt": "b", "notes.txt": "notes"]

    static func makeUserData(enabled: Bool = false) throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-x8-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("settings"), withIntermediateDirectories: true)
        if enabled {
            try Data(#"{"takesOverFinderFolders": true}"#.utf8).write(to: url.appendingPathComponent("settings/preferences.json"))
        }
        return url
    }

    /// Steps for the fake Finder (see `FinderTakeoverFeature`).
    static func fake(_ app: SuperExplorerApp, _ userData: URL, _ steps: [[String: Any]]) async throws {
        try JSONSerialization.data(withJSONObject: steps).write(to: userData.appendingPathComponent("e2e-finder.json"))
        #expect(try await app.command("finder-takeover.e2e"))
    }

    static func takeover(_ state: AppState) -> JSONValue { state.feature("finderTakeover") }
    static func closed(_ state: AppState) -> [Int] { takeover(state)["fake"]["closed"].array.compactMap(\.int) }
    static func windowIDs(_ state: AppState) -> [Int] { takeover(state)["fake"]["windows"].array.compactMap { $0["id"].int } }
    static func left(_ state: AppState) -> [String: String] {
        Dictionary(uniqueKeysWithValues: takeover(state)["left"].array.compactMap { l in l["id"].int.map { (String($0), l["reason"].string ?? "") } })
    }
    /// The folder each window shows (its selected tab's), one per window — a taken folder is a window of its own (X9).
    static func shown(_ state: AppState) -> [String] { state.windows.compactMap { $0.activeTab?.activePane?.path } }
    static func tabPaths(_ state: AppState) -> [String] { state.focusedWindow?.tabs.compactMap { $0.activePane?.path } ?? [] }

    static func openSettings(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.key("cmd+,")
        try await app.waitUntil("the Settings window is open") { $0.feature("settings")["isOpen"].bool == true }
        let number = try #require(try await app.state().feature("settings")["windowNumber"].int)
        let settings = app.overlay(number)
        try await settings.waitForElement(identifier: "settings.finder-takeover")
        return settings
    }

    static func isOn(_ settings: SuperExplorerApp.OverlayWindow, _ identifier: String) async throws -> Bool {
        let element = try await settings.elements().first { $0.identifier == identifier && $0.role == "AXCheckBox" }
        return try #require(element, "no checkbox \(identifier)").value == "1"
    }

    static func waitForCheckbox(_ settings: SuperExplorerApp.OverlayWindow, _ identifier: String, _ on: Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while try await isOn(settings, identifier) != on {
            if Date() > deadline { throw E2EError.timeout("\(identifier) did not become \(on ? "ticked" : "unticked")") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A moment in which nothing is meant to happen (a negative needs some waiting; the ticks are the clock when the watch runs).
    static func quietMoment(_ milliseconds: Int = 700) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    @Test("Off by default: Finder is left alone. Ticking the box takes over new windows only — the ones already open stay in Finder")
    func offByDefaultThenOn() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData()
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let state = try await app.state()
            #expect(Self.takeover(state)["enabled"].bool == false)
            // Finder is in front and opens a window on a folder: nothing happens, the setting is off
            try await Self.fake(app, userData, [["op": "front", "value": true], ["op": "open", "id": 101, "path": fx.path("Alpha") + "/"]])
            try await Self.quietMoment()
            let idle = try await app.state()
            #expect(Self.closed(idle).isEmpty && Self.windowIDs(idle) == [101] && Self.tabPaths(idle) == [fx.path])
            #expect(Self.takeover(idle)["watching"].bool == false && Self.takeover(idle)["fake"]["accessAsks"].int == 0)

            // tick the box: macOS is asked once for the permission to control Finder, and the window that was open stays in Finder
            let settings = try await Self.openSettings(app)
            #expect(try await Self.isOn(settings, "settings.finder-takeover") == false)
            try await settings.click(identifier: "settings.finder-takeover")
            try await app.waitUntil("the takeover watches") { Self.takeover($0)["watching"].bool == true }
            #expect(try await app.state().feature("finderTakeover")["fake"]["accessAsks"].int == 1)
            try await app.waitUntil("the choice is saved") {
                $0.feature("finderTakeover")["enabled"].bool == true
            }
            let saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: userData.appendingPathComponent("settings/preferences.json")))) as? [String: Any]
            #expect(saved?["takesOverFinderFolders"] as? Bool == true)
            try await Self.quietMoment()
            let afterTick = try await app.state()
            #expect(Self.closed(afterTick).isEmpty, "the window that was already open is not touched")
            #expect(Self.windowIDs(afterTick) == [101])

            // a NEW window on a real folder: closed, and the folder opens here in a NEW WINDOW (as Finder opens one), in front
            try await Self.fake(app, userData, [["op": "open", "id": 102, "path": fx.path("Beta") + "/"]])
            try await app.waitUntil("Beta opened as a window and Finder's window was closed") {
                Self.shown($0).contains(fx.path("Beta")) && Self.closed($0) == [102]
            }
            let done = try await app.state()
            #expect(done.windows.count == 2 && Self.tabPaths(done) == [fx.path("Beta")] && done.focusedWindow?.tabs.count == 1, "a window of its own, not a tab")
            #expect(Set(Self.shown(done)) == [fx.path, fx.path("Beta")] && done.focusedWindow?.isFocused == true)
            #expect(Self.windowIDs(done) == [101], "the older window is still in Finder")
            #expect(Self.takeover(done)["taken"].array.count == 1 && Self.takeover(done)["activations"].int == 1)
            #expect(done.feature("openFromOutside")["batches"].array.count == 1, "it came in through the same door as a Dock drop")
            // X9: Finder is asked about the one new window, not for the whole list again (the one list of the watch is the baseline)
            #expect(done.feature("finderTakeover")["fake"]["targetCalls"].int == 1 && done.feature("finderTakeover")["fake"]["listCalls"].int == 1)
        }
    }

    @Test("What stays in Finder: no folder, the Trash, ⌥ held, windows Super Explorer asked for, and windows that were already there")
    func leftInFinder() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            // a window is already open when Finder comes to the front
            try await Self.fake(app, userData, [["op": "existing", "id": 50, "path": fx.path("Alpha") + "/"], ["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }

            // Recents / AirDrop (no folder) and the Trash
            try await Self.fake(app, userData, [["op": "open", "id": 201], ["op": "open", "id": 202, "path": "/Users/someone/.Trash/"]])
            try await app.waitUntil("both were looked at") { Self.left($0).count == 2 }
            #expect(Self.left(try await app.state()) == ["201": "noFolder", "202": "trash"])

            // an old window that comes into view later (another Space, un-minimised): its number is below the watch's
            try await Self.fake(app, userData, [["op": "existing", "id": 10, "path": fx.path("Beta") + "/"]])
            try await Self.quietMoment(500)

            // ⌥ held while the folder opens: the escape hatch (the ticks have to see it first)
            let before = try await app.state().feature("finderTakeover")["ticks"].int ?? 0
            try await Self.fake(app, userData, [["op": "option", "value": true]])
            try await app.waitUntil("two ticks saw ⌥") { ($0.feature("finderTakeover")["ticks"].int ?? 0) >= before + 2 }
            try await Self.fake(app, userData, [["op": "open", "id": 203, "path": fx.path("Beta") + "/"], ["op": "option", "value": false]])
            try await app.waitUntil("the ⌥ window was looked at") { Self.left($0)["203"] != nil }
            #expect(Self.left(try await app.state())["203"] == "optionHeld")

            // Show in Finder from Super Explorer's own preview pane: the window that opens is the one we asked for
            try await app.click(identifier: "entry:\(fx.path("notes.txt"))")
            try await app.waitUntil("notes.txt is selected") { $0.pane.selectedNames == ["notes.txt"] }
            let popups = try await app.state().feature("contextmenu")["popups"].int ?? 0
            try await app.click(label: "More…", role: "AXButton")
            try await app.waitUntil("the More… menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > popups }
            #expect(try await app.menu(["Context Menu", "Show in Finder"]).performed)
            try await app.waitUntil("the app's own request is expected") { Self.takeover($0)["expected"].strings == [fx.path] }
            try await Self.fake(app, userData, [["op": "open", "id": 204, "path": fx.path + "/"]])
            try await app.waitUntil("the requested window was looked at") { Self.left($0)["204"] != nil }
            #expect(Self.left(try await app.state())["204"] == "requestedByApp")
            #expect(Self.takeover(try await app.state())["expected"].strings.isEmpty, "the request is used up")

            // none of that was taken; then an ordinary new window is, once ⌥ has been up for a moment
            let calm = try await app.state()
            #expect(Self.closed(calm).isEmpty && Self.tabPaths(calm) == [fx.path] && Self.takeover(calm)["taken"].array.isEmpty)
            #expect(Self.left(calm)["10"] == nil, "an old window is not even looked at")
            let ticks = calm.feature("finderTakeover")["ticks"].int ?? 0
            // the grace after ⌥ is 1.2 s; a tick is 1/60 s (X9), so 90 ticks are 1.5 s
            try await app.waitUntil("⌥ has been up for a moment") { ($0.feature("finderTakeover")["ticks"].int ?? 0) >= ticks + 90 }
            try await Self.fake(app, userData, [["op": "open", "id": 205, "path": fx.path("Beta") + "/"]])
            try await app.waitUntil("an ordinary window is taken") { Self.closed($0) == [205] && Self.shown($0).contains(fx.path("Beta")) }
            #expect(Set(Self.windowIDs(try await app.state())) == [50, 201, 202, 10, 203, 204])
        }
    }

    @Test("A taken folder opens in a window of its own; one a window already shows brings that window forward instead of a duplicate")
    func takenFolderOpensInAWindow() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await Self.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            try await Self.quietMoment(1500)   // ⌥ was never held; a moment past the escape hatch's grace
            // two folders: two more windows, the last one in front
            try await Self.fake(app, userData, [["op": "open", "id": 801, "path": fx.path("Alpha") + "/"]])
            try await app.waitUntil("Alpha opened") { Self.closed($0) == [801] && $0.windows.count == 2 }
            try await Self.fake(app, userData, [["op": "open", "id": 802, "path": fx.path("Beta") + "/"]])
            try await app.waitUntil("Beta opened") { Self.closed($0) == [801, 802] && $0.windows.count == 3 }
            let three = try await app.state()
            #expect(Set(Self.shown(three)) == [fx.path, fx.path("Alpha"), fx.path("Beta")])
            #expect(three.focusedWindow?.activeTab?.activePane?.path == fx.path("Beta") && three.windows.allSatisfy { $0.tabs.count == 1 })

            // Alpha again (Finder's rule: the window that shows exactly that folder comes forward, no duplicate)
            try await Self.quietMoment(1600)   // two windows on one folder within 1.5 s are one anyway: this is the later one
            try await Self.fake(app, userData, [["op": "open", "id": 803, "path": fx.path("Alpha") + "/"]])
            try await app.waitUntil("Alpha's window came forward and Finder's was closed") {
                Self.closed($0) == [801, 802, 803] && $0.focusedWindow?.activeTab?.activePane?.path == fx.path("Alpha")
            }
            let again = try await app.state()
            #expect(again.windows.count == 3, "no duplicate window")
            // …and the folder the first window shows
            try await Self.fake(app, userData, [["op": "open", "id": 804, "path": fx.path + "/"]])
            try await app.waitUntil("the first window came forward") {
                Self.closed($0) == [801, 802, 803, 804] && $0.focusedWindow?.activeTab?.activePane?.path == fx.path
            }
            #expect(try await app.state().windows.count == 3)
            #expect(Self.takeover(try await app.state())["taken"].array.count == 4)
        }
    }

    @Test("A folder that cannot be opened here leaves Finder's window as it is: the user is never left with nothing (X10: Finder's window is closed only once ours is open)")
    func unopenableFolderStaysInFinder() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await Self.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            try await Self.quietMoment(1500)
            // the folder is gone by the time we try to open it
            try await Self.fake(app, userData, [["op": "open", "id": 811, "path": fx.path("Vanished") + "/"]])
            try await app.waitUntil("Finder keeps the folder") { Self.takeover($0)["leftInFinder"].int == 1 }
            try await Self.quietMoment(300)
            let state = try await app.state()
            #expect(state.windows.count == 1, "no window opened for a folder that is not there")
            #expect(Self.closed(state).isEmpty, "Finder's window was not closed")
            #expect(Self.windowIDs(state) == [811], "Finder still shows it")
            #expect(state.opened.isEmpty, "nothing had to be handed back to Finder")
        }
    }

    @Test("A Finder window that was hidden when the watch began (minimised, another Space) is never taken, even above the visible numbers and when it comes into view")
    func hiddenWindowIsNeverTaken() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            // the newest window of all, minimised: its number is above every number the window server shows
            try await Self.fake(app, userData, [
                ["op": "existing", "id": 50, "path": fx.path("Alpha") + "/"],
                ["op": "hidden", "id": 900, "path": fx.path("Beta") + "/"],
                ["op": "front", "value": true],
            ])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            // a NEW window shows: Finder lists both, only the new one is taken
            try await Self.fake(app, userData, [["op": "open", "id": 901, "path": fx.path("Beta") + "/"]])
            try await app.waitUntil("the new window was taken") { Self.closed($0) == [901] }
            // the minimised one is un-minimised: it is in view now and still not touched
            try await Self.fake(app, userData, [["op": "show", "id": 900]])
            try await Self.quietMoment(800)
            let after = try await app.state()
            #expect(Self.closed(after) == [901], "the hidden window is not closed: \(Self.closed(after))")
            #expect(Set(Self.windowIDs(after)) == [50, 900])
            #expect(Self.takeover(after)["taken"].array.count == 1)
        }
    }

    @Test("Show in Finder from Super Explorer's own menu reaches Finder even when Super Explorer (X7) or another app is the Mac's file viewer")
    func showInFinderReachesFinder() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let ownID = try #require(try await app.state().feature("fileViewer")["ownID"].string)
            try await app.click(identifier: "entry:\(fx.path("notes.txt"))")
            try await app.waitUntil("notes.txt is selected") { $0.pane.selectedNames == ["notes.txt"] }

            func showInFinder() async throws {
                let popups = try await app.state().feature("contextmenu")["popups"].int ?? 0
                try await app.click(label: "More…", role: "AXButton")
                try await app.waitUntil("the More… menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > popups }
                #expect(try await app.menu(["Context Menu", "Show in Finder"]).performed)
            }

            // nobody set the file viewer: Finder is it, the system's own call reaches Finder
            try await showInFinder()
            try await app.waitUntil("one request, by the system's own call") { $0.feature("preview")["revealRoutes"].strings == ["system"] }

            // X7 is on (Super Explorer is the file viewer): the system's call would come back here, so it goes to Finder directly
            try X7_ShowInFinderTests.seed(userData, ownID)
            #expect(try await app.command("access.e2e-app-activated"))
            try await showInFinder()
            try await app.waitUntil("the second request goes to Finder directly") { $0.feature("preview")["revealRoutes"].strings == ["system", "finder"] }

            // ForkLift holds it: the same
            try X7_ShowInFinderTests.seed(userData, X7_ShowInFinderTests.forklift)
            try await showInFinder()
            try await app.waitUntil("the third request goes to Finder directly") { $0.feature("preview")["revealRoutes"].strings == ["system", "finder", "finder"] }

            // each one is a window the takeover expects (it must not close what the user asked to see)
            #expect(Self.takeover(try await app.state())["expected"].strings == [fx.path, fx.path, fx.path])
        }
    }

    @Test("Every failure takes nothing: the window server's list, Finder's list. A window that is really new is still taken once they work")
    func failuresTakeNothing() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            // the window server gives no usable list: no watermark, so no watch — and an old window is certainly not "new"
            try await Self.fake(app, userData, [
                ["op": "existing", "id": 50, "path": fx.path("Alpha") + "/"], ["op": "window-server", "value": "fails"], ["op": "front", "value": true],
            ])
            try await Self.quietMoment()
            try await Self.fake(app, userData, [["op": "open", "id": 60, "path": fx.path("Beta") + "/"]])
            try await Self.quietMoment()
            let failed = try await app.state()
            #expect(Self.takeover(failed)["watching"].bool == false, "no watermark, no watch")
            #expect(Self.closed(failed).isEmpty && Self.tabPaths(failed) == [fx.path] && Self.takeover(failed)["taken"].array.isEmpty)

            // Finder's list fails while a watch runs: nothing is decided
            try await Self.fake(app, userData, [["op": "window-server", "value": "works"], ["op": "list", "value": "fails"], ["op": "front", "value": false]])
            try await Self.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            try await Self.fake(app, userData, [["op": "open", "id": 70, "path": fx.path("Beta") + "/"]])
            try await Self.quietMoment(1500)
            let blind = try await app.state()
            #expect(Self.closed(blind).isEmpty && Self.tabPaths(blind) == [fx.path] && Self.takeover(blind)["taken"].array.isEmpty && Self.left(blind).isEmpty)

            // Finder answers again: the window that really appeared during the watch is taken, the old ones are not
            try await Self.fake(app, userData, [["op": "list", "value": "works"]])
            try await app.waitUntil("window 70 was taken") { Self.closed($0) == [70] && Self.shown($0).contains(fx.path("Beta")) }
            #expect(Set(Self.windowIDs(try await app.state())) == [50, 60])
        }
    }

    @Test("A Finder window listed while no watch runs is old for every later watch (the floor), whatever the window server's highest number says")
    func floorFromAnIdleList() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            // a minimised disk image window, the newest window of all, and a visible one
            try await Self.fake(app, userData, [
                ["op": "existing", "id": 50, "path": fx.path("Alpha") + "/"], ["op": "hidden", "id": 22331, "path": "/Volumes/Disk/"],
                ["op": "front", "value": true],
            ])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            // Finder goes to the back; the watch ends after its grace and Finder's windows are listed once
            try await Self.fake(app, userData, [["op": "front", "value": false]])
            try await app.waitUntil(timeout: 10, "the watch ended") { Self.takeover($0)["watching"].bool == false }
            try await app.waitUntil("the floor is the minimised window's number") { Self.takeover($0)["floor"].int == 22331 }
            // the next watch cannot start below it
            try await Self.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the second watch began") { Self.takeover($0)["watches"].int == 2 }
            #expect(Self.takeover(try await app.state())["watermark"].int == 22331)
            // un-minimised: old
            try await Self.fake(app, userData, [["op": "show", "id": 22331]])
            try await Self.quietMoment(800)
            #expect(Self.closed(try await app.state()).isEmpty)
        }
    }

    @Test("A Finder that has just been (re)launched puts its old windows back with new numbers: none of them is taken")
    func relaunchedFinderIsLeftAlone() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await Self.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            // Finder restarts (`killall Finder`) and restores the window the user had open
            try await Self.fake(app, userData, [["op": "relaunch", "ago": 1.0], ["op": "open", "id": 950, "path": fx.path("Alpha") + "/"]])
            try await Self.quietMoment(900)
            let restored = try await app.state()
            #expect(Self.closed(restored).isEmpty && Self.tabPaths(restored) == [fx.path], "the restored window stays")
            // the dust has settled (the launch was long ago): an ordinary new window is taken again
            try await Self.fake(app, userData, [["op": "relaunch", "ago": 3600], ["op": "open", "id": 951, "path": fx.path("Beta") + "/"]])
            try await app.waitUntil("an ordinary window is taken") { Self.closed($0) == [951] && Self.shown($0).contains(fx.path("Beta")) }
            #expect(Self.windowIDs(try await app.state()) == [950])
        }
    }

    @Test("The real Finder reports no launch date: the kernel's process start time stands in, so a window is taken — and with neither known, or a start under 10 s ago, nothing is")
    func finderWithoutALaunchDate() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await Self.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            // NSRunningApplication.launchDate is nil (as for the real Finder), the process has run for an hour: an ordinary window is taken
            try await Self.fake(app, userData, [
                ["op": "launch-date", "value": "unknown"], ["op": "process-start", "ago": 3600],
                ["op": "open", "id": 960, "path": fx.path("Alpha") + "/"],
            ])
            try await app.waitUntil("the window is taken") { Self.closed($0) == [960] && Self.shown($0).contains(fx.path("Alpha")) }
            // neither known: fail-safe, nothing is taken
            try await Self.fake(app, userData, [["op": "process-start", "value": "unknown"], ["op": "open", "id": 961, "path": fx.path("Beta") + "/"]])
            try await Self.quietMoment(900)
            let unknown = try await app.state()
            #expect(Self.closed(unknown) == [960] && !Self.shown(unknown).contains(fx.path("Beta")), "an unknown start takes nothing")
            // the process only started 2 s ago (a restarted Finder): nothing is taken either
            try await Self.fake(app, userData, [["op": "process-start", "ago": 2], ["op": "open", "id": 962, "path": fx.path("Beta") + "/"]])
            try await Self.quietMoment(900)
            #expect(Self.closed(try await app.state()) == [960])
        }
    }

    @Test("Unticking stops the watch at once; Finder behaves as before")
    func untickStopsAtOnce() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await Self.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { Self.takeover($0)["watching"].bool == true }
            let settings = try await Self.openSettings(app)
            try await Self.waitForCheckbox(settings, "settings.finder-takeover", true)
            try await settings.click(identifier: "settings.finder-takeover")
            try await app.waitUntil("the watch stopped") { Self.takeover($0)["watching"].bool == false && Self.takeover($0)["enabled"].bool == false }
            let stopped = try await app.state().feature("finderTakeover")["ticks"].int
            try await Self.fake(app, userData, [["op": "open", "id": 301, "path": fx.path("Alpha") + "/"]])
            try await Self.quietMoment()
            let after = try await app.state()
            #expect(Self.closed(after).isEmpty && Self.windowIDs(after) == [301] && Self.tabPaths(after) == [fx.path])
            #expect(Self.takeover(after)["ticks"].int == stopped, "no tick runs any more")
        }
    }

    @Test("macOS refuses Finder control: the box stays ticked, a line says so, and a button opens System Settings ▸ Automation")
    func permissionRefused() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let settings = try await Self.openSettings(app)
            try await Self.waitForCheckbox(settings, "settings.finder-takeover", true)
            #expect(try await settings.element(identifier: "settings.finder-takeover.denied") == nil)
            try await Self.fake(app, userData, [["op": "access", "value": "denied"], ["op": "recheck"]])
            try await settings.waitForElement(identifier: "settings.finder-takeover.denied")
            #expect(try await Self.isOn(settings, "settings.finder-takeover"), "the choice is kept")
            try await settings.click(identifier: "settings.finder-takeover.open-automation")
            try await app.waitUntil("System Settings was asked for (recorded under e2e)") { Self.takeover($0)["automationOpened"].int == 1 }
            // allowed in System Settings, back in the app: the line goes
            try await Self.fake(app, userData, [["op": "access", "value": "allowed"]])
            #expect(try await app.command("access.e2e-app-activated"))
            let deadline = Date().addingTimeInterval(5)
            while try await settings.element(identifier: "settings.finder-takeover.denied") != nil {
                if Date() > deadline { throw E2EError.timeout("the refused line stayed") }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    @Test("Open Super Explorer at login follows the system: ticking registers, System Settings changes show, a refusal and an approval are said")
    func loginItem() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData()
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let settings = try await Self.openSettings(app)
            let box = "settings.open-at-login"
            #expect(try await Self.isOn(settings, box) == false)
            try await settings.click(identifier: box)
            try await app.waitUntil("registered") { Self.takeover($0)["loginItem"].string == "on" }
            try await Self.waitForCheckbox(settings, box, true)

            // switched off in System Settings ▸ General ▸ Login Items: the box reads it back when the app comes forward
            try await Self.fake(app, userData, [["op": "login", "value": "off"]])
            #expect(try await app.command("access.e2e-app-activated"))
            try await Self.waitForCheckbox(settings, box, false)

            // macOS wants the user's approval first
            try await Self.fake(app, userData, [["op": "login-next", "value": "needsApproval"]])
            try await settings.click(identifier: box)
            try await settings.waitForElement(identifier: "settings.open-at-login.approval")
            try await settings.click(identifier: "settings.open-at-login.open-settings")
            try await app.waitUntil("Login Items settings opened (recorded)") { $0.feature("finderTakeover")["loginSettingsOpened"].int == 1 }

            // a refusal: said in words, the box stays off
            try await settings.click(identifier: box)   // off
            try await Self.waitForCheckbox(settings, box, false)
            try await Self.fake(app, userData, [["op": "login-fails"]])
            try await settings.click(identifier: box)
            try await settings.waitForElement(identifier: "settings.open-at-login.failure")
            #expect(try await Self.isOn(settings, box) == false)
        }
    }

    @Test("Settings pane with both boxes (screenshot)")
    func screenshot() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try Self.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let settings = try await Self.openSettings(app)
            try await settings.click(identifier: "settings.open-at-login")
            try await Self.waitForCheckbox(settings, "settings.open-at-login", true)
            try await Self.waitForCheckbox(settings, "settings.finder-takeover", true)
            let note = try await settings.element(identifier: "settings.finder-takeover.note")
            #expect(note?.value.contains("Hold ⌥ to keep a folder in Finder.") == true, "\(String(describing: note))")
            try await settings.screenshot("X8-desktop-takeover")
        }
    }
}
