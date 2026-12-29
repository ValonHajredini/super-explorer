import E2EKit
import Foundation
import Testing

/// X25 — one toolbar pull-down for the view (Icons · List · Columns · Gallery) and the pane layout (Single · Right · Down · Four). The
/// menu is a native `NSMenu`, which cannot be clicked (its tracking is modal): a line is chosen through the driver's `toolbarMenu`, which
/// runs it exactly as a click would. What the button and the menu show is read from `features.view-layout`.
@Suite("X25 · One toolbar dropdown for view and layout", .serialized)
struct ViewLayoutMenuTests {
    static let tree: [String: Fixture.Node] = ["Alpha/a1.txt": "a1", "Beta/b1.txt": "b1", "notes.md": "# notes", "report.txt": "report"]
    static let lines = ["as Icons", "as List", "as Columns", "as Gallery", "", "Single Pane", "Split Right", "Split Down", "Four Panes"]

    static func state(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("view-layout") }

    static func waitTicks(_ app: SuperExplorerApp, view: String, layout: String) async throws {
        try await app.waitUntil("\(view) and \(layout) are ticked") {
            $0.feature("view-layout")["checkedViews"].strings == [view] && $0.feature("view-layout")["checkedLayouts"].strings == [layout]
        }
    }

    @Test("one pull-down replaces the two groups: the views, a divider, the layouts, the current ones ticked")
    func theOneButton() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let state = try await Self.state(app)
            let items = state["toolbarItems"].strings
            #expect(items.contains("view-layout") && !items.contains("view-switch") && !items.contains("split-switch"), "\(items)")
            #expect(state["showsIndicator"].bool == true, "the system's pull-down indicator")
            #expect(state["hasAction"].bool == false, "no action: a press anywhere on the button opens the menu")
            #expect(state["enabled"].bool == true)
            #expect(try await app.viewLayoutMenu() == Self.lines)
            #expect(state["menuTitles"].strings == Self.lines.map { $0.isEmpty ? "-" : $0 })
            try await Self.waitTicks(app, view: "as List", layout: "Single Pane")
            #expect(state["symbol"].string == "list.bullet", "the icon is the current view's")

            // no radio group is left in the toolbar for either switch
            let els = try await app.elements()
            let radios = els.filter { $0.role == "AXRadioButton" && !$0.identifier.hasPrefix("tab:") }
            #expect(radios.isEmpty, "\(radios.map(\.label))")
            let button = try #require(els.with(identifier: "toolbar.view-layout"))
            #expect(button.role == "AXMenuButton" && button.enabled)
            #expect(button.label == "View and layout: List, Single Pane", "the VoiceOver label says the view and the layout: \(button.label)")
            #expect(state["toolTip"].string == "View and layout: List, Single Pane")
            #expect(state["paletteLabel"].string == "View and layout")

