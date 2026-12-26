import CoreGraphics
import E2EKit
import Foundation
import Testing

/// A name that is being typed is the user's until they end it (X28). Whatever happens around it — a terminal closes, the window gets another
/// width, the tile is scrolled away — the field stays open with every letter; and however the user goes on, what they typed is kept, for that
/// file and no other. The same goes for what they pick: a copy that ends does not take the selection away.
@Suite("X28 · A name that is being typed, and what the user picks", .serialized)
struct TypedNameTests {
    static let views = ["Icons", "List", "Columns", "Gallery"]

    private static func makeHome(files: Int = 9) throws -> Fixture {
        var tree: [String: Fixture.Node] = [".zshrc": .file(ClickMapTests.zshrc + "\n"), "Documents/notes.txt": "notes"]
        for i in 1...files { tree["Projects/app/file-\(String(format: "%03d", i)).txt"] = .file("file \(i)\n") }
        return try Fixture.makeHome(tree)
    }

    private static func show(_ view: String, _ app: SuperExplorerApp) async throws {
        if view != "List" { try await app.chooseView(view) }
        try await Task.sleep(for: .milliseconds(500))  // laid out: a click finds its file
    }

    /// The name of the file of the first pane that is open for editing, as typed so far.
    private static func typed(_ state: AppState) -> String? { state.feature("fileops")["rename"]["text"].string }

    /// Select `name` by typing it, Return, and type `text` over it.
    private static func rename(_ app: SuperExplorerApp, _ folder: String, _ name: String, typing text: String, line: Int = #line) async throws {
        try await Task.sleep(for: .milliseconds(1100))  // a word typed before is over
        try await app.type((name as NSString).deletingPathExtension)
        try await app.waitUntil("line \(line): \(name) is selected") { $0.pane.selectedNames == [name] }
        try await app.key("return")
        try await app.waitUntil("line \(line): its name is being edited") { $0.feature("fileops")["rename"]["path"].string == "\(folder)/\(name)" }
        try await app.type(text)
        try await app.waitUntil("line \(line): “\(text)” is typed") { typed($0) == "\(text).txt" }
    }

