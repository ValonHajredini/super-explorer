import Foundation
import Testing

@testable import SuperExplorerCore

/// SV1 · Save As: the copy under a chosen name and place, its tags, replacing (to the Trash, never destroyed) and undo — on real files.
@Suite("SV1 · Save As (Core)")
struct SaveAsTests {
    /// A folder of its own with its own Trash; removed at the end of the test.
    final class Sandbox {
        let root: URL
        let trash: URL

        init() throws {
            root = URL(fileURLWithPath: "/private/tmp/se-saveas-\(UUID().uuidString.prefix(8))", isDirectory: false)
            trash = root.appendingPathComponent(".trash")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { FileOperations.removeTree(root) }

        func url(_ path: String) -> URL { root.appendingPathComponent(path).fileNormalized }

        @discardableResult
        func file(_ path: String, _ text: String) throws -> URL {
            let url = url(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: false, encoding: .utf8)
            return url
        }

        @discardableResult
        func folder(_ path: String) throws -> URL {
            let url = url(path)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func text(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }
        func exists(_ path: String) -> Bool { FileSystem.exists(url(path)) }
        func names(_ path: String = "") -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: path.isEmpty ? root.path : url(path).path)) ?? []).filter { $0 != ".trash" }.sorted()
        }
        var trashed: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).sorted() }

        var operations: FileOperations { FileOperations(trasher: .folder(trash)) }
        var undo: UndoEnvironment {
            let trash = trash
            return UndoEnvironment(trasher: .folder(trash), trashFolders: { _ in [trash] })
        }

        func record(_ result: SaveAsResult) -> UndoRecord {
            UndoRecord.capture(JournalEntry(id: 1, op: .saveAs, items: result.journalItems))
        }
    }

    private func raws(_ url: URL) -> [String] {
        if case .tags(let list) = TagStorage.readRaw(url) { return list }
        return []
    }

    // MARK: saving

    @Test("a copy lands under the chosen name, with the original's tags, and the original is untouched")
    func copies() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "alpha")
        TagStorage.write(["Urgent\n6"], to: source)
        try box.folder("Sub")

        let result = box.operations.saveAs(source, to: box.url("Sub/b.txt"), replacing: false, tags: nil)

        #expect(result.failures.isEmpty && !result.tagsFailed && result.replaced == nil)
        #expect(result.copy == JournalItem(from: source, to: box.url("Sub/b.txt")))
        #expect(box.text("Sub/b.txt") == "alpha" && box.text("a.txt") == "alpha")
        #expect(raws(box.url("Sub/b.txt")) == ["Urgent\n6"] && raws(source) == ["Urgent\n6"])
        #expect(box.names("Sub") == ["b.txt"], "no working folder left: \(box.names("Sub"))")
    }

    @Test("the chosen tags are written on the copy; a name it already had keeps its colour; none at all clears them")
    func chosenTags() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "alpha")
        TagStorage.write(["Urgent\n6", "Old\n0"], to: source)

        let chosen = [FinderTag(name: "urgent", color: .none), FinderTag(name: "Green", color: .green)]
        _ = box.operations.saveAs(source, to: box.url("b.txt"), replacing: false, tags: chosen)
        #expect(raws(box.url("b.txt")) == ["Urgent\n6", "Green\n2"])
        #expect(raws(source) == ["Urgent\n6", "Old\n0"], "the original's tags are its own")

        _ = box.operations.saveAs(source, to: box.url("c.txt"), replacing: false, tags: [])
        #expect(raws(box.url("c.txt")) == [])
    }

    @Test("the same names chosen leave the copied strings alone")
    func unchangedTags() {
        #expect(SaveAsRules.tags(current: ["Red\n6", "Work"], chosen: [FinderTag(name: "work"), FinderTag(name: "Red", color: .red)]) == nil)
        #expect(SaveAsRules.tags(current: [], chosen: []) == nil)
        #expect(SaveAsRules.tags(current: ["Red\n6"], chosen: [FinderTag(name: "A"), FinderTag(name: "a")]) == ["A\n0"])
    }

    @Test("tags of a symbolic link are not written through to what it points at")
    func linkTags() throws {
        let box = try Sandbox()
        let target = try box.file("target.txt", "t")
        try FileManager.default.createSymbolicLink(at: box.url("link"), withDestinationURL: target)

        let result = box.operations.saveAs(box.url("link"), to: box.url("copy"), replacing: false, tags: [FinderTag(name: "Red", color: .red)])

        #expect(result.failures.isEmpty)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: box.url("copy").path)) == target.path)
        #expect(raws(target) == [])
    }

    @Test("a folder is copied whole, and a locked original's copy still gets its tags and keeps the lock")
    func foldersAndLocks() throws {
        let box = try Sandbox()
        try box.file("Dir/inner/x.txt", "x")
        let folder = box.operations.saveAs(box.url("Dir"), to: box.url("Dir2"), replacing: false, tags: nil)
        #expect(folder.failures.isEmpty && box.text("Dir2/inner/x.txt") == "x")

        let locked = try box.file("locked.txt", "l")
        lchflags(locked.path, UInt32(UF_IMMUTABLE))
        defer { lchflags(locked.path, 0) }
        let result = box.operations.saveAs(locked, to: box.url("locked copy.txt"), replacing: false, tags: [FinderTag(name: "Red", color: .red)])
        defer { lchflags(box.url("locked copy.txt").path, 0) }
        #expect(result.failures.isEmpty && !result.tagsFailed, "\(result.failures)")
        #expect(raws(box.url("locked copy.txt")) == ["Red\n6"])
        let info = FileSystem.linkInfo(box.url("locked copy.txt"))
        #expect(info.map { $0.st_flags & UInt32(UF_IMMUTABLE) != 0 } == true)
    }

    // MARK: replacing

    @Test("a taken name fails unless the user confirmed; confirmed, the old item goes to the Trash")
    func replacing() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("b.txt", "old")

        let refused = box.operations.saveAs(source, to: box.url("b.txt"), replacing: false, tags: nil)
        #expect(refused.failures.map(\.reason) == [.nameTaken] && refused.copy == nil && refused.journalItems.isEmpty)
        #expect(box.text("b.txt") == "old" && box.trashed.isEmpty)

        let result = box.operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil)
        #expect(result.failures.isEmpty)
        #expect(box.text("b.txt") == "new" && box.text("a.txt") == "new")
        #expect(box.trashed == ["b.txt"])
        #expect(result.replaced?.from == box.url("b.txt") && result.replaced?.to == box.trash.appendingPathComponent("b.txt").fileNormalized)
        #expect(result.journalItems == [result.replaced!, result.copy!])
    }

    @Test("replacing under another spelling of the name gives the old name back on ⌘Z")
    func replacingAnotherCase() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("notes.txt", "old")
        let result = box.operations.saveAs(source, to: box.url("Notes.txt"), replacing: true, tags: nil)
        #expect(result.failures.isEmpty && box.names() == ["Notes.txt", "a.txt"])
        #expect(result.replaced?.from?.lastPathComponent == "notes.txt")
        let undone = UndoEngine.apply(box.record(result), .undo, env: box.undo)
        #expect(undone.failures.isEmpty && box.names() == ["a.txt", "notes.txt"] && box.text("notes.txt") == "old")
    }

    @Test("a folder can replace a file and a file a folder")
    func replacingAcrossKinds() throws {
        let box = try Sandbox()
        try box.file("Dir/x.txt", "x")
        try box.file("name", "old file")
        let result = box.operations.saveAs(box.url("Dir"), to: box.url("name"), replacing: true, tags: nil)
        #expect(result.failures.isEmpty && box.text("name/x.txt") == "x" && box.trashed == ["name"])
    }

    @Test("when the Trash refuses, nothing is replaced")
    func trashFails() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("b.txt", "old")
        var operations = box.operations
        operations.trasher = Trasher { _ in throw CocoaError(.featureUnsupported) }

        let result = operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil)

        #expect(result.failures.count == 1 && result.copy == nil && result.replaced == nil)
        #expect(box.text("b.txt") == "old" && box.names() == ["a.txt", "b.txt"])
    }

    @Test("when the copy cannot take the name after all, the replaced item comes back")
    func landingFails() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("b.txt", "old")
        var operations = box.operations
        let working = operations.moveWithoutReplacing
        operations.moveWithoutReplacing = { from, to in
            if from.deletingLastPathComponent().lastPathComponent.hasPrefix(".se-") { throw POSIXError(.EIO) }
            try working(from, to)
        }

        let result = operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil)

        #expect(result.failures.count == 1 && result.copy == nil && result.replaced == nil, "\(result)")
        #expect(box.text("b.txt") == "old" && box.trashed.isEmpty && box.names() == ["a.txt", "b.txt"])
    }

    @Test("a cancelled copy leaves the item it would have replaced where it is")
    func cancelled() throws {
        let box = try Sandbox()
        let source = try box.file("big.bin", String(repeating: "x", count: 1_000_000))
        try box.file("b.txt", "old")
        // cancelled from inside the copy, at a known point: once some of the big file has been counted
        let cancelling = TransferTracker(throttleMilliseconds: 1) { tracker in
            if tracker.snapshot().bytesDone > 0 { tracker.cancel() }
        }

        let result = box.operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil, transfer: cancelling)

        #expect(result.cancelled && result.copy == nil && result.failures.isEmpty)
        #expect(box.text("b.txt") == "old" && box.trashed.isEmpty && box.names() == ["b.txt", "big.bin"])
    }

    @Test("a redo that cannot bring the copy back puts the replaced item back where it was")
    func redoWithoutTheCopy() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("b.txt", "old")
        let record = box.record(box.operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil))
        let undone = UndoEngine.apply(record, .undo, env: box.undo)
        // the Trash was emptied of the copy meanwhile (the only thing left in it: the old item is back in place)
        for name in box.trashed { try FileManager.default.removeItem(at: box.trash.appendingPathComponent(name)) }

        let redone = UndoEngine.apply(undone.record, .redo, env: box.undo)

        #expect(redone.failures.count == 1 && !redone.changedAnything, "\(redone.failures)")
        #expect(box.text("b.txt") == "old" && box.trashed.isEmpty)
    }

    @Test("when neither the copy nor the old item can take the name, the result says the old one is in the Trash, and ⌘Z restores it")
    func replacedLeftInTheTrash() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("b.txt", "old")
        var operations = box.operations
        operations.moveWithoutReplacing = { _, _ in throw POSIXError(.EIO) }

        let result = operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil)

        #expect(result.copy == nil && result.failures.count == 1 && result.replaced?.from == box.url("b.txt"))
        #expect(box.trashed == ["b.txt"] && box.names() == ["a.txt"] && box.text("a.txt") == "new")
        let record = UndoRecord.capture(JournalEntry(id: 1, op: .trash, items: [try #require(result.replaced)]))
        #expect(UndoEngine.apply(record, .undo, env: box.undo).failures.isEmpty && box.text("b.txt") == "old")
    }

    @Test("a name with a colon (a “/” typed in the save panel) is a right name")
    func colonName() throws {
        let box = try Sandbox()
        let source = try box.file("12:30.txt", "alpha")
        let result = box.operations.saveAs(source, to: box.url("1:2 report.txt"), replacing: false, tags: nil)
        #expect(result.failures.isEmpty, "\(result.failures)")
        #expect(box.text("1:2 report.txt") == "alpha" && box.text("12:30.txt") == "alpha")
    }

    // MARK: what is refused

    @Test("a link is never saved over a link it goes through, or over a folder on the way to its target")
    func linkRefusals() throws {
        let box = try Sandbox()
        try box.file("Dir/file.txt", "data")
        try box.folder("Links")
        try FileManager.default.createSymbolicLink(atPath: box.url("Links/b").path, withDestinationPath: "../Dir/file.txt")
        try FileManager.default.createSymbolicLink(atPath: box.url("a").path, withDestinationPath: "Links/b")

        #expect(SaveAsRules.refusal(source: box.url("a"), destination: box.url("Links/b")) == .itself)
        #expect(SaveAsRules.refusal(source: box.url("a"), destination: box.url("Dir/file.txt")) == .itself)
        #expect(SaveAsRules.refusal(source: box.url("a"), destination: box.url("Dir")) == .holdsOriginal)
        #expect(SaveAsRules.refusal(source: box.url("a"), destination: box.url("Links")) == .holdsOriginal)
        #expect(SaveAsRules.refusal(source: box.url("a"), destination: box.url("c")) == nil)

        let result = box.operations.saveAs(box.url("a"), to: box.url("Links/b"), replacing: true, tags: nil)
        #expect(result.copy == nil && box.trashed.isEmpty && box.text("a") == "data")
    }

    @Test("never onto itself (also under another spelling), a folder into itself, or over the folder that holds the original")
    func refusals() throws {
        let box = try Sandbox()
        let source = try box.file("Dir/Sub/a.txt", "alpha")

        #expect(SaveAsRules.refusal(source: source, destination: source) == .itself)
        #expect(SaveAsRules.refusal(source: source, destination: box.url("Dir/Sub/A.TXT")) == .itself)
        #expect(SaveAsRules.refusal(source: box.url("Dir"), destination: box.url("Dir/Sub/Dir")) == .folderIntoItself)
        #expect(SaveAsRules.refusal(source: box.url("Dir"), destination: box.url("Dir/new")) == .folderIntoItself)
        #expect(SaveAsRules.refusal(source: source, destination: box.url("Dir/Sub")) == .holdsOriginal)
        #expect(SaveAsRules.refusal(source: source, destination: box.url("Dir")) == .holdsOriginal)
        try FileManager.default.createSymbolicLink(at: box.url("link"), withDestinationURL: source)
        #expect(SaveAsRules.refusal(source: box.url("link"), destination: source) == .itself)
        #expect(SaveAsRules.refusal(source: source, destination: box.url("Dir/Sub/b.txt")) == nil)
        #expect(SaveAsRules.refusal(source: source, destination: box.url("a.txt")) == nil)

        for destination in [source, box.url("Dir/Sub"), box.url("Dir")] {
            let result = box.operations.saveAs(source, to: destination, replacing: true, tags: nil)
            #expect(result.copy == nil && result.failures.count == 1, "\(destination.path)")
        }
        let inside = box.operations.saveAs(box.url("Dir"), to: box.url("Dir/Sub/Dir"), replacing: true, tags: nil)
        #expect(inside.copy == nil && inside.failures.count == 1)
        #expect(box.text("Dir/Sub/a.txt") == "alpha" && box.trashed.isEmpty)
    }

    @Test("the save panel's own spelling of a folder is turned back into the app's")
    func respelled() throws {
        let box = try Sandbox()
        let short = URL(fileURLWithPath: box.root.path.replacingOccurrences(of: "/private/tmp", with: "/tmp") + "/b.txt")
        #expect(SaveAsRules.respelled(short, like: [box.root]).path == box.url("b.txt").path)
        #expect(SaveAsRules.respelled(short, like: []).path == short.path)
    }

    // MARK: undo

    @Test("⌘Z removes the copy; ⇧⌘Z brings it back")
    func undoCopy() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "alpha")
        let record = box.record(box.operations.saveAs(source, to: box.url("b.txt"), replacing: false, tags: nil))

        let undone = UndoEngine.apply(record, .undo, env: box.undo)
        #expect(undone.failures.isEmpty && !box.exists("b.txt") && box.text("a.txt") == "alpha")
        let redone = UndoEngine.apply(undone.record, .redo, env: box.undo)
        #expect(redone.failures.isEmpty && box.text("b.txt") == "alpha")
    }

    @Test("⌘Z after a replace removes the copy AND puts the replaced item back; ⇧⌘Z replaces again")
    func undoReplace() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("b.txt", "old")
        let record = box.record(box.operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil))
        #expect(record.items.map(\.replaced) == [true, false])

        let undone = UndoEngine.apply(record, .undo, env: box.undo)
        #expect(undone.failures.isEmpty, "\(undone.failures)")
        #expect(box.text("b.txt") == "old" && box.text("a.txt") == "new")
        #expect(undone.record.items.map(\.replaced) == [true, false])

        let redone = UndoEngine.apply(undone.record, .redo, env: box.undo)
        #expect(redone.failures.isEmpty, "\(redone.failures)")
        #expect(box.text("b.txt") == "new")

        let again = UndoEngine.apply(redone.record, .undo, env: box.undo)
        #expect(again.failures.isEmpty && box.text("b.txt") == "old")
    }

    @Test("a copy the user has since changed is left alone, and the replaced item stays in the Trash")
    func undoChangedCopy() throws {
        let box = try Sandbox()
        let source = try box.file("a.txt", "new")
        try box.file("b.txt", "old")
        let record = box.record(box.operations.saveAs(source, to: box.url("b.txt"), replacing: true, tags: nil))
        try "edited since".write(to: box.url("b.txt"), atomically: false, encoding: .utf8)

        let undone = UndoEngine.apply(record, .undo, env: box.undo)

        #expect(undone.failures.count == 1 && !undone.changedAnything)
        #expect(box.text("b.txt") == "edited since" && box.trashed == ["b.txt"])
    }

    @Test("Edit ▸ Undo reads “Undo Save As”")
    func wording() {
        let items = [JournalItem(from: URL(fileURLWithPath: "/a"), to: URL(fileURLWithPath: "/b"))]
        #expect(UndoWording.actionName(op: .saveAs, items: items) == "Save As")
    }
}
