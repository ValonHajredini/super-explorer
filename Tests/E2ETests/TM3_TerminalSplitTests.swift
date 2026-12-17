import CoreGraphics
import Darwin
import E2EKit
import Foundation
import Testing

/// TM3 — Split the built-in terminal right and down as often as you like. Every test launches the real `dist/Super Explorer.app` with
/// a fixture home (`.zshrc` with a prompt that names no user or host), `SHELL=/bin/zsh`, and reads the shells from
/// `state.features.terminal` (`terminals[]`: one entry per shell with `paneID`, `shellID`, `frame`; `splits[]`: one per terminal
/// pane with the tree, the dividers and which shell has the focus). Real login shells run; keys and clicks go through the window.
@Suite("TM3 · Split the terminal", .serialized)
struct TerminalSplitE2ETests {
    typealias T = TerminalPaneE2ETests

    static func makeHome() throws -> Fixture {
        try Fixture.makeHome([
            ".zshrc": .file(T.zshrc + "\n"),
            "Projects/app/README.md": "# app",
            "Projects/app/Sources/main.swift": "print(1)",
            "Projects/app/Docs/guide.md": "guide",
            "Documents/notes.txt": "notes",
        ])
    }

    static let env = T.env
    static let big = CGRect(x: 40, y: 40, width: 1500, height: 900)

    // MARK: helpers

    static func shells(_ app: SuperExplorerApp) async throws -> [JSONValue] { try await T.terminals(app) }

    static func split(_ app: SuperExplorerApp) async throws -> JSONValue {
        try await app.state().feature("terminal")["splits"].array.first ?? .null
    }

    /// The shell with this id.
    static func shell(_ app: SuperExplorerApp, _ id: String) async throws -> JSONValue {
        try await shells(app).first { $0["shellID"].string == id } ?? .null
    }

    /// The shell that has the keyboard (the first responder), if any.
    static func keyboard(_ app: SuperExplorerApp) async throws -> JSONValue? {
        try await shells(app).first { $0["focused"].bool == true }
    }

    static func frame(_ shell: JSONValue) -> CGRect {
        CGRect(
            x: shell["frame"]["x"].double ?? 0, y: shell["frame"]["y"].double ?? 0, width: shell["frame"]["width"].double ?? 0,
            height: shell["frame"]["height"].double ?? 0)
    }

    /// Wait until the pane holds `count` shells that all run at a prompt.
    static func waitForShells(_ app: SuperExplorerApp, _ count: Int, _ what: String? = nil) async throws {
        try await app.waitUntil(timeout: 20, what ?? "\(count) shells, each at its prompt") { state in
            let all = state.feature("terminal")["terminals"].array
            return all.count == count && all.allSatisfy { $0["running"].bool == true && $0["text"].string?.contains(" %") == true }
        }
    }

    /// Wait until `predicate` holds for the shell `id`.
    static func wait(_ app: SuperExplorerApp, _ id: String, _ what: String, timeout: TimeInterval = 10, _ predicate: @Sendable (JSONValue) -> Bool) async throws {
        do {
            try await app.waitUntil(timeout: timeout, what) {
                predicate($0.feature("terminal")["terminals"].array.first { $0["shellID"].string == id } ?? .null)
            }
        } catch {
            Issue.record("\(what): the shell says \((try? await shell(app, id)) ?? .null)")
            throw error
        }
    }

    /// Type a line into whichever shell has the keyboard, then wait for `marker` to show in the shell `id` — and nowhere else.
    static func run(_ app: SuperExplorerApp, _ line: String, in id: String, expecting marker: String) async throws {
        try await T.run(app, line)
        try await wait(app, id, "\(marker) shows in the shell") { $0["text"].string?.contains(marker) == true }
        for other in try await shells(app) where other["shellID"].string != id {
            #expect(other["text"].string?.contains(marker) == false, "\(marker) must not show in another shell")
        }
    }

    /// Open the terminal beside the files; `alone`: Single Pane, the terminal has the whole window (room for many shells: a split needs a
    /// shell of at least 321 pt to share).
    static func openTerminal(_ app: SuperExplorerApp, alone: Bool = false) async throws {
        try await app.setFrame(big)
        try await app.key("ctrl+`")
        try await app.waitUntil("split right with a terminal") { $0.feature("split")["layout"].string == "right" }
        try await T.waitForPrompt(app, "app")
        guard alone else { return }
        try await app.click(identifier: "terminal.screen")
        try await app.key("ctrl+cmd+1")
        try await app.waitUntil("the terminal alone") { $0.feature("split")["paneCount"].int == 1 && $0.pane.viewMode == "terminal" }
        try await T.wait(app, "the terminal has the keyboard") { $0["focused"].bool == true }
    }

