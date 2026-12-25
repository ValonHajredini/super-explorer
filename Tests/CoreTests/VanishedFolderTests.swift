import Foundation
import Testing

@testable import SuperExplorerCore

/// R1 · where the panes of a folder that vanished from outside go (Hap's Q2.4 `vanished`).
@Suite("A folder that vanished: where its panes go")
struct VanishedFolderTests {
    private func makeBase() throws -> URL {
        // (a URL that names a folder is compared by its path: `isDirectory` and a trailing slash are not part of who it is)
        let base = PathUtil.url("/private/tmp/se-R1-vanished-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func mkdir(_ url: URL) throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    @Test func aDeletedFolderGoesToItsParent() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let dead = base.appendingPathComponent("Projects/app")
        try mkdir(base.appendingPathComponent("Projects"))
        let resolution = VanishedFolder.resolve(dead, identity: nil)
        #expect(resolution.ancestor.path == base.path + "/Projects" && resolution.moved == nil)
        #expect(resolution.target.path == base.path + "/Projects")
    }

    @Test func aFolderDeletedWithItsParentsGoesToTheNearestSurvivor() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let resolution = VanishedFolder.resolve(base.appendingPathComponent("a/b/c/d"), identity: nil)
        #expect(resolution.ancestor.path == base.path && resolution.moved == nil)
    }

    @Test func aRenamedFolderIsFoundByItsIdentityInTheSurvivingParent() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let old = base.appendingPathComponent("Reports")
        let new = base.appendingPathComponent("Reports 2026")
        try mkdir(old)
        try mkdir(base.appendingPathComponent("Other"))
        let identity = try #require(FileIdentity.of(at: old))
        try FileManager.default.moveItem(at: old, to: new)

