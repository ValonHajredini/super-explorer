import AppKit
import E2EKit
import Foundation
import Testing

/// D1 — Drag and drop like Finder. A test cannot start a native drag session (the window server drives it), so `dragdrop.e2e-drop`
/// (e2e only, `DragDropE2E`) hands the pane's real `NSTableView` / `NSCollectionView` what AppKit hands it during a drag —
/// `draggingEntered:`, `draggingUpdated:` (its own hit-testing and our `validateDrop`), `performDragOperation:` (our `acceptDrop`), the
/// spring-loading calls — and the file system, the journal, the selection and the highlights are checked afterwards. The drag SOURCE is
/// checked through a real mouse drag from a row: AppKit starts its session and asks for the pasteboard writers. The hand checks (a real
/// mouse on a real drag into Finder, the Dock…) are in the story's report.
@Suite("D1 · Drag and drop like Finder", .serialized)
struct D1_DragDropTests {
    // MARK: helpers

    struct Env: Sendable {
        let fx: Fixture
        let userData: Fixture
        let trash: Fixture
        let home: Fixture
        let volumes: Fixture
        var env: [String: String]
        func cleanup() { fx.delete(); userData.delete(); trash.delete(); home.delete(); volumes.delete() }
        func launch<T: Sendable>(
            _ extra: [String: String] = [:], startPath: String? = nil, appearance: Appearance? = nil,
            _ body: @Sendable (SuperExplorerApp) async throws -> T
        ) async throws -> T {
            try await SuperExplorerApp.withApp(
                startPath: startPath ?? fx.path, home: home.path, userData: userData.path, appearance: appearance ?? .light,
                env: env.merging(extra) { $1 }, body)
        }
    }

    static let tree: [String: Fixture.Node] = [
        "Alpha": .folder, "Alpha/inside.txt": "inside", "Alpha/Deep": .folder, "Alpha/Deep/deeper.txt": "deeper", "Beta": .folder, "Gamma": .folder,
        "report.pdf": "pdf", "notes.md": "notes", "data.csv": "a,b",
    ]

    static func makeEnv(_ tree: [String: Fixture.Node] = D1_DragDropTests.tree) throws -> Env {
        let fx = try Fixture.make(tree)
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        let trash = try Fixture.make([:], prefix: "se-fixture-trash")
        let home = try Fixture.makeHome()
        let volumes = try Fixture.make([:], prefix: "se-fixture-volumes")
        return Env(fx: fx, userData: userData, trash: trash, home: home, volumes: volumes, env: ["SE_TRASH_DIR": trash.path, "SE_VOLUMES_DIR": volumes.path])
    }

    /// One drop (or hover / exit) for `dragdrop.e2e-drop`; returns what the seam saw. `names` are paths relative to the fixture.
    @discardableResult
    static func drop(
        _ app: SuperExplorerApp, _ env: Env, _ names: [String], onto entry: String? = nil, background: Bool = false, source: String = "own",
        modifiers: [String] = [], phase: String = "drop", spring: String? = nil
    ) async throws -> JSONValue {
        try await drop(
            app, env, paths: names.map { env.fx.path($0) }, onto: entry.map { env.fx.path($0) }, background: background, source: source, modifiers: modifiers,
            phase: phase, spring: spring)
    }

