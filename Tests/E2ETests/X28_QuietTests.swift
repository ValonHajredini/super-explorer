import CoreGraphics
import Darwin
import E2EKit
import Foundation
import Testing

/// A day's work, as the app holds it: three windows with twelve tabs, each a project's files beside a terminal in that project, a set of
/// apps in every "Open here" bar of which one shows only where there is a Swift package, and a folder with many projects to walk through.
struct Workday {
    static let projects = 12
    static let walk = 150

    let home: Fixture
    let userData: URL

    init() throws {
        var tree: [String: Fixture.Node] = [".zshrc": .file("PROMPT='se %1~ %# '\nunset RPROMPT\nunsetopt BEEP\n"), "Documents/notes.txt": "notes"]
        for p in 0..<Self.projects {
            let folder = "Projects/project-\(p)"
            tree["\(folder)/\(p % 3 == 0 ? "Package.swift" : "package.json")"] = "{}"
            for i in 0..<24 { tree["\(folder)/file-\(i).txt"] = .file("file \(i)\n") }
            for name in ["Sources", "Tests", "docs", "scripts"] { tree["\(folder)/\(name)/a.txt"] = "a" }
        }
        for i in 0..<Self.walk { tree["Walk/\(String(format: "%03d", i))/\(i % 5 == 0 ? "Package.swift" : "file.txt")"] = "x" }
        home = try Fixture.makeHome(tree)
        userData = URL(fileURLWithPath: "/private/tmp/se-X28-ud-\(String(UUID().uuidString.lowercased().prefix(8)))")
        let settings = userData.appendingPathComponent("settings")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)

        func pane(_ folder: String, _ view: String) -> [String: Any] { ["path": home.path(folder), "viewMode": view] }
        func tab(_ p: Int) -> [String: Any] {
            let folder = "Projects/project-\(p)"
            return ["layout": "right", "activePane": p % 2, "panes": [pane(folder, "icon"), pane(folder, "terminal")]]
        }
        func window(_ tabs: Range<Int>, x: Int) -> [String: Any] {
            ["frame": ["x": x, "y": 80, "width": 1200, "height": 760], "isFullScreen": false, "selectedTab": 0, "tabs": tabs.map(tab)]
        }
        let session: [String: Any] = ["version": 1, "windows": [window(0..<4, x: 40), window(4..<8, x: 90), window(8..<12, x: 140)]]
        try JSONSerialization.data(withJSONObject: session).write(to: settings.appendingPathComponent("session.json"))
        let sets: [String: Any] = [
            home.path: [
                "inherit": true,
                "items": [
                    LauncherWorld.item("always", LauncherWorld.calculator), LauncherWorld.item("notes", LauncherWorld.notes),
                    LauncherWorld.item("swift", LauncherWorld.textEdit, when: ["*.xcodeproj", "*.xcworkspace", "Package.swift"]),
                ],
            ] as [String: Any]
        ]
        try JSONSerialization.data(withJSONObject: ["sets": sets]).write(to: settings.appendingPathComponent("launcher.json"))
    }

    func delete() {
        home.delete()
        try? FileManager.default.removeItem(at: userData)
    }

    func run<T: Sendable>(env: [String: String] = [:], _ body: (SuperExplorerApp) async throws -> T) async throws -> T {
        var all = ["SHELL": "/bin/zsh", "SE_LAUNCHER_DEFAULTS": "terminal"]
        all.merge(env) { $1 }
        return try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: all) { app in
            try await app.waitUntil(timeout: 30, light: true, "three windows, twelve tabs, twelve shells") { state in
                state.windows.count == 3 && state.tabCount == Self.projects && state.feature("terminal")["terminals"].array.count >= 3
            }
            return try await body(app)
        }
    }
}