    static func splitPane(_ app: SuperExplorerApp, _ key: String, expecting count: Int) async throws {
        try await app.key(key)
        try await waitForShells(app, count)
        try await app.waitUntil("the new shell has the keyboard") { state in
            let all = state.feature("terminal")["terminals"].array
            return all.first { $0["focused"].bool == true }?["modelFocus"].bool == true
        }
    }

    static func focusedID(_ app: SuperExplorerApp) async throws -> String { try await split(app)["focused"].string ?? "" }

    static func click(_ app: SuperExplorerApp, _ shell: JSONValue) async throws {
        let f = frame(shell)
        try await app.click(x: f.midX, y: f.midY)
    }

    // MARK: splitting

    @Test("Split right and down, then split a split: six real shells, each runs its own command and shows only its own output")
    func splitAsOftenAsYouLike() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, alone: true)
            let first = try await Self.focusedID(app)
            let pane = try await Self.shells(app)[0]["paneID"].string
            #expect(try await Self.shells(app).count == 1 && first == pane, "one shell: its id is the pane's")
            let single = try await Self.split(app)
            #expect(single["count"].int == 1 && single["markVisible"].bool == false)

            // ⌃⌘\ — a new shell on the right, in the same folder, with the keyboard
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 2)
            let second = try await Self.focusedID(app)
            #expect(second != first)
            let all = try await Self.shells(app)
            #expect(all.map { $0["shellID"].string } == [first, second], "reading order: left, then right")
            #expect(all.map { $0["primary"].bool } == [true, false])
            #expect(all[1]["folder"].string == all[0]["folder"].string, "a split starts in the folder of the shell it was split from")
            #expect(Self.frame(all[0]).maxX <= Self.frame(all[1]).minX + 1 && Self.frame(all[0]).height == Self.frame(all[1]).height)
            let tree = try await Self.split(app)["tree"]
            #expect(tree["axis"].string == "columns" && tree["first"]["shell"].string == first && tree["second"]["shell"].string == second)
            #expect(try await Self.keyboard(app)?["shellID"].string == second)
            #expect(try await Self.split(app)["markVisible"].bool == true, "the focused shell is marked once there are two")

            // each shell has its own process and its own screen
            #expect(try await Set(Self.shells(app).compactMap { $0["pid"].int }).count == 2)
            try await Self.run(app, "echo two-$((6*7))", in: second, expecting: "two-42")

            // ⌃⌘- below the second one; then right of that, below that, and below the first: six shells
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 3)
            let third = try await Self.focusedID(app)
            try await Self.run(app, "echo three-$((6*7))", in: third, expecting: "three-42")
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 4)
            let fourth = try await Self.focusedID(app)
            try await Self.run(app, "echo four-$((6*7))", in: fourth, expecting: "four-42")
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 5)
            let fifth = try await Self.focusedID(app)
            try await Self.run(app, "echo five-$((6*7))", in: fifth, expecting: "five-42")
            try await Self.click(app, try await Self.shell(app, first))
            try await Self.wait(app, first, "the first shell has the keyboard") { $0["focused"].bool == true && $0["modelFocus"].bool == true }
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 6)
            let sixth = try await Self.focusedID(app)
            try await Self.run(app, "echo six-$((6*7))", in: sixth, expecting: "six-42")

            let ids = [first, second, third, fourth, fifth, sixth]
            #expect(Set(ids).count == 6)
            let after = try await Self.split(app)
            #expect(after["count"].int == 6 && after["shells"].strings.count == 6)
            #expect(Set(after["shells"].strings) == Set(ids))
            #expect(Set(try await Self.shells(app).compactMap { $0["pid"].int }).count == 6, "six processes")
            // every shell is on screen, with a size of its own, and none overlaps another
            let frames = try await Self.shells(app).map(Self.frame)
            for (i, a) in frames.enumerated() {
                #expect(a.width >= 160 && a.height >= 80, "shell \(i) keeps the minimum size: \(a)")
                for b in frames[(i + 1)...] { #expect(a.intersection(b).width < 2 || a.intersection(b).height < 2, "\(a) overlaps \(b)") }
            }
            // each one's columns / rows were told to its own shell
            for shell in try await Self.shells(app) { #expect((shell["columns"].int ?? 0) > 10 && (shell["rows"].int ?? 0) > 3) }

            // type a command in each by clicking it: the output lands in THAT shell
            for (n, id) in ids.enumerated() {
                try await Self.click(app, try await Self.shell(app, id))
                try await Self.wait(app, id, "the click gives shell \(n + 1) the keyboard") { $0["focused"].bool == true && $0["modelFocus"].bool == true }
                let marker = "tag-\(n + 1)-\(String(id.prefix(4)).lowercased())"
                try await Self.run(app, "echo \(marker)", in: id, expecting: marker)
            }
            #expect(try await Self.shells(app).filter { $0["focused"].bool == true }.count == 1, "exactly one shell has the keyboard")
            #expect(try await Self.shell(app, first)["primary"].bool == true)
        }
    }

    @Test("Moving between shells: a click, ⌃⌘] / ⌃⌘[, ⌃⌘ + arrows; the focused shell is marked and the others are not")
    func movingBetweenShells() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app)
            let a = try await Self.focusedID(app)
            // a | (b / c)
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 2)
            let b = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 3)
            let c = try await Self.focusedID(app)

            func expectKeyboard(_ id: String, _ what: String) async throws {
                try await Self.wait(app, id, what) { $0["focused"].bool == true && $0["modelFocus"].bool == true }
                #expect(try await Self.split(app)["focused"].string == id)
                #expect(try await Self.shells(app).filter { $0["focused"].bool == true }.count == 1)
            }
            // next / previous in reading order, wrapping
            try await app.key("ctrl+cmd+]")
            try await expectKeyboard(a, "next wraps to the first")
            try await app.key("ctrl+cmd+]")
            try await expectKeyboard(b, "next")
            try await app.key("ctrl+cmd+[")
            try await expectKeyboard(a, "previous")
            try await app.key("ctrl+cmd+[")
            try await expectKeyboard(c, "previous wraps to the last")
            // by direction: c is below b, a is left of both
            try await app.key("ctrl+cmd+up")
            try await expectKeyboard(b, "up")
            try await app.key("ctrl+cmd+left")
            try await expectKeyboard(a, "left")
            try await app.key("ctrl+cmd+right")
            try await expectKeyboard(b, "right from a: the one it overlaps first")
            try await app.key("ctrl+cmd+down")
            try await expectKeyboard(c, "down")
            // at the edge nothing moves (the menu line is dimmed)
            try await app.key("ctrl+cmd+down")
            try await expectKeyboard(c, "no shell below c")
            #expect(try await app.menu(["View", "Terminal", "Go to Terminal Split Below"], perform: false).enabled == false)

            // a click, and a click on the one that is not under the pointer's last place
            try await Self.click(app, try await Self.shell(app, a))
            try await expectKeyboard(a, "a click")
            // keys really reach the focused shell: type, and read it back in THAT shell only
            try await Self.run(app, "echo kbd-a", in: a, expecting: "kbd-a")
            try await app.key("ctrl+cmd+]")
            try await Self.run(app, "echo kbd-b", in: b, expecting: "kbd-b")

            // the quiet marker is the system focus colour; it is hidden again with one shell
            let marked = try await Self.split(app)
            #expect(marked["markVisible"].bool == true && ["focus", "accent", "inactive"].contains(marked["markColor"].string ?? ""))
        }
    }

    @Test("The menu: View ▸ Terminal has every line, the right-click menu splits, and the pane's header has two buttons")
    func menusAndButtons() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            // a file pane: the terminal lines are dimmed
            #expect(try await app.menu(["View", "Terminal", "Split Terminal Right"], perform: false).enabled == false)
            try await Self.openTerminal(app, alone: true)
            for line in ["Split Terminal Right", "Split Terminal Down"] {
                #expect(try await app.menu(["View", "Terminal", line], perform: false).enabled == true, "\(line)")
            }
            for line in ["Close Terminal Split", "Next Terminal Split", "Previous Terminal Split", "Equalize Terminal Splits"] {
                #expect(try await app.menu(["View", "Terminal", line], perform: false).enabled == false, "\(line): one shell has nothing to go to")
            }
            #expect(try await app.menu(["View", "Terminal", "Split Terminal Right"]).performed)
            try await Self.waitForShells(app, 2)
            for line in ["Close Terminal Split", "Next Terminal Split", "Previous Terminal Split", "Equalize Terminal Splits"] {
                #expect(try await app.menu(["View", "Terminal", line], perform: false).enabled == true, "\(line)")
            }

            // the header's buttons (the lone pane is number 1)
            try await app.click(identifier: "terminal.header-split-down:1")
            try await Self.waitForShells(app, 3)
            try await app.click(identifier: "terminal.header-split-right:1")
            try await Self.waitForShells(app, 4)

            // right-click in a shell: the menu offers the split lines with their keys
            let target = try await Self.shells(app)[0]
            let f = Self.frame(target)
            let lines = try #require(try await app.contextMenu(x: f.midX, y: f.midY))
            #expect(lines.contains("Split Terminal Right") && lines.contains("Split Terminal Down") && lines.contains("Close Terminal Split"), "\(lines)")
            try await app.contextMenu(x: f.midX, y: f.midY, pick: lines.firstIndex(of: "Split Terminal Down"))
            try await Self.waitForShells(app, 5)
            // the shell that was right-clicked is the one that was split: the first shell now has a shell below it
            let tree = try await Self.split(app)["tree"]
            #expect(tree["first"]["axis"].string == "rows" && tree["first"]["first"]["shell"].string == target["shellID"].string, "\(tree)")

            // ⌃⌘W closes the focused split only
            let focusedBefore = try await Self.focusedID(app)
            try await app.key("ctrl+cmd+w")
            try await app.waitUntil("one shell fewer") { $0.feature("terminal")["splits"][0]["count"].int == 4 }
            #expect(try await Self.shell(app, focusedBefore)["pid"].int == nil, "the closed shell is gone")
            try await Self.waitForShells(app, 4)
        }
    }

    // MARK: closing

    @Test("exit closes only that shell and its sibling takes the room; the last shell's exit closes the pane as before")
    func exitClosesOneShell() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, alone: true)
            let a = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 2)
            let b = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 3)
            let c = try await Self.focusedID(app)
            let pidA = try await Self.shell(app, a)["pid"].int ?? 0, pidB = try await Self.shell(app, b)["pid"].int ?? 0
            let widthC = Self.frame(try await Self.shell(app, c)).width

            // exit in b (click it first): its pid ends, a and c live, c grows into b's room (b | c shared one half)
            try await Self.click(app, try await Self.shell(app, b))
            try await Self.wait(app, b, "b has the keyboard") { $0["focused"].bool == true }
            try await T.run(app, "exit")
            try await T.waitForExit(pidB, "the shell that said exit")
            try await app.waitUntil("two shells") { $0.feature("terminal")["splits"][0]["count"].int == 2 }
            #expect(try await Self.shells(app).compactMap { $0["shellID"].string } == [a, c])
            try await app.waitUntil("c took b's room") { state in
                (state.feature("terminal")["terminals"].array.first { $0["shellID"].string == c }?["frame"]["width"].double ?? 0) > widthC + 20
            }
            #expect(T.alive(pidA), "the others keep running")
            #expect(try await Self.split(app)["tree"]["axis"].string == "columns")
            // the keyboard went to the shell that took its place, and it can be typed into at once
            try await app.waitUntil("the keyboard is in a shell") { $0.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true } }
            let heard = try await Self.keyboard(app)?["shellID"].string ?? ""
            #expect(heard == c || heard == a)
            try await Self.run(app, "echo still-here", in: heard, expecting: "still-here")

            // exit in the primary shell (a): c becomes the pane's primary shell
            try await Self.click(app, try await Self.shell(app, a))
            try await T.run(app, "exit")
            try await T.waitForExit(pidA, "the first shell")
            try await Self.wait(app, c, "c is the primary now") { $0["primary"].bool == true }
            let lone = try await Self.split(app)
            let widthAlone = Self.frame(try await Self.shell(app, c)).width
            #expect(lone["count"].int == 1 && widthAlone > 600)
            #expect(try await Self.split(app)["primary"].string == c)
            #expect(try await Self.split(app)["markVisible"].bool == false, "one shell: no marker")

            // the last shell: the pane closes, exactly as TM1's does (alone in its tab it turns back into the folder's list)
            try await Self.click(app, try await Self.shell(app, c))
            try await T.run(app, "exit")
            try await app.waitUntil("the pane is gone") {
                $0.feature("split")["layout"].string == "single" && $0.feature("terminal")["terminals"].array.isEmpty && $0.pane.viewMode == "list"
            }
        }
    }

    @Test("A busy shell asks before it closes: one split asks about that shell only, the pane's ✕ and a smaller layout ask about every busy one")
    func busyShellsAsk() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app)
            let a = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 2)
            let b = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 3)
            let c = try await Self.focusedID(app)

            // c runs something: closing ITS split asks, naming that command
            try await T.run(app, "sleep 71")
            try await Self.wait(app, c, "c is busy") { $0["busy"].string == "sleep 71" }
            let sleeper = try await Self.shell(app, c)["pid"].int ?? 0
            try await app.key("ctrl+cmd+w")
            try await TerminalFollowE2ETests.waitForQuestion(app, "“sleep 71” is still running")
            #expect(try await TerminalFollowE2ETests.question(app)["title"].string == "Close the terminal?")
            try await app.key("escape")
            try await TerminalFollowE2ETests.waitForNoQuestion(app)
            #expect(try await Self.split(app)["count"].int == 3, "Cancel keeps every shell")
            #expect(T.alive(sleeper))

            // an idle shell's split closes without a word, although another one is busy
            try await app.key("ctrl+cmd+[")
            try await Self.wait(app, b, "b has the keyboard") { $0["focused"].bool == true && $0["modelFocus"].bool == true }
            try await app.key("ctrl+cmd+w")
            try await app.waitUntil("b is closed without a question") { $0.feature("terminal")["splits"][0]["count"].int == 2 }
            #expect(try await TerminalFollowE2ETests.question(app)["message"].string == nil)
            #expect(try await Self.shells(app).compactMap { $0["shellID"].string }.contains(c) && T.alive(sleeper))

            // two busy shells: the pane's ✕ asks once and names how many
            try await Self.click(app, try await Self.shell(app, a))
            try await T.run(app, "sleep 72")
            try await Self.wait(app, a, "a is busy") { $0["busy"].string == "sleep 72" }
            let sleeperA = try await Self.shell(app, a)["pid"].int ?? 0
            try await app.click(identifier: "split.close:2")
            try await TerminalFollowE2ETests.waitForQuestion(app, "2 terminals are still running commands.")
            let message = try await TerminalFollowE2ETests.question(app)["message"].string ?? ""
            #expect(message.contains("“sleep 71” in app") && message.contains("“sleep 72” in app"), "\(message)")
            #expect(try await TerminalFollowE2ETests.question(app)["title"].string == "Close the terminals?")
            // so does a smaller layout (Single keeps the file pane: the whole terminal pane goes)
            try await app.key("escape")
            try await TerminalFollowE2ETests.waitForNoQuestion(app)
            try await app.key("opt+cmd+1")
            try await app.key("ctrl+cmd+1")
            try await TerminalFollowE2ETests.waitForQuestion(app, "2 terminals are still running commands.")
            try await app.click(identifier: "terminal.close.confirm")
            try await app.waitUntil("one pane, no terminal") {
                $0.feature("split")["layout"].string == "single" && $0.feature("terminal")["terminals"].array.isEmpty
            }
            try await T.waitForExit(sleeper, "the busy shell")
            try await T.waitForExit(sleeperA, "the other busy shell")
        }
    }

    // MARK: dividers

    @Test("Dividers: drag one, double-click one back to 50 / 50, equalize; the tab keeps the positions")
    func dividers() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, userData: userData.path, env: Self.env) { app in
            try await Self.openTerminal(app)
            let a = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 2)
            let b = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 3)
            let c = try await Self.focusedID(app)

            var dividers = try await Self.split(app)["dividers"].array
            #expect(dividers.count == 2 && dividers[0]["path"].string == "" && dividers[0]["axis"].string == "columns")
            #expect(dividers[1]["path"].string == "1" && dividers[1]["axis"].string == "rows")
            #expect(abs((dividers[0]["share"].double ?? 0) - 0.5) < 0.001)

            // drag the vertical divider 150 pt to the left: a gets narrower, b and c wider, the share is kept
            let before = Self.frame(try await Self.shell(app, a)).width
            let x = dividers[0]["x"].double ?? 0, y = dividers[0]["yFromTop"].double ?? 0
            try await app.drag(fromX: x, fromY: y, toX: x - 150, toY: y)
            try await app.waitUntil("the divider moved") { state in
                let w = state.feature("terminal")["terminals"].array.first { $0["shellID"].string == a }?["frame"]["width"].double ?? 0
                return w < before - 100
            }
            let after = Self.frame(try await Self.shell(app, a)).width
            #expect(abs((before - after) - 150) < 6, "the divider followed the pointer: \(before) → \(after)")
            let share = try await Self.split(app)["tree"]["share"].double ?? 0
            let shown = try await Self.split(app)["dividers"][0]["shown"].double ?? 0
            #expect(share < 0.5 && abs(share - shown) < 0.01, "the tab holds the share")
            #expect(Self.frame(try await Self.shell(app, b)).width == Self.frame(try await Self.shell(app, c)).width)
            // …and the session has it
            try await N2_TabsAndWindowsTests.waitForSession(userData, "the share is saved") { file in
                let panes = N2_TabsAndWindowsTests.sessionWindows(file).first.flatMap { N2_TabsAndWindowsTests.sessionTabs($0).first }?["panes"] as? [[String: Any]] ?? []
                let tree = (panes.last?["terminalSplit"] as? [String: Any])?["tree"] as? [String: Any]
                return abs(((tree?["share"] as? Double) ?? 0.5) - share) < 0.001
            }

            // a window resize keeps the shares (the tab owns the positions)
            let widthB = Self.frame(try await Self.shell(app, b)).width
            try await app.setFrame(CGRect(x: 40, y: 40, width: 1700, height: 900))
            try await app.waitUntil("wider") { state in
                (state.feature("terminal")["terminals"].array.first { $0["shellID"].string == b }?["frame"]["width"].double ?? 0) > widthB + 20
            }
            #expect(abs((try await Self.split(app)["tree"]["share"].double ?? 0) - share) < 0.0001)

            // a double-click on a divider is 50 / 50 again
            dividers = try await Self.split(app)["dividers"].array
            try await app.click(x: dividers[0]["x"].double ?? 0, y: dividers[0]["yFromTop"].double ?? 0, count: 2)
            try await app.waitUntil("half again") { abs(($0.feature("terminal")["splits"][0]["tree"]["share"].double ?? 0) - 0.5) < 0.001 }

            // the horizontal one by the keyboard-free way: equalize puts every divider at its even share
            try await app.drag(fromX: dividers[1]["x"].double ?? 0, fromY: dividers[1]["yFromTop"].double ?? 0, toX: dividers[1]["x"].double ?? 0, toY: (dividers[1]["yFromTop"].double ?? 0) - 120)
            try await app.waitUntil("the lower divider moved") { abs(($0.feature("terminal")["splits"][0]["tree"]["second"]["share"].double ?? 0.5) - 0.5) > 0.05 }
            try await app.key("ctrl+cmd+=")
            try await app.waitUntil("equal again") { state in
                let tree = state.feature("terminal")["splits"][0]["tree"]
                return abs((tree["share"].double ?? 0) - 0.5) < 0.001 && abs((tree["second"]["share"].double ?? 0) - 0.5) < 0.001
            }
            _ = c
        }
    }

    @Test("A split is refused, quietly, when a shell would be left smaller than 160 × 80 pt; nothing else limits the count")
    func notBelowTheMinimum() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 40, y: 40, width: 1100, height: 700))
            try await app.key("ctrl+`")
            try await app.waitUntil("a terminal") { $0.feature("split")["layout"].string == "right" }
            try await T.waitForPrompt(app, "app")
            try await app.click(identifier: "terminal.screen")
            try await app.key("ctrl+cmd+1")
            try await app.waitUntil("the terminal alone") { $0.feature("split")["paneCount"].int == 1 }
            #expect(try await app.state().feature("terminal")["refusedSplits"].int == 0)
            var count = 1
            // split right again and again: each is a real shell until the one being split is too narrow to share
            while count < 12 {
                let refused = try await app.state().feature("terminal")["refusedSplits"].int ?? 0
                try await app.key("ctrl+cmd+\\")
                let known = count
                try await app.waitUntil("a new shell or a refusal") { state in
                    (state.feature("terminal")["splits"][0]["count"].int ?? 0) > known || (state.feature("terminal")["refusedSplits"].int ?? 0) > refused
                }
                if (try await app.state().feature("terminal")["refusedSplits"].int ?? 0) > refused { break }
                count += 1
                try await Self.waitForShells(app, count)
            }
            #expect(count >= 3, "several shells fit before the refusal")
            #expect((try await app.state().feature("terminal")["refusedSplits"].int ?? 0) >= 1, "a split that leaves less than the minimum is refused")
            #expect(try await Self.split(app)["count"].int == count)
            for shell in try await Self.shells(app) { #expect(Self.frame(shell).width >= 160, "every shell keeps 160 pt") }
            // a split that does fit (down: there is height) still works
            try await app.key("ctrl+cmd+-")
            try await Self.waitForShells(app, count + 1)
            // the window's minimum grew with the shells (SP1's decision: panes keep a minimum and the window's minimum grows), and a
            // window made smaller by code is grown back, so no shell is left under 160 pt
            let minimum = try await app.state().feature("split")["windowMinSize"]["width"].double ?? 0
            #expect(minimum > 640 && minimum >= Double(count * 160 + count - 1), "the minimum holds \(count) shells: \(minimum)")
            try await app.setFrame(CGRect(x: 40, y: 40, width: 500, height: 500))
            let held = count + 1
            try await app.waitUntil("every shell keeps 160 pt in a narrow window") { state in
                let all = state.feature("terminal")["terminals"].array
                return all.count == held && all.allSatisfy { ($0["frame"]["width"].double ?? 0) >= 159.5 && ($0["frame"]["height"].double ?? 0) >= 79.5 }
            }
        }
    }

    // MARK: follow, the primary shell

    @Test("Only the pane's first shell follows the files beside it; closing it makes the next one the primary shell")
    func onlyThePrimaryFollows() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app)
            let a = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 2)
            let b = try await Self.focusedID(app)
            #expect(try await Self.shell(app, a)["follows"].string != "")
            #expect(try await Self.shell(app, b)["follows"].string == "", "the others follow nothing")

            // `cd` in the second shell: it reports its own folder; the file pane and the first shell stay
            try await T.run(app, "cd Sources")
            try await Self.wait(app, b, "b is in Sources") { $0["folder"].string == "\(project)/Sources" }
            try await Task.sleep(for: .milliseconds(500))
            #expect(try await app.state().focusedWindow?.activeTab?.panes.first?.path == project, "the file pane did not move")
            #expect(try await Self.shell(app, a)["folder"].string == project)
            #expect(try await Self.shell(app, a)["text"].string?.contains("Sources") == false, "nothing was typed into the first shell")

            // the file pane moves: only the first shell is asked to follow
            try await app.key("cmd+shift+o")  // Documents
            try await Self.wait(app, a, "a followed the file pane") { $0["folder"].string == home.path("Documents") }
            #expect(try await Self.shell(app, b)["folder"].string == "\(project)/Sources", "b was not asked to go anywhere")
            #expect(try await Self.shell(app, b)["text"].string?.contains("Documents") == false)

            // the first shell goes; the second one is the primary now: the pane's folder is its folder, and it follows the files
            try await Self.click(app, try await Self.shell(app, a))
            let pidA = try await Self.shell(app, a)["pid"].int ?? 0
            try await T.run(app, "exit")
            try await T.waitForExit(pidA, "the primary shell")
            try await Self.wait(app, b, "b is the primary shell") { $0["primary"].bool == true && ($0["follows"].string ?? "") != "" }
            try await app.key("cmd+shift+h")  // the file pane goes home: the new primary shell follows
            try await Self.wait(app, b, "b followed", timeout: 15) { $0["folder"].string == home.path }
        }
    }

    // MARK: the session

    @Test("The shells come back after a relaunch: the shape, the dividers, the focus and each shell's folder")
    func sessionRoundTrip() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let project = home.path("Projects/app")
        let first = try await SuperExplorerApp.launch(startPath: project, home: home.path, userData: userData.path, env: Self.env)
        var pids: [Int] = []
        var treeBefore: JSONValue = .null
        var foldersBefore: [String] = []
        do {
            try await Self.openTerminal(first)
            let a = try await Self.focusedID(first)
            try await Self.splitPane(first, "ctrl+cmd+\\", expecting: 2)
            let b = try await Self.focusedID(first)
            try await T.run(first, "cd Sources")
            try await Self.wait(first, b, "b is in Sources") { $0["folder"].string == "\(project)/Sources" }
            try await Self.splitPane(first, "ctrl+cmd+-", expecting: 3)
            let c = try await Self.focusedID(first)
            try await T.run(first, "cd ../Docs")
            try await Self.wait(first, c, "c is in Docs") { $0["folder"].string == "\(project)/Docs" }
            // a's divider is at 35 %: drag
            let divider = try await Self.split(first)["dividers"][0]
            let x = divider["x"].double ?? 0, y = divider["yFromTop"].double ?? 0
            try await first.drag(fromX: x, fromY: y, toX: x - 200, toY: y)
            try await first.waitUntil("the divider moved") { ($0.feature("terminal")["splits"][0]["tree"]["share"].double ?? 0.5) < 0.45 }
            try await Self.click(first, try await Self.shell(first, b))
            try await Self.wait(first, b, "b has the keyboard") { $0["focused"].bool == true && $0["modelFocus"].bool == true }
            treeBefore = try await Self.split(first)["tree"]
            foldersBefore = try await Self.shells(first).compactMap { $0["folder"].string }
            pids = try await Self.shells(first).compactMap { $0["pid"].int }
            _ = a
            try await N2_TabsAndWindowsTests.waitForSession(userData, "the split is saved") { file in
                let panes = N2_TabsAndWindowsTests.sessionWindows(file).first.flatMap { N2_TabsAndWindowsTests.sessionTabs($0).first }?["panes"] as? [[String: Any]] ?? []
                let split = panes.last?["terminalSplit"] as? [String: Any]
                let folders = split?["folders"] as? [String: String] ?? [:]
                return split != nil && folders.count == 2 && folders.values.contains("\(project)/Docs")
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()
        for pid in pids { try await T.waitForExit(pid, "a shell of the app that quit") }

        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: Self.env) { app in
            try await Self.waitForShells(app, 3)
            let pane = try await Self.split(app)
            #expect(pane["count"].int == 3)
            let tree = pane["tree"]
            #expect(tree["axis"].string == treeBefore["axis"].string && tree["second"]["axis"].string == treeBefore["second"]["axis"].string)
            #expect(abs((tree["share"].double ?? 0) - (treeBefore["share"].double ?? 1)) < 0.001, "the divider is where it was")
            #expect(try await Self.shells(app).compactMap { $0["folder"].string } == foldersBefore, "each shell restarted in its folder")
            #expect(Set(try await Self.shells(app).compactMap { $0["pid"].int }).isDisjoint(with: pids), "fresh shells")
            // the focus came back: the second shell (reading order)
            let ids = pane["shells"].strings
            #expect(pane["focused"].string == ids[1])
            let restored = try await Self.shells(app)
            #expect(restored[0]["primary"].bool == true && restored[0]["shellID"].string == restored[0]["paneID"].string)
            // and they work: type in the one that has the focus
            try await app.waitUntil("the keyboard is in a shell") { $0.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true } }
            try await Self.run(app, "echo after-$((6*7))", in: try await Self.keyboard(app)?["shellID"].string ?? "", expecting: "after-42")
        }
    }

    // MARK: screenshots

    @Test("screenshots", arguments: [E2EKit.Appearance.light, .dark])
    func screenshots(_ appearance: E2EKit.Appearance) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, appearance: appearance, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1400, height: 800))
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await T.run(app, "ls -G")
            try await T.waitForText(app, "README.md")
            let a = try await Self.focusedID(app)
            try await Self.splitPane(app, "ctrl+cmd+\\", expecting: 2)
            try await T.run(app, "cd Sources && ls")
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 3)
            try await T.run(app, #"print -P "%F{red}red %F{green}green %F{blue}blue%f""#)
            try await Self.click(app, try await Self.shell(app, a))
            try await Self.splitPane(app, "ctrl+cmd+-", expecting: 4)
            try await T.run(app, "echo four shells, one pane")
            try await Task.sleep(for: .milliseconds(400))
            try await SplitViewTests.shot(app, appearance == .light ? "TM3-terminal-splits" : "TM3-terminal-splits-dark")
        }
    }
}