    @discardableResult
    static func drop(
        _ app: SuperExplorerApp, _ env: Env, paths: [String], onto entry: String? = nil, background: Bool = false, source: String = "own",
        modifiers: [String] = [], phase: String = "drop", spring: String? = nil
    ) async throws -> JSONValue {
        var job: [String: Any] = ["urls": paths, "source": source, "modifiers": modifiers, "phase": phase]
        var target: [String: Any] = [:]
        if let entry { target["entry"] = entry }
        if background { target["background"] = true }
        job["target"] = target
        if let spring { job["spring"] = spring }
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: env.userData.path("e2e-drop.json")))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["error"].string == nil, "the seam failed: \(outcome)")
        return outcome
    }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    static func dragdrop(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("dragdrop") }
    static func listing(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() }
    static func drops(_ app: SuperExplorerApp) async throws -> [JSONValue] { try await dragdrop(app)["log"].array.filter { $0["event"].string == "drop" } }

    static func showIcons(_ app: SuperExplorerApp) async throws {
        try await app.click(label: "Icons", role: "AXRadioButton")
        try await app.waitUntil("the pane shows icons") { $0.pane.viewMode == "icon" }
        try await Task.sleep(for: .milliseconds(400))
    }

    /// The drop runs in the background (off the main thread): wait for its effect on disk.
    static func settle(_ what: String, _ app: SuperExplorerApp, _ check: @Sendable @escaping () -> Bool) async throws {
        try await app.waitUntil(what) { _ in check() }
    }

    // MARK: the list — move, copy, refuse

    @Test("List: a drop on a folder row moves the dragged items into it, and the journal records it")
    func listDropMoves() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            let outcome = try await Self.drop(app, env, ["report.pdf", "Gamma"], onto: "Beta")
            #expect(outcome["operation"].string == "move", "a drag inside the app moves")
            #expect(outcome["performed"].bool == true)
            #expect(outcome["surface"]["target"].string.map { ($0 as NSString).lastPathComponent } == "Beta", "the folder row under the pointer is the target")
            try await Self.settle("both moved into Beta", app) { Self.exists(env.fx.path("Beta/report.pdf")) && Self.exists(env.fx.path("Beta/Gamma")) }
            #expect(!Self.exists(env.fx.path("report.pdf")) && !Self.exists(env.fx.path("Gamma")), "moved, not copied")
            try await app.waitUntil("the folder lost them") { $0.pane.visibleNames == ["Alpha", "Beta", "data.csv", "notes.md"] }

            // the journal (what ⌘Z will read) knows both items went from here to there
            let entry = try #require(try await app.state().feature("fileops")["journal"].array.last)
            #expect(entry["op"].string == "move")
            #expect(Set(entry["items"].array.map { $0["to"].string ?? "" }) == [env.fx.path("Beta/report.pdf"), env.fx.path("Beta/Gamma")])
            #expect(Set(entry["items"].array.map { $0["from"].string ?? "" }) == [env.fx.path("report.pdf"), env.fx.path("Gamma")])
        }
    }

    @Test("List: ⌥ copies; another app's files copy, and ⌘ makes them move; a clash is numbered, never overwritten")
    func listModifiersAndForeignDrags() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            // ⌥ on our own drag: a copy
            var outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Beta", modifiers: ["opt"])
            #expect(outcome["operation"].string == "copy")
            try await Self.settle("copied", app) { Self.exists(env.fx.path("Beta/report.pdf")) }
            #expect(Self.exists(env.fx.path("report.pdf")), "the original stays")

            // the same name again: numbered, the first copy untouched
            outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Beta", modifiers: ["opt"])
            try await Self.settle("numbered", app) { Self.exists(env.fx.path("Beta/report 2.pdf")) }
            #expect(try String(contentsOfFile: env.fx.path("Beta/report.pdf"), encoding: .utf8) == "pdf")

            // Finder's drag (not ours): copies by default
            outcome = try await Self.drop(app, env, ["notes.md"], onto: "Gamma", source: "foreign")
            #expect(outcome["operation"].string == "copy", "files from another app are copied")
            try await Self.settle("copied from Finder", app) { Self.exists(env.fx.path("Gamma/notes.md")) }
            #expect(Self.exists(env.fx.path("notes.md")))

            // … and ⌘ moves them
            outcome = try await Self.drop(app, env, ["data.csv"], onto: "Gamma", source: "foreign", modifiers: ["cmd"])
            #expect(outcome["operation"].string == "move")
            try await Self.settle("moved from Finder", app) { Self.exists(env.fx.path("Gamma/data.csv")) && !Self.exists(env.fx.path("data.csv")) }

            let drops = try await Self.drops(app)
            #expect(drops.map { $0["reason"].string ?? "" } == ["option", "option", "foreign", "command"], "\(drops)")
        }
    }

    @Test("List: nothing happens, and nothing lights up, where the items already are or for a folder into itself")
    func listRefusals() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            // a file dropped on the pane's own folder
            var outcome = try await Self.drop(app, env, ["report.pdf"], background: true)
            #expect(outcome["operation"].string == "none", "no badge")
            #expect(outcome["surface"]["target"].string == "none", "no highlight")
            #expect(outcome["performed"].bool != true)
            // even with ⌥ (Finder would duplicate; here a drop on the same place never does anything)
            outcome = try await Self.drop(app, env, ["report.pdf"], background: true, modifiers: ["opt"])
            #expect(outcome["operation"].string == "none")
            // a folder onto itself
            outcome = try await Self.drop(app, env, ["Alpha"], onto: "Alpha")
            #expect(outcome["surface"]["target"].string != "row:\(env.fx.path("Alpha"))", "a folder is no target for itself")
            #expect(outcome["operation"].string == "none")
            // the files already inside a folder, dropped on that folder
            outcome = try await Self.drop(app, env, ["Alpha/inside.txt"], onto: "Alpha")
            #expect(outcome["operation"].string == "none", "inside.txt is in Alpha already")
            // a mixed selection is fine for a third folder
            outcome = try await Self.drop(app, env, ["Alpha", "report.pdf"], onto: "Beta")
            #expect(outcome["operation"].string == "move")
            try await Self.settle("moved", app) { Self.exists(env.fx.path("Beta/Alpha")) && Self.exists(env.fx.path("Beta/report.pdf")) }
            let drops = try await Self.drops(app)
            #expect(drops.count == 1, "only the last drop did anything: \(drops)")
            #expect(Self.listing(env.fx.path("Beta/Alpha")) == ["Deep", "inside.txt"], "the folder arrived whole")
        }
    }

    @Test("List: a drop on the pane's background goes into the pane's folder, and the dropped items end up selected")
    func listBackgroundDropSelectsWhatLanded() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch(startPath: env.fx.path("Beta")) { app in
            let outcome = try await Self.drop(app, env, ["report.pdf", "notes.md"], background: true)
            #expect(outcome["operation"].string == "move")
            #expect(outcome["surface"]["target"].string == "background")
            try await app.waitUntil("the items landed and are selected") {
                $0.pane.visibleNames == ["notes.md", "report.pdf"] && Set($0.pane.selectedNames) == ["notes.md", "report.pdf"]
            }
            #expect(!Self.exists(env.fx.path("report.pdf")))
        }
    }

    @Test("List: files dragged to another volume are copied, not moved, and the original stays")
    func listAnotherVolumeCopies() async throws {
        let volume = try TestVolume.mount()
        defer { volume.unmount() }
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch(startPath: volume.path) { app in
            let outcome = try await Self.drop(app, env, ["report.pdf"], background: true)
            #expect(outcome["operation"].string == "copy", "another disk: a copy (the + badge)")
            try await Self.settle("copied across", app) { Self.exists(volume.path + "/report.pdf") }
            #expect(Self.exists(env.fx.path("report.pdf")), "the original is untouched")
            let drops = try await Self.drops(app)
            #expect(drops.first?["reason"].string == "otherVolume", "\(drops)")
        }
    }

    // MARK: the icon grid

    @Test("Grid: a folder tile takes the drop, the background drops into the pane's folder; ⌥ copies; refusals show nothing")
    func gridDrops() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            try await Self.showIcons(app)
            // hover ON a folder tile: it is the target (the system's drop-target state lights it up)
            var outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Beta", phase: "hover")
            #expect(outcome["operation"].string == "move")
            #expect(outcome["surface"]["kind"].string == "grid")
            #expect(outcome["surface"]["target"].string == "item:\(env.fx.path("Beta"))")
            #expect(outcome["surface"]["frame"].bool == false, "a folder takes it: no frame round the whole grid")
            try await Self.drop(app, env, [], phase: "exit")

            // drop on a folder tile
            outcome = try await Self.drop(app, env, ["report.pdf", "Gamma"], onto: "Beta")
            #expect(outcome["operation"].string == "move")
            try await Self.settle("moved", app) { Self.exists(env.fx.path("Beta/report.pdf")) && Self.exists(env.fx.path("Beta/Gamma")) }
            #expect(!Self.exists(env.fx.path("report.pdf")))

            // ⌥: a copy
            outcome = try await Self.drop(app, env, ["notes.md"], onto: "Alpha", modifiers: ["opt"])
            #expect(outcome["operation"].string == "copy")
            try await Self.settle("copied", app) { Self.exists(env.fx.path("Alpha/notes.md")) }
            #expect(Self.exists(env.fx.path("notes.md")))

            // refusals
            outcome = try await Self.drop(app, env, ["data.csv"], background: true)
            #expect(outcome["operation"].string == "none")
            #expect(outcome["surface"]["target"].string == "none")
            #expect(outcome["surface"]["frame"].bool == false)
            outcome = try await Self.drop(app, env, ["Alpha"], onto: "Alpha")
            #expect(outcome["operation"].string == "none")
            #expect(Self.exists(env.fx.path("data.csv")))
        }
    }

    @Test("Grid: a drop on the background of a sub-folder pane frames the grid, lands the items there and selects them")
    func gridBackgroundDrop() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch(startPath: env.fx.path("Beta")) { app in
            try await Self.showIcons(app)
            var outcome = try await Self.drop(app, env, ["report.pdf"], background: true, phase: "hover")
            #expect(outcome["surface"]["target"].string == "background")
            #expect(outcome["surface"]["frame"].bool == true, "the accent frame says: into this folder")
            outcome = try await Self.drop(app, env, ["report.pdf"], background: true, phase: "drop")
            #expect(outcome["performed"].bool == true)
            #expect(outcome["surface"]["frame"].bool == false, "the frame goes with the drop")
            try await app.waitUntil("landed and selected") { $0.pane.visibleNames == ["report.pdf"] && $0.pane.selectedNames == ["report.pdf"] }
            #expect(!Self.exists(env.fx.path("report.pdf")))
            // a drag over an EMPTY grid has no tile to be "on" (AppKit is told "before the first"): the header must stay the header
            try await app.waitUntil("the grid's summary counts the file") { $0.feature("icon-view")["summary"].string?.hasSuffix("1 file") == true }
            let summary = try await app.state().feature("icon-view")["summary"].string ?? ""
            try await app.waitForText(identifier: "icon-grid.summary", equals: summary)
        }
    }

    // MARK: spring-loading

    @Test("Spring-loading: a drag resting on a folder row blinks it and opens it, deeper and deeper; moves nothing")
    func springLoading() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            // the countdown blinks the row …
            var outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Alpha", phase: "hover", spring: "blink")
            #expect(outcome["surface"]["blink"].bool == true, "\(outcome)")
            #expect((outcome["surface"]["springRow"].int ?? -1) >= 0)
            // … then opens it in the pane
            outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Alpha", phase: "hover", spring: "open")
            try await app.waitUntil("the pane is inside Alpha") { $0.pane.path == env.fx.path("Alpha") }
            try await Self.drop(app, env, [], phase: "exit")
            // the drag goes on into the next folder
            try await app.waitUntil("Deep is listed") { $0.pane.visibleNames.contains("Deep") }
            try await Self.drop(app, env, ["report.pdf"], onto: "Alpha/Deep", phase: "hover", spring: "open")
            try await app.waitUntil("the pane is inside Deep") { $0.pane.path == env.fx.path("Alpha/Deep") }
            try await Self.drop(app, env, [], phase: "exit")
            #expect(Self.exists(env.fx.path("report.pdf")), "springing moves nothing")
            let opened = try await Self.dragdrop(app)["log"].array.filter { $0["event"].string == "spring" }.map { $0["folder"].string ?? "" }
            #expect(opened == [env.fx.path("Alpha"), env.fx.path("Alpha/Deep")], "\(opened)")
        }
    }

    @Test("Spring-loading on the grid opens a folder tile; a folder being dragged never springs open")
    func springLoadingGridAndRefusal() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            try await Self.showIcons(app)
            // the folder being carried does not open under the drag
            var outcome = try await Self.drop(app, env, ["Alpha"], onto: "Alpha", phase: "hover", spring: "open")
            #expect(outcome["surface"]["springItem"].int == -1, "\(outcome)")
            try await Self.drop(app, env, [], phase: "exit")
            #expect(try await app.state().pane.path == env.fx.path, "the pane did not move")
            // another folder does
            outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Beta", phase: "hover", spring: "blink")
            #expect(outcome["surface"]["blink"].bool == true, "\(outcome)")
            outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Beta", phase: "hover", spring: "open")
            try await app.waitUntil("the pane is inside Beta") { $0.pane.path == env.fx.path("Beta") }
            try await Self.drop(app, env, [], phase: "exit")
        }
    }

    // MARK: the source

    @Test("Dragging out: a real mouse drag from a row starts the system's drag with the whole selection as file URLs and a Finder-style image")
    func dragSource() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            func row(_ name: String) -> String { "entry:\(env.fx.path(name))" }
            try await app.click(identifier: row("report.pdf"))
            try await app.click(identifier: row("notes.md"), modifiers: [.cmd])
            try await app.click(identifier: row("Alpha"), modifiers: [.cmd])
            try await Self.dragByName(row("report.pdf"), to: row("Beta"), app)
            let log = try await Self.dragdrop(app)["log"].array
            let began = log.first { $0["event"].string == "began" }
            #expect(began?["pasteboard"].strings.map { ($0 as NSString).lastPathComponent } == ["Alpha", "notes.md", "report.pdf"], "the pasteboard carries all three: \(log)")
            let image = began?["image"].array ?? []
            #expect(image.count == 3, "one dragging item per file")
            // the sidebar tells our drag from Finder's by the drag pasteboard's change count: nothing may write it after the drag began
            // (the session is still in flight here: the window server ends it at the next real button release, or when the app quits)
            let now = try await Self.dragdrop(app)["dragChangeCount"].int
            #expect(began?["changeCount"].int != nil && now == began?["changeCount"].int, "\(String(describing: began)) now \(String(describing: now))")
            for item in image {
                #expect(item["components"].strings.contains { $0.hasPrefix("icon") }, "the drag image has an icon: \(item)")
                #expect((item["width"].double ?? 0) < 400, "icon and name only — not the whole row: \(item)")
            }
        }
    }

    @Test("Dragging out of the grid: a real mouse drag from a tile carries the whole selection as file URLs, with an image per tile")
    func dragSourceGrid() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let images = try Fixture.make([:], prefix: "se-fixture-dragimage")
        defer { images.delete() }
        try await env.launch(["SE_DRAG_IMAGE_DIR": images.path]) { app in
            try await Self.showIcons(app)
            func tile(_ name: String) -> String { "entry:\(env.fx.path(name))" }
            try await app.click(identifier: tile("report.pdf"))
            try await app.click(identifier: tile("notes.md"), modifiers: [.cmd])
            try await app.click(identifier: tile("Alpha"), modifiers: [.cmd])
            try await app.drag(fromIdentifier: tile("report.pdf"), toIdentifier: tile("Beta"), steps: 12)
            let log = try await Self.dragdrop(app)["log"].array
            let began = log.first { $0["event"].string == "began" }
            #expect(Set(began?["pasteboard"].strings.map { ($0 as NSString).lastPathComponent } ?? []) == ["Alpha", "notes.md", "report.pdf"], "the pasteboard carries all three: \(log)")
            #expect(began?["image"].array.count == 3, "one dragging item (and picture) per tile: \(String(describing: began))")
            for item in began?["image"].array ?? [] {
                let parts = item["components"].array.compactMap(\.string)
                #expect(parts.contains { $0.hasPrefix("icon") } && parts.contains { $0.hasPrefix("label") }, "the icon and the name on a pill, not the whole tile: \(item)")
            }
        }
    }

    // MARK: the path bar's crumbs (N1's bar adopts the adapter: drops go through the real `pathbar.control`)

    /// Wait until the path bar shows the crumb of `folder` (and has adopted the drop adapter).
    static func waitForCrumb(_ app: SuperExplorerApp, _ folder: String) async throws {
        try await app.waitUntil("the path bar shows the crumb of \(folder)") { state in
            let control = state.feature("dragdrop")["pathControl"]
            return control["adopted"].bool == true && control["crumbs"].array.contains { $0["path"].string == folder }
        }
    }

    /// A drop at a crumb of the hosted path control, like `dropOnSidebar`.
    @discardableResult
    static func dropOnCrumb(
        _ app: SuperExplorerApp, _ env: Env, crumb: String, _ paths: [String], source: String = "own", modifiers: [String] = [], phase: String = "drop"
    ) async throws -> JSONValue {
        let control = try await dragdrop(app)["pathControl"]
        guard let at = control["crumbs"].array.first(where: { $0["path"].string == crumb }), let x = at["x"].double, let y = at["y"].double else {
            throw NSError(domain: "D1", code: 2, userInfo: [NSLocalizedDescriptionKey: "no crumb for \(crumb) in \(control)"])
        }
        let job: [String: Any] = ["urls": paths, "source": source, "modifiers": modifiers, "phase": phase, "target": ["point": [x, y]]]
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: env.userData.path("e2e-drop.json")))
        #expect(try await app.command("dragdrop.e2e-drop"))
        return try await dragdrop(app)["e2e"]
    }

    @Test("Path bar: a drop on a crumb moves or copies into that folder; nothing (and a refused cursor) where the items already are or for a folder onto itself")
    func pathBarCrumbs() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch(startPath: env.fx.path("Alpha/Deep")) { app in
            let root = env.fx.path, alpha = env.fx.path("Alpha"), deep = env.fx.path("Alpha/Deep")
            try await Self.waitForCrumb(app, deep)
            #expect(try await Self.dragdrop(app)["pathControl"]["identifier"].string == "pathbar.control", "the real path bar, not a stand-in")

            // a drop on the fixture's crumb moves the file out of Alpha, into the folder
            var out = try await Self.dropOnCrumb(app, env, crumb: root, [env.fx.path("Alpha/inside.txt")])
            #expect(out["destination"].string?.contains("PathBarControl") == true && out["operation"].string == "move" && out["performed"].bool == true, "\(out)")
            try await Self.settle("inside.txt moved to the root", app) { Self.exists(env.fx.path("inside.txt")) && !Self.exists(env.fx.path("Alpha/inside.txt")) }

            // where the items already are: refused, nothing happens
            out = try await Self.dropOnCrumb(app, env, crumb: deep, [env.fx.path("Alpha/Deep/deeper.txt")])
            #expect(out["operation"].string == "none" && out["performed"].bool == false, "\(out)")
            // a folder onto itself, and onto a crumb inside it
            out = try await Self.dropOnCrumb(app, env, crumb: alpha, [alpha])
            #expect(out["operation"].string == "none", "\(out)")
            out = try await Self.dropOnCrumb(app, env, crumb: deep, [alpha])
            #expect(out["operation"].string == "none", "a folder onto a crumb below it: \(out)")
            #expect(Self.exists(env.fx.path("Alpha/Deep/deeper.txt")))

            // ⌥ copies; so does another app's drag
            out = try await Self.dropOnCrumb(app, env, crumb: alpha, [env.fx.path("report.pdf")], modifiers: ["opt"])
            #expect(out["operation"].string == "copy", "\(out)")
            try await Self.settle("report.pdf copied into Alpha", app) { Self.exists(env.fx.path("Alpha/report.pdf")) }
            #expect(Self.exists(env.fx.path("report.pdf")), "the original stays")
            out = try await Self.dropOnCrumb(app, env, crumb: root, [env.fx.path("Alpha/Deep/deeper.txt")], source: "foreign")
            #expect(out["operation"].string == "copy", "files from another app are copied: \(out)")
            try await Self.settle("deeper.txt copied to the root", app) { Self.exists(env.fx.path("deeper.txt")) }
            #expect(Self.exists(env.fx.path("Alpha/Deep/deeper.txt")))
        }
    }

    @Test("Path bar: a drag resting on a crumb opens that folder in the pane; leaving the bar cancels it")
    func pathBarSpringLoading() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch(["SE_SPRING_DELAY_MS": "250"], startPath: env.fx.path("Alpha/Deep")) { app in
            let alpha = env.fx.path("Alpha")
            try await Self.waitForCrumb(app, alpha)

            // leaving before the countdown ends: nothing opens
            _ = try await Self.dropOnCrumb(app, env, crumb: alpha, [env.fx.path("report.pdf")], phase: "hover")
            _ = try await Self.dropOnCrumb(app, env, crumb: alpha, [env.fx.path("report.pdf")], phase: "exit")
            try await Task.sleep(for: .milliseconds(700))
            #expect(try await app.state().pane.path == env.fx.path("Alpha/Deep"), "a drag that left opens nothing")

            // resting: the pane goes to the crumb's folder (the drag asks again while it rests; the seam asks once, so ask as often as AppKit does)
            _ = try await Self.dropOnCrumb(app, env, crumb: alpha, [env.fx.path("report.pdf")], phase: "hover")
            try await app.waitUntil("the pane opened Alpha") { $0.pane.path == alpha }
            _ = try await Self.dropOnCrumb(app, env, crumb: alpha, [env.fx.path("report.pdf")], phase: "exit")
            #expect(Self.exists(env.fx.path("report.pdf")), "springing moves nothing")
            let log = try await Self.dragdrop(app)["log"].array
            #expect(log.contains { $0["event"].string == "spring" }, "\(log)")
        }
    }

    /// A real drag of a list row by its name — as in Finder, only the name drags: a press on the row's other cells draws a selection
    /// rectangle (L1).
    static func dragByName(_ identifier: String, to target: String, _ app: SuperExplorerApp) async throws {
        let from = try await app.waitForElement(identifier) { $0.identifier == identifier }.frame
        let to = try await app.waitForElement(target) { $0.identifier == target }.frame
        try await app.drag(fromX: from.minX + 44, fromY: from.midY, toX: to.minX + 44, toY: to.midY, steps: 12)
    }

    @Test("Dragging out: pressing on a row that is not selected drags just that row")
    func dragSourceUnselected() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            func row(_ name: String) -> String { "entry:\(env.fx.path(name))" }
            try await app.click(identifier: row("notes.md"))
            try await Self.dragByName(row("data.csv"), to: row("Beta"), app)
            let began = try await Self.dragdrop(app)["log"].array.first { $0["event"].string == "began" }
            #expect(began?["pasteboard"].strings.map { ($0 as NSString).lastPathComponent } == ["data.csv"])
        }
    }

    // MARK: the sidebar

    /// A drop (or hover) at the centre of the sidebar row `sidebar:<path>`.
    @discardableResult
    static func dropOnSidebar(
        _ app: SuperExplorerApp, _ env: Env, row path: String, _ paths: [String], source: String = "own", modifiers: [String] = [], phase: String = "drop"
    ) async throws -> JSONValue {
        guard let element = try await app.element(identifier: "sidebar:\(path)") else { throw NSError(domain: "D1", code: 1, userInfo: [NSLocalizedDescriptionKey: "no sidebar row for \(path)"]) }
        let job: [String: Any] = ["urls": paths, "source": source, "modifiers": modifiers, "phase": phase, "target": ["point": [element.frame.midX, element.frame.midY]]]
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: env.userData.path("e2e-drop.json")))
        #expect(try await app.command("dragdrop.e2e-drop"))
        return try await app.state().feature("dragdrop")["e2e"]
    }

    @Test("Sidebar: a drop on a favourite copies files from another app, moves the app's own drag, ⌥ copies; nothing (and no highlight) where the items are already")
    func sidebarDrop() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let dest = env.home.path("Documents")
        try await env.launch { app in
            // files from another app: copied
            var outcome = try await Self.dropOnSidebar(app, env, row: dest, [env.fx.path("report.pdf"), env.fx.path("Alpha")], source: "foreign")
            #expect(outcome["operation"].string == "copy", "\(outcome)")
            try await Self.settle("copied into Documents", app) { Self.exists(dest + "/report.pdf") && Self.exists(dest + "/Alpha/inside.txt") }
            #expect(Self.exists(env.fx.path("report.pdf")) && Self.exists(env.fx.path("Alpha/inside.txt")), "the originals stay")
            // the app's own drag: moved
            outcome = try await Self.dropOnSidebar(app, env, row: dest, [env.fx.path("notes.md")], source: "own")
            #expect(outcome["operation"].string == "move", "\(outcome)")
            try await Self.settle("moved into Documents", app) { Self.exists(dest + "/notes.md") && !Self.exists(env.fx.path("notes.md")) }
            // ⌥: copied
            outcome = try await Self.dropOnSidebar(app, env, row: dest, [env.fx.path("data.csv")], source: "own", modifiers: ["opt"])
            #expect(outcome["operation"].string == "copy", "\(outcome)")
            try await Self.settle("copied", app) { Self.exists(dest + "/data.csv") }
            #expect(Self.exists(env.fx.path("data.csv")))
            // already there: the row takes nothing (no highlight, no badge) and nothing happens
            let before = try await Self.drops(app).count
            outcome = try await Self.dropOnSidebar(app, env, row: dest, [dest + "/report.pdf"], source: "own")
            #expect(outcome["operation"].string == "none", "report.pdf is in Documents already: \(outcome)")
            try await Task.sleep(for: .milliseconds(500))
            #expect(try await Self.drops(app).count == before)
        }
    }

    @Test("Sidebar: a drag resting on a favourite blinks it, then opens that folder in the pane; leaving cancels; a folder being dragged does not open")
    func sidebarSpringLoading() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let docs = env.home.path("Documents")
        try await env.launch(["SE_SPRING_DELAY_MS": "300"]) { app in
            // leaving before the countdown ends: nothing opens
            try await Self.dropOnSidebar(app, env, row: docs, [env.fx.path("report.pdf")], phase: "hover")
            let counting = try await Self.dragdrop(app)["sidebarSpring"]
            #expect(counting["folder"].string == docs && counting["phase"].string == "counting", "\(counting)")
            try await Self.drop(app, env, [], phase: "exit")
            try await Task.sleep(for: .milliseconds(600))
            #expect(try await app.state().pane.path == env.fx.path, "the pane stayed")
            #expect(try await Self.dragdrop(app)["sidebarSpring"]["folder"].string == "")

            // resting: it opens
            try await Self.dropOnSidebar(app, env, row: docs, [env.fx.path("report.pdf")], phase: "hover")
            try await app.waitUntil("the pane opened Documents") { $0.pane.path == docs }
            try await Self.drop(app, env, [], phase: "exit")
            #expect(Self.exists(env.fx.path("report.pdf")), "springing moves nothing")

            // a folder being dragged does not open under its own drag: Desktop carried over the Desktop row
            let desktop = env.home.path("Desktop")
            try await Self.dropOnSidebar(app, env, row: desktop, [desktop], phase: "hover")
            try await Task.sleep(for: .milliseconds(700))
            #expect(try await app.state().pane.path == docs, "the pane stayed in Documents")
            try await Self.drop(app, env, [], phase: "exit")
        }
    }
}

