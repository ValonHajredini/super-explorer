import E2EKit
import Foundation
import Testing

/// D1 in V2's column view: the browser takes drops on its folder rows and on its columns, springs folders open, and drags its rows out.
extension D1_DragDropTests {
    static func showColumns(_ app: SuperExplorerApp) async throws {
        try await app.key("cmd+3")
        try await app.waitUntil("the column view") { $0.pane.viewMode == "column" && $0.columns.folders.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
    }

    /// A drop at a point of the window (top-left origin): the seam sends it to the view AppKit would, the one registered there.
    @discardableResult
    static func drop(
        _ app: SuperExplorerApp, _ env: Env, paths: [String], at point: [Double], source: String = "own", phase: String = "drop"
    ) async throws -> JSONValue {
        let job: [String: Any] = ["urls": paths, "source": source, "modifiers": [String](), "phase": phase, "target": ["point": point]]
        try JSONSerialization.data(withJSONObject: job).write(to: URL(fileURLWithPath: env.userData.path("e2e-drop.json")))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["error"].string == nil, "the seam failed: \(outcome)")
        return outcome
    }

    /// The empty space of the column that lists `folder`, as the view reports it.
    static func emptyPoint(of folder: String, _ app: SuperExplorerApp) async throws -> [Double] {
        let columns = try await dragdrop(app)["surface"]["columns"].array
        let column = columns.first { $0["folder"].string == folder }
        let point = column?["emptyPoint"].array.compactMap(\.double) ?? []
        #expect(point.count == 2, "no empty space in the column of \(folder): \(columns)")
        return point
    }

    /// The middle of an element (a browser row), in the window's top-left coordinates — where the seam puts a drag by point.
    static func middle(of identifier: String, _ app: SuperExplorerApp) async throws -> [Double] {
        let frame = try await app.waitForElement(identifier) { $0.identifier == identifier }.frame
        return [frame.midX, frame.midY]
    }

    @Test("Column view: a drop on a folder row goes into it; on a column's empty space into the folder that column lists; refusals do nothing")
    func columnViewDrops() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            try await Self.showColumns(app)
            func row(_ name: String) -> String { "entry:\(env.fx.path(name))" }

            // a folder row: AppKit's drag reaches the column's own table, which asks the browser's delegate — the row takes it
            var outcome = try await Self.drop(app, env, paths: [env.fx.path("report.pdf")], at: try await Self.middle(of: row("Beta"), app))
            #expect(outcome["destination"].string == "NSBrowserTableView", "the destination AppKit uses: \(outcome)")
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            #expect(try await Self.dragdrop(app)["surface"]["target"].string == "row:" + env.fx.path("Beta"))
            try await Self.settle("report.pdf moved into Beta", app) { Self.exists(env.fx.path("Beta/report.pdf")) && !Self.exists(env.fx.path("report.pdf")) }
            let entry = try #require(try await app.state().feature("fileops")["journal"].array.last)
            #expect(entry["op"].string == "move")

            // Alpha selected: its contents are the second column — a drop on that column's empty space goes into Alpha
            try await app.click(identifier: row("Alpha"))
            try await app.waitUntil("Alpha's column") { $0.columns.folders == [env.fx.path, env.fx.path("Alpha")] }
            let alphaColumn = try await Self.emptyPoint(of: env.fx.path("Alpha"), app)
            outcome = try await Self.drop(app, env, paths: [env.fx.path("notes.md")], at: alphaColumn)
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            #expect(try await Self.dragdrop(app)["surface"]["target"].string == "column:" + env.fx.path("Alpha"))
            try await Self.settle("notes.md moved into Alpha", app) { Self.exists(env.fx.path("Alpha/notes.md")) && !Self.exists(env.fx.path("notes.md")) }
            try await app.waitUntil("Alpha's column lists it") { $0.columns.names(1).contains("notes.md") }

            // what is in Alpha already, dropped on Alpha's column: refused — no badge, nothing moves
            outcome = try await Self.drop(app, env, paths: [env.fx.path("Alpha/inside.txt")], at: alphaColumn)
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            // a folder onto its own row: refused
            outcome = try await Self.drop(app, env, paths: [env.fx.path("Alpha")], at: try await Self.middle(of: row("Alpha"), app))
            #expect(outcome["operation"].string == "none" && outcome["performed"].bool != true, "\(outcome)")
            #expect(Self.exists(env.fx.path("Alpha/inside.txt")) && Self.exists(env.fx.path("Alpha")))

