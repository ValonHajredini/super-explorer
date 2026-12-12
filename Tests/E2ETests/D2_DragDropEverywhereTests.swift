import AppKit
import E2EKit
import Foundation
import Testing

/// D2 — Drag and drop everywhere: groups (⌥⌘ makes one, a group's tile takes drops, the popover's "Add Folder" takes a folder), the gallery
/// (the strip and the big preview drag out; the strip, its tiles and the area around the preview take drops) and the search results (hits
/// drag out, a folder hit takes a drop, the results take no drop anywhere else).
///
/// Same method as D1 (`D1_DragDropTests`): a test cannot start a native drag session, so `dragdrop.e2e-drop` hands the REAL destination —
/// the strip's `NSCollectionView`, the results' `NSTableView`, the strip of groups' SwiftUI hosting view, the popover's — what AppKit hands it
/// during a drag, and the disk, the groups file's state, the highlights and the log are checked afterwards. The drag SOURCES (a tile of the
/// gallery, the big preview, a hit) are checked through a real mouse drag: AppKit starts its session and asks for the pasteboard writers. The
/// hand checks (a drag into Finder, Mail, the Dock; the real ⌥⌘ cursor) are in the story's report.
@Suite("D2 · Drag and drop everywhere", .serialized)
struct D2_DragDropEverywhereTests {
    typealias D1 = D1_DragDropTests
    typealias G1 = G1_GroupsTests
    typealias Env = D1_DragDropTests.Env

    /// The group gesture's keys: ⌥⌘.
    static let gesture = ["opt", "cmd"]

    static let tree: [String: Fixture.Node] = [
        "Alpha/a1.txt": "1", "Alpha/Deep/deeper.txt": "d", "Beta/b1.txt": "1", "Gamma": .folder, "Delta/d.md": "d", "Epsilon": .folder,
        "Tools.app/Contents/x": "x", "notes.md": "n", "report.pdf": "pdf", "data.csv": "a,b",
    ]

    static func makeEnv(_ tree: [String: Fixture.Node] = D2_DragDropEverywhereTests.tree) throws -> Env { try D1.makeEnv(tree) }

    // MARK: helpers

    static func groups(_ app: SuperExplorerApp) async throws -> JSONValue { try await G1.groups(app) }
    static func groupList(_ app: SuperExplorerApp) async throws -> [JSONValue] { try await groups(app)["groups"].array }
    static func heldNames(_ group: JSONValue) -> [String] { G1.names(group["folders"].strings) }
    static func visible(_ app: SuperExplorerApp) async throws -> Set<String> { Set(try await app.state().pane.visibleNames) }