// MARK: review: what a drag must never get wrong

extension D1_DragDropTests {
    @Test("A Finder drag of the same files right after one of ours (inside the 3 s the sidebar waits for its URLs) still copies, never moves")
    func finderDragRightAfterOursCopies() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let docs = env.home.path("Documents")
        try await env.launch { app in
            // our own drag of report.pdf, let go over nothing (it ends: the sidebar's grace for its own late URLs begins)
            try await Self.drop(app, env, ["report.pdf"], onto: "Beta", phase: "hover")
            try await Self.drop(app, env, [], phase: "exit")
            // at once, Finder drags the very same file onto a sidebar row: another app's drag — a copy, the original stays
            let outcome = try await Self.dropOnSidebar(app, env, row: docs, [env.fx.path("report.pdf")], source: "foreign")
            #expect(outcome["operation"].string == "copy", "a drag that is not ours copies, however soon after ours: \(outcome)")
            try await Self.settle("copied into Documents", app) { Self.exists(docs + "/report.pdf") }
            #expect(Self.exists(env.fx.path("report.pdf")), "Finder's original is never moved away")
            #expect(try await Self.drops(app).last?["reason"].string == "foreign")
        }
    }

    @Test("Spring-loading then letting go: the items land in the folder that sprang open (its background or a folder in it)")
    func springOpenThenDrop() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            // rest on Alpha until it opens, then let go over the new listing's empty space: into Alpha
            try await Self.drop(app, env, ["report.pdf"], onto: "Alpha", phase: "hover", spring: "open")
            try await app.waitUntil("the pane is inside Alpha") { $0.pane.path == env.fx.path("Alpha") }
            try await app.waitUntil("Alpha is listed") { $0.pane.visibleNames.contains("Deep") }
            var outcome = try await Self.drop(app, env, [], background: true)
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            try await Self.settle("landed in Alpha", app) { Self.exists(env.fx.path("Alpha/report.pdf")) && !Self.exists(env.fx.path("report.pdf")) }
            try await app.waitUntil("and selected there") { $0.pane.selectedNames == ["report.pdf"] }
            // again, deeper: spring Alpha open, then let go ON the folder Deep inside it
            try await app.key("cmd+up")
            try await app.waitUntil("back in the fixture") { $0.pane.path == env.fx.path && $0.pane.visibleNames.contains("notes.md") }
            try await Self.drop(app, env, ["notes.md"], onto: "Alpha", phase: "hover", spring: "open")
            try await app.waitUntil("the pane is inside Alpha again") { $0.pane.path == env.fx.path("Alpha") && $0.pane.visibleNames.contains("Deep") }
            outcome = try await Self.drop(app, env, [], onto: "Alpha/Deep")
            #expect(outcome["operation"].string == "move", "\(outcome)")
            try await Self.settle("landed in Deep", app) { Self.exists(env.fx.path("Alpha/Deep/notes.md")) && !Self.exists(env.fx.path("notes.md")) }
        }
    }

    @Test("A folder deleted while the drag hovers over it takes nothing: the drop is refused and the items stay where they were")
    func folderDeletedMidDrag() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            var outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Gamma", phase: "hover")
            #expect(outcome["operation"].string == "move")
            try env.fx.remove("Gamma")
            outcome = try await Self.drop(app, env, [], phase: "drop")  // let go where it rests
            #expect(outcome["performed"].bool != true, "nothing is dropped into a folder that is gone: \(outcome)")
            try await Task.sleep(for: .milliseconds(500))
            #expect(Self.exists(env.fx.path("report.pdf")), "the file stays")
            #expect(!Self.exists(env.fx.path("Gamma")), "the folder is not made again")
            #expect(try await Self.drops(app).isEmpty)
            #expect(try await app.state().feature("fileops")["alerts"].array.isEmpty, "no error to show: nothing was tried")
        }
    }

    @Test("1,000 files: a drop on a folder row and on a sidebar row is answered at once and lands every item, nothing overwritten")
    func aThousandFiles() async throws {
        var tree = D1_DragDropTests.tree
        let names = (0..<1000).map { String(format: "file-%04d.txt", $0) }
        for name in names { tree["Many/" + name] = "x" }
        let env = try Self.makeEnv(tree)
        defer { env.cleanup() }
        let docs = env.home.path("Documents")
        try await env.launch { app in
            let paths = names.map { env.fx.path("Many/" + $0) }
            // our own drag: moved into Beta
            var started = ContinuousClock.now
            var outcome = try await Self.drop(app, env, paths: paths, onto: env.fx.path("Beta"), phase: "hover")
            let hover = ContinuousClock.now - started
            #expect(outcome["operation"].string == "move", "\(outcome["operation"])")
            #expect(hover < .seconds(2), "the drag is answered at once: \(hover)")
            outcome = try await Self.drop(app, env, [], phase: "drop")
            #expect(outcome["performed"].bool == true)
            try await Self.settle("all 1,000 in Beta", app) { Self.listing(env.fx.path("Beta")).count == 1000 }
            #expect(Self.listing(env.fx.path("Many")).isEmpty)
            let entry = try #require(try await app.state().feature("fileops")["journal"].array.last)
            #expect(entry["op"].string == "move" && entry["items"].array.count == 1000)

            // Finder's drag of the same 1,000 onto a sidebar row: copied (its row is asked on every pointer move — read once per drag)
            let moved = names.map { env.fx.path("Beta/" + $0) }
            started = ContinuousClock.now
            outcome = try await Self.dropOnSidebar(app, env, row: docs, moved, source: "foreign")
            let sidebar = ContinuousClock.now - started
            #expect(outcome["operation"].string == "copy", "\(outcome["operation"])")
            #expect(sidebar < .seconds(3), "\(sidebar)")
            try await Self.settle("all 1,000 copied into Documents", app) { Self.listing(docs).filter { $0.hasPrefix("file-") }.count == 1000 }
            #expect(Self.listing(env.fx.path("Beta")).count == 1000, "the originals stay")
        }
    }
}

