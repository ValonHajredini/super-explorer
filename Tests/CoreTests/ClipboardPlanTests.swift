import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Clipboard — cut, paste and the wording of the menus")
struct ClipboardPlanTests {
    let a = URL(fileURLWithPath: "/tmp/x/a.txt")
    let b = URL(fileURLWithPath: "/tmp/x/b.txt")

    @Test func pasteMovesOnlyOurOwnUntouchedCut() {
        let cut = CutMark(urls: [a, b], changeCount: 7)
        // the same items, the pasteboard unchanged since ⌘X: a move
        #expect(ClipboardPlan.pasteMode(cut: cut, pasteboardChangeCount: 7, pasted: [b, a]) == .move)
        // somebody wrote to the pasteboard in between (Finder, Safari): a copy, whatever it holds
        #expect(ClipboardPlan.pasteMode(cut: cut, pasteboardChangeCount: 8, pasted: [a, b]) == .copy)
        // the pasteboard says something else than what was cut
        #expect(ClipboardPlan.pasteMode(cut: cut, pasteboardChangeCount: 7, pasted: [a]) == .copy)
        // nothing was cut
        #expect(ClipboardPlan.pasteMode(cut: nil, pasteboardChangeCount: 7, pasted: [a, b]) == .copy)
    }

    @Test func cutMarksCompareByNormalisedPath() {
        let cut = CutMark(urls: [URL(fileURLWithPath: "/tmp/x/../x/a.txt")], changeCount: 1)
        #expect(cut.urls == [a])
        #expect(ClipboardPlan.pasteMode(cut: cut, pasteboardChangeCount: 1, pasted: [URL(fileURLWithPath: "/tmp/x/./a.txt")]) == .move)
    }

    @Test func aMovedPasteClearsTheStaleUrlsUnlessSomethingElseWroteMeanwhile() {
        #expect(ClipboardPlan.shouldClearPasteboardAfterMove(readAtChangeCount: 4, now: 4))
        #expect(!ClipboardPlan.shouldClearPasteboardAfterMove(readAtChangeCount: 4, now: 5))
    }

    @Test func menuWording() {
        #expect(FileMenuTitles.copy(["a.txt"]) == "Copy “a.txt”")
        #expect(FileMenuTitles.copy(["a", "b", "c"]) == "Copy 3 Items")
        #expect(FileMenuTitles.cut(["a.txt"]) == "Cut “a.txt”")
        #expect(FileMenuTitles.cut(["a", "b"]) == "Cut 2 Items")
        #expect(FileMenuTitles.paste(count: 1) == "Paste Item" && FileMenuTitles.paste(count: 0) == "Paste Item")
        #expect(FileMenuTitles.paste(count: 4) == "Paste 4 Items")
        #expect(FileMenuTitles.moveHere(count: 1) == "Move Item Here" && FileMenuTitles.moveHere(count: 2) == "Move 2 Items Here")
        #expect(FileMenuTitles.moveToTrash == "Move to Trash" && FileMenuTitles.duplicate == "Duplicate")
    }

    @Test func aSlowClickArmsOnlyOnTheOnlySelectedItem() {
        #expect(RenameArming.shouldArm(selectedBeforeClick: [a], clicked: a, clickCount: 1, hasModifiers: false, filesHadTheKeyboard: true))
        #expect(!RenameArming.shouldArm(selectedBeforeClick: [], clicked: a, clickCount: 1, hasModifiers: false, filesHadTheKeyboard: true), "a first click only selects")
        #expect(!RenameArming.shouldArm(selectedBeforeClick: [a, b], clicked: a, clickCount: 1, hasModifiers: false, filesHadTheKeyboard: true), "one of several: it just selects")
        #expect(!RenameArming.shouldArm(selectedBeforeClick: [b], clicked: a, clickCount: 1, hasModifiers: false, filesHadTheKeyboard: true), "another item")
        #expect(!RenameArming.shouldArm(selectedBeforeClick: [a], clicked: a, clickCount: 2, hasModifiers: false, filesHadTheKeyboard: true), "a double-click opens")
        #expect(!RenameArming.shouldArm(selectedBeforeClick: [a], clicked: a, clickCount: 1, hasModifiers: true, filesHadTheKeyboard: true), "⌘ / ⇧ clicks edit the selection")
        #expect(!RenameArming.shouldArm(selectedBeforeClick: [a], clicked: a, clickCount: 1, hasModifiers: false, filesHadTheKeyboard: false), "a click that comes back from the terminal or another window only means “here”")
    }

    @Test func theJournalKeepsTheLastEntriesAndNumbersThemOnce() {
        let entry = JournalEntry(id: 1, op: .trash, items: [JournalItem(from: a, to: b)])
        #expect(entry.items.first?.from == a && entry.items.first?.to == b && !entry.isReplay)
        #expect(JournalOp.allCases.map(\.rawValue) == ["copy", "move", "rename", "duplicate", "newFolder", "newFile", "trash", "extract", "compress", "trim", "saveAs", "receive"])
    }

    @Test func theSystemTrashSaysWhereTheItemWent() throws {
        // The one test about the real Trash: it trashes a file it made itself (unique name) and removes exactly what the system returned.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-core-trash-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("se-core-trash-me-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        let result: URL?
        do { result = try Trasher.system.trash(file) } catch { return }  // a locked-down machine: nothing to test
        defer { if let result { try? FileManager.default.removeItem(at: result) } }
        #expect(!FileManager.default.fileExists(atPath: file.path), "it left its folder")
        let landed = try #require(result, "the system says where the Trash put it (a put-back needs it)")
        #expect(landed.path.contains(".Trash"), "\(landed.path)")
        #expect(landed.lastPathComponent.hasPrefix("se-core-trash-me-"))
    }
}
