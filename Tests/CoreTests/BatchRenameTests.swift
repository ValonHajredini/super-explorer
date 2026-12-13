import Foundation
import Testing

@testable import SuperExplorerCore

/// "Rename N Items": the rules of the three modes and their conflicts (Hap's `renameMany.test.ts`), and the batch on real files —
/// all or nothing, shifted series and swaps, nothing overwritten, one undo.
@Suite("Batch rename")
struct BatchRenameTests {
    static let utc = TimeZone(identifier: "UTC")!

    static func source(_ name: String, folder: Bool = false, in directory: String = "/x", modified: Date = Date(timeIntervalSince1970: 0)) -> BatchRename.Source {
        BatchRename.Source(url: URL(fileURLWithPath: "\(directory)/\(name)"), isFolder: folder, modified: modified)
    }

    static func settings(_ mode: BatchRename.Mode, _ change: (inout BatchRename.Settings) -> Void = { _ in }) -> BatchRename.Settings {
        var s = BatchRename.Settings()
        s.mode = mode
        change(&s)
        return s
    }

    // MARK: the modes

    @Test func replaceTextKeepsTheExtensionAndIsCaseSensitive() {
        let sources = [Self.source("IMG_img.img"), Self.source("site.tar.gz"), Self.source(".gitignore"), Self.source("a.b.txt")]
        let s = Self.settings(.replace) { $0.find = "img"; $0.replaceWith = "pic" }
        #expect(BatchRename.newNames(sources, s) == ["IMG_pic.img", "site.tar.gz", ".gitignore", "a.b.txt"])
        #expect(BatchRename.newNames(sources, Self.settings(.replace) { $0.find = "tar"; $0.replaceWith = "x" })[1] == "site.tar.gz")
        #expect(BatchRename.newNames(sources, Self.settings(.replace)) == sources.map(\.name), "nothing to find: nothing changes")
    }

    @Test func replaceTextMatchesTypedLettersInDecomposedDiskNames() {
        // the disk answers "u" + combining diaeresis; a text field gives the single letter
        let sources = [Self.source("Mu\u{308}ller.txt")]
        #expect(BatchRename.newNames(sources, Self.settings(.replace) { $0.find = "\u{FC}"; $0.replaceWith = "ue" }) == ["Mueller.txt"])
        let plain = BatchRename.preview(sources, Self.settings(.replace) { $0.find = "u"; $0.replaceWith = "x" }, existing: [:])
        #expect(BatchRename.summary(plain).changes == 0, "a plain u is not the ü")
    }

