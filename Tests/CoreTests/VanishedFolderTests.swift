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
