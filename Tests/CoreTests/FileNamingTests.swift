import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("File naming — paste, duplicate, new items, rename")
struct FileNamingTests {
    @Test func extnameFollowsNode() {
        #expect(FileNaming.extname("a.txt") == ".txt")
        #expect(FileNaming.extname("a.b.c") == ".c")
        #expect(FileNaming.extname(".gitignore") == "")
        #expect(FileNaming.extname("noext") == "")
        #expect(FileNaming.extname("a.") == ".")
        #expect(FileNaming.extname("..") == "")
    }

    @Test func splitsNamesLikeHap() {
        #expect(FileNaming.split("one.txt", isDirectory: false) == (base: "one", ext: ".txt"))
        #expect(FileNaming.split("site.tar.gz", isDirectory: false) == (base: "site", ext: ".tar.gz"))
        #expect(FileNaming.split("SITE.TAR.GZ", isDirectory: false) == (base: "SITE", ext: ".TAR.GZ"))
        #expect(FileNaming.split(".gitignore", isDirectory: false) == (base: ".gitignore", ext: ""))
        // a plain folder has no extension, a package keeps its own
        #expect(FileNaming.split("Photos 2026.07", isDirectory: true) == (base: "Photos 2026.07", ext: ""))
        #expect(FileNaming.split("Foo.app", isDirectory: true) == (base: "Foo", ext: ".app"))
    }

    @Test func pasteNumbersTheName() {
        #expect(FileNaming.pasteName("Report.pdf", isDirectory: false, n: 1) == "Report.pdf")
        #expect(FileNaming.pasteName("Report.pdf", isDirectory: false, n: 2) == "Report 2.pdf")
        #expect(FileNaming.pasteName("Report.pdf", isDirectory: false, n: 3) == "Report 3.pdf")
        #expect(FileNaming.pasteName("Alpha", isDirectory: true, n: 2) == "Alpha 2")
        #expect(FileNaming.pasteName("Foo.app", isDirectory: true, n: 2) == "Foo 2.app")
        #expect(FileNaming.pasteName("site.tar.gz", isDirectory: false, n: 2) == "site 2.tar.gz")
        #expect(FileNaming.pasteName(".env", isDirectory: false, n: 2) == ".env 2")
    }

    @Test func duplicateCountsCopies() {
        #expect(FileNaming.copyName("one.txt", isDirectory: false, n: 1) == "one copy.txt")
        #expect(FileNaming.copyName("one.txt", isDirectory: false, n: 2) == "one copy 2.txt")
        #expect(FileNaming.copyName("Alpha", isDirectory: true, n: 1) == "Alpha copy")
        #expect(FileNaming.copyName("Alpha", isDirectory: true, n: 3) == "Alpha copy 3")
        // duplicating a copy keeps counting instead of "one copy copy.txt"
        #expect(FileNaming.copyName("one copy.txt", isDirectory: false, n: 1) == "one copy.txt")
        #expect(FileNaming.copyName("one copy.txt", isDirectory: false, n: 2) == "one copy 2.txt")
        #expect(FileNaming.copyName("one copy 2.txt", isDirectory: false, n: 3) == "one copy 3.txt")
        #expect(FileNaming.copyName("Foo.app", isDirectory: true, n: 1) == "Foo copy.app")
        #expect(FileNaming.copyName("Foo copy.app", isDirectory: true, n: 2) == "Foo copy 2.app")
        // a name that is nothing but " copy" is kept whole (Hap: `stem || base`), not stripped down to nothing
        #expect(FileNaming.copyName(" copy.txt", isDirectory: false, n: 1) == " copy copy.txt")
    }

    @Test func newItemNames() {
        #expect(FileNaming.newFolderName(n: 1) == "untitled folder")
        #expect(FileNaming.newFolderName(n: 2) == "untitled folder 2")
        #expect(FileNaming.newFileName(.text, n: 1) == "untitled.txt")
        #expect(FileNaming.newFileName(.text, n: 2) == "untitled 2.txt")
        #expect(FileNaming.newFileName(.markdown, n: 1) == "untitled.md")
        #expect(FileNaming.newFileName(.markdown, n: 3) == "untitled 3.md")
    }

    @Test func renameSelectsTheNameWithoutItsExtension() {
        #expect(FileNaming.baseNameLength("notes.md", isFolder: false) == 5)
        #expect(FileNaming.baseNameLength("site.tar.gz", isFolder: false) == 4)
        #expect(FileNaming.baseNameLength("untitled.txt", isFolder: false) == 8)
        #expect(FileNaming.baseNameLength(".gitignore", isFolder: false) == 10)
        #expect(FileNaming.baseNameLength("README", isFolder: false) == 6)
        #expect(FileNaming.baseNameLength("Photos 2026.07", isFolder: true) == 14, "a folder is selected whole")
        #expect(FileNaming.baseNameLength("Foo.app", isFolder: false) == 3, "a package is a file: its .app is left out")
        // UTF-16 units, what NSTextView counts: an emoji is two
        #expect(FileNaming.baseNameLength("🎉.txt", isFolder: false) == 2)
    }

