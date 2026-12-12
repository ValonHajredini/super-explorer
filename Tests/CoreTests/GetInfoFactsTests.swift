import Darwin
import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Get Info · reading an item")
struct GetInfoFactsTests {
    @Test func aFileReportsItsNameKindSizeDatesAndOwner() throws {
        let box = try Sandbox()
        let file = try box.file("Report 2026.txt", String(repeating: "x", count: 1500))
        let facts = try #require(GetInfoReader.read(file))
        #expect(facts.name == "Report 2026.txt")
        #expect(facts.baseName == "Report 2026")
        #expect(facts.logicalSize == 1500)
        #expect(facts.allocatedSize >= 1500)  // a whole number of blocks
        #expect(!facts.isDirectory && !facts.isPackage && !facts.isSymlink && !facts.needsWalk)
        #expect(!facts.kind.isEmpty)
        #expect(facts.hasExtension)
        let modified = try #require(facts.modified)
        #expect(abs(modified.timeIntervalSinceNow) < 60)
        #expect(facts.created != nil)
        #expect(facts.ownerID == getuid())
        #expect(facts.ownerName == GetInfoReader.userName(getuid()))
        #expect(facts.ownerName?.isEmpty == false)
        #expect(facts.groupName?.isEmpty == false)
        #expect(facts.mode & 0o600 == 0o600)  // we can read and write what we just made
        #expect(!facts.isLocked)
    }

    @Test func aFolderNeedsAWalkAndAPackageIsAFileThatNeedsOne() throws {
        let box = try Sandbox()
        let folder = try box.folder("Projects")
        let package = try box.folder("Demo.app/Contents")
        let facts = try #require(GetInfoReader.read(folder))
        #expect(facts.isDirectory && !facts.isPackage && facts.needsWalk && !facts.hasExtension)
        let app = try #require(GetInfoReader.read(box.url("Demo.app")))
        #expect(!app.isDirectory && app.isPackage && app.needsWalk)
        #expect(app.hasExtension)
        _ = package
    }

    @Test func aLinkIsDescribedAsItselfAndNeverWalked() throws {
        let box = try Sandbox()
        let folder = try box.folder("Real")
        let link = box.url("Shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let facts = try #require(GetInfoReader.read(link))
        #expect(facts.isSymlink && !facts.isDirectory && !facts.needsWalk)
        #expect(facts.linkDestination == folder.path)
    }

    @Test func anItemThatIsNotThereIsNil() throws {
        let box = try Sandbox()
        #expect(GetInfoReader.read(box.url("nothing")) == nil)
    }

    @Test func theFileIDSurvivesARename() throws {
        let box = try Sandbox()
        let old = try box.file("before.txt")
        let id = try #require(GetInfoReader.read(old)).fileID
        let new = box.url("after.txt")
        try FileManager.default.moveItem(at: old, to: new)
        #expect(try #require(GetInfoReader.read(new)).fileID == id)
    }

    @Test func theLockAndTheHiddenExtensionAreReadFromTheFile() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        var values = URLResourceValues()
        values.isUserImmutable = true
        var url = file
        try url.setResourceValues(values)
        #expect(try #require(GetInfoReader.read(file)).isLocked)
        values.isUserImmutable = false
        values.hasHiddenExtension = true
        try url.setResourceValues(values)
        let unlocked = try #require(GetInfoReader.read(file))
        #expect(!unlocked.isLocked)
        #expect(unlocked.hasHiddenExtension)
    }

    @Test func theTagNamesOfAFileAreRead() throws {
        let box = try Sandbox()
        var file = try box.file("tagged.txt")
        var values = URLResourceValues()
        values.tagNames = ["Work", "Red"]
        try file.setResourceValues(values)
        #expect(Set(try #require(GetInfoReader.read(file)).tagNames) == ["Work", "Red"])
    }
}

