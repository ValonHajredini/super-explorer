import Darwin
import E2EKit
import Foundation
import Testing

/// S0.1 — the parts of the foundation every later story leans on without looking: the selection never names a row the
/// user cannot see, a folder reached through a symlink behaves like any other, a big folder is quick, and the test driver
/// is reachable by nobody but the user who started it.
@Suite("S0.1 · Foundation")
struct S0_1_FoundationTests {
    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    @Test("a selected hidden file leaves the selection when hidden files are turned off")
    func hiddenSelectionIsDropped() async throws {
        let fx = try Fixture.make(["Alpha": .folder, "notes.md": "n", ".secret": "hidden"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+shift+.")
            try await app.waitUntil("hidden files show") { $0.pane.visibleNames.contains(".secret") }
            try await app.click(identifier: Self.entry(fx, ".secret"))
            try await app.waitUntil(".secret selected") { $0.pane.selectedNames == [".secret"] }
            try await app.waitForText(identifier: "status.selection", equals: "1 selected")

            try await app.key("cmd+shift+.")
            // nothing on disk changed, so no listing will ever say so: the pane itself must let go of what it now hides
            try await app.waitUntil("the hidden file is neither shown nor selected") {
                !$0.pane.visibleNames.contains(".secret") && $0.pane.selection.isEmpty
            }
            #expect(try await app.element(identifier: "status.selection") == nil, "no '1 selected' for a row nobody sees")

            // …while a visible selection survives the same toggle
            try await app.click(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("notes.md selected") { $0.pane.selectedNames == ["notes.md"] }
            try await app.key("cmd+shift+.")
            try await app.waitUntil("hidden files show again") { $0.pane.visibleNames.contains(".secret") }
            #expect(try await app.state().pane.selectedNames == ["notes.md"])
        }
    }

    @Test("a folder reached through a symlink (/tmp) keeps its own path, updates live and selects")
    func symlinkedPath() async throws {
        let fx = try Fixture.make(["Alpha/inside.txt": "x", "notes.md": "n"])
        defer { fx.delete() }
        // `/tmp` is a symlink to `/private/tmp`: FSEvents reports the real path, the pane keeps the one it was given
        let viaLink = "/tmp/\(fx.name)"
        try await SuperExplorerApp.withApp(startPath: viaLink) { app in
            try await app.waitUntil("listed through the link") { $0.pane.path == viaLink && $0.pane.visibleNames == ["Alpha", "notes.md"] }

            try fx.write("fresh.txt", "hello")
            try await app.waitUntil(timeout: 3, "a change under the real path reaches the pane at the link") {
                $0.pane.visibleNames.contains("fresh.txt")
            }

            // rows are named by the pane's own path, so they can be clicked and their selection is the pane's
            try await app.click(identifier: "entry:\(viaLink)/notes.md")
            try await app.waitUntil("notes.md selected") { $0.pane.selection == ["\(viaLink)/notes.md"] }
            try await app.doubleClick(identifier: "entry:\(viaLink)/Alpha")
            try await app.waitUntil("Alpha opens under the link") { $0.pane.path == "\(viaLink)/Alpha" && $0.pane.visibleNames == ["inside.txt"] }
            try await app.key("cmd+up")
            try await app.waitUntil("Up comes back to the link, Alpha selected") {
                $0.pane.path == viaLink && $0.pane.selection == ["\(viaLink)/Alpha"]
            }
        }
    }

    @Test("only the folder on screen is watched, however far you walk")
    func watchesDoNotLeak() async throws {
        let fx = try Fixture.make(["Alpha/Deep/x.txt": "x", "Beta/y.txt": "y", "notes.md": "n"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            #expect(try await app.state().watchedFolders == 1)
            for (click, folder) in [("Alpha", "Alpha"), ("Alpha/Deep", "Alpha/Deep")] {
                try await app.doubleClick(identifier: Self.entry(fx, click))
                try await app.waitUntil("in \(folder)") { $0.pane.path == fx.path(folder) && $0.pane.loadState == "loaded" }
            }
            try await app.key("cmd+[")
            try await app.key("cmd+[")
            try await app.waitUntil("back at the start") { $0.pane.path == fx.path }
            try await app.key("cmd+]")
            try await app.waitUntil("forward again") { $0.pane.path == fx.path("Alpha") }
            // three folders were shown; the two that are cached for an instant Back hold no FSEvents stream. Back / Forward bring the
            // selection back (Deep), and the preview pane (P1) counts a selected folder's items live: that folder is on screen too
            try await app.waitUntil("one watch, and one for the folder the preview pane counts") { state in
                let counted = state.feature("preview")["countedFolder"].string
                return state.watchedFolders == Set([state.pane.path] + (counted.map { [$0] } ?? [])).count
            }

            // a cached folder that changed while nobody watched it is fresh when it is shown again
            try fx.write("late.txt", "made while the pane was elsewhere")
            try await app.key("cmd+[")
            try await app.waitUntil(timeout: 3, "the revisited folder lists again") {
                $0.pane.path == fx.path && $0.pane.visibleNames.contains("late.txt")
            }

            // a closed window watches nothing (the app lives on without a window, like Finder)
            let close = try await app.menu(["File", "Close Window"])
            #expect(close.performed, "File ▸ Close Window: \(close)")
            try await app.waitUntil("the window is gone and its folder is no longer watched") {
                $0.windows.isEmpty && $0.watchedFolders == 0
            }
        }
    }

    @Test("Edit ▸ Copy / Paste belong to the text field while one is edited, and wait for their commands in the list")
    func editMenuIsResponderChain() async throws {
        let fx = try Fixture.make(["notes.md": "n"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: Self.entry(fx, "notes.md"))
            try await app.waitUntil("notes.md selected") { $0.pane.selectedNames == ["notes.md"] }
            // the list has the keyboard: Cut / Copy / Paste reach the window, which runs `edit.cut` / `edit.copy` /
            // `edit.paste` — commands the clipboard story registers. Until one exists its line is dimmed, never a dead click.
            let registered = Set(try await app.state().commandIDs)
            for (title, id) in [("Cut", "edit.cut"), ("Copy", "edit.copy"), ("Paste", "edit.paste")] where !registered.contains(id) {
                let item = try await app.menu(["Edit", title], perform: false)
                #expect(item.found && !item.enabled, "Edit ▸ \(title) without a '\(id)' command: \(item)")
            }
            // the table answers Select All itself
            #expect(try await app.menu(["Edit", "Select All"], perform: false).enabled)
        }
    }

    @Test("a 10,000-file folder lists, sorts and shows its first rows quickly")
    func tenThousandFiles() async throws {
        let fx = try Fixture.make(["small/a.txt": "a"])
        defer { fx.delete() }
        let big = URL(fileURLWithPath: fx.path("big"))
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        for i in 0..<10_000 {
            FileManager.default.createFile(atPath: big.appendingPathComponent(String(format: "file-%05d.txt", i)).path, contents: nil)
        }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let started = Date()
            try await app.doubleClick(identifier: Self.entry(fx, "big"))
            try await app.waitUntil(timeout: 10, "the big folder lists") { $0.pane.path == big.path && $0.pane.loadState == "loaded" }
            try await app.waitForElement(timeout: 10, "its first row") { $0.identifier == "entry:\(big.path)/file-00000.txt" }
            let elapsed = Date().timeIntervalSince(started)
            print("S0.1 10,000 files: open → first row in \(String(format: "%.2f", elapsed)) s")
            // measured 0.5–0.7 s on a busy machine (a debug build, the driver's double-click pause included); the limit only
            // catches something pathological — a view per entry, a listing on the main thread
            #expect(elapsed < 5, "opening a 10,000-file folder took \(elapsed) s")

            let state = try await app.state()
            #expect(state.pane.visibleNames.count == 10_000)
            #expect(state.pane.visibleNames.first == "file-00000.txt" && state.pane.visibleNames.last == "file-09999.txt")
            // "10,000 items" / "10.000 Objekte": the number is grouped the user's way, so compare its digits
            try await app.waitForElement("the status bar counts 10,000") {
                $0.identifier == "status.item-count" && $0.text.filter(\.isNumber) == "10000"
            }
            // the table is windowed: a screenful of rows exists, not ten thousand
            let rows = try await app.elements().identifiers(withPrefix: "entry:").count
            #expect(rows > 5 && rows < 200, "\(rows) rows are mounted")

            // one more file: the whole folder is listed and sorted again, and the list still answers quickly
            let changed = Date()
            FileManager.default.createFile(atPath: big.appendingPathComponent("aaa-first.txt").path, contents: nil)
            try await app.waitUntil(timeout: 5, "the new file sorts to the top") { $0.pane.visibleNames.first == "aaa-first.txt" }
            let update = Date().timeIntervalSince(changed)
            print("S0.1 10,000 files: live update in \(String(format: "%.2f", update)) s")
            // measured 0.4–1.5 s with several suites running (150 ms of it is FSEvents' own coalescing)
            #expect(update < 5, "a live update of a 10,000-file folder took \(update) s")
        }
    }

    @Test("the test driver's socket is private: a 0700 folder of ours, the socket 0600")
    func driverSocketIsPrivate() async throws {
        let fx = try Fixture.make(["a.txt": "a"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let socket = app.socketPath
            var info = stat()
            #expect(lstat(socket, &info) == 0, "no socket at \(socket)")
            #expect((info.st_mode & S_IFMT) == S_IFSOCK)
            #expect(info.st_mode & 0o777 == 0o600, "socket mode is \(String(info.st_mode & 0o777, radix: 8))")
            #expect(info.st_uid == getuid())

            let folder = (socket as NSString).deletingLastPathComponent
            #expect(lstat(folder, &info) == 0)
            #expect((info.st_mode & S_IFMT) == S_IFDIR, "the socket's folder is a real folder, not a link")
            #expect(info.st_mode & 0o777 == 0o700, "folder mode is \(String(info.st_mode & 0o777, radix: 8))")
            #expect(info.st_uid == getuid())
        }
    }

    @Test("an app whose test driver cannot have a private socket does not listen at all")
    func driverRefusesAPublicSocket() async throws {
        let fx = try Fixture.make(["a.txt": "a"])
        defer { fx.delete() }
        // a socket path straight in the shared, world-writable /private/tmp: the driver must refuse it
        let name = "se-e2e-run-public-\(UUID().uuidString.prefix(8)).sock"
        let publicSocket = "/private/tmp/\(name)"
        defer { unlink(publicSocket) }
        do {
            let app = try await SuperExplorerApp.launch(startPath: fx.path, env: ["SE_E2E_SOCKET": publicSocket])
            await app.quit()
            Issue.record("the driver listened on \(publicSocket)")
        } catch {
            #expect("\(error)".contains("must belong to this user"), "\(error)")
            #expect(!FileManager.default.fileExists(atPath: publicSocket))
        }
    }
}
