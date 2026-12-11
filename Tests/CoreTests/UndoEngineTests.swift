import Foundation
import Testing

@testable import SuperExplorerCore

/// Undo and redo of journal entries on real files (Hap's `file-journal.test.ts`, ported): nothing is overwritten, only the same
/// item is touched, nothing the user changed since goes to the Trash, a put-back finds the item by its exact Trash path, by inode,
/// or through Finder, and an entry that can never apply again is stale. The "Trash" is always a scratch folder.
@Suite("Undo and redo — real files")
struct UndoEngineTests {
    /// A world: a sandbox, a fake Trash inside it, and operations that trash into that fake Trash.
    struct World {
        let box: Sandbox
        let trash: URL
        let ops: FileOperations
        var env: UndoEnvironment

        init(finder: (@Sendable (URL, URL) throws -> URL?)? = nil) throws {
            box = try Sandbox()
            trash = try box.folder("Trash")
            ops = FileOperations(trasher: .folder(trash))
            let folder = trash
            env = UndoEnvironment(trasher: .folder(trash), trashFolders: { _ in [folder] }, finderMove: finder)
        }

        /// What the app does after an operation: the journal entry, then the record an undo works from.
        func record(_ op: JournalOp, _ items: [JournalItem]) -> UndoRecord {
            UndoRecord.capture(JournalEntry(id: 1, op: op, items: items))
        }
        func undo(_ record: UndoRecord) -> UndoOutcome { UndoEngine.apply(record, .undo, env: env) }
        func redo(_ record: UndoRecord) -> UndoOutcome { UndoEngine.apply(record, .redo, env: env) }
    }

    // MARK: rename

    @Test func undoAndRedoOfARename() throws {
        let w = try World()
        let old = try w.box.file("old.txt", "one")
        let renamed = try w.ops.rename(old, to: "new.txt").get()
        let record = w.record(.rename, [JournalItem(from: old, to: renamed)])

        let undone = w.undo(record)
        #expect(undone.failures.isEmpty && undone.done == [JournalItem(from: old, to: renamed)])
        #expect(try w.box.names() == ["Trash", "old.txt"])
        #expect(try w.box.text("old.txt") == "one")
        #expect(undone.events.map(\.op) == [.rename])
        #expect(undone.events[0].items == [JournalItem(from: renamed, to: old)], "the replay says what happened: new → old")
        #expect(undone.record.undone)

        let redone = w.redo(undone.record)
        #expect(redone.failures.isEmpty)
        #expect(try w.box.names() == ["Trash", "new.txt"])
        #expect(!redone.record.undone)
    }

    @Test func undoOfARenameRefusesAtATakenNameAndStaysRetryable() throws {
        let w = try World()
        let old = try w.box.file("old.txt", "one")
        let renamed = try w.ops.rename(old, to: "again.txt").get()
        let record = w.record(.rename, [JournalItem(from: old, to: renamed)])
        try w.box.file("old.txt", "somebody else made this")

        let refused = w.undo(record)
        #expect(refused.done.isEmpty && refused.failures == [UndoFailure(.nameTaken(old))])
        #expect(!refused.isStale, "a taken name may be cleared: the entry is kept")
        #expect(refused.record == record, "nothing changed, the record is untouched")
        #expect(try w.box.text("old.txt") == "somebody else made this")
        #expect(try w.box.text("again.txt") == "one", "nothing lost, nothing overwritten")

        try FileManager.default.removeItem(at: old)
        let retried = w.undo(refused.record)
        #expect(retried.failures.isEmpty)
        #expect(try w.box.text("old.txt") == "one")
    }

    @Test func aChangeOfCaseOnlyIsARename() throws {
        let w = try World()
        let lower = try w.box.file("a.txt", "x")
        let upper = try w.ops.rename(lower, to: "A.txt").get()
        let record = w.record(.rename, [JournalItem(from: lower, to: upper)])
        let undone = w.undo(record)
        #expect(undone.failures.isEmpty, "\(undone.failures)")
        #expect(try w.box.names().contains("a.txt"))
    }