    /// `old` is called `new` now, nothing is being edited any more, and no field is left on the screen.
    private static func expectKept(_ app: SuperExplorerApp, _ folder: String, _ old: String, _ new: String, _ what: String) async throws {
        do {
            try await app.waitUntil(timeout: 6, "\(what): \(new) is there") { state in
                state.feature("fileops")["rename"].isNull && FileManager.default.fileExists(atPath: "\(folder)/\(new)")
            }
        } catch {
            let state = try await app.state()
            let files = try FileManager.default.contentsOfDirectory(atPath: folder).filter { !$0.hasPrefix("file-") }.sorted()
            Issue.record("\(what): “\(new)” was not kept: still typed \(typed(state) ?? "nothing"), files \(files), \(ClickMapTests.describe(state.feature("split")))")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: "\(folder)/\(old)"), "\(what): \(old) is still there")
        #expect(try await app.element(identifier: "rename.field") == nil, "\(what): a field is left on the screen")
    }

    @Test("a folder or a tag in the sidebar, ⌘↑, Back, another file, a right-click, another view: the name is kept, and no field stays open", arguments: views)
    func goingOnKeepsTheName(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let folder = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: folder, home: home.path, env: ["SHELL": "/bin/zsh", "SE_SPOTLIGHT_ROOT": home.path]) { app in
            try await app.setWindowHeight(1000)
            try await app.waitForElement("the tags are on screen") { $0.identifier == "sidebar.tag:Red" }
            // (Back has somewhere to go)
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await app.waitUntil("in Documents") { $0.pane.path == home.path("Documents") }
            try await app.key("shift+cmd+g")
            try await app.type(folder)
            try await app.key("return")
            try await app.waitUntil("in app") { $0.pane.path == folder && $0.pane.visibleNames.count == 9 }
            try await Self.show(view, app)

            func press(_ identifier: String, _ button: SuperExplorerApp.Button = .left) async throws {
                // (a tile's or a row's NAME would do as well; the middle of a list's row is empty room)
                let frame = try #require(try await app.elements().first { $0.identifier == identifier && $0.frame.width > 0 }, "\(identifier) is on screen").frame
                let row = view == "List" || view == "Columns"
                try await app.click(x: row ? frame.minX + 50 : frame.midX, y: row ? frame.midY : frame.minY + 30, button: button)
            }
            let next = "entry:\(folder)/file-004.txt"
            let mode = ["Icons": "icon", "List": "list", "Columns": "column"][view] ?? "gallery"
            var ways: [(String, @Sendable (AppState) -> Bool, () async throws -> Void)] = [
                ("a folder in the sidebar", { $0.pane.path == home.path("Documents") }, { try await app.click(identifier: "sidebar:\(home.path("Documents"))") }),
                ("a tag in the sidebar", { $0.feature("tags")["pane"]["tag"].string == "Red" }, { try await app.click(identifier: "sidebar.tag:Red") }),
                ("⌘↑", { $0.pane.path == home.path("Projects") }, { try await app.key("cmd+up") }),
                ("⌘[", { $0.pane.path != folder }, { try await app.key("cmd+[") }),
                ("a click on another file", { $0.pane.selectedNames == ["file-004.txt"] }, { try await press(next) }),
                ("a right-click on another file", { $0.pane.selectedNames == ["file-004.txt"] }, { try await press(next, .right) }),
                ("another view", { $0.pane.viewMode != mode }, { try await app.key(view == "List" ? "cmd+1" : "cmd+2") }),
            ]
            if view == "Gallery" {
                ways.append(("a click on the big picture", { !$0.pane.selection.isEmpty }, {
                    let picture = try #require(try await app.elements().first { $0.identifier == "gallery.preview" }).frame
                    try await app.click(x: picture.minX + 20, y: picture.minY + 20)
                }))
            }
            for (number, (name, there, go)) in ways.enumerated() {
                // (next to one another, so the gallery's strip shows the file that is clicked)
                let old = "file-003.txt", new = "file-003 \(number).txt"
                try await Self.rename(app, folder, old, typing: "file-003 \(number)")
                try await go()
                try await app.waitUntil("\(view), \(name): the user is there") { there($0) }
                try await Self.expectKept(app, folder, old, new, "\(view), \(name)")
                let (yes, split) = try await ClickMapTests.holds(app, pane: 1)
                #expect(yes, "\(view), \(name): \(ClickMapTests.describe(split))")
                // …and the file with its new name did not become the selected one where the user is now
                let state = try await app.state()
                #expect(there(state), "\(view), \(name), later: at \(state.pane.path), selected \(state.pane.selectedNames)")
                let shown = Set(state.pane.visibleNames)
                #expect(state.pane.selectedNames.allSatisfy { shown.contains($0) }, "\(view), \(name): selected but not shown: \(state.pane.selectedNames)")

                // back, with the old name
                try FileManager.default.moveItem(atPath: "\(folder)/\(new)", toPath: "\(folder)/\(old)")
                if state.feature("tags")["pane"]["tag"].string == "Red" { try await app.key("escape") }
                if state.pane.path != folder {
                    // (the columns start over in the folder: else they go on from its parent, which keeps the keyboard, as in Finder)
                    if view == "Columns" { try await app.chooseView("List") }
                    try await app.key("shift+cmd+g")
                    try await app.type(folder)
                    try await app.key("return")
                }
                try await app.waitUntil("back in app") { $0.pane.path == folder && $0.pane.visibleNames.contains(old) && !$0.pane.visibleNames.contains(new) }
                try await app.chooseView(view)
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// The session's end rebuilt the split around the file view: half a name was saved, or none, and in the icon view for another file.
    @Test("the terminal beside the files closes by itself: a name, an address and a search lose no letter", arguments: views)
    func theTerminalBesideCloses(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let folder = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: folder, home: home.path, env: ClickMapTests.env) { app in
            for place in ["a name", "an address", "a search"] {
                try await ClickMapTests.openTerminal(app, view: view)
                try await app.type("sleep 4; exit")
                try await app.key("return")
                try await ClickMapTests.go(app, to: 1)
                switch place {
                case "a name":
                    try await app.type("file-007")
                    try await app.waitUntil("file-007.txt is selected") { $0.focusedWindow?.activeTab?.panes.first?.selectedNames == ["file-007.txt"] }
                    try await app.key("return")
                    try await app.waitUntil("its name is being edited") { !$0.feature("fileops")["rename"].isNull }
                    try await app.type("a long")
                case "an address":
                    try await app.key("cmd+l")
                    try await app.type(home.path("Docu"))
                default:
                    try await app.key("cmd+f")
                    try await app.type("file-00")
                }
                #expect(try await app.state(light: true).focusedWindow?.activeTab?.panes.count == 2, "\(view), \(place): the terminal was gone too early to tell")
                try await app.waitUntil(timeout: 12, "the terminal is gone") { $0.focusedWindow?.activeTab?.panes.count == 1 }
                try await Task.sleep(for: .milliseconds(300))
                switch place {
                case "a name":
                    #expect(Self.typed(try await app.state(light: true)) == "a long.txt", "\(view): the field is still open")
                    try await app.type(" name")
                    try await app.key("return")
                    try await Self.expectKept(app, folder, "file-007.txt", "a long name.txt", "\(view), the terminal closed")
                case "an address":
                    try await app.type("ments")
                    try await app.key("return")
                    try await app.waitUntil("\(view): at the address that was typed") { $0.pane.path == home.path("Documents") }
                    try await app.key("cmd+[")
                    try await app.waitUntil("back") { $0.pane.path == folder }
                default:
                    try await app.type("4")
                    try await app.waitUntil("\(view): the search that was typed") { $0.feature("search")["query"].string == "file-004" }
                    try await app.key("escape")
                }
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// The icon grid uses the tile with the open field for another file: the name went to that file, or half of it was saved.
    @Test("the file whose name is being typed is scrolled away, the window gets another width, the icons another size: the name goes on", arguments: ["Icons", "List"])
    func theTileGoesAway(view: String) async throws {
        let home = try Self.makeHome(files: 250)
        defer { home.delete() }
        let folder = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: folder, home: home.path) { app in
            try await app.setFrame(CGRect(x: 40, y: 80, width: 1000, height: 700))
            try await app.waitUntil("the files are listed") { $0.pane.visibleNames.count == 250 }
            try await Self.show(view, app)
            let end = view == "Icons" ? "icon-view.scroll-to-end" : "list.debug.reveal-last"
            func others() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasPrefix("file-") }.count }

            // scrolled away: the letters go on arriving, and the field is at its file when the user comes back
            try await Self.rename(app, folder, "file-002.txt", typing: "scro")
            #expect(try await app.command(end))
            try await Task.sleep(for: .milliseconds(400))
            let away = try await app.state(light: true)
            #expect(Self.typed(away) == "scro.txt", "\(view): the field is still open")
            try await app.type("lled")
            if view == "Icons" {
                #expect(away.feature("fileops")["rename"]["inSight"].bool == false, "the file is out of sight")
                #expect(try await app.command("icon-view.scroll-to-start"))
                try await app.waitUntil("the field is back in sight") { $0.feature("fileops")["rename"]["inSight"].bool == true }
                let field = ClickMapTests.rect(try await app.state(light: true).feature("fileops")["rename"]["frame"])
                let tile = try #require(try await app.elements().first { $0.identifier == "entry:\(folder)/file-002.txt" }, "its file is on screen").frame
                #expect(tile.insetBy(dx: -8, dy: -8).contains(field), "the field \(field) is at its file \(tile)")
            }
            try await app.key("return")
            try await Self.expectKept(app, folder, "file-002.txt", "scrolled.txt", "\(view), scrolled away")
            try await app.waitUntil("\(view): it is the selected one") { $0.pane.selectedNames == ["scrolled.txt"] }

            // …and Esc there leaves everything as it was
            try await Self.rename(app, folder, "file-003.txt", typing: "nothing")
            #expect(try await app.command(end))
            try await Task.sleep(for: .milliseconds(400))
            try await app.key("escape")
            try await app.waitUntil("\(view): Esc ends it") { $0.feature("fileops")["rename"].isNull }
            #expect(try await app.element(identifier: "rename.field") == nil, "\(view): a field is left on the screen")
            let left = try others()
            #expect(left == 249 && FileManager.default.fileExists(atPath: "\(folder)/file-003.txt"))

            // more columns, fewer columns, bigger icons, no sidebar
            var ways: [(String, () async throws -> Void)] = [
                ("wide", { try await app.setFrame(CGRect(x: 40, y: 80, width: 1500, height: 700)) }),
                ("narrow", { try await app.setFrame(CGRect(x: 40, y: 80, width: 800, height: 700)) }),
                ("sidebar", { try await app.key("ctrl+cmd+s") }),
            ]
            if view == "Icons" { ways.append(("bigger", { _ = try await app.command("view.icons-bigger") })) }
            for (number, (name, go)) in ways.enumerated() {
                let old = "file-01\(number).txt"
                try await Self.rename(app, folder, old, typing: "half")
                try await go()
                try await Task.sleep(for: .milliseconds(600))
                #expect(Self.typed(try await app.state(light: true)) == "half.txt", "\(view), \(name): the field is still open")
                try await app.type(" \(name)")
                try await app.key("return")
                try await Self.expectKept(app, folder, old, "half \(name).txt", "\(view), \(name)")
                let left = try others()
                #expect(left == 248 - number, "\(view), \(name): another file got a name")
            }
        }
    }

    /// The grid takes the tile away and goes on with the name a turn later. Who went to another folder in that very turn lost what they had typed.
    @Test("the file is scrolled away and the user goes on in the same moment: the name is kept")
    func goingOnWhileTheTileGoes() async throws {
        let home = try Self.makeHome(files: 250)
        defer { home.delete() }
        let folder = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: home.path("Projects"), home: home.path, env: ["SE_SPOTLIGHT_ROOT": home.path]) { app in
            let ways: [(String, @Sendable (AppState) -> Bool)] = [
                ("go.enclosing", { $0.pane.path == home.path("Projects") }),
                ("go.back", { $0.pane.path != folder }),
                ("view.as-list", { $0.pane.viewMode == "list" }),
                ("tag", { $0.feature("tags")["pane"]["tag"].string == "Red" }),
                ("file.rename", { $0.pane.path == folder }),
            ]
            for (number, (way, there)) in ways.enumerated() {
                try await app.key("shift+cmd+g")
                try await app.type(folder)
                try await app.key("return")
                try await app.waitUntil("\(way): in app") { $0.pane.path == folder && $0.pane.visibleNames.count == 250 }
                if try await app.state().pane.viewMode != "icon" { try await app.chooseView("Icons") }
                try await Task.sleep(for: .milliseconds(500))
                let old = "file-01\(number).txt", new = "kept \(number).txt"
                try await Self.rename(app, folder, old, typing: "kept \(number)")
                #expect(try await app.command("icon-view.e2e-scrolled-away-then.\(way)"))
                try await app.waitUntil("\(way): the user is there") { there($0) }
                try await Self.expectKept(app, folder, old, new, way)
                let state = try await app.state()
                #expect(state.feature("icon-view")["parkedNames"].int == number + 1, "\(way): the name was not on its way when the user went on")
                #expect(state.feature("fileops")["alert"].isNull, "\(way): \(state.feature("fileops")["alert"])")
                // no other file got the name, and every tile says the name of its own file
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasPrefix("file-") }.count == 249 - number)
                for tile in state.feature("icon-view")["tiles"].array {
                    let name = tile["name"].string ?? "", label = tile["label"].string ?? ""
                    #expect(name.count > 14 || label == name, "\(way): the tile of \(name) says \(label)")
                }
                let (yes, split) = try await ClickMapTests.holds(app, pane: 1)
                #expect(yes, "\(way): \(ClickMapTests.describe(split))")
                if way == "tag" { try await app.key("escape") }
            }
        }
    }

    /// The terminal beside the files goes to another folder by itself while a name is being typed, and the files follow it.
    @Test("a `cd` in the terminal beside the files takes them elsewhere: the name is kept", arguments: views)
    func theTerminalGoesElsewhere(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let folder = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: folder, home: home.path, env: ClickMapTests.env) { app in
            try await ClickMapTests.openTerminal(app, view: view)
            try await app.type("sleep 5; cd ~/Documents")
            try await app.key("return")
            try await ClickMapTests.go(app, to: 1)
            try await Self.rename(app, folder, "file-007.txt", typing: "a long name")
            try await app.waitUntil(timeout: 12, "\(view): the files followed the terminal") { $0.pane.path == home.path("Documents") }
            try await Self.expectKept(app, folder, "file-007.txt", "a long name.txt", "\(view), cd")
        }
    }

    @Test("a copy ends, a name was changed: the file the user has picked since stays selected; who picked nothing gets the new one", arguments: views)
    func whatArrivesTakesNoSelection(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let folder = home.path("Projects/app")
        try home.write("Documents/big.bin", String(repeating: "x", count: 6_000_000))
        try await SuperExplorerApp.withApp(startPath: home.path("Documents"), home: home.path, env: ["SE_COPY_THROTTLE_MS": "60"]) { app in
            try await app.type("big")
            try await app.waitUntil("big.bin is selected") { $0.pane.selectedNames == ["big.bin"] }
            try await app.key("cmd+c")
            try await app.key("shift+cmd+g")
            try await app.type(folder)
            try await app.key("return")
            try await app.waitUntil("in app") { $0.pane.path == folder && $0.pane.visibleNames.count == 9 }
            try await Self.show(view, app)
            let done: @Sendable (AppState) -> Bool = { $0.feature("transfers")["transfers"].array.isEmpty }

            // the copy takes a second and a half; the user goes on to another file meanwhile
            try await app.type("file-002")
            try await app.waitUntil("a file is selected") { $0.pane.selectedNames == ["file-002.txt"] }
            try await app.key("cmd+v")
            try await app.waitUntil("the copy runs") { !done($0) }
            try await Task.sleep(for: .milliseconds(1100))
            try await app.type("file-005")
            try await app.waitUntil("another file is picked") { $0.pane.selectedNames == ["file-005.txt"] }
            #expect(!done(try await app.state(light: true)), "the copy was over too early to tell")
            try await app.waitUntil(timeout: 20, "the copy is there") { done($0) && $0.pane.visibleNames.contains("big.bin") }
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(100))
                let selected = try await app.state().pane.selectedNames
                #expect(selected == ["file-005.txt"], "\(view): the copy took the selection: \(selected)")
            }
            // nothing picked: the copy is the selected one, as in Finder
            try await app.key("cmd+v")
            try await app.waitUntil(timeout: 20, "\(view): the second copy is selected") { $0.pane.selectedNames == ["big 2.bin"] }

            // a new name, Return, and the next file at once (one with a neighbour on its right: → does nothing at the end of a row of icons)
            try await Self.rename(app, folder, "file-003.txt", typing: "file-003b")
            try await app.key("return")
            try await app.key(view == "List" || view == "Columns" ? "down" : "right")
            try await app.waitUntil("\(view): the next file") { $0.pane.selectedNames == ["file-004.txt"] }
            try await app.waitUntil("\(view): the new name is listed") { $0.pane.visibleNames.contains("file-003b.txt") }
            try await Task.sleep(for: .milliseconds(500))
            #expect(try await app.state().pane.selectedNames == ["file-004.txt"], "\(view): the renamed file took the selection back")
        }
    }
}