// MARK: screenshots

extension D1_DragDropTests {
    /// What a drag looks like while it hovers: the folder that takes it, the pane that takes it, the folder that is about to open.
    @Test("Screenshots: the drop highlights in the list and the grid, the spring blink, light and dark", arguments: [false, true])
    func screenshots(dark: Bool) async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let suffix = dark ? "-dark" : ""
        try await env.launch(["SE_SPRING_DELAY_MS": "4000"], appearance: dark ? .dark : .light) { app in
            // the list: a folder row takes the drop
            try await Self.drop(app, env, ["report.pdf", "notes.md"], onto: "Beta", phase: "hover")
            try await app.screenshot("D1-drop-on-folder-list" + suffix)
            try await Self.drop(app, env, [], phase: "exit")
            if dark { return }
            // … the pane takes it (the whole list is framed)
            try await Self.drop(app, env, ["Alpha/inside.txt"], background: true, phase: "hover")
            try await app.screenshot("D1-drop-on-pane-list")
            try await Self.drop(app, env, [], phase: "exit")
            // … the countdown on a folder row
            try await Self.drop(app, env, ["report.pdf"], onto: "Gamma", phase: "hover", spring: "blink")
            try await app.screenshot("D1-spring-blink-list")
            try await Self.drop(app, env, [], phase: "exit")
        }
    }

    @Test("Screenshots: the grid and the sidebar while a drag hovers", arguments: [false, true])
    func screenshotsGridAndSidebar(dark: Bool) async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let suffix = dark ? "-dark" : ""
        try await env.launch(["SE_SPRING_DELAY_MS": "4000"], appearance: dark ? .dark : .light) { app in
            try await Self.showIcons(app)
            try await Self.drop(app, env, ["report.pdf", "notes.md"], onto: "Beta", phase: "hover")
            try await app.screenshot("D1-drop-on-folder-grid" + suffix)
            try await Self.drop(app, env, [], phase: "exit")
            if dark { return }
            try await Self.drop(app, env, ["Alpha/inside.txt"], background: true, phase: "hover")
            try await app.screenshot("D1-drop-on-pane-grid")
            try await Self.drop(app, env, [], phase: "exit")
            try await Self.drop(app, env, ["report.pdf"], onto: "Gamma", phase: "hover", spring: "blink")
            try await app.screenshot("D1-spring-blink-grid")
            try await Self.drop(app, env, [], phase: "exit")
            // the sidebar: a row that takes the drop, with the countdown running
            try await Self.dropOnSidebar(app, env, row: env.home.path("Documents"), [env.fx.path("report.pdf")], source: "foreign", phase: "hover")
            try await app.screenshot("D1-drop-on-sidebar")
            try await Self.drop(app, env, [], phase: "exit")
        }
    }
}

/// A second volume for the cross-disk tests: a small disk image attached (hidden from Finder) at a fixed mount point, gone afterwards.
struct TestVolume: Sendable {
    let path: String
    private let image: String

    static func mount() throws -> TestVolume {
        let id = String(UUID().uuidString.lowercased().prefix(6))
        let image = "/private/tmp/se-D1-vol-\(id).dmg"
        let mount = "/private/tmp/se-D1-mnt-\(id)"
        try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["create", "-size", "8m", "-fs", "HFS+", "-volname", "SEVOL", "-ov", image])
        try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-noautoopen", "-mountpoint", mount, image])
        return TestVolume(path: URL(fileURLWithPath: mount).resolvingSymlinksInPath().path, image: image)
    }

    func unmount() {
        _ = try? Self.run("/usr/bin/hdiutil", ["detach", "-force", path])
        try? FileManager.default.removeItem(atPath: image)
        try? FileManager.default.removeItem(atPath: path)
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        process.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else { throw NSError(domain: "TestVolume", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: text]) }
        return text
    }
}