@Suite("Get Info · counting a folder")
struct FolderSizeTests {
    @Test func itCountsItemsBytesAndBlocksBelowTheFolder() throws {
        let box = try Sandbox()
        try box.file("Tree/a.txt", String(repeating: "a", count: 10))
        try box.file("Tree/sub/b.txt", String(repeating: "b", count: 20))
        try box.file("Tree/sub/deeper/c.txt", String(repeating: "c", count: 5000))
        try box.file("Tree/.hidden", "h")  // hidden files are part of the folder
        let totals = try #require(FolderSize.measure(box.url("Tree")))
        // a.txt, sub, b.txt, deeper, c.txt, .hidden
        #expect(totals.items == 6)
        #expect(totals.logicalBytes == 10 + 20 + 5000 + 1)
        #expect(totals.allocatedBytes >= totals.logicalBytes - 5000)  // blocks, never wildly under the data
        #expect(totals.allocatedBytes % 512 == 0)
        #expect(!totals.isPartial)
    }

    @Test func anEmptyFolderHoldsNothing() throws {
        let box = try Sandbox()
        let totals = try #require(FolderSize.measure(try box.folder("Empty")))
        #expect(totals.items == 0 && totals.logicalBytes == 0)
    }

    @Test func aHardLinkedFileIsCountedOnceByWeight() throws {
        let box = try Sandbox()
        let first = try box.file("Tree/one.bin", String(repeating: "z", count: 20_000))
        let alone = try #require(FolderSize.measure(box.url("Tree")))
        #expect(link(first.path, box.url("Tree/two.bin").path) == 0)
        let both = try #require(FolderSize.measure(box.url("Tree")))
        #expect(both.items == 2)
        #expect(both.logicalBytes == alone.logicalBytes)
        #expect(both.allocatedBytes == alone.allocatedBytes)
    }

    @Test func aLinkIsNotFollowed() throws {
        let box = try Sandbox()
        try box.file("Elsewhere/big.bin", String(repeating: "x", count: 100_000))
        try box.folder("Tree")
        try FileManager.default.createSymbolicLink(at: box.url("Tree/link"), withDestinationURL: box.url("Elsewhere"))
        let totals = try #require(FolderSize.measure(box.url("Tree")))
        #expect(totals.items == 1)
        #expect(totals.logicalBytes == 0)
    }

    @Test func aFolderItCannotReadIsCountedAndSaidSo() throws {
        let box = try Sandbox()
        try box.file("Tree/open.txt", "x")
        try box.file("Tree/locked/inside.txt", "y")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: box.url("Tree/locked").path)
        let totals = try #require(FolderSize.measure(box.url("Tree")))
        #expect(totals.unreadableFolders == 1)
        #expect(totals.isPartial)
        #expect(totals.items == 2)  // open.txt and the folder itself; what is inside it is not known
    }

    @Test func aCancelledWalkAnswersNil() throws {
        let box = try Sandbox()
        for i in 0..<200 { try box.file("Tree/f\(i).txt") }
        #expect(FolderSize.measure(box.url("Tree"), isCancelled: { true }) == nil)
    }

    @Test func progressIsReportedWhileItWalks() throws {
        let box = try Sandbox()
        for i in 0..<300 { try box.file("Tree/f\(i).txt") }
        nonisolated(unsafe) var reports: [Int] = []
        let totals = FolderSize.measure(box.url("Tree"), progressInterval: 0, progress: { reports.append($0.items) })
        #expect(totals?.items == 300)
        #expect(!reports.isEmpty)
        #expect(reports == reports.sorted())
        #expect((reports.last ?? 0) <= 300)
    }

    @Test func aFolderThatIsNotThereIsReportedUnreadable() throws {
        let box = try Sandbox()
        let totals = FolderSize.measure(box.url("nowhere"))
        #expect(totals?.items == 0)
        #expect(totals?.unreadableFolders == 1)
    }
}