    @Test func anItemThatWasReplacedSinceIsLeftAloneAndTheEntryIsStale() throws {
        let w = try World()
        let old = try w.box.file("old.txt", "one")
        let renamed = try w.ops.rename(old, to: "new.txt").get()
        let record = w.record(.rename, [JournalItem(from: old, to: renamed)])
        // somebody deletes it and makes another file with the same name: same path, another inode
        try FileManager.default.removeItem(at: renamed)
        try w.box.file("new.txt", "a different file")

        let outcome = w.undo(record)
        #expect(outcome.done.isEmpty)
        #expect(outcome.failures == [UndoFailure(.replaced(renamed))])
        #expect(outcome.isStale)
        #expect(try w.box.text("new.txt") == "a different file")
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test func aGoneItemIsStale() throws {
        let w = try World()
        let old = try w.box.file("old.txt")
        let renamed = try w.ops.rename(old, to: "new.txt").get()
        let record = w.record(.rename, [JournalItem(from: old, to: renamed)])
        try FileManager.default.removeItem(at: renamed)
        let outcome = w.undo(record)
        #expect(outcome.failures == [UndoFailure(.notThere(renamed))] && outcome.isStale)
    }

    // MARK: move

    @Test func undoAndRedoOfAMove() throws {
        let w = try World()
        let file = try w.box.file("A/m.txt", "move me")
        try w.box.folder("B")
        let result = w.ops.paste([file], into: w.box.url("B"), mode: .move)
        let record = w.record(.move, result.moved)
        #expect(try w.box.names("B") == ["m.txt"])

        let undone = w.undo(record)
        #expect(undone.failures.isEmpty)
        #expect(try w.box.names("A") == ["m.txt"] && w.box.names("B").isEmpty)
        #expect(undone.events[0].op == .move && undone.events[0].items == [JournalItem(from: w.box.url("B/m.txt"), to: file)])

        let redone = w.redo(undone.record)
        #expect(redone.failures.isEmpty)
        #expect(try w.box.names("B") == ["m.txt"] && w.box.names("A").isEmpty)
    }

    @Test func undoOfAMoveIntoAMissingFolderIsRefusedNotStale() throws {
        let w = try World()
        let file = try w.box.file("A/m.txt")
        try w.box.folder("B")
        let record = w.record(.move, w.ops.paste([file], into: w.box.url("B"), mode: .move).moved)
        try FileManager.default.removeItem(at: w.box.url("A"))
        let outcome = w.undo(record)
        #expect(outcome.failures == [UndoFailure(.folderGone(w.box.url("A")))] && !outcome.isStale)
        #expect(try w.box.names("B") == ["m.txt"], "the file stays where it is")
    }

    @Test func undoOfAMoveAcrossDisksCopiesVerifiesAndRemovesTheOriginal() throws {
        var w = try World()
        let file = try w.box.file("A/big.txt", "payload")
        try w.box.folder("B")
        let moved = w.box.url("B/big.txt")
        try FileManager.default.moveItem(at: file, to: moved)
        let record = w.record(.move, [JournalItem(from: file, to: moved)])
        // the first rename says "another disk" (EXDEV), as moving back across volumes would
        let crossing = moved.path
        w.env.moveWithoutReplacing = { source, destination in
            if source.path == crossing { throw POSIXError(.EXDEV) }
            try FileSystem.moveWithoutReplacing(source, to: destination)
        }
        // the hidden working folder of the copy is written down while it exists, so a crash mid-copy is cleaned up at the next launch
        let ledgerFile = w.box.url("staging.json")
        w.env.ledger = StagingLedger(file: ledgerFile)
        let destinationFolder = w.box.url("A").path
        w.env.copy = { source, destination in
            let written = (try? String(contentsOf: ledgerFile, encoding: .utf8)) ?? ""
            #expect(written.contains(destinationFolder), "the ledger names the folder before the first byte is copied: \(written)")
            try CopyEngine.copy(from: source, to: destination)
        }
        let outcome = w.undo(record)
        #expect(outcome.failures.isEmpty, "\(outcome.failures)")
        #expect(try w.box.text("A/big.txt") == "payload")
        #expect(!FileManager.default.fileExists(atPath: moved.path), "the original is removed after a verified copy")
        #expect(try w.box.names("A") == ["big.txt"], "no hidden working folder is left behind")
        #expect(!FileManager.default.fileExists(atPath: ledgerFile.path), "and the ledger is empty again")
    }

    @Test func aCopyBackAcrossDisksThatCannotBeTrustedKeepsTheOriginal() throws {
        var w = try World()
        let file = try w.box.file("A/big.txt", "payload")
        try w.box.folder("B")
        let moved = w.box.url("B/big.txt")
        try FileManager.default.moveItem(at: file, to: moved)
        let record = w.record(.move, [JournalItem(from: file, to: moved)])
        let crossing = moved.path
        w.env.moveWithoutReplacing = { source, destination in
            if source.path == crossing { throw POSIXError(.EXDEV) }
            try FileSystem.moveWithoutReplacing(source, to: destination)
        }
        // a copy that comes out short (the disk filled up, the item changed under it)
        w.env.copy = { _, destination in try Data("pay".utf8).write(to: destination) }
        let short = w.undo(record)
        #expect(short.done.isEmpty && short.failures.count == 1 && !short.isStale, "\(short.failures)")
        #expect(try w.box.text("B/big.txt") == "payload", "the original is still where it was")
        #expect(try w.box.names("A").isEmpty, "the short copy was taken away again, and so was the working folder")
        // a copy that fails outright
        w.env.copy = { _, _ in throw POSIXError(.ENOSPC) }
        let failed = w.undo(record)
        #expect(failed.done.isEmpty && !failed.isStale)
        #expect(try w.box.text("B/big.txt") == "payload" && w.box.names("A").isEmpty)
    }

    // MARK: what an operation created

    @Test func undoOfADuplicateSendsTheCopyToTheTrashAndRedoBringsItBack() throws {
        let w = try World()
        let original = try w.box.file("dup.txt", "two")
        let result = w.ops.duplicate([original])
        let record = w.record(.duplicate, result.items)
        let copy = w.box.url("dup copy.txt")
        #expect(FileManager.default.fileExists(atPath: copy.path))

        let undone = w.undo(record)
        #expect(undone.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try w.box.names("Trash") == ["dup copy.txt"], "nothing is deleted: it is in the Trash")
        #expect(try w.box.text("dup.txt") == "two", "the original is untouched")
        #expect(undone.events[0].op == .trash)
        #expect(undone.events[0].items == [JournalItem(from: copy, to: w.box.url("Trash/dup copy.txt"))])
        #expect(undone.record.items[0].trashedURL == w.box.url("Trash/dup copy.txt"), "where it went is remembered")

        let redone = w.redo(undone.record)
        #expect(redone.failures.isEmpty)
        #expect(try w.box.text("dup copy.txt") == "two")
        #expect(try w.box.names("Trash").isEmpty, "taken out of the Trash again")
        #expect(redone.events[0].op == .move)

        // and undo again — the stamp was taken anew when it was put back
        let again = w.undo(redone.record)
        #expect(again.failures.isEmpty, "\(again.failures)")
        #expect(try w.box.names("Trash") == ["dup copy.txt"])
    }

    @Test func aDuplicatedFolderTheUserWorkedInIsLeftAlone() throws {
        let w = try World()
        let work = try w.box.folder("Work")
        try w.box.file("Work/a.txt", "A")
        _ = work
        let record = w.record(.duplicate, w.ops.duplicate([w.box.url("Work")]).items)
        try w.box.file("Work copy/my work.txt", "hours of work")

        let outcome = w.undo(record)
        #expect(outcome.done.isEmpty)
        #expect(outcome.failures == [UndoFailure(.changed(w.box.url("Work copy")))])
        #expect(outcome.isStale, "it can never be undone: it is forgotten, and ⌘Z moves on to the operation before")
        #expect(try w.box.names("Work copy") == ["a.txt", "my work.txt"])
        #expect(try w.box.names("Trash").isEmpty)
    }

    @Test func aFileEditedSinceIsNotTrashedEither() throws {
        let w = try World()
        let original = try w.box.file("a.txt", "one")
        let record = w.record(.duplicate, w.ops.duplicate([original]).items)
        try Data("edited".utf8).write(to: w.box.url("a copy.txt"))
        // make the edit visible to the stamp even on a coarse clock
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: w.box.url("a copy.txt").path)
        let outcome = w.undo(record)
        #expect(outcome.failures == [UndoFailure(.changed(w.box.url("a copy.txt")))])
    }