/// X28 — the app is at rest when nothing happens. A view that follows the model runs again whenever something it read has changed; two
/// that change what the other one reads keep each other going for ever, with a full core and memory that only grows. These tests bring
/// the app into the state where that happened and then look at it for a while: nothing may run.
@Suite("X28 · At rest when nothing happens", .serialized)
struct QuietTests {
    static func usage(_ app: SuperExplorerApp) -> (cpu: Double, megabytes: Double) {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(app.pid, RUSAGE_INFO_V2, $0) }
        }
        guard result == 0 else { return (0, 0) }
        var timebase = mach_timebase_info()
        mach_timebase_info(&timebase)
        let seconds = Double(usage.ri_user_time + usage.ri_system_time) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        return (seconds, Double(usage.ri_phys_footprint) / 1_048_576)
    }

    /// The share of one core the app uses over the next `seconds`, with nobody asking it anything.
    static func load(_ app: SuperExplorerApp, over seconds: Double) async throws -> Double {
        let before = usage(app).cpu
        try await Task.sleep(for: .seconds(seconds))
        return (usage(app).cpu - before) / seconds
    }

    /// How often the views that follow the model ran since launch, by the place in the code that made them.
    static func loops(_ app: SuperExplorerApp) async throws -> [String: Int] {
        try await app.state(light: true).feature("loops")["runs"].object.compactMapValues(\.int)
    }

    /// What ran between two looks, the busiest first.
    static func grown(_ before: [String: Int], _ after: [String: Int]) -> [(place: String, runs: Int)] {
        after.map { ($0.key, $0.value - (before[$0.key] ?? 0)) }.filter { $0.1 != 0 }.sorted { $0.1 > $1.1 }
    }

    static func work(_ app: SuperExplorerApp) async throws -> (reads: Int, rebuilds: Int) {
        let work = try await app.launcher()["work"]
        return (work["folderReads"].int ?? -1, work["rebuilds"].int ?? -1)
    }

    /// How often the rows of a window's sidebar were made, all windows together.
    static func sidebars(_ app: SuperExplorerApp) async throws -> Int {
        try await app.state(light: true).feature("sidebar")["rebuilds"].int ?? -1
    }

    /// Hand folders to the app as the Dock does: each opens in a tab of the front window.
    static func open(_ paths: [String], in app: SuperExplorerApp, userData: URL) async throws {
        try JSONSerialization.data(withJSONObject: paths).write(to: userData.appendingPathComponent("e2e-open-urls.json"))
        try await app.command("open-from-outside.e2e-deliver")
    }

    @Test("twelve project tabs and a walk through a hundred and fifty folders: when the user lets go, everything stops")
    func aWorkdayRests() async throws {
        let day = try Workday()
        defer { day.delete() }
        try await day.run { app in
            try await Self.open([day.home.path("Walk")], in: app, userData: day.userData)
            try await app.waitUntil(light: true, "the walk is in front") { $0.pane.folderName == "Walk" && $0.pane.visibleCount == Workday.walk }
            // a selected folder is what the bar opens, so every step asks what that folder holds
            try await app.key("cmd+2")
            try await app.waitUntil(light: true, "a list") { $0.pane.viewMode == "list" }
            for _ in 0..<Workday.walk { try await app.key("down") }
            try await app.waitUntil(light: true, "the walk is over") { $0.pane.selectionCount == 1 }
            #expect(try await app.state().pane.selectedNames == ["\(Workday.walk - 1)"])
            try await Task.sleep(for: .seconds(3))

            let load = try await Self.load(app, over: 5)
            print("QUIET workday: \(Int(load * 100)) % of a core at rest, \(Int(Self.usage(app).megabytes)) MB")
            #expect(load < 0.1, "the app uses \(Int(load * 100)) % of a core at rest")

            // something is written all the time on every Mac: the free space changes, and the sidebars have nothing to do with it
            let writing = Task { () -> Int in
                var kilobytes = 0
                while !Task.isCancelled {
                    kilobytes += 4096
                    try? Data(count: 4_194_304).write(to: day.userData.appendingPathComponent("written-\(kilobytes % 32768)"))
                    try? await Task.sleep(for: .milliseconds(200))
                }
                return kilobytes
            }
            let before = try await Self.work(app), loops = try await Self.loops(app), sidebars = try await Self.sidebars(app)
            try await Task.sleep(for: .seconds(5))
            let after = try await Self.work(app), ran = Self.grown(loops, try await Self.loops(app)), sidebarsAfter = try await Self.sidebars(app)
            writing.cancel()
            print("QUIET workday: bars \(before) → \(after), sidebars \(sidebars) → \(sidebarsAfter), views that ran: \(ran), \(await writing.value) KB written")
            #expect(sidebarsAfter == sidebars, "the sidebars are made anew although nothing in them changed")
            #expect(after.reads == before.reads, "folders are read although nothing changed")
            #expect(after.rebuilds == before.rebuilds, "the bars are rebuilt although nothing changed")
            #expect(ran.isEmpty, "views follow a model that does not change: \(ran)")
            #expect(
                before.reads >= Workday.walk && before.reads < 2 * (Workday.walk + Workday.projects),
                "\(before.reads) folder reads for a walk through \(Workday.walk) folders")

            // …and the bars still say the right thing: a project with a package has all three apps, a folder that gets one now, too
            try day.home.write("Walk/\(Workday.walk - 1)/Package.swift", "// swift")
            try await app.key("up")
            try await app.key("down")
            try await app.waitForBar(["Calculator", "Notes", "TextEdit"])
        }
    }

    @Test("a bar that makes its buttons anew gives the old ones' memory back")
    func rebuildsCostNoMemory() async throws {
        let day = try Workday()
        defer { day.delete() }
        try await day.run { app in
            func thousand() async throws {
                let before = try await Self.work(app).rebuilds
                try await app.command("launcher.e2e-rebuild")
                for _ in 0..<900 where try await Self.work(app).rebuilds < before + 1000 { try await Task.sleep(for: .milliseconds(100)) }
                #expect(try await Self.work(app).rebuilds >= before + 1000)
            }
            try await app.key("cmd+opt+1")  // the files: a terminal has no bar
            try await thousand()  // what AppKit keeps for a while is there now
            let before = Self.usage(app).megabytes
            for _ in 0..<3 { try await thousand() }
            let grown = Self.usage(app).megabytes - before
            print("QUIET rebuilds: \(before) MB + \(grown) MB in 3000 rebuilds")
            #expect(grown < 3, "3000 rebuilds of a bar left \(grown) MB behind")
        }
    }

    /// A program that prints twenty times a second. (A window that is closed while a program runs in it is put away, TM9.)
    @Test("a terminal in a tab behind another one, or in a window that was put away: it is painted now and then only, and at once when it shows")
    func aHiddenTerminalIsHardlyPainted() async throws {
        let home = try ClickMapTests.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: ClickMapTests.env) { app in
            func terminal() async throws -> JSONValue {
                try #require(try await app.state(light: true).feature("terminal")["terminals"].array.first, "the terminal is gone")
            }
            func paintings(over seconds: Double) async throws -> Int {
                let before = try await terminal()["paintings"].int ?? 0
                try await Task.sleep(for: .seconds(seconds))
                return (try await terminal()["paintings"].int ?? 0) - before
            }
            func waitUntilShown(_ shown: Bool, _ what: String) async throws {
                try await app.waitUntil(light: true, what) { $0.feature("terminal")["terminals"].array.first?["shown"].bool == shown }
            }
            try await ClickMapTests.openTerminal(app, view: "Icons")
            try await TerminalPaneE2ETests.run(app, "zsh ../noise.zsh")
            try await TerminalPaneE2ETests.waitForText(app, "......")
            #expect(try await terminal()["shown"].bool == true)
            let inFront = try await paintings(over: 5)
            #expect(inFront > 20, "a terminal that shows is painted as it changes, not \(inFront) times in five seconds")

            func looksRight(_ place: String) async throws {
                try await waitUntilShown(true, "back from \(place)")
                // (what was left out is painted within the same turn: a program that prints would hide that, so it is asked at once)
                #expect(try await terminal()["painted"].bool == true, "\(place): the screen shows something old")
                let again = try await paintings(over: 5)
                #expect(again > 20, "\(place): painted \(again) times in five seconds after it came back")
            }

            try await app.key("cmd+t")
            try await waitUntilShown(false, "another tab in front")
            let behind = try await paintings(over: 10)
            #expect(behind >= 3 && behind <= 7, "painted \(behind) times in ten seconds behind another tab")
            let text = try await terminal()["text"].string ?? ""
            try await Task.sleep(for: .seconds(1))
            #expect(try await terminal()["text"].string != text, "its program goes on")
            try await app.key("ctrl+tab")
            try await looksRight("the tab behind")

            try await app.key("cmd+shift+w")
            try await waitUntilShown(false, "the window is put away")
            let away = try await paintings(over: 10)
            #expect(away >= 3 && away <= 7, "painted \(away) times in ten seconds in a window that was put away")
            #expect(try await app.command("windows.e2e-dock-reopen"))
            try await looksRight("the window that was put away")
            print("QUIET hidden terminal: \(inFront) paintings in 5 s in front, \(behind) in 10 s behind another tab, \(away) in 10 s put away")

            try await ClickMapTests.go(app, to: 2)
            try await app.key("ctrl+c")
            try await TerminalPaneE2ETests.waitForPrompt(app, "app")
        }
    }

    /// An agent at work beside the icons. All of them were made anew each time it wrote to a file, and the picture of that file went away until
    /// there was a new one.
    @Test("one file is written to again and again: its own tile follows, the others are left alone, and a name that is being typed goes on", arguments: ["Icons", "Gallery"])
    func oneFileIsWrittenTo(view: String) async throws {
        var tree: [String: Fixture.Node] = ["a log.txt": "start\n", "b picture.png": .data(makePNG(width: 320, height: 200))]
        for i in 1...40 { tree["file-\(i).txt"] = .file("file \(i)\n") }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.chooseView(view)
            let feature = view == "Icons" ? "icon-view" : "gallery"
            @Sendable func tile(_ state: AppState, _ name: String) -> JSONValue {
                state.feature(feature)["tiles"].array.first { $0["name"].string == name } ?? .null
            }
            try await app.waitUntil(timeout: 10, "both have their picture") { state in
                ["a log.txt", "b picture.png"].allSatisfy { tile(state, $0)["hasThumbnail"].bool == true }
            }
            // the name of the very file that is written to is being typed meanwhile
            try await app.type("a log")
            try await app.waitUntil("the log is selected") { $0.pane.selectedNames == ["a log.txt"] }
            try await app.key("return")
            try await app.waitUntil("its name is being edited") { !$0.feature("fileops")["rename"].isNull }
            let reloads = try await app.state().feature(feature)["reloads"].int

            let line = "one more line\n"
            for (number, letter) in "journal".enumerated() {
                try ("start\n" + String(repeating: line, count: number + 1)).write(toFile: fx.path("a log.txt"), atomically: false, encoding: .utf8)
                try await app.type(String(letter))
                try await Task.sleep(for: .milliseconds(250))
                #expect(tile(try await app.state(), "a log.txt")["hasThumbnail"].bool == true, "\(view): its picture stays until there is a new one")
            }
            // …and a picture is replaced by one of another shape
            try makePNG(width: 200, height: 320).write(to: URL(fileURLWithPath: fx.path("b picture.png")))
            let size = "\(6 + 7 * line.utf8.count)"
            try await app.waitUntil(timeout: 10, "\(view): the tiles have followed") { state in
                if view == "Gallery" { return state.feature(feature)["caption"]["detail"].string?.contains(size) == true && (state.feature(feature)["refreshes"].int ?? 0) > 1 }
                return tile(state, "a log.txt")["info"].string?.contains(size) == true && (tile(state, "b picture.png")["thumbnailAspect"].double ?? 9) < 1
            }
            let after = try await app.state()
            #expect(after.feature(feature)["reloads"].int == reloads, "\(view): all the tiles were made anew")
            #expect(after.feature("fileops")["rename"]["text"].string == "journal.txt", "\(view): the name goes on")
            try await app.key("return")
            try await app.waitUntil("\(view): the name is kept") { $0.pane.visibleNames.contains("journal.txt") && $0.pane.selectedNames == ["journal.txt"] }
        }
    }
}