@Suite("Get Info · comments and the app chosen for one file")
struct GetInfoXattrTests {
    @Test func aCommentRoundTripsAndEmptyingItRemovesIt() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        #expect(GetInfoComment.read(file) == "")
        #expect(GetInfoComment.write("Check the totals on page 2.\nThen send.", to: file) == nil)
        #expect(GetInfoComment.read(file) == "Check the totals on page 2.\nThen send.")
        // the attribute is the one Finder and Spotlight read: a binary property list holding one string
        let raw = try #require(GetInfoXattr.read(GetInfoComment.attribute, at: file))
        #expect(String(decoding: raw.prefix(6), as: UTF8.self) == "bplist")
        #expect(try PropertyListSerialization.propertyList(from: raw, options: [], format: nil) as? String == "Check the totals on page 2.\nThen send.")
        #expect(GetInfoComment.write("   \n", to: file) == nil)
        #expect(GetInfoComment.read(file) == "")
        #expect(GetInfoXattr.read(GetInfoComment.attribute, at: file) == nil)
    }

    @Test func aCommentKeepsEmojiAndAccents() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        GetInfoComment.write("Rückfrage: ok ✅ — 日本語", to: file)
        #expect(GetInfoComment.read(file) == "Rückfrage: ok ✅ — 日本語")
    }

    @Test func aCommentOnAFileWeMayNotChangeFailsInPlainWords() throws {
        let box = try Sandbox()
        let file = try box.file("locked.txt")
        var values = URLResourceValues()
        values.isUserImmutable = true
        var url = file
        try url.setResourceValues(values)
        let failure = try #require(GetInfoComment.write("nope", to: file))
        #expect(!failure.sentence.isEmpty)
        values.isUserImmutable = false
        try url.setResourceValues(values)
    }

    @Test func theAppForOneFileRoundTrips() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        #expect(GetInfoOpenWith.read(file) == nil)
        let binding = GetInfoOpenWith.Binding(bundleIdentifier: "com.apple.TextEdit", path: "/System/Applications/TextEdit.app")
        #expect(GetInfoOpenWith.write(binding, to: file) == nil)
        #expect(GetInfoOpenWith.read(file) == binding)
        #expect(GetInfoOpenWith.write(nil, to: file) == nil)
        #expect(GetInfoOpenWith.read(file) == nil)
    }
}

@Suite("Get Info · following the item")
struct GetInfoFollowTests {
    private func u(_ path: String) -> URL { URL(fileURLWithPath: path) }

    @Test func aRenameMovesTheItemAndWhatIsInsideIt() {
        let rename = [JournalItem(from: u("/t/Docs"), to: u("/t/Papers"))]
        #expect(GetInfoFollow.apply(op: .rename, items: rename, to: u("/t/Docs")) == .movedTo(u("/t/Papers")))
        #expect(GetInfoFollow.apply(op: .rename, items: rename, to: u("/t/Docs/a/b.txt")) == .movedTo(u("/t/Papers/a/b.txt")))
        #expect(GetInfoFollow.apply(op: .rename, items: rename, to: u("/t/Docs2/a.txt")) == .unchanged)  // not a prefix of a NAME
        #expect(GetInfoFollow.apply(op: .rename, items: rename, to: u("/t/other.txt")) == .unchanged)
    }

    @Test func aMoveIsFollowedToo() {
        let move = [JournalItem(from: u("/a/x.txt"), to: u("/b/x.txt")), JournalItem(from: u("/a/y.txt"), to: u("/b/y 2.txt"))]
        #expect(GetInfoFollow.apply(op: .move, items: move, to: u("/a/y.txt")) == .movedTo(u("/b/y 2.txt")))
    }

    @Test func theTrashClosesTheItemAndAnythingInsideIt() {
        let trash = [JournalItem(from: u("/t/Docs"), to: u("/Users/me/.Trash/Docs"))]
        #expect(GetInfoFollow.apply(op: .trash, items: trash, to: u("/t/Docs")) == .gone)
        #expect(GetInfoFollow.apply(op: .trash, items: trash, to: u("/t/Docs/a.txt")) == .gone)
        #expect(GetInfoFollow.apply(op: .trash, items: trash, to: u("/t/Other")) == .unchanged)
    }

    @Test func copiesAndNewItemsChangeNothing() {
        let items = [JournalItem(from: u("/t/a"), to: u("/t/a copy"))]
        #expect(GetInfoFollow.apply(op: .duplicate, items: items, to: u("/t/a")) == .unchanged)
        #expect(GetInfoFollow.apply(op: .copy, items: items, to: u("/t/a")) == .unchanged)
        #expect(GetInfoFollow.apply(op: .newFolder, items: [JournalItem(from: nil, to: u("/t/a"))], to: u("/t/a")) == .unchanged)
    }