            // the lines' pictures: the view's own symbol, then SP1's layout symbols
            #expect(state["lines"].array.map { $0["symbol"].string } == [
                "square.grid.2x2", "list.bullet", "rectangle.split.3x1", "square.grid.3x1.below.line.grid.1x2",
                "rectangle", "rectangle.split.2x1", "rectangle.split.1x2", "rectangle.split.2x2",
            ])
        }
    }

    @Test("the open menu shows every line: all four views, \"as Icons\" first, as in Finder (AppKit hid a new first item as the pull-down's title)")
    func theOpenMenuShowsEveryLine() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let shown = Self.lines.map { $0.isEmpty ? "-" : $0 }
            // brought up to date again and again, as every opening does: no line is lost
            for round in 1...3 { #expect(try await app.viewLayoutMenu() == Self.lines, "round \(round)") }
            // …nor after the view and the layout changed
            try await app.chooseView("Icons")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            try await app.chooseLayout("Split Right")
            try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
            #expect(try await app.viewLayoutMenu() == Self.lines)
            #expect(try await Self.state(app)["hiddenItems"].strings.isEmpty, "no item of the menu is hidden")

            // the real menu, opened by a press on the real button, twice
            for round in 1...2 {
                #expect(try await app.command("view-layout.e2e-open-probe"))
                let probe = try await Self.state(app)["openProbe"]
                #expect(probe["opened"].bool == true && probe["closedByProbe"].bool == true, "round \(round): the menu opened: \(probe)")
                #expect(probe["menuWindowOnScreen"].bool == true, "round \(round): the menu's window was on screen")
                #expect(probe["shown"].strings == shown, "round \(round): \(probe["shown"].strings)")
                #expect(probe["accessible"].strings == shown, "round \(round): what VoiceOver is given: \(probe["accessible"].strings)")
                #expect(probe["hidden"].strings.isEmpty, "round \(round): hidden: \(probe["hidden"].strings)")
            }
            // the first line still does what it says
            try await app.chooseView("List")
            try await app.waitUntil("list") { $0.pane.viewMode == "list" }
            try await app.chooseView("Icons")
            try await app.waitUntil("icons again") { $0.pane.viewMode == "icon" }
        }
    }

    @Test("the pull-down's lines carry no key equivalents: with them AppKit stripped ⌘1–4 from the View menu after the first navigation")
    func menuBarChordsSurvive() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.chooseView("Icons")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            try await app.doubleClick(identifier: "entry:\(fx.path)/Alpha")
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.chooseLayout("Split Right")
            try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
            for (key, view) in [("cmd+3", "column"), ("cmd+2", "list"), ("cmd+1", "icon")] {
                let via = try await app.key(key)
                #expect(via == "menu", "\(key) reaches the View menu's line: \(via)")
                try await app.waitUntil("\(key) shows \(view)") { $0.pane.viewMode == view }
            }
            let via = try await app.key("ctrl+cmd+1")
            #expect(via == "menu", "ctrl+cmd+1: \(via)")
        }
    }

    @Test("a title-only pull-down in the file area has an accessibility label (with a menu toolbar item in the window AppKit answers an empty one for a pull-down that sets none)")
    func otherPullDownsKeepTheirTitle() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.chooseView("Icons")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            #expect(try await app.command("icon-view.sort.kind"))
            try await app.waitUntil("sorted") { $0.pane.json["sort"]["key"].string == "kind" }
            let sort = try await app.waitForElement("the sort pull-down") { $0.identifier == "icon-grid.sort" && !$0.label.isEmpty }
            #expect(sort.label.contains("Kind"), "\(sort.label)")
        }
    }

    @Test("choosing a view line or a layout line does what the buttons did; the ticks and the icon follow")
    func choosing() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.chooseView("Icons")
            try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" }
            try await Self.waitTicks(app, view: "as Icons", layout: "Single Pane")
            #expect(try await Self.state(app)["symbol"].string == "square.grid.2x2")

            try await app.chooseLayout("Split Right")
            try await app.waitUntil("two panes") { $0.feature("split")["layout"].string == "right" && $0.feature("split")["paneCount"].int == 2 }
            try await Self.waitTicks(app, view: "as Icons", layout: "Split Right")
            #expect(try await Self.state(app)["toolTip"].string == "View and layout: Icons, Split Right")

            try await app.chooseView("Gallery")
            try await app.waitUntil("gallery") { $0.pane.viewMode == "gallery" }
            try await Self.waitTicks(app, view: "as Gallery", layout: "Split Right")
            try await app.chooseLayout("Four Panes")
            try await app.waitUntil("four panes") { $0.feature("split")["paneCount"].int == 4 }
            try await Self.waitTicks(app, view: "as Gallery", layout: "Four Panes")
            try await app.chooseLayout("Split Down")
            try await app.waitUntil("down") { $0.feature("split")["layout"].string == "down" }
            try await app.chooseLayout("Single Pane")
            try await app.waitUntil("single") { $0.feature("split")["layout"].string == "single" }
            try await Self.waitTicks(app, view: "as Gallery", layout: "Single Pane")
        }
    }

    @Test("⌘1–4, ⌃⌘1–4, the View menu and the pull-down agree: each moves the ticks and the button's icon")
    func keysAndMenusFollow() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let symbols = ["cmd+1": ("as Icons", "square.grid.2x2"), "cmd+2": ("as List", "list.bullet"), "cmd+3": ("as Columns", "rectangle.split.3x1"), "cmd+4": ("as Gallery", "square.grid.3x1.below.line.grid.1x2")]
            for key in ["cmd+1", "cmd+3", "cmd+4", "cmd+2"] {
                let (title, symbol) = try #require(symbols[key])
                try await app.key(key)
                try await Self.waitTicks(app, view: title, layout: "Single Pane")
                #expect(try await Self.state(app)["symbol"].string == symbol, "\(key)")
            }
            let layouts = ["ctrl+cmd+2": ("Split Right", 2), "ctrl+cmd+3": ("Split Down", 2), "ctrl+cmd+4": ("Four Panes", 4), "ctrl+cmd+1": ("Single Pane", 1)]
            for key in ["ctrl+cmd+2", "ctrl+cmd+3", "ctrl+cmd+4", "ctrl+cmd+1"] {
                let (title, count) = try #require(layouts[key])
                try await app.key(key)
                try await Self.waitTicks(app, view: "as List", layout: title)
                #expect(try await app.state().feature("split")["paneCount"].int == count, "\(key)")
                #expect(try await Self.state(app)["toolTip"].string == "View and layout: List, \(title)")
            }
            // the View menu's own lines move them as well
            try await app.menu(["View", "as Icons"])
            try await Self.waitTicks(app, view: "as Icons", layout: "Single Pane")
            try await app.menu(["View", "Split", "Split Right"])
            try await Self.waitTicks(app, view: "as Icons", layout: "Split Right")
        }
    }

    @Test("a window with a terminal pane: the view ticked is the file pane's, the layout ticked as well")
    func terminalPane() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+`")
            try await app.waitUntil("the terminal is the active pane") { $0.pane.viewMode == "terminal" }
            let state = try await Self.state(app)
            #expect(state["checkedViews"].strings == ["as List"], "a terminal is no file view: the ticked view is the file pane's, the one a choice changes")
            #expect(state["symbol"].string == "list.bullet")
            #expect(state["checkedLayouts"].strings == ["Split Right"])
            #expect(state["toolTip"].string?.hasPrefix("View and layout:") == true)
            // choosing a view acts on the file pane beside the terminal and the ticks follow it
            try await app.chooseView("Gallery")
            try await Self.waitTicks(app, view: "as Gallery", layout: "Split Right")
        }
    }

    @Test("a toolbar saved with the two old items keeps its control: they become the one new item, at the first place")
    func migration() async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        let userData = "/private/tmp/se-x25-userdata-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: userData, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: userData) }
        let saved = ["NSToolbarToggleSidebarItem", "nav", "pathbar", "split-switch", "search", "view-switch", "preview.toggle"]
        let data = try JSONSerialization.data(withJSONObject: ["TB Item Identifiers": saved, "TB Display Mode": 2])
        try data.write(to: URL(fileURLWithPath: userData + "/e2e-toolbar-config.json"))
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData) { app in
            let migration = try await Self.state(app)["migration"]
            #expect(migration["changed"].bool == true)
            #expect(migration["before"].strings == saved)
            // (the system's sidebar button became the app's own with TB5)
            #expect(migration["after"].strings == ["sidebar.toggle", "nav", "pathbar", "view-layout", "search", "preview.toggle"])
        }
        // the next window finds a list that is already right
        let again = try Data(contentsOf: URL(fileURLWithPath: userData + "/e2e-toolbar-config.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: again) as? [String: Any])
        #expect(object["TB Item Identifiers"] as? [String] == ["sidebar.toggle", "nav", "pathbar", "view-layout", "search", "preview.toggle"])
        #expect(object["TB Display Mode"] as? Int == 2, "the rest of the saved configuration is untouched")
    }

    @Test("pictures: the button in light and dark", arguments: [Appearance.light, Appearance.dark])
    func pictures(appearance: Appearance) async throws {
        let suffix = appearance == .dark ? "-dark" : ""
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance) { app in
            try await app.chooseView("Icons")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            try await app.chooseLayout("Split Right")
            try await Self.waitTicks(app, view: "as Icons", layout: "Split Right")
            let els = try await app.elements()
            let button = try #require(els.with(identifier: "toolbar.view-layout"))
            #expect(button.frame.height >= 36 && button.frame.width > 40, "Finder-sized: \(button.frame)")
            try await app.screenshot("X25-view-layout-button\(suffix)")
        }
    }
}
