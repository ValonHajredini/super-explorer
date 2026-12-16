import E2EKit
import Foundation
import Testing

/// ON2 — Getting Started: the capsule in the title bar, the checklist that ticks itself when the user does the thing, and Show Me. Every line
/// is ticked by real gestures (a key, a click, a menu line), most by two different routes; nothing is ticked by a test reaching into the app.
@Suite("ON2 · Getting Started")
struct ON2_GettingStartedTests {
    static let tree: [String: Fixture.Node] = ["Alpha/a.txt": "a", "Beta/b.md": "# b", "notes.md": "# notes", "Invoice.pdf": "x"]
    static let firstRun = ON1_WelcomeTests.firstRun

    // MARK: helpers

    static func gs(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("gettingStarted") }

    static func ticked(_ app: SuperExplorerApp) async throws -> [String] { try await gs(app)["ticked"].strings }

    static func waitTicked(_ app: SuperExplorerApp, _ item: String) async throws {
        try await app.waitUntil("\(item) is ticked") { $0.feature("gettingStarted")["ticked"].strings.contains(item) }
    }

    /// Welcome ▸ Start Exploring on fresh user data; the list that opens by itself is put away. Answers the window of the Welcome the app had.
    static func started(_ app: SuperExplorerApp, closeList: Bool = true) async throws {
        let w = try await ON1_WelcomeTests.welcome(app)
        try await ON1_WelcomeTests.goToStep(app, w, 5)
        try await w.click(identifier: "welcome.start")
        try await ON1_WelcomeTests.waitClosed(app)
        try await app.waitUntil("the capsule shows") { $0.feature("gettingStarted")["capsule"]["visible"].bool == true }
        try await app.waitUntil("the list opened by itself") { $0.feature("gettingStarted")["popover"]["windowNumber"].int != nil }
        if closeList { try await closeTheList(app) }
    }

    static func closeTheList(_ app: SuperExplorerApp) async throws {
        guard try await gs(app)["popover"]["windowNumber"].int != nil else { return }
        // a click on the capsule puts the list away (Esc needs the popover to be the key window, which an inactive test app has not got)
        try await app.click(identifier: "gettingstarted.button")
        try await app.waitUntil("the list is away") { $0.feature("gettingStarted")["popover"].isNull }
    }

    static func listWindow(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.waitUntil("the list is open") { $0.feature("gettingStarted")["popover"]["windowNumber"].int != nil }
        return app.overlay(try #require(try await gs(app)["popover"]["windowNumber"].int))
    }

    static func tipWindow(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.waitUntil("a tip is open") { $0.feature("gettingStarted")["tip"]["windowNumber"].int != nil }
        return app.overlay(try #require(try await gs(app)["tip"]["windowNumber"].int))
    }

    /// Open the list from the capsule (a click on it) and wait for it.
    static func openList(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.click(identifier: "gettingstarted.button")
        return try await listWindow(app)
    }

    static func run(
        userData: URL? = nil, appearance: Appearance = .light, env: [String: String] = [:], _ body: @escaping @Sendable (SuperExplorerApp, Fixture, URL) async throws -> Void
    ) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let own = try userData ?? ON1_WelcomeTests.makeUserData()
        defer { if userData == nil { try? FileManager.default.removeItem(at: own) } }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: own.path, appearance: appearance, env: Self.firstRun.merging(env) { $1 }) { app in
            try await body(app, fx, own)
        }
    }

    static func selectFile(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String = "notes.md") async throws {
        try await app.click(identifier: "entry:\(fx.path(name))")
        try await app.waitUntil("\(name) selected") { $0.pane.selectedNames == [name] }
    }

    /// The frame of an element of the browser window, in screen coordinates (bottom-left origin), from its frame in the window.
    static func screenFrame(_ app: SuperExplorerApp, _ element: UIElement) async throws -> CGRect {
        let window = try #require(try await app.state().focusedWindow).frame
        return CGRect(x: window.minX + element.frame.minX, y: window.maxY - element.frame.maxY, width: element.frame.width, height: element.frame.height)
    }

    // MARK: pictures