    @Test func aBookmarkFindsAnItemRenamedBehindOurBack() throws {
        let box = try Sandbox()
        let old = try box.file("before.txt")
        let bookmark = try #require(GetInfoLocator.bookmark(for: old))
        #expect(GetInfoLocator.locate(old, bookmark: bookmark) == .found(old))
        let new = box.url("after.txt")
        try FileManager.default.moveItem(at: old, to: new)
        guard case .found(let found) = GetInfoLocator.locate(old, bookmark: bookmark) else {
            Issue.record("the renamed file was not found")
            return
        }
        #expect(found.realPath == new.realPath)
    }

    @Test func anItemInTheTrashOrGoneIsGone() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        let bookmark = try #require(GetInfoLocator.bookmark(for: file))
        let trash = try box.folder(".Trash")
        try FileManager.default.moveItem(at: file, to: trash.appendingPathComponent("a.txt"))
        #expect(GetInfoLocator.locate(file, bookmark: bookmark) == .gone)
        let other = try box.file("b.txt")
        let otherBookmark = try #require(GetInfoLocator.bookmark(for: other))
        try FileManager.default.removeItem(at: other)
        #expect(GetInfoLocator.locate(other, bookmark: otherBookmark) == .gone)
        #expect(GetInfoLocator.locate(other, bookmark: nil) == .gone)
    }

    @Test func anItemIsFoundAgainOnItsOwnVolume() throws {
        let box = try Sandbox()
        let old = try box.file("before.txt")
        let bookmark = try #require(GetInfoLocator.bookmark(for: old))
        let home = try #require(GetInfoVolume.of(old))
        #expect(GetInfoLocator.locate(old, bookmark: bookmark, volume: home) == .found(old))
        #expect(GetInfoLocator.locate(old, bookmark: nil, volume: home) == .found(old))
        let new = box.url("after.txt")
        try FileManager.default.moveItem(at: old, to: new)
        guard case .found(let found) = GetInfoLocator.locate(old, bookmark: bookmark, volume: home) else {
            Issue.record("the renamed file was not found on its own volume")
            return
        }
        #expect(found.realPath == new.realPath)
        #expect(GetInfoVolume.of(new) == home, "a rename does not change the volume")
        #expect(GetInfoVolume.of(box.url("nothing-here.txt")) == nil)
    }

    /// The window was opened on one volume; what a bookmark or the path answers now is on another (the drive was ejected and a
    /// look-alike is mounted — see `I1_GetInfoTests.aWindowNeverFollowsItsItemOntoALookAlikeVolume` for the real thing with two disk
    /// images). Here the "other volume" is made by saying the item used to be on a different one.
    @Test func whatIsFoundOnAnotherVolumeIsNotOurItem() throws {
        let box = try Sandbox()
        let file = try box.file("report.txt")
        let bookmark = try #require(GetInfoLocator.bookmark(for: file))
        let here = try #require(GetInfoVolume.of(file))
        let otherDevice = GetInfoVolume(device: here.device &+ 1, uuid: here.uuid)
        let otherUUID = GetInfoVolume(device: here.device, uuid: "00000000-0000-0000-0000-000000000000")
        for elsewhere in [otherDevice, otherUUID] {
            #expect(GetInfoLocator.locate(file, bookmark: bookmark, volume: elsewhere) == .gone, "still at its path, but that is another volume: \(elsewhere)")
            #expect(GetInfoLocator.locate(file, bookmark: nil, volume: elsewhere) == .gone, "the path alone answers the same")
        }
        // renamed: the bookmark finds it, on a volume that is not the window's
        try FileManager.default.moveItem(at: file, to: box.url("renamed.txt"))
        #expect(GetInfoLocator.locate(file, bookmark: bookmark, volume: otherDevice) == .gone)
        #expect(GetInfoLocator.locate(file, bookmark: bookmark, volume: here) != .gone)
    }

    @Test func twoMountedVolumesAreToldApart() throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        let disk = try #require(GetInfoVolume.of(file))
        let devices = try #require(GetInfoVolume.of(URL(fileURLWithPath: "/dev/null")))  // devfs: always mounted, never the disk
        #expect(disk != devices && disk.device != devices.device)
        #expect(disk.uuid != nil, "the disk has a UUID")
        // a link is on the volume that holds it, wherever it points
        try FileManager.default.createSymbolicLink(atPath: box.url("link").path, withDestinationPath: "/dev/null")
        #expect(GetInfoVolume.of(box.url("link")) == disk)
    }
}