    @Test func illegalNames() {
        #expect(FileNaming.problem(with: "fine name.txt") == nil)
        #expect(FileNaming.problem(with: "") == .empty)
        #expect(FileNaming.problem(with: "   ") == .empty)
        #expect(FileNaming.problem(with: ".") == .dot("."))
        #expect(FileNaming.problem(with: "..") == .dot(".."))
        #expect(FileNaming.problem(with: "a/b") == .containsSlash)
        #expect(FileNaming.problem(with: "a:b") == .containsColon)
        #expect(FileNaming.problem(with: "a\0b") == .containsNull)
        #expect(FileNaming.problem(with: String(repeating: "a", count: 256)) == .tooLong)
        #expect(FileNaming.problem(with: String(repeating: "a", count: 255)) == nil)
        // 255 BYTES, not characters
        #expect(FileNaming.problem(with: String(repeating: "é", count: 128)) == .tooLong)
        #expect(FileNaming.problem(with: "a:b")!.message(for: "a:b").contains("a:b"))
    }

    @Test func theChangeTheExtensionQuestion() {
        let changed = FileNaming.extensionChange(from: "notes.txt", to: "notes.md", isFolder: false)
        #expect(changed?.kind == .changed && changed?.old == ".txt" && changed?.new == ".md")
        #expect(changed?.question == "Are you sure you want to change the extension from “.txt” to “.md”?")
        #expect(changed?.useTitle == "Use .md" && changed?.keepTitle == "Keep .txt")
        let removed = FileNaming.extensionChange(from: "notes.txt", to: "notes", isFolder: false)
        #expect(removed?.kind == .removed && removed?.new == "")
        #expect(removed?.question == "Are you sure you want to remove the extension “.txt”?")
        // no question: same extension (case aside), a folder, a name that had none, a dotfile
        #expect(FileNaming.extensionChange(from: "notes.txt", to: "other.txt", isFolder: false) == nil)
        #expect(FileNaming.extensionChange(from: "notes.txt", to: "Notes.TXT", isFolder: false) == nil)
        #expect(FileNaming.extensionChange(from: "Photos.2026", to: "Photos.2027", isFolder: true) == nil)
        #expect(FileNaming.extensionChange(from: "README", to: "README 2.1", isFolder: false) == nil)
        #expect(FileNaming.extensionChange(from: ".env", to: "env", isFolder: false) == nil)
    }

    @Test func aDotInFrontAsksBecauseItHidesTheItem() {
        #expect(FileNaming.hidingName(from: "notes.md", to: ".notes.md", showsHidden: false)?.detail == "“.notes.md” will be hidden. To see hidden items, choose View > Show Hidden Files.")
        #expect(FileNaming.hidingName(from: "notes.md", to: ".notes.md", showsHidden: true) == nil, "it stays in sight: nothing to ask")
        #expect(FileNaming.hidingName(from: ".env", to: ".env.local", showsHidden: false) == nil, "it was a dot-file already")
        #expect(FileNaming.hidingName(from: "notes.md", to: "notes.v2.md", showsHidden: false) == nil)
        #expect(FileNaming.problem(with: ".gitignore") == nil, "a dot-file is a legal name")
    }

    @Test func keepingTheOldExtension() {
        #expect(FileNaming.keepingExtension(of: "notes.txt", in: "ideas.md") == "ideas.txt")
        #expect(FileNaming.keepingExtension(of: "notes.txt", in: "ideas") == "ideas.txt")
        #expect(FileNaming.keepingExtension(of: "a.jpg", in: "b.png") == "b.jpg")
    }

    @Test func failureWording() {
        let a = URL(fileURLWithPath: "/tmp/Alpha")
        let into = FileOpMessages.alert(for: [FileOpFailure(url: a, reason: .folderIntoItself)], action: .paste)
        #expect(into.title == "You can’t paste “Alpha” here because a folder can’t contain itself.")
        let mv = FileOpMessages.alert(for: [FileOpFailure(url: a, reason: .folderIntoItself)], action: .move)
        #expect(mv.title == "You can’t move “Alpha” here because a folder can’t contain itself.")
        let perm = FileOpMessages.alert(for: [FileOpFailure(url: a, reason: .permissionDenied)], action: .trash)
        #expect(perm.title == "“Alpha” couldn’t be moved to the Trash." && perm.detail == "You don’t have permission to do that.")
        let taken = FileOpMessages.alert(for: [FileOpFailure(url: a, reason: .nameTaken)], action: .rename)
        #expect(taken.title == "The name “Alpha” is already taken." && taken.detail == "Please choose a different name.")
        let many = FileOpMessages.alert(
            for: ["a", "b", "c", "d", "e"].map { FileOpFailure(url: a.deletingLastPathComponent().appendingPathComponent($0), reason: .notFound) },
            action: .duplicate)
        #expect(many.title == "5 items couldn’t be duplicated.")
        #expect(many.detail == "“a”: It isn’t there any more.\n“b”: It isn’t there any more.\n“c”: It isn’t there any more.\nand 2 more")
    }

    @Test func errorsBecomeReasons() {
        #expect(FileOpFailure.Reason(error: POSIXError(.EACCES)) == .permissionDenied)
        #expect(FileOpFailure.Reason(error: POSIXError(.ENOSPC)) == .diskFull)
        #expect(FileOpFailure.Reason(error: POSIXError(.EEXIST)) == .nameTaken)
        #expect(FileOpFailure.Reason(error: CocoaError(.fileWriteNoPermission)) == .permissionDenied)
        #expect(FileOpFailure.Reason(error: CocoaError(.fileNoSuchFile)) == .notFound)
        // a Cocoa error wrapping a POSIX one is classified by the POSIX code
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EROFS))])
        #expect(FileOpFailure.Reason(error: wrapped) == .readOnlyVolume)
    }
}
