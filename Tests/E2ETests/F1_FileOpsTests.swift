import AppKit
import E2EKit
import Foundation
import Testing

/// F1 — Copy, cut, paste, duplicate, rename, new folder / file, trash. Every test launches the real `dist/Super Explorer.app` on a
/// fixture and drives it with real mouse / key events and the real menu bar. The app never touches the developer's clipboard or Trash
/// under test: it uses a private named pasteboard (`SE_PASTEBOARD`, which the test process reads and writes too, exactly as Finder
/// would) and a fixture folder as the Trash (`SE_TRASH_DIR`).
@Suite("F1 · Copy, cut, paste, duplicate, rename, new folder / file, trash", .serialized)
struct F1_FileOpsTests {
    // MARK: helpers

    static let tree: [String: Fixture.Node] = [
        "Alpha": .folder, "Alpha/inside.txt": "inside", "Beta": .folder, "report.pdf": "pdf", "notes.md": "notes", "data.csv": "a,b",
    ]

    struct Env: Sendable {
        let pasteboardName: String
        let trash: Fixture
        var env: [String: String]
        /// The app's private pasteboard, as any other app (Finder) would open it by name.
        var pasteboard: NSPasteboard { NSPasteboard(name: NSPasteboard.Name(pasteboardName)) }
        /// What is on it (resolved paths), read the way Finder would.
        var paths: [String] { F1_FileOpsTests.pasteboardPaths(pasteboard) }
    }