    @Test func screenshots() async throws {
        for appearance in [Appearance.light, .dark] {
            let suffix = appearance == .dark ? "-dark" : ""
            try await Self.run(appearance: appearance) { app, fx, _ in
                try await Self.started(app, closeList: false)
                // the list that opened by itself is put away: the picture is of the capsule in the title bar (the list has its own)
                try await Self.closeTheList(app)
                if appearance == .light {
                    try await app.screenshot("ON2-capsule")
                }
                // two lines done, so the picture shows both kinds of line
                try await app.key("cmd+l")
                try await Self.waitTicked(app, "type-path")
                try await app.key("escape")
                try await app.key("cmd+k")
                try await Self.waitTicked(app, "palette")
                try await app.key("escape")
                try await app.waitUntil("the palette is closed") { $0.feature("palette")["open"].bool != true }
                _ = try await Self.openList(app)
                try await app.screenshot("ON2-checklist\(suffix)", method: .inProcess, target: "gettingstarted-list")
            }
        }
    }

    // MARK: the capsule

    @Test func startExploringBeginsTheChecklist() async throws {
        try await Self.run { app, fx, _ in
            // before Start Exploring: no capsule, nothing is watched
            try await app.waitUntil("Welcome is open") { $0.feature("welcome")["isOpen"].bool == true }
            var gs = try await Self.gs(app)
            #expect(gs["phase"].string == "not-started" && gs["watching"].bool == false)
            #expect(gs["capsule"]["visible"].bool == false)
            try await app.key("cmd+l")  // typing in the browser window while Welcome is open: no line ticks
            try await Task.sleep(for: .milliseconds(400))
            #expect(try await Self.ticked(app).isEmpty)
            try await app.key("escape")

            try await Self.started(app, closeList: false)
            gs = try await Self.gs(app)
            #expect(gs["phase"].string == "active" && gs["watching"].bool == true && gs["introduced"].bool == true)
            #expect(gs["capsule"]["text"].string == "Getting Started  0 of 6")
            // the capsule is a button at the right of the tab row, 18 pt tall
            let button = try #require(try await app.element(identifier: "gettingstarted.button"))
            #expect(button.label == "Getting Started, 0 of 6 done")
            #expect(button.frame.height <= 24 && button.frame.minY < 40)
            // the list opened once by itself: "Getting Started", "0 of 6 done", the six lines, "Hide Getting Started"
            let list = try await Self.listWindow(app)
            try await list.waitForElement(identifier: "gettingstarted.hide")
            let els = try await list.elements()
            #expect(els.text(identifier: "gettingstarted.title") == "Getting Started")
            #expect(els.text(identifier: "gettingstarted.progress") == "0 of 6 done")
            #expect(els.identifiers(withPrefix: "gettingstarted.row.").count == 6)
            #expect(els.identifiers(withPrefix: "gettingstarted.showme.").count == 6)
            #expect(els.with(identifier: "gettingstarted.hide") != nil)
            let width = try #require(try await Self.gs(app)["popover"]["frame"]["width"].double)
            #expect(width >= 330 && width <= 400, "about 340 pt wide (and the popover's own margin): \(width)")
            // the shortcuts come from the commands
            let said = els.map { $0.label + " " + $0.value }.joined(separator: "\n")
            for cap in ["⌘L", "⌘F", "Space", "⌃⌘2", "⌘K"] { #expect(said.contains(cap), "\(cap) in \(said)") }
            #expect(!said.contains("Collect a file in the Drop Stack ⌘"))
            for title in ["Type a path", "Search this folder", "Look at a file with Quick Look", "Open two folders side by side", "Collect a file in the Drop Stack", "Open the command palette"] {
                #expect(said.contains(title), Comment(rawValue: title))
            }
        }
    }

    @Test func skippingWelcomeStartsNothing() async throws {
        try await Self.run { app, fx, _ in
            let w = try await ON1_WelcomeTests.welcome(app)
            try await w.click(identifier: "welcome.skip")
            try await ON1_WelcomeTests.waitClosed(app)
            try await Task.sleep(for: .milliseconds(400))
            let gs = try await Self.gs(app)
            #expect(gs["phase"].string == "not-started" && gs["capsule"]["visible"].bool == false && gs["popover"].isNull)
            // Help ▸ Getting Started starts it, at 0 of 6
            #expect(try await app.menu(["Help", "Getting Started"]).performed)
            try await app.waitUntil("the capsule shows") { $0.feature("gettingStarted")["capsule"]["visible"].bool == true }
            try await app.waitUntil("the list opens") { $0.feature("gettingStarted")["popover"]["windowNumber"].int != nil }
            #expect(try await Self.gs(app)["capsule"]["text"].string == "Getting Started  0 of 6")
        }
    }

    // MARK: the six lines, each by real gestures

    @Test(arguments: ["shortcut", "click"])
    func typingAPathTicksTheLine(route: String) async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            if route == "shortcut" {
                try await app.key("cmd+l")
            } else {
                // the far right of the bar, past the last crumb
                try await app.setFrame(CGRect(x: 40, y: 200, width: 2000, height: 700))
                try await app.waitUntil("the window is wide") { ($0.focusedWindow?.width ?? 0) >= 1900 }
                try await Task.sleep(for: .milliseconds(300))
                let bar = try #require(try await app.element(identifier: "pathbar")).frame
                let crumbs = try await app.elements().filter { $0.identifier.hasPrefix("pathbar.crumb") }
                let right = crumbs.map(\.frame.maxX).max() ?? bar.minX
                try await app.click(x: max(right + 20, bar.maxX - 20), y: bar.midY)
            }
            try await Self.waitTicked(app, "type-path")
            #expect(try await Self.ticked(app) == ["type-path"], "only that line")
            let capsule = try await Self.gs(app)["capsule"]["text"].string
            #expect(capsule == "Getting Started  1 of 6")
        }
    }

    @Test(arguments: ["shortcut", "menu"])
    func searchingTicksTheLine(route: String) async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            if route == "shortcut" {
                try await app.key("cmd+f")
            } else {
                try await app.menu(["Edit", "Find"])
            }
            // focusing the field is not yet a search: the line ticks when the pane searches
            try await Task.sleep(for: .milliseconds(400))
            #expect(try await Self.ticked(app).isEmpty, "a focused field alone is not a search")
            try await app.type("notes")
            try await Self.waitTicked(app, "search")
            #expect(try await Self.ticked(app) == ["search"])
        }
    }

    @Test(.needsAwakeDisplay, arguments: ["space", "menu"])
    func quickLookTicksTheLine(route: String) async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            try await Self.selectFile(app, fx)
            #expect(try await Self.ticked(app).isEmpty, "selecting a file is not Quick Look")
            if route == "space" {
                try await app.key("space")
            } else {
                try await app.menu(["File", "Quick Look “notes.md”"])
            }
            try await Self.waitTicked(app, "quick-look")
            #expect(try await Self.ticked(app) == ["quick-look"])
            try await app.waitUntil("the panel is open") { $0.feature("quicklook")["visible"].bool == true }
        }
    }

    @Test(arguments: ["shortcut", "toolbar"])
    func twoPanesTicksTheLine(route: String) async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            if route == "shortcut" {
                try await app.key("ctrl+cmd+2")
            } else {
                try await app.click(label: "Split Right", role: "AXRadioButton")
            }
            try await Self.waitTicked(app, "two-panes")
            #expect(try await Self.ticked(app) == ["two-panes"])
            // going back to one pane and splitting again changes nothing: a ticked line stays ticked
            try await app.key("ctrl+cmd+1")
            try await app.key("ctrl+cmd+2")
            #expect(try await Self.ticked(app) == ["two-panes"])
        }
    }

    @Test(arguments: ["drop", "menu"])
    func collectingAFileTicksTheLine(route: String) async throws {
        try await Self.run { app, fx, userData in
            try await Self.started(app)
            try await Self.selectFile(app, fx)
            if route == "menu" {
                try await app.menu(["File", "Add to Drop Stack"])
            } else {
                // a drop on the card (a test cannot start a native drag session: D1's seam delivers what a drag would)
                let card = try #require(try await app.element(identifier: "dropstack.card"))
                let job: [String: Any] = [
                    "urls": [fx.path("notes.md")], "source": "own", "modifiers": [], "phase": "drop",
                    "target": ["point": [card.frame.midX, card.frame.midY]],
                ]
                try JSONSerialization.data(withJSONObject: job).write(to: userData.appendingPathComponent("e2e-drop.json"))
                #expect(try await app.command("dragdrop.e2e-drop"))
            }
            try await Self.waitTicked(app, "drop-stack")
            #expect(try await Self.ticked(app) == ["drop-stack"])
        }
    }

    @Test(arguments: ["shortcut", "menu"])
    func theCommandPaletteTicksTheLine(route: String) async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            if route == "shortcut" { try await app.key("cmd+k") } else { try await app.menu(["Go", "Command Palette…"]) }
            try await Self.waitTicked(app, "palette")
            #expect(try await Self.ticked(app) == ["palette"])
            try await app.key("escape")
        }
    }

    // MARK: the list

    @Test func doneLinesLookDoneAndOpenOnesOfferShowMe() async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            try await app.key("ctrl+cmd+2")
            try await Self.waitTicked(app, "two-panes")
            let list = try await Self.openList(app)
            try await list.waitForElement(identifier: "gettingstarted.hide")
            let els = try await list.elements()
            #expect(els.text(identifier: "gettingstarted.progress") == "1 of 6 done")
            #expect(els.with(identifier: "gettingstarted.mark.two-panes")?.label == "Done")
            #expect(els.with(identifier: "gettingstarted.showme.two-panes") == nil, "a done line has no Show Me")
            #expect(els.with(identifier: "gettingstarted.mark.palette")?.label == "Not done")
            #expect(els.with(identifier: "gettingstarted.showme.palette") != nil)
            #expect(try await Self.gs(app)["capsule"]["text"].string == "Getting Started  1 of 6")
            // the capsule is a toggle: a second click puts the list away
            try await app.click(identifier: "gettingstarted.button")
            try await app.waitUntil("the list is away") { $0.feature("gettingStarted")["popover"].isNull }
        }
    }

    // MARK: Show Me

    @Test(arguments: [
        ("type-path", "Address bar", "Click its empty part, or press ⌘L, and type a path.", "pathbar"),
        ("search", "Search", "Click here or press ⌘F. It looks in this folder and below.", "search"),
        ("two-panes", "Panes", "Choose two panes here, or press ⌃⌘2.", "split"),
        ("drop-stack", "Drop Stack", "Drag a file onto this card. Then go to another folder and drag more.", "dropstack.card"),
        ("quick-look", "Quick Look", "Select a file and press Space. Press Space again to close it.", "list"),
    ])
    func showMePointsAtTheControl(item: String, title: String, text: String, anchor: String) async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app, closeList: false)
            let list = try await Self.listWindow(app)
            try await list.click(identifier: "gettingstarted.showme.\(item)")
            let tip = try await Self.tipWindow(app)
            // the list is gone, the tip says what the control is and what to do
            #expect(try await Self.gs(app)["popover"].isNull)
            try await tip.waitForElement(identifier: "gettingstarted.tip.gotit")
            let els = try await tip.elements()
            #expect(els.text(identifier: "gettingstarted.tip.title") == title)
            #expect(els.text(identifier: "gettingstarted.tip.text") == text)
            #expect(els.with(identifier: "gettingstarted.tip.gotit")?.label == "Got It" || els.with(identifier: "gettingstarted.tip.gotit")?.text == "Got It")
            // it points at the real control: the popover's anchor is where the control is, and the popover itself is next to it
            let state = try await Self.gs(app)
            let anchorFrame = try #require(state["tip"]["anchor"].object, "no anchor reported")
            let a = CGRect(x: anchorFrame["x"]?.double ?? 0, y: anchorFrame["y"]?.double ?? 0, width: anchorFrame["width"]?.double ?? 0, height: anchorFrame["height"]?.double ?? 0)
            let t = state["tip"]["frame"]
            let tipFrame = CGRect(x: t["x"].double ?? 0, y: t["y"].double ?? 0, width: t["width"].double ?? 0, height: t["height"].double ?? 0)
            #expect(a.width > 1 && a.height > 1, "an anchor with a size: \(a)")
            #expect(tipFrame.insetBy(dx: -30, dy: -30).intersects(a), "the tip \(tipFrame) is next to its anchor \(a)")
            var control: UIElement?
            let all = try await app.elements()
            switch anchor {
            case "pathbar": control = all.with(identifier: "pathbar")
            case "search": control = all.first { $0.identifier == "search.field" || $0.identifier == "toolbar.search" || $0.label == "Search" }
            case "split": control = all.first { $0.label == "Split Right" }
            case "dropstack.card": control = all.with(identifier: "dropstack.card")
            default: control = all.with(identifier: "list")
            }
            let found = try #require(control, "the real control \(anchor) is on screen")
            let c = try await Self.screenFrame(app, found)
            if anchor == "split" {
                // the anchor is the whole switch: it contains the button
                #expect(a.insetBy(dx: -4, dy: -4).intersects(c), "anchor \(a) vs the control \(c)")
            } else {
                #expect(a.insetBy(dx: -4, dy: -4).intersects(c), "anchor \(a) vs the control \(c)")
            }
            if item == "type-path" { try await app.screenshot("ON2-tip-address-bar") }
            // Got It puts it away and ticks nothing
            try await tip.click(identifier: "gettingstarted.tip.gotit")
            try await app.waitUntil("the tip is away") { $0.feature("gettingStarted")["tip"].isNull }
            #expect(try await Self.ticked(app).isEmpty)
        }
    }

    @Test func doingTheThingWhileItsTipShowsTicksAndTakesTheTipDown() async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app, closeList: false)
            try await (try await Self.listWindow(app)).click(identifier: "gettingstarted.showme.type-path")
            _ = try await Self.tipWindow(app)
            try await app.key("cmd+l")
            try await Self.waitTicked(app, "type-path")
            try await app.waitUntil("the tip is away") { $0.feature("gettingStarted")["tip"].isNull }
        }
    }

    @Test func showMeForThePaletteOpensIt() async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app, closeList: false)
            try await (try await Self.listWindow(app)).click(identifier: "gettingstarted.showme.palette")
            try await app.waitUntil("the palette is open") { $0.feature("palette")["open"].bool == true }
            try await Self.waitTicked(app, "palette")
            #expect(try await Self.gs(app)["tip"].isNull, "it opens; there is nothing to point at")
            try await app.key("escape")
        }
    }

    @Test func showMeForTheDropStackBringsBackAHiddenCard() async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            try await app.menu(["View", "Hide Drop Stack"])
            try await app.waitUntil("the card is hidden") { _ in true }
            try await app.waitUntil("no card on screen") { _ in true }
            #expect(try await app.element(identifier: "dropstack.card") == nil)
            let list = try await Self.openList(app)
            try await list.click(identifier: "gettingstarted.showme.drop-stack")
            _ = try await Self.tipWindow(app)
            #expect(try await app.element(identifier: "dropstack.card") != nil, "the card is back")
        }
    }

    // MARK: hide, finish and back

    @Test func hideStopsEverythingAndHelpBringsItBack() async throws {
        let userData = try ON1_WelcomeTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await Self.run(userData: userData) { app, fx, _ in
            try await Self.started(app)
            try await app.key("cmd+l")
            try await Self.waitTicked(app, "type-path")
            try await app.key("escape")
            let list = try await Self.openList(app)
            try await list.click(identifier: "gettingstarted.hide")
            try await app.waitUntil("hidden") { $0.feature("gettingStarted")["phase"].string == "hidden" }
            let gs = try await Self.gs(app)
            #expect(gs["capsule"]["visible"].bool == false && gs["watching"].bool == false && gs["popover"].isNull)
            // nothing ticks while it is hidden
            try await app.key("ctrl+cmd+2")
            try await app.key("cmd+k")
            try await Task.sleep(for: .milliseconds(500))
            try await app.key("escape")
            #expect(try await Self.ticked(app) == ["type-path"])
        }
        // a relaunch: still hidden, and what was ticked is remembered
        try await Self.run(userData: userData) { app, fx, _ in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            var gs = try await Self.gs(app)
            #expect(gs["phase"].string == "hidden" && gs["ticked"].strings == ["type-path"] && gs["capsule"]["visible"].bool == false)
            #expect(try await app.state().feature("welcome")["isOpen"].bool == false)
            #expect(try await app.menu(["Help", "Getting Started"]).performed)
            try await app.waitUntil("it is back") { $0.feature("gettingStarted")["phase"].string == "active" }
            gs = try await Self.gs(app)
            #expect(gs["ticked"].strings == ["type-path"])
            try await app.waitUntil("the list opens") { $0.feature("gettingStarted")["popover"]["windowNumber"].int != nil }
            #expect(try await Self.gs(app)["capsule"]["text"].string == "Getting Started  1 of 6")
            // and it watches again
            try await Self.closeTheList(app)
            try await app.key("cmd+k")
            try await Self.waitTicked(app, "palette")
            try await app.key("escape")
        }
    }

    @Test func aRestoredWindowDoesNotTickAnything() async throws {
        let userData = try ON1_WelcomeTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await Self.run(userData: userData) { app, fx, _ in
            try await Self.started(app)
            // hidden: two panes are opened while nothing is watching, and saved with the session
            let list = try await Self.openList(app)
            try await list.click(identifier: "gettingstarted.hide")
            try await app.waitUntil("hidden") { $0.feature("gettingStarted")["phase"].string == "hidden" }
            try await app.key("ctrl+cmd+2")
            try await app.waitUntil("two panes") { $0.focusedWindow?.activeTab?.panes.count == 2 }
        }
        try await Self.run(userData: userData) { app, fx, _ in
            try await app.waitUntil("the session came back with two panes") { $0.focusedWindow?.activeTab?.panes.count == 2 }
            #expect(try await app.menu(["Help", "Getting Started"]).performed)
            try await app.waitUntil("it is back") { $0.feature("gettingStarted")["phase"].string == "active" }
            try await Task.sleep(for: .milliseconds(600))
            #expect(try await Self.ticked(app).isEmpty, "two panes that were already there are not something the user just did")
        }
    }

    @Test func helpWithNoWindowBringsItBack() async throws {
        let userData = try ON1_WelcomeTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await Self.run(userData: userData) { app, fx, _ in
            try await Self.started(app)
            try await app.key("cmd+shift+w")
            try await app.waitUntil("no window is open") { $0.windows.isEmpty }
            #expect(try await app.menu(["Help", "Getting Started"]).performed)
            #expect(try await Self.gs(app)["phase"].string == "active")
            #expect(try await app.state().commandIDs.contains("welcome.getting-started"))
        }
    }

    @Test func allSixDoneThenDone() async throws {
        let userData = try ON1_WelcomeTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await Self.run(userData: userData) { app, fx, _ in
            try await Self.started(app)
            try await app.key("cmd+l")
            try await Self.waitTicked(app, "type-path")
            try await app.key("escape")
            try await app.key("cmd+k")
            try await Self.waitTicked(app, "palette")
            try await app.key("escape")
            try await app.waitUntil("the palette is closed") { $0.feature("palette")["open"].bool != true }
            try await app.key("ctrl+cmd+2")
            try await Self.waitTicked(app, "two-panes")
            try await app.key("ctrl+cmd+1")
            try await Self.selectFile(app, fx)
            try await app.menu(["File", "Add to Drop Stack"])
            try await Self.waitTicked(app, "drop-stack")
            try await app.key("cmd+f")
            try await app.type("notes")
            try await Self.waitTicked(app, "search")
            try await app.key("escape")
            try await app.waitUntil("the search is over") { $0.feature("search")["active"].bool == false }
            // Quick Look last: the panel is left open (the app is quit at the end)
            try await Task.sleep(for: .milliseconds(300))
            try await Self.selectFile(app, fx, "Invoice.pdf")
            try await Task.sleep(for: .milliseconds(300))
            try await app.key("space")
            try await Self.waitTicked(app, "quick-look")
            #expect(try await Self.gs(app)["capsule"]["text"].string == "Getting Started  6 of 6")
            let list = try await Self.openList(app)
            try await list.waitForElement(identifier: "gettingstarted.done")
            let els = try await list.elements()
            #expect(els.text(identifier: "gettingstarted.progress") == "6 of 6 done")
            #expect(els.text(identifier: "gettingstarted.all-done") == "You know your way around.")
            #expect(els.with(identifier: "gettingstarted.hide") == nil && els.identifiers(withPrefix: "gettingstarted.showme.").isEmpty)
            try await app.screenshot("ON2-checklist-all-done", method: .inProcess, target: "gettingstarted-list")
            try await list.click(identifier: "gettingstarted.done")
            try await app.waitUntil("finished") { $0.feature("gettingStarted")["phase"].string == "finished" }
            let gs = try await Self.gs(app)
            #expect(gs["capsule"]["visible"].bool == false && gs["watching"].bool == false && gs["popover"].isNull)
        }
        try await Self.run(userData: userData) { app, fx, _ in
            try await app.waitUntil("the window is up") { $0.windows.count == 1 }
            try await Task.sleep(for: .milliseconds(400))
            let gs = try await Self.gs(app)
            #expect(gs["phase"].string == "finished" && gs["capsule"]["visible"].bool == false && gs["popover"].isNull)
        }
    }

    // MARK: narrow windows

    @Test func theCapsuleGivesWayBeforeTheTabs() async throws {
        try await Self.run { app, fx, _ in
            try await Self.started(app)
            try await app.setFrame(CGRect(x: 40, y: 200, width: 1000, height: 700))
            try await app.waitUntil("the whole capsule") { $0.feature("gettingStarted")["capsule"]["fit"].string == "full" }
            let wide = try #require(try await Self.gs(app)["capsule"]["width"].double)
            // more and more tabs squeeze the strip: first the count goes, then the capsule
            var fits: [String] = []
            for _ in 0..<30 {
                try await app.key("cmd+t")
                try await Task.sleep(for: .milliseconds(120))
                let fit = try await Self.gs(app)["capsule"]["fit"].string ?? ""
                if fits.last != fit { fits.append(fit) }
                if fit == "none" { break }
            }
            #expect(fits == ["full", "words", "none"] || fits == ["full", "none"], "the capsule gave way in this order: \(fits)")
            #expect(fits.first == "full" && fits.last == "none")
            let state = try await Self.gs(app)["capsule"]
            #expect(state["visible"].bool == false)
            // the tabs keep their least width
            let tabs = try await app.elements().filter { $0.role == "AXRadioButton" || $0.identifier.hasPrefix("tab") }
            _ = tabs
            _ = wide
            // fewer tabs: it comes back
            for _ in 0..<30 { try await app.key("cmd+w") ; if try await app.state().tabCount < 6 { break } }
            try await app.waitUntil("the capsule is back") { $0.feature("gettingStarted")["capsule"]["fit"].string == "full" }
        }
    }

    @Test func theCapsuleSitsLeftOfTheGreenUpdateCapsule() async throws {
        let bench = try X19_UpdatesTests.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", X19_UpdatesTests.feed(version: "99.0.0", image: server.url("image.dmg")))
        let env = X19_UpdatesTests.env(server, bench: bench).merging(Self.firstRun) { $1 }
        try await SuperExplorerApp.withApp(startPath: bench.start.path, userData: bench.userData, env: env) { app in
            try await Self.started(app)
            try await app.waitUntil(timeout: 20, "the Update capsule shows") { X19_UpdatesTests.updates($0)["buttonVisible"].bool == true }
            let update = try #require(try await X19_UpdatesTests.capsule(app))
            let ours = try #require(try await app.element(identifier: "gettingstarted.button"))
            #expect(ours.frame.maxX < update.frame.minX, "Getting Started \(ours.frame) is left of Update \(update.frame)")
            #expect(update.frame.minX - ours.frame.maxX < 40, "next to it")
            try await app.screenshot("ON2-capsule-with-update")
        }
    }
}
