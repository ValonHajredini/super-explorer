import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Context menu rules")
struct ContextMenuRulesTests {
    private func file(_ name: String, link: Bool = false, alias: Bool = false) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/x/\(name)"), isDirectory: false, isSymlink: link, isAlias: alias)
    }
    private func folder(_ name: String, link: Bool = false) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/x/\(name)"), isDirectory: true, isSymlink: link)
    }
    private func package(_ name: String) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/x/\(name)"), isDirectory: false, isPackage: true)
    }

    @Test func openWithIsForDocumentsOnly() {
        #expect(ContextMenuRules.showsOpenWith([file("a.txt")]))
        #expect(ContextMenuRules.showsOpenWith([file("a.txt"), file("b.png")]))
        #expect(ContextMenuRules.showsOpenWith([package("Notes.pages")]), "a document package is opened with an app")
        #expect(!ContextMenuRules.showsOpenWith([]))
        #expect(!ContextMenuRules.showsOpenWith([folder("Alpha")]))
        #expect(!ContextMenuRules.showsOpenWith([package("Safari.app")]), "an application is opened, not opened with")
        #expect(!ContextMenuRules.showsOpenWith([file("a.txt"), folder("Alpha")]))
        #expect(!ContextMenuRules.showsOpenWith([file("link", link: true)]))
        #expect(!ContextMenuRules.showsOpenWith([file("alias", alias: true)]))
    }

    @Test func newTabIsForFoldersOnly() {
        #expect(ContextMenuRules.showsOpenInNewTab([folder("Alpha")]))
        #expect(ContextMenuRules.showsOpenInNewTab([folder("Alpha"), folder("Beta")]))
        #expect(!ContextMenuRules.showsOpenInNewTab([]))
        #expect(!ContextMenuRules.showsOpenInNewTab([folder("Alpha"), file("a.txt")]))
        #expect(!ContextMenuRules.showsOpenInNewTab([package("Safari.app")]))
        #expect(!ContextMenuRules.showsOpenInNewTab([folder("Folder link", link: true)]))
    }

    @Test func packageContentsAreForOnePackage() {
        #expect(ContextMenuRules.showsShowPackageContents([package("Safari.app")]))
        #expect(!ContextMenuRules.showsShowPackageContents([package("Safari.app"), package("Mail.app")]))
        #expect(!ContextMenuRules.showsShowPackageContents([folder("Alpha")]))
        #expect(!ContextMenuRules.showsShowPackageContents([file("a.txt")]))
    }

    @Test func showOriginalIsForOneLink() {
        #expect(ContextMenuRules.showsShowOriginal([file("link", link: true)]))
        #expect(ContextMenuRules.showsShowOriginal([file("alias", alias: true)]))
        #expect(ContextMenuRules.showsShowOriginal([folder("Folder link", link: true)]))
        #expect(!ContextMenuRules.showsShowOriginal([file("a.txt")]))
        #expect(!ContextMenuRules.showsShowOriginal([file("l1", link: true), file("l2", link: true)]))
    }

    @Test func wordingFollowsFinder() {
        #expect(ContextMenuTitles.compress(["a.txt"]) == "Compress “a.txt”")
        #expect(ContextMenuTitles.compress(["a", "b", "c"]) == "Compress 3 Items")
        #expect(ContextMenuTitles.copyAsPathname(["a.txt"]) == "Copy “a.txt” as Pathname")
        #expect(ContextMenuTitles.copyAsPathname(["a", "b"]) == "Copy 2 Items as Pathnames")
        #expect(ContextMenuTitles.openInNewTab(count: 1) == "Open in New Tab")
        #expect(ContextMenuTitles.openInNewTab(count: 3) == "Open in New Tabs")
        #expect(ContextMenuTitles.openInNewWindow(count: 2) == "Open in New Windows")
        #expect(ContextMenuTitles.pathnames([URL(fileURLWithPath: "/a/b.txt"), URL(fileURLWithPath: "/a/c d.txt")]) == "/a/b.txt\n/a/c d.txt")
    }
}