            // Finder's drag onto a folder row: copied, the original stays
            outcome = try await Self.drop(app, env, paths: [env.fx.path("data.csv")], at: try await Self.middle(of: row("Gamma"), app), source: "foreign")
            #expect(outcome["operation"].string == "copy" && outcome["performed"].bool == true, "\(outcome)")
            try await Self.settle("data.csv copied into Gamma", app) { Self.exists(env.fx.path("Gamma/data.csv")) }
            #expect(Self.exists(env.fx.path("data.csv")), "Finder's original is never moved away")
        }
    }

    @Test("Column view: a drag resting on a folder row springs it open (the system's delay), and lets go into the column it opened")
    func columnViewSpringLoading() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch(["SE_SPRING_DELAY_MS": "250"]) { app in
            try await Self.showColumns(app)
            // rest on Beta: it blinks while the countdown runs, then opens — the pane goes into it and the browser lists it
            var outcome = try await Self.drop(app, env, ["report.pdf"], onto: "Beta", phase: "hover")
            #expect(outcome["surface"]["springFolder"].string == env.fx.path("Beta"), "\(outcome)")
            try await app.waitUntil("Beta sprang open") { $0.pane.path == env.fx.path("Beta") && $0.columns.folders == [env.fx.path, env.fx.path("Beta")] }
            let opened = try await Self.dragdrop(app)["log"].array.filter { $0["event"].string == "spring" }.map { $0["folder"].string ?? "" }
            #expect(opened == [env.fx.path("Beta")], "opened once, however long the drag rests there: \(opened)")
            // the same drag lets go over Beta's (empty) column: into Beta
            outcome = try await Self.drop(app, env, [], background: true)
            #expect(outcome["operation"].string == "move" && outcome["performed"].bool == true, "\(outcome)")
            try await Self.settle("landed in Beta", app) { Self.exists(env.fx.path("Beta/report.pdf")) && !Self.exists(env.fx.path("report.pdf")) }

            // a folder being dragged never springs open; a drag let go before the delay opens nothing
            outcome = try await Self.drop(app, env, ["Gamma"], onto: "Gamma", phase: "hover")
            #expect(outcome["surface"]["springFolder"].string == "", "\(outcome)")
            try await Self.drop(app, env, [], phase: "exit")
            outcome = try await Self.drop(app, env, ["notes.md"], onto: "Alpha", phase: "hover")
            #expect(outcome["surface"]["springFolder"].string == env.fx.path("Alpha"))
            try await Self.drop(app, env, [], phase: "exit")
            try await Task.sleep(for: .milliseconds(600))
            #expect(try await app.state().pane.path == env.fx.path("Beta"), "a drag that left before the delay opens nothing")
        }
    }

    @Test("Column view: a real mouse drag from a row carries the column's selection as file URLs, reported as our own drag")
    func columnViewDragSource() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await env.launch { app in
            try await Self.showColumns(app)
            func row(_ name: String) -> String { "entry:\(env.fx.path(name))" }
            try await app.click(identifier: row("notes.md"))
            try await app.click(identifier: row("report.pdf"), modifiers: [.cmd])
            // from the NAME: a drag from the empty rest of a row selects rows and carries no file (MS1)
            let source = try #require(try await app.element(identifier: row("report.pdf"))).frame
            let target = try #require(try await app.element(identifier: row("Gamma"))).frame
            try await app.drag(fromX: source.minX + 40, fromY: source.midY, toX: target.midX, toY: target.midY, steps: 12)
            let log = try await Self.dragdrop(app)["log"].array
            let began = log.first { $0["event"].string == "began" }
            #expect(began?["pasteboard"].strings.map { ($0 as NSString).lastPathComponent }.sorted() == ["notes.md", "report.pdf"], "\(log)")
            #expect(try await Self.dragdrop(app)["ownDrag"].strings.count == 2, "the drag is known as ours (the sidebar moves it, Finder copies)")
        }
    }

    @Test("Screenshots: a drag over a folder row and over a column in the column view")
    func columnViewScreenshots() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        // no spring-loading while the pictures are taken (a drag resting on a folder opens it)
        try await env.launch(["SE_SPRING_DELAY_MS": "600000"]) { app in
            try await Self.showColumns(app)
            func row(_ name: String) -> String { "entry:\(env.fx.path(name))" }
            try await app.click(identifier: row("Alpha"))
            try await app.waitUntil("Alpha's column") { $0.columns.folders == [env.fx.path, env.fx.path("Alpha")] }
            try await Self.drop(app, env, paths: [env.fx.path("report.pdf")], at: try await Self.middle(of: row("Gamma"), app), phase: "hover")
            try await Task.sleep(for: .milliseconds(300))
            try await app.screenshot("D1-drop-on-folder-columns")
            try await Self.drop(app, env, [], phase: "exit")
            let alphaColumn = try await Self.emptyPoint(of: env.fx.path("Alpha"), app)
            try await Self.drop(app, env, paths: [env.fx.path("report.pdf")], at: alphaColumn, phase: "hover")
            // the browser draws nothing for a drop on a whole column: the column is framed, as the grid is
            #expect(try await Self.dragdrop(app)["surface"]["frame"].int == 1)
            try await Task.sleep(for: .milliseconds(300))
            try await app.screenshot("D1-drop-on-column")
            try await Self.drop(app, env, [], phase: "exit")
            // AppKit tells the browser nothing when a drag leaves: the frame still goes
            try await app.waitUntil("the frame goes with the drag") { $0.feature("dragdrop")["surface"]["frame"].int == -1 }
        }
    }
}