    static func makeEnv() throws -> Env {
        let name = "se.test.\(UUID().uuidString.prefix(8))"
        let trash = try Fixture.make([:], prefix: "se-fixture-trash")
        return Env(
            pasteboardName: name, trash: trash,
            env: ["SE_PASTEBOARD": name, "SE_TRASH_DIR": trash.path])
    }

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    static func pasteboardPaths(_ pb: NSPasteboard) -> [String] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map { $0.resolvingSymlinksInPath().path }
    }

    static func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// Select `names` in the list by real clicks (⌘-click adds).
    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ names: [String]) async throws {
        for (i, name) in names.enumerated() {
            try await app.click(identifier: row(fx, name), modifiers: i == 0 ? [] : [.cmd])
        }
        let expected = Set(names)
        try await app.waitUntil("\(names) selected") { Set($0.pane.selectedNames) == expected }
    }

    static func fileops(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("fileops") }
    static func clipboard(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("clipboard") }

    // MARK: copy / cut / paste

    @Test("⌘C then ⌘V copies; a clash is numbered, never overwritten; Finder's pasteboard works both ways")
    func copyAndPasteBothWaysWithFinder() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+c")
            try await app.waitUntil("the pasteboard holds the file") { _ in t.paths == [Self.real(fx.path("report.pdf"))] }
            #expect(try await Self.clipboard(app)["cut"].strings.isEmpty, "a copy is not a cut")

            // into Beta
            try await app.doubleClick(identifier: Self.row(fx, "Beta"))
            try await app.waitUntil("Beta is open") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+v")
            try await app.waitUntil("the copy is there and selected") { $0.pane.visibleNames == ["report.pdf"] && $0.pane.selectedNames == ["report.pdf"] }
            #expect(Self.exists(fx.path("report.pdf")), "the original stays")

            // the same name again: never overwritten, numbered
            try await app.key("cmd+v")
            try await app.waitUntil("report 2.pdf") { $0.pane.visibleNames == ["report 2.pdf", "report.pdf"] }
            try await app.key("cmd+v")
            try await app.waitUntil("report 3.pdf") { $0.pane.visibleNames == ["report 2.pdf", "report 3.pdf", "report.pdf"] }
            let journal = try await Self.fileops(app)["journal"].array
            #expect(journal.map { $0["op"].string } == ["copy", "copy", "copy"], "each paste is one journal entry: \(journal)")

            // Finder → Super Explorer: another app puts a file URL on the pasteboard, ⌘V pastes it
            t.pasteboard.clearContents()
            t.pasteboard.writeObjects([URL(fileURLWithPath: fx.path("Alpha/inside.txt")) as NSURL])
            try await app.key("cmd+v")
            try await app.waitUntil("Finder's file arrives") { $0.pane.visibleNames.contains("inside.txt") }
            #expect(try String(contentsOfFile: fx.path("Beta/inside.txt"), encoding: .utf8) == "inside")
        }
    }

    @Test("⌘X dims the items until ⌘V moves them; a copy made elsewhere in between turns the move into a copy")
    func cutDimsAndPasteMoves() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf", "notes.md"])
            try await app.key("cmd+x")
            try await app.waitUntil("cut rows are dimmed") { state in
                state.feature("clipboard")["dimmed"].strings == [fx.path("notes.md"), fx.path("report.pdf")]
            }
            #expect(Self.exists(fx.path("report.pdf")), "nothing moves before the paste")
            #expect(t.paths.count == 2, "a cut is also on the pasteboard, so Finder can paste it")

            try await app.doubleClick(identifier: Self.row(fx, "Beta"))
            try await app.waitUntil("Beta is open") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+v")
            try await app.waitUntil("moved") { $0.pane.visibleNames == ["notes.md", "report.pdf"] }
            #expect(!Self.exists(fx.path("report.pdf")) && !Self.exists(fx.path("notes.md")), "the originals are gone")
            let after = try await Self.clipboard(app)
            #expect(after["dimmed"].strings.isEmpty && after["cut"].strings.isEmpty)
            #expect(t.paths.isEmpty, "the stale URLs are removed from the pasteboard")
            let ops = try await Self.fileops(app)["journal"].array.map { $0["op"].string }
            #expect(ops == ["move"])

            // ⌘X, then somebody else copies, then ⌘V: that is a plain copy — never a surprise move
            try await app.key("cmd+up")
            try await app.waitUntil("back in the parent") { $0.pane.path == fx.path }
            try await Self.select(app, fx, ["data.csv"])
            try await app.key("cmd+x")
            try await app.waitUntil("cut") { $0.feature("clipboard")["cut"].strings == [fx.path("data.csv")] }
            t.pasteboard.clearContents()
            t.pasteboard.writeObjects([URL(fileURLWithPath: fx.path("Alpha/inside.txt")) as NSURL])
            try await app.doubleClick(identifier: Self.row(fx, "Beta"))
            try await app.waitUntil("in Beta") { $0.pane.path == fx.path("Beta") }
            try await app.key("cmd+v")
            try await app.waitUntil("copied") { $0.pane.visibleNames.contains("inside.txt") }
            #expect(Self.exists(fx.path("Alpha/inside.txt")) && Self.exists(fx.path("data.csv")), "nothing was moved")
            #expect(try await Self.clipboard(app)["dimmed"].strings.isEmpty, "the stale cut mark is gone")
        }
    }

    @Test("⌥⌘V moves what ⌘C copied (Finder's Move Item Here)")
    func moveItemHere() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+c")
            try await app.waitUntil("copied") { _ in t.paths.count == 1 }
            try await app.doubleClick(identifier: Self.row(fx, "Beta"))
            try await app.waitUntil("in Beta") { $0.pane.path == fx.path("Beta") }
            let item = try await app.menu(["Edit", "Move Item Here"], perform: false)
            #expect(item.found && item.enabled, "Edit ▸ Move Item Here is there and enabled after a ⌘C")
            try await app.key("cmd+opt+v")
            try await app.waitUntil("moved here") { $0.pane.visibleNames == ["report.pdf"] }
            #expect(!Self.exists(fx.path("report.pdf")))
        }
    }

    @Test("copies made by the app keep tags, extended attributes and dates")
    func copiesKeepWhatFinderKeeps() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        let source = URL(fileURLWithPath: fx.path("report.pdf"))
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Red\n6"], format: .binary, options: 0)
        plist.withUnsafeBytes { _ = setxattr(source.path, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, plist.count, 0, 0) }
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old, .posixPermissions: 0o640], ofItemAtPath: source.path)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+d")
            try await app.waitUntil("the duplicate") { $0.pane.visibleNames.contains("report copy.pdf") }
        }
        let copy = URL(fileURLWithPath: fx.path("report copy.pdf"))
        #expect(try copy.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Red"], "the Finder tag survived")
        let attrs = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect(attrs[.modificationDate] as? Date == old && attrs[.posixPermissions] as? Int == 0o640)
    }

    @Test("failures are said in plain words: a folder into itself, a folder you may not write to")
    func failuresSayWhy() async throws {
        let fx = try Fixture.make(Self.tree.merging(["Locked": .folder]) { a, _ in a })
        let t = try Self.makeEnv()
        defer {
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fx.path("Locked"))
            fx.delete()
            t.trash.delete()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fx.path("Locked"))
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["Alpha"])
            try await app.key("cmd+c")
            try await app.waitUntil("copied") { _ in t.paths.count == 1 }
            try await app.doubleClick(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("in Alpha") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+v")
            try await app.waitUntil("the sheet explains") { $0.feature("fileops")["alert"]["title"].string != nil }
            var alert = try await Self.fileops(app)["alert"]
            #expect(alert["title"].string == "You can’t paste “Alpha” here because a folder can’t contain itself.")
            #expect(try await app.state().pane.visibleNames == ["inside.txt"], "nothing was created")
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("the sheet is gone") { $0.feature("fileops")["alert"].isNull }

            try await app.key("cmd+up")
            try await app.waitUntil("up") { $0.pane.path == fx.path }
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+c")
            try await app.waitUntil("copied") { _ in t.paths == [Self.real(fx.path("report.pdf"))] }
            try await app.doubleClick(identifier: Self.row(fx, "Locked"))
            try await app.waitUntil("in Locked") { $0.pane.path == fx.path("Locked") }
            try await app.key("cmd+v")
            try await app.waitUntil("the sheet explains") { $0.feature("fileops")["alert"]["title"].string != nil }
            alert = try await Self.fileops(app)["alert"]
            #expect(alert["title"].string == "“report.pdf” couldn’t be copied.")
            #expect(alert["detail"].string == "You don’t have permission to do that.")
            try await app.command("fileops.alert.button-1")
        }
    }

    // MARK: duplicate, new folder / file

    @Test("⌘D duplicates as “name copy”, then “name copy 2”, and selects the copies")
    func duplicate() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf", "Alpha"])
            try await app.key("cmd+d")
            try await app.waitUntil("two copies, selected") {
                Set($0.pane.selectedNames) == ["report copy.pdf", "Alpha copy"]
            }
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+d")
            try await app.waitUntil("report copy 2.pdf") { $0.pane.selectedNames == ["report copy 2.pdf"] }
            #expect(try String(contentsOfFile: fx.path("Alpha copy/inside.txt"), encoding: .utf8) == "inside", "a folder is copied with its content")
            let journal = try await Self.fileops(app)["journal"].array
            #expect(journal.map { $0["op"].string } == ["duplicate", "duplicate"])
        }
    }

    @Test("⇧⌘N makes “untitled folder” in rename mode; Return keeps the typed name, Esc keeps “untitled”")
    func newFolderStartsRenaming() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await app.key("cmd+shift+n")
            try await app.waitUntil("the new folder is being renamed") { $0.feature("fileops")["rename"]["path"].string == fx.path("untitled folder") }
            var rename = try await Self.fileops(app)["rename"]
            #expect(rename["text"].string == "untitled folder")
            #expect(rename["selectionStart"].int == 0 && rename["selectionLength"].int == "untitled folder".count, "a folder's whole name is selected")
            #expect(try await app.state().pane.selectedNames == ["untitled folder"])

            try await app.type("Projects")
            try await app.key("return")
            try await app.waitUntil("renamed") { $0.pane.visibleNames.contains("Projects") && !$0.pane.visibleNames.contains("untitled folder") }
            try await app.waitUntil("Projects is selected, the field is gone") { $0.pane.selectedNames == ["Projects"] && $0.feature("fileops")["rename"].isNull }
            #expect(Self.exists(fx.path("Projects")))

            // a second one is "untitled folder" again; Esc leaves it as it is
            try await app.key("cmd+shift+n")
            try await app.waitUntil("renaming again") { $0.feature("fileops")["rename"]["path"].string == fx.path("untitled folder") }
            try await app.key("escape")
            try await app.waitUntil("field gone") { $0.feature("fileops")["rename"].isNull }
            #expect(try await app.state().pane.visibleNames.contains("untitled folder"))
            rename = try await Self.fileops(app)["journal"]
            #expect(rename.array.map { $0["op"].string } == ["newFolder", "rename", "newFolder"])
        }
    }

    @Test("⌥⌘N makes untitled.txt in rename mode with “untitled” selected; the menu also has a Markdown file")
    func newTextFile() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await app.key("cmd+opt+n")
            try await app.waitUntil("renaming untitled.txt") { $0.feature("fileops")["rename"]["path"].string == fx.path("untitled.txt") }
            let rename = try await Self.fileops(app)["rename"]
            #expect(rename["selectionStart"].int == 0 && rename["selectionLength"].int == 8, "“untitled” is selected, “.txt” is not: \(rename)")
            try await app.key("escape")
            try await app.waitUntil("field gone") { $0.feature("fileops")["rename"].isNull }
            let untitled = try Data(contentsOf: URL(fileURLWithPath: fx.path("untitled.txt")))
            #expect(untitled.isEmpty, "a new text file is empty")

            try await app.menu(["File", "New Markdown File"])
            try await app.waitUntil("untitled.md") { $0.feature("fileops")["rename"]["path"].string == fx.path("untitled.md") }
            try await app.type("journal")
            try await app.key("return")
            try await app.waitUntil("journal.md") { $0.pane.selectedNames == ["journal.md"] }
            #expect(Self.exists(fx.path("journal.md")))
            try await app.key("cmd+opt+n")
            try await app.waitUntil("a second text file is numbered") { $0.feature("fileops")["rename"]["path"].string == fx.path("untitled 2.txt") }
            try await app.key("escape")
        }
    }

    // MARK: rename

    @Test("Return renames in place with the extension left out of the selection; Esc cancels")
    func returnRenamesInPlace() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["notes.md"])
            #expect(try await app.key("return") == "router")
            try await app.waitUntil("renaming notes.md") { $0.feature("fileops")["rename"]["path"].string == fx.path("notes.md") }
            let rename = try await Self.fileops(app)["rename"]
            #expect(rename["text"].string == "notes.md" && rename["selectionStart"].int == 0 && rename["selectionLength"].int == 5)
            let els = try await app.elements()
            #expect(els.with(identifier: "rename.field") != nil, "the name cell is an editable field while renaming")
            // the keyboard belongs to the field: the file commands that would act on the selection are off meanwhile
            for title in ["Move to Trash", "Duplicate", "Rename"] {
                #expect(try await app.menu(["File", title], perform: false).enabled == false, "File ▸ \(title) is dimmed while a name is edited")
            }
            #expect(try await app.menu(["Edit", "Copy"], perform: false).enabled, "Copy copies the text of the field now (the field editor takes it)")

            try await app.key("escape")
            try await app.waitUntil("cancelled") { $0.feature("fileops")["rename"].isNull }
            #expect(Self.exists(fx.path("notes.md")))
            #expect(try await app.state().pane.path == fx.path, "Return did not open anything")

            try await app.key("return")
            try await app.waitUntil("renaming again") { !$0.feature("fileops")["rename"].isNull }
            try await app.type("ideas")
            try await app.key("return")
            try await app.waitUntil("ideas.md") { $0.pane.visibleNames.contains("ideas.md") && $0.pane.selectedNames == ["ideas.md"] }
            #expect(!Self.exists(fx.path("notes.md")) && Self.exists(fx.path("ideas.md")))
            let last = try await Self.fileops(app)["journal"].array.last
            #expect(last?["op"].string == "rename" && last?["items"][0]["from"].string == fx.path("notes.md") && last?["items"][0]["to"].string == fx.path("ideas.md"))
        }
    }

    @Test("a file arriving while you type a name does not end the rename; an item that vanishes cancels it")
    func theFieldSurvivesTheListChanging() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["notes.md"])
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.type("half")
            try fx.write("aaa-arrived.txt", "x")  // a download finishing in this folder
            try await app.waitUntil("the list shows it") { $0.pane.visibleNames.contains("aaa-arrived.txt") }
            var rename = try await Self.fileops(app)["rename"]
            #expect(rename["path"].string == fx.path("notes.md") && rename["text"].string == "half.md", "still editing, with what was typed: \(rename)")
            #expect(Self.exists(fx.path("notes.md")), "nothing was committed behind the user's back")
            try await app.type("-draft")
            try await app.key("return")
            try await app.waitUntil("the typed name is applied") { $0.pane.visibleNames.contains("half-draft.md") }
            #expect(!Self.exists(fx.path("notes.md")))

            // the item being renamed disappears: the rename ends, nothing is renamed
            try await Self.select(app, fx, ["data.csv"])
            try await app.key("return")
            try await app.waitUntil("renaming data.csv") { $0.feature("fileops")["rename"]["path"].string == fx.path("data.csv") }
            try await app.type("x")
            try fx.remove("data.csv")
            try await app.waitUntil("the rename is cancelled") { !$0.pane.visibleNames.contains("data.csv") && $0.feature("fileops")["rename"].isNull }
            rename = try await Self.fileops(app)["journal"]
            #expect(rename.array.map { $0["op"].string } == ["rename"], "only the first rename happened")
        }
    }

    @Test("File ▸ Rename works; ⌘O still opens; Return with a folder renames instead of opening")
    func renameFromTheMenu() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let none = try await app.menu(["File", "Rename"], perform: false)
            #expect(none.found && !none.enabled, "nothing selected: Rename is dimmed")
            try await Self.select(app, fx, ["Beta"])
            try await app.menu(["File", "Rename"])
            try await app.waitUntil("renaming Beta") { $0.feature("fileops")["rename"]["path"].string == fx.path("Beta") }
            #expect(try await Self.fileops(app)["rename"]["selectionLength"].int == 4)
            try await app.type("Gamma")
            try await app.key("return")
            try await app.waitUntil("Gamma") { $0.pane.visibleNames.contains("Gamma") }
            try await app.key("cmd+o")
            try await app.waitUntil("⌘O opens the folder") { $0.pane.path == fx.path("Gamma") }
        }
    }

    @Test("Finder's rules: ':' and '/' are refused, a taken name is refused, and changing the extension asks first")
    func renameRules() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["report.pdf"])

            // an illegal character: a sheet says so, the field comes back with what was typed
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.type("a:b")
            try await app.key("return")
            try await app.waitUntil("the sheet") { $0.feature("fileops")["alert"]["title"].string?.contains("can’t be used") == true }
            #expect(try await Self.fileops(app)["alert"]["title"].string == "The name “a:b.pdf” can’t be used. Names can’t contain a slash (/) or a colon (:).")
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("the field is back with the typed name") { $0.feature("fileops")["rename"]["text"].string == "a:b.pdf" }
            try await app.key("escape")
            try await app.waitUntil("field gone") { $0.feature("fileops")["rename"].isNull }
            #expect(Self.exists(fx.path("report.pdf")))

            // a taken name
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.key("cmd+a")
            try await app.type("data.csv")
            try await app.key("return")
            // data.csv + .pdf kept → "data.csv" changes the extension .pdf → .csv: that question comes first
            try await app.waitUntil("the extension question") { $0.feature("fileops")["alert"]["buttons"].strings == ["Keep .pdf", "Use .csv"] }
            try await app.command("fileops.alert.button-2")  // Use .csv
            try await app.waitUntil("then the name is taken") { $0.feature("fileops")["alert"]["title"].string == "The name “data.csv” is already taken." }
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("field is back") { $0.feature("fileops")["rename"]["text"].string == "data.csv" }
            try await app.key("escape")
            let csv = try String(contentsOfFile: fx.path("data.csv"), encoding: .utf8)
            #expect(Self.exists(fx.path("report.pdf")) && csv == "a,b", "both files untouched")

            // the extension question: Keep
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.key("cmd+a")
            try await app.type("summary.txt")
            try await app.key("return")
            try await app.waitUntil("the question") {
                $0.feature("fileops")["alert"]["title"].string == "Are you sure you want to change the extension from “.pdf” to “.txt”?"
            }
            // Finder's default button is Keep: a second Return never changes the extension by accident
            #expect(try await Self.fileops(app)["alert"]["buttons"].strings == ["Keep .pdf", "Use .txt"])
            try await app.command("fileops.alert.button-1")  // Keep .pdf
            try await app.waitUntil("renamed, extension kept") { $0.pane.visibleNames.contains("summary.pdf") }
            #expect(!Self.exists(fx.path("summary.txt")))

            // Use
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.key("cmd+a")
            try await app.type("summary.txt")
            try await app.key("return")
            try await app.waitUntil("the question") { $0.feature("fileops")["alert"]["buttons"].strings == ["Keep .pdf", "Use .txt"] }
            try await app.command("fileops.alert.button-2")
            try await app.waitUntil("renamed to .txt") { $0.pane.visibleNames.contains("summary.txt") }
            #expect(Self.exists(fx.path("summary.txt")))
        }
    }

    @Test("a slow second click on the name of the selected item renames it; a double-click opens; a first click never renames")
    func slowClickRenames() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            func nameSpot(_ name: String) async throws -> (x: Double, y: Double) {
                // the row may not be drawn yet right after the launch (a busy machine): wait for its label, never read once
                let deadline = Date().addingTimeInterval(10)
                while true {
                    let els = try await app.elements()
                    if let label = els.subtree(of: Self.row(fx, name)).first(where: { $0.role == "AXStaticText" && $0.text == name }) {
                        return (label.frame.minX + 10, label.frame.midY)
                    }
                    try #require(Date() < deadline, "the name label of \(name) never showed")
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            // a first click only selects, however long we wait
            var spot = try await nameSpot("report.pdf")
            try await app.click(x: spot.x, y: spot.y)
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["report.pdf"] }
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(100))
                #expect(try await Self.fileops(app)["rename"].isNull, "a first click must not rename")
            }
            // the second click on the same name, a moment later: the name becomes a field
            spot = try await nameSpot("report.pdf")
            try await app.click(x: spot.x, y: spot.y)
            try await app.waitUntil(timeout: 4, "the name is being edited") { $0.feature("fileops")["rename"]["path"].string == fx.path("report.pdf") }
            let rename = try await Self.fileops(app)["rename"]
            #expect(rename["selectionLength"].int == "report".count)
            try await app.key("escape")

            // a double-click on a folder opens it and never renames
            try await app.doubleClick(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("Alpha opened") { $0.pane.path == fx.path("Alpha") }
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(100))
                #expect(try await Self.fileops(app)["rename"].isNull)
            }
        }
    }

    // MARK: trash

    @Test("⌘⌫ moves to the Trash (a fixture folder here), plays the sound and records where the items went")
    func trash() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            let none = try await app.menu(["File", "Move to Trash"], perform: false)
            #expect(none.found && !none.enabled && none.title == "Move to Trash", "nothing selected: dimmed")
            try await Self.select(app, fx, ["report.pdf", "Alpha"])
            try await app.key("cmd+delete")
            try await app.waitUntil("gone from the list") { !$0.pane.visibleNames.contains("report.pdf") && !$0.pane.visibleNames.contains("Alpha") }
            #expect(!Self.exists(fx.path("report.pdf")) && !Self.exists(fx.path("Alpha")))
            #expect(Self.exists(t.trash.path("report.pdf")) && Self.exists(t.trash.path("Alpha/inside.txt")), "they are in the (fixture) Trash")
            let ops = try await Self.fileops(app)
            #expect(ops["trashSounds"].int == 1, "Finder's sound played once")
            let entry = try #require(ops["journal"].array.last)
            #expect(entry["op"].string == "trash")
            #expect(Set(entry["items"].array.map { $0["to"].string ?? "" }) == [t.trash.path("report.pdf"), t.trash.path("Alpha")], "the journal knows where the Trash put each item (undo needs it)")
            #expect(try await app.state().pane.selectedNames.isEmpty)
        }
    }

    @Test("a name that begins with a dot asks first (it hides the item); Cancel gives the field back")
    func aDotInFrontAsks() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        // what a copy that is running right now has in the folder: never listed, hidden files or not
        try FileManager.default.createDirectory(atPath: fx.path(".se-copy-\(UUID().uuidString)-abcd1234"), withIntermediateDirectories: false)
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            try await Self.select(app, fx, ["notes.md"])
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.key("cmd+a")
            try await app.type(".notes.md")
            try await app.key("return")
            try await app.waitUntil("the question") {
                $0.feature("fileops")["alert"]["title"].string == "Are you sure you want to use a name that begins with a dot “.”?"
            }
            let alert = try await Self.fileops(app)["alert"]
            #expect(alert["buttons"].strings == ["Use Dot", "Cancel"])
            #expect(alert["detail"].string == "“.notes.md” will be hidden. To see hidden items, choose View > Show Hidden Files.")
            #expect(Self.exists(fx.path("notes.md")), "nothing is renamed before the answer")
            try await app.command("fileops.alert.button-2")  // Cancel
            try await app.waitUntil("the field is back with the typed name") { $0.feature("fileops")["rename"]["text"].string == ".notes.md" }
            try await app.key("return")
            try await app.waitUntil("asked again") { !$0.feature("fileops")["alert"].isNull }
            try await app.command("fileops.alert.button-1")  // Use Dot
            try await app.waitUntil("renamed, and out of the list") { !$0.pane.visibleNames.contains("notes.md") && Self.exists(fx.path(".notes.md")) }
            #expect(!Self.exists(fx.path("notes.md")))

            // with hidden files shown the item stays in sight: no question
            try await app.key("cmd+shift+.")
            try await app.waitUntil("hidden files show") { $0.pane.visibleNames.contains(".notes.md") }
            #expect(try await app.state().pane.visibleNames.allSatisfy { !$0.hasPrefix(".se-copy-") }, "a copy's working folder is never listed")
            try await Self.select(app, fx, ["data.csv"])
            try await app.key("return")
            try await app.waitUntil("renaming") { !$0.feature("fileops")["rename"].isNull }
            try await app.key("cmd+a")
            try await app.type(".data.csv")
            try await app.key("return")
            try await app.waitUntil("renamed at once") { $0.pane.visibleNames.contains(".data.csv") }
            #expect(try await Self.fileops(app)["alert"].isNull)
        }
    }

    // MARK: many files

    @Test("copying 10,000 files never blocks the window, and all of them arrive")
    func tenThousandFiles() async throws {
        let fx = try Fixture.make(["dest": .folder])
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        let big = fx.path("big")
        try FileManager.default.createDirectory(atPath: big, withIntermediateDirectories: true)
        for i in 0..<10_000 { FileManager.default.createFile(atPath: "\(big)/file-\(String(format: "%05d", i)).txt", contents: Data("\(i)".utf8)) }
        try await SuperExplorerApp.withApp(startPath: big, env: t.env) { app in
            try await app.waitUntil(timeout: 20, "the big folder lists") { $0.pane.loadState == "loaded" && $0.pane.visibleNames.count == 10_000 }
            try await app.click(identifier: "entry:\(big)/file-00000.txt")
            try await app.menu(["Edit", "Select All"])
            try await app.waitUntil(timeout: 20, "all selected") { $0.pane.selection.count == 10_000 }
            var asked = Date()
            try await app.key("cmd+c")
            let copyTook = Date().timeIntervalSince(asked)
            try await app.key("cmd+up")
            try await app.waitUntil("up") { $0.pane.path == fx.path }
            try await app.doubleClick(identifier: Self.row(fx, "dest"))
            try await app.waitUntil("dest is open") { $0.pane.path == fx.path("dest") }

            let started = Date()
            try await app.key("cmd+v")
            let pasteTook = Date().timeIntervalSince(started)
            // while the copy runs the window must keep answering: the driver answers on the main thread, so a round trip IS how
            // long the main thread was busy. (`tokens` is the cheapest question; `state` itself lists 10,000 names.)
            var slowest = 0.0
            var slowestState = 0.0
            var arrived = 0
            var round = 0
            while arrived < 10_000 {
                asked = Date()
                _ = try await app.tokens()
                slowest = max(slowest, Date().timeIntervalSince(asked))
                if round % 10 == 0 {
                    asked = Date()
                    arrived = try await app.state().pane.visibleNames.count
                    slowestState = max(slowestState, Date().timeIntervalSince(asked))
                }
                round += 1
                #expect(Date().timeIntervalSince(started) < 120, "the copy takes too long (\(arrived) arrived)")
                if Date().timeIntervalSince(started) >= 120 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let elapsed = Date().timeIntervalSince(started)
            print("F1 10,000 files: pasted in \(String(format: "%.1f", elapsed)) s, slowest answer of the window \(String(format: "%.2f", slowest)) s (state: \(String(format: "%.2f", slowestState)) s); ⌘C took \(String(format: "%.2f", copyTook)) s, ⌘V \(String(format: "%.2f", pasteTook)) s")
            #expect(copyTook < 2 && pasteTook < 2, "⌘C / ⌘V held the window for \(copyTook) s / \(pasteTook) s")
            #expect(slowest < 2, "the window did not answer for \(slowest) s while copying")
            let names = try FileManager.default.contentsOfDirectory(atPath: fx.path("dest"))
            #expect(names.count == 10_000 && names.allSatisfy { $0.hasPrefix("file-") }, "all arrived, no working folder left: \(names.count)")
            #expect(try String(contentsOfFile: fx.path("dest/file-09999.txt"), encoding: .utf8) == "9999")
            try await app.waitUntil(timeout: 20, "the copies are selected") { $0.pane.selection.count == 10_000 }
        }
    }

    // MARK: the menus

    @Test("the menu bar and the right-click menu follow Finder, and dim with the selection")
    func menusAndShortcuts() async throws {
        let fx = try Fixture.make(Self.tree)
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: t.env) { app in
            // File menu
            for (title, key) in [("New Folder", "n"), ("New Text File", "n"), ("Rename", ""), ("Duplicate", "d")] {
                let item = try await app.menu(["File", title], perform: false)
                #expect(item.found, "File ▸ \(title)")
                _ = key
            }
            // Edit ▸ Copy / Cut / Paste follow the selection and the pasteboard
            t.pasteboard.clearContents()
            var copy = try await app.menu(["Edit", "Copy"], perform: false)
            var paste = try await app.menu(["Edit", "Paste"], perform: false)
            #expect(!copy.enabled && !paste.enabled, "nothing selected, nothing on the pasteboard")
            try await Self.select(app, fx, ["notes.md"])
            copy = try await app.menu(["Edit", "Copy"], perform: false)
            let cut = try await app.menu(["Edit", "Cut"], perform: false)
            #expect(copy.enabled && cut.enabled)
            try await app.menu(["Edit", "Copy"])
            try await app.waitUntil("copied") { _ in t.paths.count == 1 }
            paste = try await app.menu(["Edit", "Paste"], perform: false)
            #expect(paste.enabled, "a file on the pasteboard")

            // the right-click menu (the real one is modal under test: the app reports what it would hold) — this feature's lines of it, in
            // order, a divider where a block ends (Move to Trash is in Finder's top block, C1; the other stories' lines are left out)
            func ours(_ menu: [String]) -> [String] {
                let titles = ["Move to Trash", "Rename", "Duplicate", "Copy “", "Copy 2", "Cut ", "New Folder", "New Text File", "New Markdown File", "Paste Item", "-"]
                var out: [String] = []
                for title in menu where titles.contains(where: { title.hasPrefix($0) }) {
                    if title == "-", out.last == "-" || out.isEmpty { continue }
                    out.append(title)
                }
                while out.last == "-" { out.removeLast() }
                return out
            }
            var menu = try await Self.fileops(app)["contextMenu"].strings
            #expect(ours(menu) == ["Move to Trash", "-", "Rename", "Duplicate", "-", "Copy “notes.md”", "Cut “notes.md”"], "\(menu)")
            try await Self.select(app, fx, ["notes.md", "data.csv"])
            menu = try await Self.fileops(app)["contextMenu"].strings
            #expect(ours(menu) == ["Move to Trash", "-", "Rename…", "Duplicate", "-", "Copy 2 Items", "Cut 2 Items"], "\(menu)")  // several: I2's "Rename N Items"
            // the background: new things and Paste
            try await app.click(x: 400, y: 560)  // below the rows
            try await app.waitUntil("nothing selected") { $0.pane.selection.isEmpty }
            menu = try await Self.fileops(app)["contextMenu"].strings
            #expect(ours(menu) == ["New Folder", "New Text File", "New Markdown File", "-", "Paste Item"], "\(menu)")
        }
    }

    // MARK: the screenshot

    @Test("screenshot: a cut item dimmed, a name being edited — light and dark", arguments: [Appearance.light, Appearance.dark])
    func screenshot(appearance: Appearance) async throws {
        let fx = try Fixture.make([
            "Invoices": .folder, "Photos": .folder, "Archive": .folder, "budget.xlsx": .sized(42_000), "invoice-2026-11.pdf": .sized(184_000),
            "notes.md": .sized(6_000), "readme.txt": .sized(900),
        ])
        let t = try Self.makeEnv()
        defer { fx.delete(); t.trash.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: appearance, env: t.env) { app in
            try await Self.select(app, fx, ["budget.xlsx"])
            try await app.key("cmd+x")
            try await app.waitUntil("dimmed") { $0.feature("clipboard")["dimmed"].strings == [fx.path("budget.xlsx")] }
            try await Self.select(app, fx, ["notes.md"])
            try await app.key("return")
            try await app.waitUntil("renaming") { $0.feature("fileops")["rename"]["path"].string == fx.path("notes.md") }
            try await app.type("meeting-notes")
            try await app.screenshot(appearance == .dark ? "F1-file-ops-dark" : "F1-file-ops")
            try await app.key("escape")
        }
    }
}