    @Test func aCreatedItemReplacedSinceIsNotTrashed() throws {
        let w = try World()
        let result = try w.ops.newFolder(in: w.box.root).get()
        let record = w.record(.newFolder, [JournalItem(from: nil, to: result)])
        try FileManager.default.removeItem(at: result)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: false)
        let outcome = w.undo(record)
        #expect(outcome.failures == [UndoFailure(.replaced(result))] && outcome.isStale)
        #expect(FileManager.default.fileExists(atPath: result.path))
    }

    @Test func undoAndRedoOfNewFolderAndNewFile() throws {
        let w = try World()
        let folder = try w.ops.newFolder(in: w.box.root).get()
        let file = try w.ops.newFile(.text, in: w.box.root).get()
        let folderRecord = w.record(.newFolder, [JournalItem(from: nil, to: folder)])
        let fileRecord = w.record(.newFile, [JournalItem(from: nil, to: file)])
        #expect(w.undo(folderRecord).failures.isEmpty && w.undo(fileRecord).failures.isEmpty)
        #expect(try w.box.names() == ["Trash"])
        #expect(try w.box.names("Trash") == ["untitled folder", "untitled.txt"])
    }

    @Test func undoOfACopyTrashesTheCopyButNeverTheSource() throws {
        let w = try World()
        let source = try w.box.file("A/report.pdf", "original")
        try w.box.folder("B")
        let result = w.ops.paste([source], into: w.box.url("B"), mode: .copy)
        let record = w.record(.copy, result.copied)
        let undone = w.undo(record)
        #expect(undone.failures.isEmpty)
        #expect(try w.box.names("B").isEmpty && w.box.names("A") == ["report.pdf"])
    }

    // MARK: the Trash

    @Test func undoOfATrashPutsTheItemBackFromItsExactPathAndRedoTrashesItAgain() throws {
        let w = try World()
        let file = try w.box.file("gone.txt", "three")
        let node = FileNode.of(file)
        let result = w.ops.trash([file])
        let record = w.record(.trash, result.items)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let undone = w.undo(record)
        #expect(undone.failures.isEmpty)
        #expect(try w.box.text("gone.txt") == "three")
        #expect(FileNode.of(file) == node, "the same file, not a copy")
        #expect(try w.box.names("Trash").isEmpty)
        #expect(undone.events[0].op == .move)
        #expect(undone.events[0].items == [JournalItem(from: w.box.url("Trash/gone.txt"), to: file)])

        let redone = w.redo(undone.record)
        #expect(redone.failures.isEmpty, "\(redone.failures)")
        #expect(try w.box.names("Trash") == ["gone.txt"])
        #expect(redone.events[0] .op == .trash)
        let again = w.undo(redone.record)
        #expect(again.failures.isEmpty)
        #expect(try w.box.text("gone.txt") == "three")
    }

    @Test func aTrashedItemWithANumberedNameInTheTrashComesBackUnderItsOwnName() throws {
        let w = try World()
        try w.box.file("Trash/gone.txt", "an older one already in the Trash")
        let file = try w.box.file("gone.txt", "mine")
        let result = w.ops.trash([file])
        #expect(result.items[0].to == w.box.url("Trash/gone 2.txt"))
        let undone = w.undo(w.record(.trash, result.items))
        #expect(undone.failures.isEmpty)
        #expect(try w.box.text("gone.txt") == "mine")
        #expect(try w.box.names("Trash") == ["gone.txt"], "the older one is untouched")
    }

    @Test func undoOfATrashRefusesWhenTheOldPlaceIsTaken() throws {
        let w = try World()
        let file = try w.box.file("gone.txt", "three")
        let record = w.record(.trash, w.ops.trash([file]).items)
        try w.box.file("gone.txt", "a new file with that name")
        let refused = w.undo(record)
        #expect(refused.failures == [UndoFailure(.nameTaken(file))] && !refused.isStale)
        #expect(try w.box.text("gone.txt") == "a new file with that name")
        #expect(try w.box.names("Trash") == ["gone.txt"], "still in the Trash")
        try FileManager.default.removeItem(at: file)
        #expect(w.undo(refused.record).failures.isEmpty)
        #expect(try w.box.text("gone.txt") == "three")
    }

    @Test func undoOfATrashWhoseFolderIsGoneLeavesTheItemInTheTrashAndStaysRetryable() throws {
        let asked = Mutex2<[String]>([])
        let w = try World(finder: { source, _ in
            asked.append(source.lastPathComponent)
            return nil
        })
        try w.box.folder("Project")
        let file = try w.box.file("Project/plan.txt", "plan")
        let record = w.record(.trash, w.ops.trash([file]).items)
        try FileManager.default.removeItem(at: w.box.url("Project"))

        let refused = w.undo(record)
        #expect(refused.failures == [UndoFailure(.folderGone(w.box.url("Project")))] && !refused.isStale, "\(refused.failures)")
        #expect(refused.failures.first?.sentence == "The folder “Project” is not there any more.")
        #expect(try w.box.names("Trash") == ["plan.txt"], "the item stays in the Trash: nothing is made up, nothing is lost")
        #expect(!FileManager.default.fileExists(atPath: w.box.url("Project").path), "no folder is created in its place")

        // the Trash closed to the app (macOS privacy): still no Finder for a folder that is not there
        chmod(w.trash.path, 0)
        let closed = w.undo(record)
        chmod(w.trash.path, 0o755)
        #expect(closed.failures == [UndoFailure(.folderGone(w.box.url("Project")))] && !closed.isStale, "\(closed.failures)")
        #expect(asked.value.isEmpty, "Finder is never asked to put an item into a folder that is gone")

        // the user makes the folder again: the same entry now works
        try w.box.folder("Project")
        #expect(w.undo(refused.record).failures.isEmpty)
        #expect(try w.box.text("Project/plan.txt") == "plan")
    }

    @Test func withoutARecordedPlaceThePutBackSearchesTheTrashByInode() throws {
        let w = try World()
        let file = try w.box.file("gone.txt", "three")
        // a Trash that does not say where it put the item
        let folderTrash = Trasher.folder(w.trash)
        let silent = FileOperations(trasher: Trasher { url in
            _ = try folderTrash.trash(url)
            return nil
        })
        let node = FileNode.of(file)
        let result = silent.trash([file])
        #expect(result.items[0].to == nil)
        // the record needs the item's identity: capture it the way the app does when it is told where it went
        var record = w.record(.trash, [JournalItem(from: file, to: w.box.url("Trash/gone.txt"))])
        record.items[0].trashedURL = nil
        #expect(record.items[0].node == node)
        let undone = w.undo(record)
        #expect(undone.failures.isEmpty, "\(undone.failures)")
        #expect(try w.box.text("gone.txt") == "three")
    }

    @Test func aStrangerWithTheSameNameInTheTrashIsNeverPutBack() throws {
        let w = try World()
        let file = try w.box.file("gone.txt", "three")
        let record = w.record(.trash, w.ops.trash([file]).items)
        // the item left the Trash, and another file has its name there
        try FileManager.default.removeItem(at: w.box.url("Trash/gone.txt"))
        try w.box.file("Trash/gone.txt", "somebody else's file")
        let outcome = w.undo(record)
        #expect(outcome.failures == [UndoFailure(.notInTrash(file))] && outcome.isStale)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try w.box.text("Trash/gone.txt") == "somebody else's file")
    }

    @Test func aTrashMacOSKeepsFromUsAsksFinderAndChecksWhatArrives() throws {
        let box = try Sandbox()
        let trash = try box.folder("Trash")
        let ops = FileOperations(trasher: .folder(trash))
        let file = try box.file("gone.txt", "three")
        let record = UndoRecord.capture(JournalEntry(id: 1, op: .trash, items: ops.trash([file]).items))
        // macOS privacy: the Trash cannot be listed or looked into
        chmod(trash.path, 0)
        defer { chmod(trash.path, 0o755) }
        let asked = Mutex2<[String]>([])
        var env = UndoEnvironment(trasher: .folder(trash), trashFolders: { _ in [trash] }, finderMove: { source, folder in
            asked.append("\(source.lastPathComponent) → \(folder.lastPathComponent)")
            chmod(trash.path, 0o755)  // Finder may read and write the Trash whatever our own rights are
            let landed = folder.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: landed)
            chmod(trash.path, 0)
            return landed
        })
        let outcome = UndoEngine.apply(record, .undo, env: env)
        #expect(outcome.failures.isEmpty, "\(outcome.failures)")
        #expect(asked.value == ["gone.txt → \(box.root.lastPathComponent)"])
        #expect(try box.text("gone.txt") == "three")

        // without Finder (or when the user says no): the Trash is closed, and the entry is kept
        env.finderMove = nil
        chmod(trash.path, 0o755)
        let record2 = UndoRecord.capture(JournalEntry(id: 2, op: .trash, items: ops.trash([box.url("gone.txt")]).items))
        chmod(trash.path, 0)
        let closed = UndoEngine.apply(record2, .undo, env: env)
        #expect(closed.failures == [UndoFailure(.trashClosed)] && closed.trashClosed && !closed.isStale)
        env.finderMove = { _, _ in throw FinderMoveError.denied }
        let denied = UndoEngine.apply(record2, .undo, env: env)
        #expect(denied.failures == [UndoFailure(.finderDenied)] && denied.trashClosed)
    }

    @Test func finderBringingAnotherItemGoesStraightBackToTheTrash() throws {
        let box = try Sandbox()
        let trash = try box.folder("Trash")
        let ops = FileOperations(trasher: .folder(trash))
        let file = try box.file("gone.txt", "three")
        let record = UndoRecord.capture(JournalEntry(id: 1, op: .trash, items: ops.trash([file]).items))
        chmod(trash.path, 0)
        defer { chmod(trash.path, 0o755) }
        let env = UndoEnvironment(trasher: .folder(trash), trashFolders: { _ in [trash] }, finderMove: { source, folder in
            // Finder, finding the name in the Trash, moves a DIFFERENT item that has it
            chmod(trash.path, 0o755)
            try FileManager.default.removeItem(at: source)
            try Data("a stranger".utf8).write(to: source)
            let landed = folder.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: landed)
            return landed  // (the Trash stays open for the system's own trashing that follows)
        })
        let outcome = UndoEngine.apply(record, .undo, env: env)
        #expect(outcome.failures == [UndoFailure(.notInTrash(file))] && outcome.isStale)
        #expect(!FileManager.default.fileExists(atPath: file.path), "the stranger went back to the Trash")
        #expect(try box.text("Trash/gone.txt") == "a stranger")
    }

    // MARK: partial, stale, the rest

    @Test func everyItemIsAttemptedAndTheRecordKeepsWhatWasDone() throws {
        let w = try World()
        let a = try w.box.file("a.txt"), b = try w.box.file("b.txt"), c = try w.box.file("c.txt")
        let items = try [a, b, c].map { JournalItem(from: $0, to: try w.ops.rename($0, to: "x-" + $0.lastPathComponent).get()) }
        let record = w.record(.rename, items)
        try FileManager.default.removeItem(at: items[1].to!)  // b's new name is gone
        let outcome = w.undo(record)
        #expect(outcome.done == [items[0], items[2]])
        #expect(outcome.failures == [UndoFailure(.notThere(items[1].to!))])
        #expect(!outcome.isStale, "something was done")
        #expect(outcome.record.items.count == 2, "a redo repeats only what was undone")
        #expect(try w.box.names() == ["Trash", "a.txt", "c.txt"])
    }

    @Test func anEntryUndoneAlreadyCannotBeUndoneTwice() throws {
        let w = try World()
        let old = try w.box.file("old.txt")
        let renamed = try w.ops.rename(old, to: "new.txt").get()
        let undone = w.undo(w.record(.rename, [JournalItem(from: old, to: renamed)]))
        let twice = w.undo(undone.record)
        #expect(twice.done.isEmpty && twice.failures.count == 1)
        let redo = w.redo(w.record(.rename, [JournalItem(from: old, to: renamed)]))  // a fresh record has nothing to redo
        #expect(redo.done.isEmpty)
    }

    @Test func aRecordIsCapturedWithIdentitiesAndStamps() throws {
        let w = try World()
        let file = try w.box.file("a.txt", "x")
        let copy = w.ops.duplicate([file]).items
        let record = w.record(.duplicate, copy)
        #expect(record.items[0].node == FileNode.of(w.box.url("a copy.txt")))
        #expect(record.items[0].stamp == FileStamp.of(w.box.url("a copy.txt")) && record.items[0].stamp != nil)
        let renamed = w.record(.rename, [JournalItem(from: file, to: file)])
        #expect(renamed.items[0].stamp == nil, "only what an operation creates is stamped")
    }

    // MARK: the stamp

    @Test func aStampSeesAddedRemovedRenamedAndEditedFiles() throws {
        let box = try Sandbox()
        try box.file("F/a.txt", "A")
        try box.file("F/sub/b.txt", "B")
        let folder = box.url("F")
        let base = FileStamp.of(folder)
        #expect(base == FileStamp.of(folder), "stable")
        try box.file("F/.DS_Store", "finder looked at it")
        #expect(FileStamp.of(folder) == base, ".DS_Store is ignored")
        try box.file("F/sub/c.txt")
        #expect(FileStamp.of(folder) != base, "added deep inside")
        try FileManager.default.removeItem(at: box.url("F/sub/c.txt"))
        #expect(FileStamp.of(folder) == base)
        try FileManager.default.moveItem(at: box.url("F/a.txt"), to: box.url("F/z.txt"))
        #expect(FileStamp.of(folder) != base, "renamed")
        #expect(FileStamp.of(box.url("nothing")) == nil)
    }
}

/// A tiny lock-protected box so a `@Sendable` closure can report what it was asked.
final class Mutex2<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func append<E>(_ element: E) where Value == [E] { lock.withLock { stored.append(element) } }
}