        let resolution = VanishedFolder.resolve(old, identity: identity)
        #expect(resolution.moved?.path == new.path)
        #expect(resolution.ancestor.path == base.path)
        #expect(resolution.target.path == new.path)
    }

    @Test func aFolderThatWasDeletedAndMadeAgainIsNotTheSameFolder() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let old = base.appendingPathComponent("Reports")
        try mkdir(old)
        let identity = try #require(FileIdentity.of(at: old))
        try FileManager.default.removeItem(at: old)
        try mkdir(base.appendingPathComponent("Reports 2"))  // another folder, another identity
        #expect(VanishedFolder.resolve(old, identity: identity).moved == nil)
    }

    @Test func aLinkToTheFolderIsNotTheFolder() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let old = base.appendingPathComponent("Reports")
        try mkdir(old)
        let identity = try #require(FileIdentity.of(at: old))
        try FileManager.default.removeItem(at: old)
        try mkdir(base.appendingPathComponent("elsewhere"))
        try FileManager.default.createSymbolicLink(
            atPath: base.appendingPathComponent("link").path, withDestinationPath: base.appendingPathComponent("elsewhere").path)
        #expect(VanishedFolder.renamedFolder(identity, in: base) == nil)
    }

    @Test func aFolderMovedToAnotherFolderIsOnlyLostAboveWhereItWas() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appendingPathComponent("A/x"))
        try mkdir(base.appendingPathComponent("B"))
        let old = base.appendingPathComponent("A/x")
        let identity = try #require(FileIdentity.of(at: old))
        try FileManager.default.moveItem(at: old, to: base.appendingPathComponent("B/x"))
        let resolution = VanishedFolder.resolve(old, identity: identity)
        #expect(resolution.moved == nil && resolution.ancestor.path == base.path + "/A")
    }

    /// X28 — a project's folder is renamed in a terminal while a tab is deep inside it.
    @Test func theFoldersAboveAreKnownToo() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let pane = base.appendingPathComponent("Projects/app/src")
        try mkdir(pane)
        let known = VanishedFolder.identities(of: pane)
        for folder in [pane, base.appendingPathComponent("Projects/app"), base.appendingPathComponent("Projects"), base] {
            #expect(known[folder.path] == FileIdentity.of(at: folder), "\(folder.path)")
        }
        #expect(known["/"] == nil)

        try FileManager.default.moveItem(at: base.appendingPathComponent("Projects"), to: base.appendingPathComponent("Work"))
        let resolution = VanishedFolder.resolve(pane, identity: known[pane.path])
        #expect(resolution.moved == nil && resolution.ancestor.path == base.path, "its own folder is not to be found beside where it was")
        let gone = VanishedFolder.goneFolder(pane, above: resolution.ancestor)
        let identity = try #require(known[gone.path])
        #expect(VanishedFolder.renamedFolder(identity, in: resolution.ancestor)?.path == base.path + "/Work")
        #expect(VanishedFolder.identities(of: pane).isEmpty, "nothing is known of a folder that is gone")
    }

    /// The root of every disk has the same inode, and a disk that comes may get the number of the one that went.
    @Test func theRootOfADiskIsNobody() {
        let inodes: [String: (Int32, UInt64)] = [
            "/Volumes/Backup/Photos/2026": (7, 40), "/Volumes/Backup/Photos": (7, 30), "/Volumes/Backup": (7, 2), "/Volumes": (1, 9),
        ]
        func known(_ path: String) -> [String] {
            VanishedFolder.identities(of: PathUtil.url(path)) { path in inodes[path].map { FileIdentity(device: $0.0, inode: $0.1) } }.keys.sorted()
        }
        #expect(known("/Volumes/Backup/Photos/2026") == ["/Volumes/Backup/Photos", "/Volumes/Backup/Photos/2026"])
        #expect(known("/Volumes/Backup/Photos") == ["/Volumes/Backup/Photos"])
        #expect(known("/Volumes/Backup") == ["/Volumes/Backup"], "a pane that shows the disk itself: as before")
        #expect(known("/Volumes") == ["/Volumes"] && known("/nowhere") == [])
    }

    @Test func aDiskThatIsGoneSendsThePaneHome() throws {
        let home = try makeBase()
        let volumes = try makeBase()
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: volumes)
        }
        let resolution = VanishedFolder.resolve(
            volumes.appendingPathComponent("Backup/Photos"), identity: nil, home: home, mountRoots: [volumes])
        #expect(resolution.ancestor.path == home.path, "the mount point says nothing about where the user was")
        // an ordinary survivor is not replaced by home
        try mkdir(volumes.appendingPathComponent("Backup"))
        #expect(
            VanishedFolder.resolve(volumes.appendingPathComponent("Backup/Photos"), identity: nil, home: home, mountRoots: [volumes]).ancestor
                .path == volumes.path + "/Backup")
    }

    @Test func theNoticeSaysWhatHappened() {
        let old = PathUtil.url("/Users/a/Reports")
        #expect(VanishedFolder.message(for: old, moved: nil) == "“Reports” was moved or deleted")
        #expect(VanishedFolder.message(for: old, moved: PathUtil.url("/Users/a/Reports 2026")) == "Followed “Reports” to “Reports 2026”")
    }

    @Test func theNoticeNamesTheFolderThatWentNotTheOneThePaneWasIn() {
        let ancestor = PathUtil.url("/Users/a/Projects")
        #expect(VanishedFolder.goneFolder(PathUtil.url("/Users/a/Projects/api/src/auth"), above: ancestor).path == "/Users/a/Projects/api")
        #expect(VanishedFolder.goneFolder(PathUtil.url("/Users/a/Projects/app"), above: ancestor).path == "/Users/a/Projects/app")
        // the pane went home because the disk is gone: it names its own folder
        #expect(VanishedFolder.goneFolder(PathUtil.url("/Volumes/Backup/Photos"), above: PathUtil.url("/Users/a")).path == "/Volumes/Backup/Photos")
        #expect(VanishedFolder.goneFolder(PathUtil.url("/Users/a/Projects"), above: ancestor).path == "/Users/a/Projects")
    }

    @Test func theSettleIsShortButNotInstant() {
        #expect(VanishedFolder.settleMilliseconds == 600)
        #expect(VanishedFolder.reviveAgainMilliseconds > VanishedFolder.settleMilliseconds)
    }
}