    @Test func addTextGoesBeforeOrAfterTheBaseName() {
        let sources = [Self.source("a.txt"), Self.source("Photos 2026.07", folder: true)]
        #expect(BatchRename.newNames(sources, Self.settings(.add) { $0.addText = "_old" }) == ["a_old.txt", "Photos 2026.07_old"])
        #expect(
            BatchRename.newNames(sources, Self.settings(.add) { $0.addText = "old "; $0.addPosition = .before })
                == ["old a.txt", "old Photos 2026.07"])
    }

    @Test func formatNumbersInOrder() {
        let sources = (1...3).map { Self.source("IMG_\($0).jpg") }
        let index = Self.settings(.format) { $0.customName = "Photo" }
        #expect(BatchRename.newNames(sources, index) == ["Photo 1.jpg", "Photo 2.jpg", "Photo 3.jpg"])
        var from9 = index
        from9.start = "99"
        from9.format = .counter
        #expect(BatchRename.newNames(sources, from9) == ["Photo 099.jpg", "Photo 100.jpg", "Photo 101.jpg"])
        var counter = index
        counter.format = .counter
        counter.formatPosition = .before
        #expect(BatchRename.newNames(sources, counter) == ["01 Photo.jpg", "02 Photo.jpg", "03 Photo.jpg"])
        var blank = index
        blank.customName = ""
        blank.start = "nonsense"
        #expect(BatchRename.newNames(sources, blank) == ["1.jpg", "2.jpg", "3.jpg"], "no name: the number alone; nonsense is 1")
        var date = index
        date.format = .date
        #expect(
            BatchRename.newNames([Self.source("a.jpg", modified: Date(timeIntervalSince1970: 90_061))], date, timeZone: Self.utc)
                == ["Photo 1970-01-02 01.01.01.jpg"])
    }

    // MARK: conflicts

    static func problems(_ sources: [BatchRename.Source], _ s: BatchRename.Settings, existing: [String], hidden: Bool = false) -> [String?] {
        BatchRename.preview(sources, s, existing: [URL(fileURLWithPath: "/x"): existing], showsHidden: hidden).map { $0.problem?.kind }
    }

    @Test func aNameSomethingElseHasIsTakenButTheBatchsOwnNamesAreNot() {
        let sources = [Self.source("a-1.txt"), Self.source("b-1.txt")]
        let strip = Self.settings(.replace) { $0.find = "-1" }
        #expect(Self.problems(sources, strip, existing: ["a-1.txt", "b-1.txt", "A.TXT"]) == ["taken", nil], "another case is the same name")
        // Photo 1-2 → Photo 2-3: "Photo 2" is one of the batch and frees its name
        let shift = Self.settings(.format) { $0.customName = "Photo"; $0.start = "2" }
        #expect(Self.problems([Self.source("Photo 1"), Self.source("Photo 2")], shift, existing: ["Photo 1", "Photo 2"]) == [nil, nil])
    }

    @Test func twoItemsWithOneNameAreBothMarked() {
        let sources = [Self.source("a1.txt"), Self.source("a2.txt")]
        #expect(Self.problems(sources, Self.settings(.replace) { $0.find = "1"; $0.replaceWith = "2" }, existing: []) == ["duplicate", "duplicate"])
    }

    @Test func namesThatCannotBeUsed() {
        let one = [Self.source("ab.txt")]
        #expect(Self.problems(one, Self.settings(.replace) { $0.find = "a"; $0.replaceWith = "x/y" }, existing: []) == ["invalid"])
        #expect(Self.problems(one, Self.settings(.replace) { $0.find = "a"; $0.replaceWith = ":" }, existing: []) == ["invalid"])
        #expect(Self.problems(one, Self.settings(.replace) { $0.find = "ab" }, existing: []) == ["invalid"], "no name left before the extension")
        #expect(Self.problems(one, Self.settings(.add) { $0.addText = String(repeating: "n", count: 260) }, existing: []) == ["invalid"])
        let dot = Self.settings(.add) { $0.addText = "."; $0.addPosition = .before }
        #expect(Self.problems(one, dot, existing: []) == ["hidden"])
        #expect(Self.problems(one, dot, existing: [], hidden: true) == [nil])
    }

    @Test func summaryAllowsRenameOnlyWhenSomethingChangesAndNothingIsWrong() {
        let sources = [Self.source("a.txt"), Self.source("b.txt")]
        let nothing = BatchRename.summary(BatchRename.preview(sources, Self.settings(.replace), existing: [:]))
        #expect(!nothing.canRename && nothing.changes == 0)
        let one = BatchRename.preview(sources, Self.settings(.replace) { $0.find = "a"; $0.replaceWith = "c" }, existing: [:])
        #expect(BatchRename.summary(one).canRename && BatchRename.pairs(one).map(\.to.lastPathComponent) == ["c.txt"])
    }

    @Test func anItemInsideAnotherCannotBeRenamedWithIt() {
        let urls = ["/x/a", "/x/a/b.txt"].map { URL(fileURLWithPath: $0) }
        #expect(!BatchRename.canRenameTogether(urls))
        #expect(BatchRename.canRenameTogether(["/x/a", "/x/ab", "/y/a/b"].map { URL(fileURLWithPath: $0) }))
    }

    // MARK: on real files

    let ops = FileOperations(trasher: .folder(URL(fileURLWithPath: "/nonexistent")))

    static func pairs(_ box: Sandbox, _ names: [(String, String)]) -> [RenamePair] {
        names.map { RenamePair(from: box.url($0.0), to: box.url($0.1)) }
    }

    /// name → content of everything in the sandbox.
    static func contents(_ box: Sandbox) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try box.names().map { ($0, try box.text($0)) })
    }

    @Test func aShiftedSeriesKeepsEveryFile() throws {
        let box = try Sandbox()
        for n in 1...3 { try box.file("Photo \(n).jpg", "p\(n)") }
        let r = ops.renameMany(Self.pairs(box, [("Photo 1.jpg", "Photo 2.jpg"), ("Photo 2.jpg", "Photo 3.jpg"), ("Photo 3.jpg", "Photo 4.jpg")]))
        #expect(r.failures.isEmpty && r.items.count == 3)
        #expect(try Self.contents(box) == ["Photo 2.jpg": "p1", "Photo 3.jpg": "p2", "Photo 4.jpg": "p3"])
    }

    @Test func swappedNamesAndARingWork() throws {
        let box = try Sandbox()
        for name in ["a", "b", "c"] { try box.file("\(name).txt", name) }
        let r = ops.renameMany(Self.pairs(box, [("a.txt", "b.txt"), ("b.txt", "c.txt"), ("c.txt", "a.txt")]))
        #expect(r.failures.isEmpty, "\(r)")
        #expect(try Self.contents(box) == ["a.txt": "c", "b.txt": "a", "c.txt": "b"])
    }

    @Test func aTakenNameRollsTheWholeBatchBack() throws {
        let box = try Sandbox()
        for name in ["a", "b", "z"] { try box.file("\(name).txt", name) }
        let before = try Self.contents(box)
        let r = ops.renameMany(Self.pairs(box, [("a.txt", "a2.txt"), ("b.txt", "Z.txt")]))
        #expect(r.items.isEmpty && r.stranded.isEmpty)
        #expect(r.failures.map(\.reason) == [.nameTaken])
        #expect(try Self.contents(box) == before, "nothing overwritten, a is back")
    }

    @Test func aRingWithAnOutsiderInTheWayIsRolledBack() throws {
        let box = try Sandbox()
        for name in ["a", "b", "c", "taken"] { try box.file(name, name) }
        let before = try Self.contents(box)
        let r = ops.renameMany(Self.pairs(box, [("a", "b"), ("b", "a"), ("c", "taken")]))
        #expect(r.failures.map(\.reason) == [.nameTaken])
        #expect(try Self.contents(box) == before)
    }

    @Test func aFailureHalfWayTakesTheEarlierStepsBack() throws {
        let box = try Sandbox()
        for name in ["a", "b"] { try box.file(name, name) }
        var failing = ops
        failing.moveWithoutReplacing = { source, target in
            if target.lastPathComponent == "b2" { throw POSIXError(.EPERM) }
            try FileSystem.moveWithoutReplacing(source, to: target)
        }
        let r = failing.renameMany(Self.pairs(box, [("a", "a2"), ("b", "b2")]))
        #expect(r.items.isEmpty && r.stranded.isEmpty)
        #expect(r.failures.map(\.reason) == [.permissionDenied])
        #expect(try box.names() == ["a", "b"])
    }

    @Test func whatCannotBePutBackIsReported() throws {
        let box = try Sandbox()
        for name in ["a", "b"] { try box.file(name, name) }
        var failing = ops
        failing.moveWithoutReplacing = { source, target in
            // the second rename fails, and so does taking the first one back
            if target.lastPathComponent != "a2" { throw POSIXError(.EPERM) }
            try FileSystem.moveWithoutReplacing(source, to: target)
        }
        let r = failing.renameMany(Self.pairs(box, [("a", "a2"), ("b", "b2")]))
        #expect(r.stranded == [JournalItem(from: box.url("a").fileNormalized, to: box.url("a2").fileNormalized)])
        #expect(try box.names() == ["a2", "b"])
    }

    @Test func caseOnlyChangesAndWhatIsRefusedUpFront() throws {
        let box = try Sandbox()
        try box.file("a.txt", "A")
        try box.file("b.txt", "B")
        let r = ops.renameMany(Self.pairs(box, [("a.txt", "A.txt"), ("b.txt", "B.TXT")]))
        #expect(r.failures.isEmpty)
        #expect(try box.names() == ["A.txt", "B.TXT"])
        #expect(!ops.renameMany(Self.pairs(box, [("A.txt", "n"), ("B.TXT", "N")])).failures.isEmpty, "one name twice")
        #expect(try box.names() == ["A.txt", "B.TXT"])
    }

    @Test func aSetAsideNameFitsTheFileSystem() {
        let long = String(repeating: "é", count: 126) + ".txt"
        let aside = RenameRunner.asideName(long)
        #expect(aside.utf8.count <= FileNaming.maxNameBytes && aside.hasSuffix(".txt") && aside.contains("(renaming "))
    }

    // MARK: undo of a batch

    private func record(_ items: [JournalItem]) -> UndoRecord { UndoRecord.capture(JournalEntry(id: 1, op: .rename, items: items)) }
    private let env = UndoEnvironment(trasher: .folder(URL(fileURLWithPath: "/nonexistent")))

    @Test func oneUndoReversesAShiftedSeriesAndASwapAndRedoDoesThemAgain() throws {
        for names in [[("p1", "p2"), ("p2", "p3"), ("p3", "p4")], [("p1", "p2"), ("p2", "p1")]] {
            let box = try Sandbox()
            for (from, _) in names { try box.file(from, from) }
            let before = try Self.contents(box)
            let renamed = ops.renameMany(Self.pairs(box, names))
            #expect(renamed.failures.isEmpty)
            let after = try Self.contents(box)

            let undone = UndoEngine.apply(record(renamed.items), .undo, env: env)
            #expect(undone.failures.isEmpty && undone.done.count == names.count)
            #expect(try Self.contents(box) == before)
            #expect(undone.events.map(\.op) == [.rename] && undone.events[0].items.count == names.count, "one event: followers move together")

            let redone = UndoEngine.apply(undone.record, .redo, env: env)
            #expect(redone.failures.isEmpty)
            #expect(try Self.contents(box) == after)
        }
    }

    @Test func undoLeavesOutWhatIsGoneOrTakenAndDoesTheRest() throws {
        let box = try Sandbox()
        for name in ["a", "b", "c"] { try box.file(name, name) }
        let renamed = ops.renameMany(Self.pairs(box, [("a", "a2"), ("b", "b2"), ("c", "c2")]))
        let kept = record(renamed.items)
        try FileManager.default.removeItem(at: box.url("b2"))
        try box.file("a", "somebody else's")

        let undone = UndoEngine.apply(kept, .undo, env: env)
        #expect(undone.failures.count == 2 && !undone.isStale)
        #expect(try Self.contents(box) == ["a": "somebody else's", "a2": "a", "c": "c"])
        #expect(undone.record.items.count == 1)
    }

    @Test func anUndoThatCannotBeRolledBackStillSaysWhatMoved() throws {
        let box = try Sandbox()
        for name in ["a", "b"] { try box.file(name, name) }
        let renamed = ops.renameMany(Self.pairs(box, [("a", "a2"), ("b", "b2")]))
        let kept = record(renamed.items)
        var failing = env
        failing.moveWithoutReplacing = { source, target in
            // taking "a2" back works; "b2" fails, and so does undoing the first step
            if target.lastPathComponent != "a" { throw POSIXError(.EPERM) }
            try FileSystem.moveWithoutReplacing(source, to: target)
        }
        let outcome = UndoEngine.apply(kept, .undo, env: failing)
        #expect(outcome.done.isEmpty && !outcome.failures.isEmpty)
        #expect(outcome.events.map(\.op) == [.rename])
        #expect(outcome.events.first?.items.map(\.to) == [box.url("a").fileNormalized])
        #expect(try box.names() == ["a", "b2"])
    }

    @Test func theEditMenuNamesTheBatch() {
        let items = [JournalItem(from: URL(fileURLWithPath: "/a"), to: URL(fileURLWithPath: "/b")), JournalItem(from: URL(fileURLWithPath: "/c"), to: URL(fileURLWithPath: "/d"))]
        #expect(UndoWording.actionName(op: .rename, items: items) == "Rename of 2 Items")
        #expect(UndoWording.actionName(op: .rename, items: [items[0]]) == "Rename")
    }

    @Test func foldersThatSwappedNamesKeepTheirViews() {
        var memory = FolderViewMemory()
        let (a, b) = (URL(fileURLWithPath: "/x/a"), URL(fileURLWithPath: "/x/b"))
        memory.remember("icon", for: a)
        memory.remember("column", for: b)
        memory.followMoves([PathMove(from: a, to: b), PathMove(from: b, to: a)])
        #expect(memory.mode(for: a) == "column" && memory.mode(for: b) == "icon")
    }
}