    /// A drop (or hover) at a point of a window (`window` = its number; nil = the pane's window), for the SwiftUI drop sites (a group's tile,
    /// the popover's "Add Folder") that are found by where they are.
    @discardableResult
    static func dropAt(
        _ app: SuperExplorerApp, _ env: Env, paths: [String], x: Double, y: Double, window: Int? = nil, source: String = "own", modifiers: [String] = [],
        phase: String = "drop"
    ) async throws -> JSONValue {
        var job: [String: Any] = ["urls": paths, "source": source, "modifiers": modifiers, "phase": phase, "target": ["point": [x, y]]]
        if let window { job["window"] = window }
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: env.userData.path("e2e-drop.json")))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["error"].string == nil, "the seam failed: \(outcome)")
        return outcome
    }

    /// A ⌥⌘ drop whose mask the keys do NOT narrow (`"narrow": false`): a system that ignored the chord. The app must still refuse to move
    /// or copy anything (D2's review).
    @discardableResult
    static func gestureDropUnnarrowed(_ app: SuperExplorerApp, _ env: Env, paths: [String], onto entry: String? = nil) async throws -> JSONValue {
        let target: [String: Any] = entry.map { ["entry": $0] } ?? ["background": true]
        let job: [String: Any] = ["urls": paths, "source": "own", "modifiers": gesture, "phase": "drop", "target": target, "narrow": false]
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: env.userData.path("e2e-drop.json")))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["error"].string == nil, "the seam failed: \(outcome)")
        return outcome
    }

    /// The centre of a group's tile in the strip.
    static func tileCentre(_ app: SuperExplorerApp, _ id: String) async throws -> (x: Double, y: Double) {
        let element = try await app.waitForElement("the tile of group \(id)") { $0.identifier == "groups.tile:\(id)" }
        return (element.frame.midX, element.frame.midY)
    }

    /// ⌥⌘ and `dropped` (names under the fixture) on `target`: the group is made (and its popover is up). Returns its id.
    @discardableResult
    static func makeGroupByGesture(_ app: SuperExplorerApp, _ env: Env, _ dropped: [String], onto target: String) async throws -> String {
        let outcome = try await D1.drop(app, env, dropped, onto: target, modifiers: gesture)
        #expect(outcome["performed"].bool == true, "\(outcome)")
        try await app.waitUntil("the group exists") { $0.feature("groups")["groups"].array.count == 1 }
        return try #require(try await groups(app)["groups"][0]["id"].string)
    }

    static func closePopover(_ app: SuperExplorerApp) async throws {
        _ = try await app.command("groups.test.close-popover")
        try await G1.popoverGone(app)
    }

    static func gallery(_ app: SuperExplorerApp, expecting count: Int? = nil) async throws {
        // under a heavy load the first click right after launch can be lost (seen once in review): a second click, then the same wait
        do {
            try await app.click(label: "Gallery", role: "AXRadioButton")
            try await app.waitUntil("the pane shows the gallery") { $0.pane.viewMode == "gallery" }
        } catch {
            try await app.click(label: "Gallery", role: "AXRadioButton")
            try await app.waitUntil("the pane shows the gallery") { $0.pane.viewMode == "gallery" }
        }
        if let count { try await app.waitForGallery("the strip shows \(count) entries") { $0["entries"].int == count } }
        try await Task.sleep(for: .milliseconds(400))
    }

    static func began(_ app: SuperExplorerApp) async throws -> JSONValue? { try await D1.dragdrop(app)["log"].array.last { $0["event"].string == "began" } }

    static func crashReports() -> Set<String> {
        let dir = NSHomeDirectory() + "/Library/Logs/DiagnosticReports"
        return Set(((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.contains("Super Explorer") || $0.contains("SuperExplorer") })
    }

    /// The compositor picture (glass and all) when the display is awake; the in-process one when nothing can be captured (a locked screen).
    static func shoot(_ app: SuperExplorerApp, _ name: String) async throws {
        var method: SuperExplorerApp.ScreenshotMethod?
        for _ in 0..<(Display.flatScreenshotsAllowed ? 1 : 6) {
            try await app.screenshot(name)
            method = await app.lastScreenshotMethod
            if method == .compositor { break }
            try await Task.sleep(for: .seconds(4))
        }
        let note = await app.lastScreenshotNote ?? ""
        #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it: \(note)")
    }

    // MARK: ⌥⌘ makes a group — the list

    @Test("List: ⌥⌘ and folders dropped on a folder make a group of them, target first — a plain drop still moves, nothing moves on disk")
    func listMakesAGroup() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            // a plain drop on a folder is what it always was: a move, and no group
            var outcome = try await D1.drop(app, env, ["Delta"], onto: "Epsilon")
            #expect(outcome["operation"].string == "move", "\(outcome)")
            try await D1.settle("Delta moved into Epsilon", app) { D1.exists(env.fx.path("Epsilon/Delta/d.md")) }
            #expect(try await Self.groupList(app).isEmpty, "a plain drop never makes a group")

            // resting on Alpha with ⌥⌘: the folder row is the target of the gesture (lit), the cursor answers an operation
            outcome = try await D1.drop(app, env, ["Beta", "Gamma"], onto: "Alpha", modifiers: Self.gesture, phase: "hover")
            #expect(outcome["surface"]["target"].string?.hasPrefix("gesture:make-group:") == true, "\(outcome)")
            #expect(outcome["operation"].string == "link", "the alias cursor — a reference, nothing moves: \(outcome)")
            #expect(try await Self.groupList(app).isEmpty, "hovering makes nothing")

            // let go
            outcome = try await D1.drop(app, env, ["Beta", "Gamma"], onto: "Alpha", modifiers: Self.gesture)
            #expect(outcome["performed"].bool == true, "\(outcome)")
            try await app.waitUntil("the group exists, its popover is up with the name ready") {
                $0.feature("groups")["groups"].array.count == 1 && $0.feature("groups")["popover"]["windowNumber"].int != nil
            }
            let groups = try await Self.groupList(app)
            let group = try #require(groups.first)
            #expect(group["name"].string == "Alpha & Beta & Gamma", "named for the folders, the target first")
            #expect(Self.heldNames(group) == ["Alpha", "Beta", "Gamma"], "the target first, then what was dropped in drag order")
            #expect(try await Self.groups(app)["open"]["group"].string == group["id"].string, "the popover of the new group opens")

            // a group only shows folders: nothing moved
            #expect(D1.listing(env.fx.path("Alpha")) == ["Deep", "a1.txt"], "Alpha holds what it held")
            #expect(D1.exists(env.fx.path("Beta/b1.txt")) && D1.exists(env.fx.path("Gamma")), "Beta and Gamma are where they were")
            try await app.waitUntil("the held folders left the list") {
                let shown = Set($0.pane.visibleNames)
                return !shown.contains("Alpha") && !shown.contains("Beta") && !shown.contains("Gamma") && shown.contains("Epsilon")
            }
            let log = try await D1.dragdrop(app)["log"].array
            let made = try #require(log.last { $0["event"].string == "gesture-make-group" }, "\(log)")
            #expect(made["items"].strings.map { ($0 as NSString).lastPathComponent } == ["Beta", "Gamma"])
        }
    }

    @Test("List: ⌥⌘ makes no group of a file, a package, a folder with itself or a folder with the folder it is in — and those drags keep their old meaning")
    func listRefusesToMakeAGroup() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            func hovered(_ paths: [String], onto target: String) async throws -> JSONValue {
                let outcome = try await D1.drop(app, env, paths: paths, onto: env.fx.path(target), modifiers: Self.gesture, phase: "hover")
                try await D1.drop(app, env, [], phase: "exit")
                return outcome
            }
            // a file among the dragged items
            var outcome = try await hovered([env.fx.path("Beta"), env.fx.path("notes.md")], onto: "Alpha")
            #expect(outcome["surface"]["target"].string?.hasPrefix("gesture:") != true, "a file cannot be grouped: \(outcome)")
            // a package (a folder on disk, a file for the user)
            outcome = try await hovered([env.fx.path("Tools.app")], onto: "Alpha")
            #expect(outcome["surface"]["target"].string?.hasPrefix("gesture:") != true, "a package cannot be grouped: \(outcome)")
            // a folder with itself: D1's rule — a folder never drops into itself — and no group
            outcome = try await hovered([env.fx.path("Alpha")], onto: "Alpha")
            #expect(outcome["surface"]["target"].string?.hasPrefix("gesture:") != true && outcome["operation"].string == "none", "\(outcome)")
            // the folder the pane shows, dropped on one of its folders: a folder never drops into its own subfolder (and is no group either)
            outcome = try await hovered([env.fx.path], onto: "Alpha")
            #expect(outcome["surface"]["target"].string?.hasPrefix("gesture:") != true && outcome["operation"].string == "none", "\(outcome)")
            #expect(try await Self.groupList(app).isEmpty)

            // ⌥⌘ never moves or copies a file (D2's review): a ⌥⌘ drop the gesture does not take is Finder's alias chord, which this app
            // refuses — on a folder, on the list's background, from another app
            outcome = try await D1.drop(app, env, paths: [env.fx.path("Beta"), env.fx.path("notes.md")], onto: env.fx.path("Alpha"), modifiers: Self.gesture)
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            outcome = try await D1.drop(app, env, paths: [env.fx.path("Alpha/a1.txt")], background: true, modifiers: Self.gesture)
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            outcome = try await D1.drop(app, env, paths: [env.fx.path("data.csv")], onto: env.fx.path("Beta"), source: "foreign", modifiers: Self.gesture)
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            // … and so it stays if the system did not narrow the mask for the chord (the keys alone decide)
            outcome = try await Self.gestureDropUnnarrowed(app, env, paths: [env.fx.path("Beta"), env.fx.path("notes.md")], onto: env.fx.path("Alpha"))
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            outcome = try await Self.gestureDropUnnarrowed(app, env, paths: [env.fx.path("Alpha/a1.txt")])
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            try await Task.sleep(for: .milliseconds(400))
            #expect(D1.exists(env.fx.path("notes.md")) && D1.exists(env.fx.path("Beta/b1.txt")) && D1.exists(env.fx.path("Alpha/a1.txt")), "nothing moved")
            #expect(!D1.exists(env.fx.path("Alpha/notes.md")) && !D1.exists(env.fx.path("Alpha/Beta")) && !D1.exists(env.fx.path("a1.txt")), "nothing moved")
            #expect(!D1.exists(env.fx.path("Beta/data.csv")), "nothing was copied")
            #expect(try await Self.groupList(app).isEmpty)

            // a plain drop of a file on a folder: the move it always was
            outcome = try await D1.drop(app, env, ["notes.md"], onto: "Beta")
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("notes.md moved", app) { D1.exists(env.fx.path("Beta/notes.md")) && !D1.exists(env.fx.path("notes.md")) }
            #expect(try await Self.groupList(app).isEmpty)
        }
    }

    @Test("Icons: ⌥⌘ and a folder dropped on a folder tile make a group; a drop without the keys moves")
    func gridMakesAGroup() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            try await D1.showIcons(app)
            var outcome = try await D1.drop(app, env, ["Delta"], onto: "Epsilon")
            #expect(outcome["operation"].string == "move", "\(outcome)")
            try await D1.settle("Delta moved into Epsilon", app) { D1.exists(env.fx.path("Epsilon/Delta/d.md")) }
            #expect(try await Self.groupList(app).isEmpty)

            outcome = try await D1.drop(app, env, ["Gamma"], onto: "Alpha", modifiers: Self.gesture, phase: "hover")
            #expect(outcome["surface"]["target"].string?.hasPrefix("gesture:make-group:") == true, "\(outcome)")
            #expect(outcome["surface"]["springItem"].int == -1, "the folder is the destination of the gesture, it does not spring open")
            try await D1.drop(app, env, [], phase: "exit")

            let id = try await Self.makeGroupByGesture(app, env, ["Gamma"], onto: "Alpha")
            let group = try #require(try await Self.group(app, id))
            #expect(group["name"].string == "Alpha & Gamma")
            #expect(Self.heldNames(group) == ["Alpha", "Gamma"])
            try await app.waitUntil("Alpha and Gamma left the grid") { !$0.pane.visibleNames.contains("Alpha") && !$0.pane.visibleNames.contains("Gamma") }
            #expect(D1.exists(env.fx.path("Alpha/a1.txt")) && D1.exists(env.fx.path("Gamma")), "nothing moved on disk")
        }
    }

    static func group(_ app: SuperExplorerApp, _ id: String) async throws -> JSONValue? { try await G1.group(app, id) }

    // MARK: a group's tile

    /// A group of Alpha and Beta (first folder: Alpha), its popover closed: the strip shows its tile. Returns the group's id.
    static func groupWithStrip(_ app: SuperExplorerApp, _ env: Env) async throws -> String {
        let id = try await makeGroupByGesture(app, env, ["Beta"], onto: "Alpha")
        try await closePopover(app)
        return id
    }

    @Test("A group's tile: a file is moved into the group's first folder (⌥ copies, another app's files copy), a folder joins the group — as a reference")
    func tileTakesDrops() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            let id = try await Self.groupWithStrip(app, env)
            let at = try await Self.tileCentre(app, id)

            // resting on the tile: it lights up, and the cursor says what the drop would do
            var outcome = try await Self.dropAt(app, env, paths: [env.fx.path("notes.md")], x: at.x, y: at.y, phase: "hover")
            #expect(outcome["operation"].string == "move", "\(outcome)")
            var drop = try await Self.groups(app)["drop"]
            #expect(drop["tile"].string == id && drop["operation"].string == "move", "\(drop)")
            try await D1.drop(app, env, [], phase: "exit")
            #expect(try await Self.groups(app)["drop"]["tile"].string == "", "the light goes with the drag")

            // the app's own file: moved into Alpha
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("notes.md")], x: at.x, y: at.y)
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("notes.md moved into Alpha", app) { D1.exists(env.fx.path("Alpha/notes.md")) && !D1.exists(env.fx.path("notes.md")) }

            // ⌥: copied
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("data.csv")], x: at.x, y: at.y, modifiers: ["opt"])
            #expect(outcome["operation"].string == "copy", "\(outcome)")
            try await D1.settle("data.csv copied into Alpha", app) { D1.exists(env.fx.path("Alpha/data.csv")) }
            #expect(D1.exists(env.fx.path("data.csv")), "the original stays")

            // another app's file: copied
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("report.pdf")], x: at.x, y: at.y, source: "foreign")
            #expect(outcome["operation"].string == "copy", "\(outcome)")
            try await D1.settle("report.pdf copied into Alpha", app) { D1.exists(env.fx.path("Alpha/report.pdf")) }
            #expect(D1.exists(env.fx.path("report.pdf")))

            // a folder would JOIN (a reference, it stays where it is): the app's own drag is answered "move" (the plain cursor), another
            // app's "copy" — no other app is ever told that its folder "moved" (D2's review)
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Gamma")], x: at.x, y: at.y, phase: "hover")
            #expect(outcome["operation"].string == "move", "\(outcome)")
            try await D1.drop(app, env, [], phase: "exit")
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Gamma")], x: at.x, y: at.y, source: "foreign", phase: "hover")
            #expect(outcome["operation"].string == "copy", "\(outcome)")
            try await D1.drop(app, env, [], phase: "exit")
            #expect(try await Self.groups(app)["groups"][0]["folders"].array.count == 2, "a drag that only rested on the tile added nothing")

            // a folder joins the group: no move, no copy — the folder stays where it is, and leaves the list (it is in a group now)
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Gamma")], x: at.x, y: at.y)
            #expect(outcome["operation"].string != "none" && outcome["performed"].bool == true, "\(outcome)")
            try await app.waitUntil("Gamma joined the group") { $0.feature("groups")["groups"][0]["folders"].array.count == 3 }
            let group = try #require(try await Self.group(app, id))
            #expect(Self.heldNames(group) == ["Alpha", "Beta", "Gamma"])
            #expect(D1.exists(env.fx.path("Gamma")) && !D1.exists(env.fx.path("Alpha/Gamma")), "a reference: Gamma did not move")
            try await app.waitUntil("Gamma left the list") { !$0.pane.visibleNames.contains("Gamma") }

            // folders and the rest together: the folder joins, the package (a file for the user) moves
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Delta"), env.fx.path("Tools.app")], x: at.x, y: at.y)
            #expect(outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("Tools.app moved into Alpha", app) { D1.exists(env.fx.path("Alpha/Tools.app/Contents/x")) && !D1.exists(env.fx.path("Tools.app")) }
            try await app.waitUntil("Delta joined too") { $0.feature("groups")["groups"][0]["folders"].array.count == 4 }
            #expect(D1.exists(env.fx.path("Delta/d.md")), "Delta did not move")

            // a mixed drop whose file has a name the first folder already holds: the folder joins, the file arrives NUMBERED — nothing in
            // the first folder is overwritten, nothing is lost (D2's review)
            let clash = try Fixture.make(["a1.txt": "from elsewhere", "Zeta": .folder], prefix: "se-fixture-clash")
            defer { clash.delete() }
            outcome = try await Self.dropAt(app, env, paths: [clash.path("Zeta"), clash.path("a1.txt")], x: at.x, y: at.y, source: "foreign")
            #expect(outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("the second a1.txt arrived beside the first", app) { D1.listing(env.fx.path("Alpha")).filter { $0.hasPrefix("a1") }.count == 2 }
            #expect((try? String(contentsOfFile: env.fx.path("Alpha/a1.txt"), encoding: .utf8)) == "1", "the file that was there is untouched")
            let arrived = D1.listing(env.fx.path("Alpha")).filter { $0.hasPrefix("a1") && $0 != "a1.txt" }
            #expect(arrived.count == 1 && (try? String(contentsOfFile: env.fx.path("Alpha/\(arrived[0])"), encoding: .utf8)) == "from elsewhere", "\(arrived)")
            #expect(D1.exists(clash.path("a1.txt")) && D1.exists(clash.path("Zeta")), "another app's file is copied, the folder is a reference")
            try await app.waitUntil("Zeta joined") { $0.feature("groups")["groups"][0]["folders"].array.count == 5 }

            let log = try await D1.dragdrop(app)["log"].array
            #expect(log.contains { $0["event"].string == "group-add" }, "the join is in the log: \(log)")
        }
    }

    @Test("A group's tile takes nothing where there is nothing to do: items already in its first folder, folders it holds, an alias-only drag")
    func tileRefuses() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            let id = try await Self.groupWithStrip(app, env)
            let at = try await Self.tileCentre(app, id)
            let before = try await Self.groups(app)["groups"].array.first?["folders"].strings ?? []
            // already in the first folder
            var outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Alpha/a1.txt")], x: at.x, y: at.y, phase: "hover")
            #expect(outcome["operation"].string == "none", "\(outcome)")
            #expect(try await Self.groups(app)["drop"]["tile"].string == "", "a tile that takes nothing is not lit")
            try await D1.drop(app, env, [], phase: "exit")
            // a folder the group holds already (and nothing else)
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Beta")], x: at.x, y: at.y)
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            // an alias-only drag (⌃): as everywhere, no
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("notes.md")], x: at.x, y: at.y, modifiers: ["ctrl"])
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            // ⌥⌘ (Finder's alias chord) moves and copies nothing here either
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("notes.md")], x: at.x, y: at.y, modifiers: D2_DragDropEverywhereTests.gesture)
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            try await Task.sleep(for: .milliseconds(400))
            #expect(D1.exists(env.fx.path("notes.md")) && !D1.exists(env.fx.path("Alpha/notes.md")))
            #expect(try await Self.groups(app)["groups"].array.first?["folders"].strings == before, "the group is as it was")
        }
    }

    // MARK: undo — a tile's and the gallery's drops are transfers (TR1), journaled, so ⌘Z takes them back (U1)

    @Test("A drop on a group's tile and a drop on a gallery tile are undone by ⌘Z like any move; the folder that joined the group stays in it")
    func tileAndGalleryDropsAreUndone() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            let id = try await Self.groupWithStrip(app, env)
            let at = try await Self.tileCentre(app, id)
            // a mixed drop on the tile: Gamma joins (a reference), notes.md moves into Alpha, the group's first folder
            var outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Gamma"), env.fx.path("notes.md")], x: at.x, y: at.y)
            #expect(outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("notes.md moved into Alpha", app) { D1.exists(env.fx.path("Alpha/notes.md")) && !D1.exists(env.fx.path("notes.md")) }
            try await app.waitUntil("Gamma joined") { $0.feature("groups")["groups"][0]["folders"].array.count == 3 }
            try await app.waitUntil("Undo names the move") { $0.feature("undo")["undoTitle"].string?.hasPrefix("Undo Move") == true }

            try await app.key("cmd+z")
            try await D1.settle("notes.md is back where it was", app) { D1.exists(env.fx.path("notes.md")) && !D1.exists(env.fx.path("Alpha/notes.md")) }
            #expect((try? String(contentsOfFile: env.fx.path("notes.md"), encoding: .utf8)) == "n", "the same file, whole")
            #expect(D1.listing(env.fx.path("Alpha")) == ["Deep", "a1.txt"], "the first folder is as it was")
            // the join is no file operation: undo takes back what moved on disk, the group keeps the folder (the popover removes it)
            let group = try #require(try await Self.group(app, id))
            #expect(Self.heldNames(group) == ["Alpha", "Beta", "Gamma"] && D1.exists(env.fx.path("Gamma")))

            // the gallery: a drop on a folder tile, then ⌘Z
            try await Self.gallery(app)
            outcome = try await D1.drop(app, env, ["report.pdf"], onto: "Delta")
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("report.pdf moved into Delta", app) { D1.exists(env.fx.path("Delta/report.pdf")) && !D1.exists(env.fx.path("report.pdf")) }
            try await app.waitUntil("Undo names the move") { $0.feature("undo")["undoTitle"].string?.hasPrefix("Undo Move") == true }
            try await app.key("cmd+z")
            try await D1.settle("report.pdf is back", app) { D1.exists(env.fx.path("report.pdf")) && !D1.exists(env.fx.path("Delta/report.pdf")) }
            #expect((try? String(contentsOfFile: env.fx.path("report.pdf"), encoding: .utf8)) == "pdf" && D1.listing(env.fx.path("Delta")) == ["d.md"])
        }
    }

    // MARK: the popover's "Add Folder"

    @Test("The popover's Add Folder tile: a folder dropped on it joins the group (nothing moves); a file, a folder it holds, are refused")
    func popoverAddFolderTakesAFolder() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            let id = try await Self.makeGroupByGesture(app, env, ["Beta"], onto: "Alpha")
            var pop = try await G1.popover(app)
            // the gesture is told where groups are explained (Finder has no such gesture, so nothing else would teach it)
            let hint = try await pop.waitForElement(identifier: "groups.gesture-hint")
            #expect((hint.label + hint.value).contains("⌥⌘"), "\(hint)")
            func target() async throws -> (x: Double, y: Double, window: Int) {
                pop = try await G1.popover(app)
                let tile = try await pop.waitForElement(identifier: "groups.add-folder")
                return (tile.frame.midX, tile.frame.midY, pop.number)
            }
            var at = try await target()
            // a file: refused, the tile is not lit
            var outcome = try await Self.dropAt(app, env, paths: [env.fx.path("notes.md")], x: at.x, y: at.y, window: at.window, phase: "hover")
            #expect(outcome["operation"].string == "none", "\(outcome)")
            #expect(try await Self.groups(app)["drop"]["addTile"].string == "")
            try await D1.drop(app, env, [], phase: "exit")
            // a folder the group holds already: refused
            at = try await target()
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Beta")], x: at.x, y: at.y, window: at.window, phase: "hover")
            #expect(outcome["operation"].string == "none", "\(outcome)")
            try await D1.drop(app, env, [], phase: "exit")

            // a folder: the tile lights up, and it joins the group
            at = try await target()
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Gamma")], x: at.x, y: at.y, window: at.window, phase: "hover")
            #expect(outcome["operation"].string != "none", "\(outcome)")
            #expect(try await Self.groups(app)["drop"]["addTile"].string == id, "the tile is lit while a folder it would take is over it")
            outcome = try await Self.dropAt(app, env, paths: [env.fx.path("Gamma")], x: at.x, y: at.y, window: at.window)
            #expect(outcome["performed"].bool == true, "\(outcome)")
            try await app.waitUntil("Gamma joined the group") { $0.feature("groups")["groups"][0]["folders"].array.count == 3 }
            let group = try #require(try await Self.group(app, id))
            #expect(Self.heldNames(group) == ["Alpha", "Beta", "Gamma"])
            #expect(D1.exists(env.fx.path("Gamma")) && D1.listing(env.fx.path("Alpha")) == ["Deep", "a1.txt"], "a reference: nothing moved")
            #expect(try await Self.groups(app)["drop"]["addTile"].string == "", "the light is out after the drop")
        }
    }

    // MARK: the gallery

    static let galleryTree: [String: Fixture.Node] = [
        "Alpha/a1.txt": "1", "Beta/b1.txt": "1", "Gamma": .folder, "notes.md": "n", "report.pdf": "pdf",
    ]

    @Test("Gallery: a folder tile takes the drop into itself, the strip's empty space the pane's folder; ⌥⌘ makes a group; a plain drop never does")
    func galleryTakesDrops() async throws {
        let env = try Self.makeEnv(Self.galleryTree)
        let elsewhere = try Fixture.make(["from-elsewhere.txt": "x"], prefix: "se-fixture-elsewhere")
        defer { env.cleanup(); elsewhere.delete() }
        try await env.launch { app in
            try await Self.gallery(app, expecting: 5)
            // a tile of a folder: the drop goes into it
            var outcome = try await D1.drop(app, env, ["notes.md"], onto: "Beta")
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("notes.md moved into Beta", app) { D1.exists(env.fx.path("Beta/notes.md")) && !D1.exists(env.fx.path("notes.md")) }
            #expect(try await Self.groupList(app).isEmpty, "a plain drop never makes a group")

            // the strip's empty space: the pane's folder (another app's file is copied there)
            outcome = try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], background: true, source: "foreign")
            #expect(outcome["operation"].string == "copy" && outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("the file arrived in the pane's folder", app) { D1.exists(env.fx.path("from-elsewhere.txt")) }
            #expect(D1.exists(elsewhere.path("from-elsewhere.txt")), "the original stays")
            // … and where the items already are, nothing: no frame, no badge
            outcome = try await D1.drop(app, env, ["report.pdf"], background: true)
            #expect(outcome["operation"].string == "none" && outcome["surface"]["frame"].bool != true, "\(outcome)")

            // a drag over a folder tile lights it, and a drop on a tile that cannot take it (a folder onto itself) does nothing
            outcome = try await D1.drop(app, env, ["Alpha"], onto: "Alpha", phase: "hover")
            #expect(outcome["operation"].string == "none", "\(outcome)")
            try await D1.drop(app, env, [], phase: "exit")

            // ⌥⌘: a group of the two (the strip's tiles are folders of the pane's folder, so the gesture works here too)
            let id = try await Self.makeGroupByGesture(app, env, ["Gamma"], onto: "Alpha")
            let group = try #require(try await Self.group(app, id))
            #expect(group["name"].string == "Alpha & Gamma" && Self.heldNames(group) == ["Alpha", "Gamma"])
            #expect(D1.exists(env.fx.path("Alpha/a1.txt")) && D1.exists(env.fx.path("Gamma")), "nothing moved")
            try await app.waitForGallery("the strip lost the held folders") { $0["entries"].int == 3 }
        }
    }

    @Test("Gallery: a real drag from a tile carries the whole selection as file URLs, with a thumbnail per tile as the drag image")
    func galleryTileDragsOut() async throws {
        let env = try Self.makeEnv(Self.galleryTree)
        defer { env.cleanup() }
        try await env.launch { app in
            try await Self.gallery(app, expecting: 5)
            func tile(_ name: String) -> String { "entry:\(env.fx.path(name))" }
            // two tiles selected, a real drag from one of them: both go
            try await app.click(identifier: tile("report.pdf"))
            try await app.click(identifier: tile("notes.md"), modifiers: [.cmd])
            try await app.waitUntil("both selected") { Set($0.pane.selectedNames) == ["report.pdf", "notes.md"] }
            // a click's centring waits out the double-click interval: press only once the strip has settled
            try await app.waitForGallery("the strip has settled") { abs($0.centerError) <= 1 }
            try await app.drag(fromIdentifier: tile("report.pdf"), toIdentifier: tile("Gamma"), steps: 12)
            let began = try #require(try await Self.began(app), "the drag from a tile began")
            #expect(Set(began["pasteboard"].strings.map { ($0 as NSString).lastPathComponent }) == ["notes.md", "report.pdf"], "\(began)")
            #expect(began["image"].array.count == 2, "one dragging item (and picture) per tile: \(began)")
            for item in began["image"].array {
                #expect(item["components"].strings.contains { $0.hasPrefix("icon") }, "the picture is the tile's thumbnail: \(item)")
                #expect((item["width"].double ?? 0) < 200, "the thumbnail, not the tile with its ring and caption: \(item)")
            }
        }
    }

    @Test("Gallery: a real drag from the big preview carries the item on show as a file URL, with its icon and name as the drag image")
    func galleryPreviewDragsOut() async throws {
        let env = try Self.makeEnv(Self.galleryTree)
        defer { env.cleanup() }
        try await env.launch { app in
            try await Self.gallery(app, expecting: 5)
            // a session that starts on the screen is real and stays so (a locked screen never delivers its end): it is the test's last act
            try await app.click(identifier: "entry:\(env.fx.path("Alpha"))")
            try await app.waitForGallery("the preview shows Alpha, centred") { $0.previewPath == env.fx.path("Alpha") && abs($0.centerError) <= 1 }
            try await app.drag(fromIdentifier: "gallery.preview", toIdentifier: "entry:\(env.fx.path("Beta"))", steps: 12)
            let began = try #require(try await Self.began(app), "the drag from the preview began")
            #expect(began["pasteboard"].strings.map { ($0 as NSString).lastPathComponent } == ["Alpha"], "the item on show: \(began)")
            #expect(began["image"].array.count == 1, "\(began)")
            #expect((began["image"].array.first?["components"].strings ?? []).contains { $0.hasPrefix("icon") }, "an icon and the name: \(began)")
        }
    }

    @Test("Gallery: an empty folder's strip takes a drop into the folder, and a drag resting on it does no harm (the app does not crash)")
    func emptyGalleryTakesDrops() async throws {
        let env = try Self.makeEnv(["Empty": .folder, "Other/o.txt": "o"])
        let elsewhere = try Fixture.make(["from-elsewhere.txt": "x"], prefix: "se-fixture-elsewhere")
        defer { env.cleanup(); elsewhere.delete() }
        let reportsBefore = Self.crashReports()
        try await env.launch(startPath: env.fx.path("Empty")) { app in
            try await Self.gallery(app)
            // a drag resting on the empty strip: AppKit proposes "before the first" and asks for its gap indicator
            for _ in 0..<3 {
                let outcome = try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], background: true, source: "foreign", phase: "hover")
                #expect(outcome["operation"].string == "copy", "\(outcome)")
                try await Task.sleep(for: .milliseconds(150))
                try await D1.drop(app, env, [], phase: "exit")
            }
            #expect(try await app.state().pane.viewMode == "gallery", "the app answers")
            // … and the drop goes into the (empty) folder
            let outcome = try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], background: true, source: "foreign")
            #expect(outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("the file arrived", app) { D1.exists(env.fx.path("Empty/from-elsewhere.txt")) }
            try await app.waitForGallery("the strip shows it") { $0["entries"].int == 1 }
        }
        // the process is gone: if it had crashed on the way, the system would have written a report
        try await Task.sleep(for: .seconds(1))
        #expect(Self.crashReports().subtracting(reportsBefore).isEmpty, "a crash report was written: \(Self.crashReports().subtracting(reportsBefore))")
    }

    // MARK: the search results

    static func searchTree() -> [String: Fixture.Node] {
        [
            "Projects/auth-notes.txt": "notes", "Projects/Authors/x.txt": "x", "Projects/api/auth.ts": "export {}", "Projects/api/auth-two.ts": "export {}",
            "Projects/Other/readme.md": "r",
        ]
    }

    @Test("Search results: hits drag out as file URLs (one or several), a folder hit takes a drop into itself, the rest of the results takes none")
    func searchResultsDragAndDrop() async throws {
        let fx = try Fixture.make(Self.searchTree())
        let home = try Fixture.makeHome()
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        let elsewhere = try Fixture.make(["from-elsewhere.txt": "x"], prefix: "se-fixture-elsewhere")
        defer { fx.delete(); home.delete(); userData.delete(); elsewhere.delete() }
        let env = Env(fx: fx, userData: userData, trash: try Fixture.make([:], prefix: "se-fixture-trash"), home: home, volumes: try Fixture.make([:], prefix: "se-fixture-volumes"), env: [:])
        defer { env.trash.delete(); env.volumes.delete() }
        try await env.launch(startPath: fx.path("Projects")) { app in
            try await app.searchFor("auth")
            @Sendable func row(_ rel: String) -> String { "entry:\(fx.path("Projects/\(rel)"))" }
            let probe = row("api/auth.ts")
            try await app.waitForElement("the result rows") { $0.identifier == probe }

            // a hit that is a folder takes the drop into itself: another app's file is copied there
            var outcome = try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], onto: fx.path("Projects/Authors"), source: "foreign")
            #expect(outcome["operation"].string == "copy" && outcome["performed"].bool == true, "\(outcome)")
            try await D1.settle("the file arrived in Authors", app) { D1.exists(fx.path("Projects/Authors/from-elsewhere.txt")) }

            // the results are no folder: over the empty space, or over a hit that is a file, nothing — no frame, no light, no badge
            outcome = try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], background: true, source: "foreign", phase: "hover")
            #expect(outcome["operation"].string == "none" && outcome["surface"]["target"].string == "none", "\(outcome)")
            try await D1.drop(app, env, [], phase: "exit")
            outcome = try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], background: true, source: "foreign")
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            outcome = try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], onto: fx.path("Projects/auth-notes.txt"), source: "foreign")
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            try await Task.sleep(for: .milliseconds(500))
            #expect(!D1.exists(fx.path("Projects/from-elsewhere.txt")) && !D1.exists(fx.path("Projects/api/from-elsewhere.txt")), "nothing landed in the folder behind the results")

            // a real drag from two selected hits: both go, as file URLs, with the icon and name on the image
            try await app.click(identifier: row("api/auth.ts"))
            try await app.click(identifier: row("auth-notes.txt"), modifiers: [.cmd])
            try await app.waitUntil("two hits selected") { Set($0.pane.selectedNames) == ["auth.ts", "auth-notes.txt"] }
            try await D1.dragByName(row("auth-notes.txt"), to: row("Authors"), app)
            let began = try #require(try await Self.began(app), "the drag from a hit began")
            #expect(Set(began["pasteboard"].strings.map { ($0 as NSString).lastPathComponent }) == ["auth.ts", "auth-notes.txt"], "\(began)")
            #expect(began["image"].array.count == 2, "\(began)")
        }
    }

    // MARK: how it looks

    @Test("screenshots: ⌥⌘ over a folder, a drag over a group's tile, the empty gallery strip taking a drop, a folder hit of the search taking one")
    func screenshots() async throws {
        let env = try Self.makeEnv()
        let elsewhere = try Fixture.make(["from-elsewhere.txt": "x"], prefix: "se-fixture-elsewhere")
        defer { env.cleanup(); elsewhere.delete() }
        try await env.launch { app in
            // the list: a folder lit as the place a group would be made
            try await D1.drop(app, env, ["Beta", "Gamma"], onto: "Alpha", modifiers: Self.gesture, phase: "hover")
            try await Self.shoot(app, "D2-make-group-gesture")
            try await D1.drop(app, env, [], phase: "exit")
            // a group's tile with a file over it
            let id = try await Self.groupWithStrip(app, env)
            let at = try await Self.tileCentre(app, id)
            try await Self.dropAt(app, env, paths: [env.fx.path("notes.md")], x: at.x, y: at.y, phase: "hover")
            try await Task.sleep(for: .milliseconds(300))
            try await Self.shoot(app, "D2-group-tile-drop")
            try await D1.drop(app, env, [], phase: "exit")
            // the popover with "or drop one here"
            try await app.click(identifier: "groups.tile:\(id)")
            _ = try await G1.popover(app)
            try await Task.sleep(for: .milliseconds(300))
            try await Self.shoot(app, "D2-group-popover-add-folder")
            try await Self.closePopoverIfNeeded(app)
            // the gallery: a drag over a folder tile, and over the strip's empty space (the frame)
            try await Self.gallery(app)
            try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], onto: env.fx.path("Epsilon"), source: "foreign", phase: "hover")
            try await Task.sleep(for: .milliseconds(300))
            try await Self.shoot(app, "D2-gallery-drop")
            try await D1.drop(app, env, [], phase: "exit")
        }
    }

    static func closePopoverIfNeeded(_ app: SuperExplorerApp) async throws {
        if try await groups(app)["popover"]["windowNumber"].int != nil { try await closePopover(app) }
    }

    @Test("screenshot: a folder hit of the search results taking a drop")
    func searchScreenshot() async throws {
        let fx = try Fixture.make(Self.searchTree())
        let home = try Fixture.makeHome()
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        let elsewhere = try Fixture.make(["from-elsewhere.txt": "x"], prefix: "se-fixture-elsewhere")
        let trash = try Fixture.make([:], prefix: "se-fixture-trash")
        let volumes = try Fixture.make([:], prefix: "se-fixture-volumes")
        defer { fx.delete(); home.delete(); userData.delete(); elsewhere.delete(); trash.delete(); volumes.delete() }
        let env = Env(fx: fx, userData: userData, trash: trash, home: home, volumes: volumes, env: [:])
        try await env.launch(startPath: fx.path("Projects")) { app in
            try await app.searchFor("auth")
            try await app.waitForElement("the result rows") { $0.identifier == "entry:\(fx.path("Projects/api/auth.ts"))" }
            try await D1.drop(app, env, paths: [elsewhere.path("from-elsewhere.txt")], onto: fx.path("Projects/Authors"), source: "foreign", phase: "hover")
            try await Task.sleep(for: .milliseconds(300))
            try await Self.shoot(app, "D2-search-folder-hit-drop")
            try await D1.drop(app, env, [], phase: "exit")
        }
    }
}
