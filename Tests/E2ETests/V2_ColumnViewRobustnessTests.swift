import E2EKit
import Foundation
import Testing

/// V2 — Column view, when the disk does not cooperate: a folder that goes away under the columns, links that point back up,
/// folders that may not be read, and paths far deeper than the window is wide.
@Suite("V2 · Column view — folders that vanish, links, locked folders, deep paths")
struct V2_ColumnViewRobustnessTests {
    typealias V = V2_ColumnViewTests

    @Test("a folder deleted while it is a middle column: the columns to its right go and the pane goes to its parent")
    func aMiddleColumnIsDeleted() async throws {
        let fx = try Fixture.make(V.tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await V.withColumns(fx, home: home) { app in
            for folder in ["Projects", "Projects/api-server", "Projects/api-server/src", "Projects/api-server/src/auth"] {
                try await app.click(identifier: V.entry(p(folder)))
                try await app.waitUntil("\(folder) open") { $0.columns.folders.last == p(folder) }
            }
            try await app.click(identifier: V.entry(p("Projects/api-server/src/auth/jwt.guard.ts")))
            try await app.waitUntil("a file deep down is previewed") {
                $0.pane.path == p("Projects/api-server/src/auth") && $0.columns.preview?.name == "jwt.guard.ts"
            }

            // api-server (the third of five columns) is deleted behind the app's back
            try fx.remove("Projects/api-server")
            try await app.waitUntil("the pane is in the folder that held it") {
                $0.pane.path == p("Projects") && $0.columns.folders == [fx.path, p("Projects")]
            }
            var s = try await app.state()
            #expect(s.pane.selection.isEmpty && s.columns.preview == nil, "nothing of the dead folder is left: \(s.pane.selection)")
            #expect(s.columns.names(1) == ["mobile-app", "README.md", "scripts", "Tool.app"])
            #expect(s.columns.selected(0) == ["Projects"] && s.columns.selected(1) == [])
            #expect(s.pane.loadState == "loaded")
            #expect(s.columns.message == nil, "no error in the columns")

            // the columns work on: another folder opens, and Back does not strand the pane in the folder that is gone
            // (the browser slides back after losing three columns, and a click during that lands nowhere: click until one does)
            for _ in 0..<20 {
                try await app.click(identifier: V.entry(p("Projects/mobile-app")))
                if try await app.state().pane.selectedNames == ["mobile-app"] { break }
            }
            try await app.waitUntil("mobile-app open") { $0.columns.folders == [fx.path, p("Projects"), p("Projects/mobile-app")] }
            try await app.key("cmd+[")
            try await app.waitUntil("Back never rests in a dead folder") {
                $0.pane.loadState == "loaded" && FileManager.default.fileExists(atPath: $0.pane.path)
            }
            s = try await app.state()
            #expect(s.columns.folders.allSatisfy { FileManager.default.fileExists(atPath: $0) }, "\(s.columns.folders)")
        }
    }

    @Test("a linked folder lists what it points to; a link back up opens one column at a time; a dangling link is a file")
    func links() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a", "Beta": .folder])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: fx.path("Loop"), withDestinationPath: fx.path)
        try fm.createSymbolicLink(atPath: fx.path("ToAlpha"), withDestinationPath: "Alpha")
        try fm.createSymbolicLink(atPath: fx.path("dangling"), withDestinationPath: "nowhere")
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await V.withColumns(fx, home: home) { app in
            var s = try await app.state()
            #expect(s.columns.names(0) == ["Alpha", "Beta", "dangling", "Loop", "ToAlpha"])
            try await app.click(identifier: V.entry(p("ToAlpha")))
            try await app.waitUntil("the linked folder opens under its own name") { $0.columns.folders == [fx.path, p("ToAlpha")] }
            try await app.waitUntil("with what it points to") { $0.columns.names(1) == ["a.txt"] }

            // a link to the folder above: each click opens ONE more column, nothing walks the loop by itself
            try await app.click(identifier: V.entry(p("Loop")))
            try await app.waitUntil("Loop opens") { $0.columns.folders == [fx.path, p("Loop")] && $0.columns.names(1) == $0.columns.names(0) }
            try await app.click(identifier: V.entry(p("Loop/Loop")))
            try await app.waitUntil("Loop/Loop opens") { $0.columns.folders == [fx.path, p("Loop"), p("Loop/Loop")] }
            try await app.click(identifier: V.entry(p("Loop/Loop/Alpha")))
            try await app.waitUntil("a folder behind the loop") { $0.columns.folders.count == 4 && $0.columns.names(3) == ["a.txt"] }
            s = try await app.state()
            #expect(s.pane.path == p("Loop/Loop") && s.pane.selectedNames == ["Alpha"])
            #expect(s.columns.folders.count == 4, "no column opened by itself: \(s.columns.folders)")

            // a link to nothing is a file: no column, no error
            try await app.click(identifier: V.entry(p("dangling")))
            try await app.waitUntil("the dangling link is selected") { $0.pane.path == fx.path && $0.pane.selectedNames == ["dangling"] }
            s = try await app.state()
            #expect(s.columns.folders == [fx.path] && s.columns.message == nil, "\(s.columns.folders)")
        }
    }

    @Test("a folder that may not be read is an empty column, says why when it is opened, and the way back works")
    func lockedFolder() async throws {
        let fx = try Fixture.make(["Locked/secret.txt": "s", "Open/o.txt": "o", "notes.md": "n"])
        let home = try Fixture.makeHome()
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fx.path("Locked"))
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fx.path("Locked"))
            fx.delete(); home.delete()
        }
        let p = { @Sendable (rel: String) -> String in fx.path(rel) }

        try await V.withColumns(fx, home: home) { app in
            try await app.click(identifier: V.entry(p("Locked")))
            try await app.waitUntil("Locked is a column with nothing in it") { $0.columns.folders == [fx.path, p("Locked")] }
            var s = try await app.state()
            #expect(s.columns.names(1).isEmpty && s.pane.path == fx.path && s.pane.selectedNames == ["Locked"])
            // its own column says why it is empty, in plain words
            try await app.waitUntil("the column says why") { $0.columns.message?.contains("permission") == true }

            try await app.key("cmd+down")
            // R1: the pane's own folder that cannot be read is not a column any more: the pane shows the same empty state in every view
            // (features.access), in plain words — the column view's in-column note stays for the columns in the middle of the path
            try await app.waitUntil("the pane is in Locked, which cannot be read, and says so") {
                $0.pane.path == p("Locked") && $0.pane.loadState.hasPrefix("failed")
                    && $0.feature("access")["screens"].array.contains {
                        $0["kind"].string == "denied" && $0["message"].string?.contains("permission") == true
                    }
            }
            #expect(try await app.state().pane.path == p("Locked"), "the pane stays: the folder is there, only closed to us")

            // the way back, and on to a folder that can be read
            try await app.key("cmd+up")
            try await app.waitUntil("back above it") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Locked"] }
            try await app.click(identifier: V.entry(p("Open")))
            try await app.waitUntil("Open lists its file") { $0.columns.folders == [fx.path, p("Open")] && $0.columns.names(1) == ["o.txt"] }
            #expect(try await app.state().columns.message == nil)
        }
    }

    @Test("thirty folders deep: → walks all the way down, the last column is on screen, ← walks all the way back")
    func deepPaths() async throws {
        let depth = 30
        let chain = (1...depth).map { String(format: "level-%02d", $0) }
        let fx = try Fixture.make([chain.joined(separator: "/") + "/leaf.txt": "leaf"])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let deepest = fx.path(chain.joined(separator: "/"))

        try await V.withColumns(fx, home: home) { app in
            try await app.key("down")
            try await app.waitUntil("level-01 selected") { $0.pane.selectedNames == ["level-01"] }
            for level in 1...depth {
                try await app.key("right")
                let name = level < depth ? chain[level] : "leaf.txt"
                try await app.waitUntil("→ into \(chain[level - 1])") { $0.pane.selectedNames == [name] }
            }
            var s = try await app.state()
            #expect(s.pane.path == deepest && s.columns.folders.count == depth + 1 && s.columns.preview?.name == "leaf.txt")
            // the browser scrolled along: the file's row is inside the window
            let windowWidth = try #require(s.focusedWindow?.json["frame"]["width"].double)
            let row = try await app.waitForElement("the deepest row") { $0.identifier == V.entry(deepest + "/leaf.txt") }
            #expect(row.frame.minX >= 0 && row.frame.maxX <= windowWidth, "\(row.frame) in a window \(windowWidth) wide")

            for level in stride(from: depth, through: 1, by: -1) {
                try await app.key("left")
                try await app.waitUntil("← back to \(chain[level - 1])") { $0.pane.selectedNames == [chain[level - 1]] }
            }
            s = try await app.state()
            #expect(s.pane.path == fx.path && s.pane.selectedNames == ["level-01"])
            // ← in the first column: nothing to the left, nothing happens (Finder)
            try await app.key("left")
            try await app.key("left")
            try await app.key("down")  // a key the browser answers, so the two ← before it have been dealt with
            s = try await app.state()
            #expect(s.pane.path == fx.path && s.pane.selectedNames == ["level-01"] && s.columns.folders.first == fx.path, "\(s.pane.path) \(s.pane.selectedNames)")
        }
    }
}
