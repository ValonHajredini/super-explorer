import E2EKit
import Foundation
import Testing

/// FLK — the drive fixture cleans up after a test process that was killed. No app is launched: these tests mount real disk images
/// (`DriveFixture`) and look at the mount table. Every sweep here is told `only:` its own fixture, so a zero age never judges a
/// drive that belongs to a test running in another worktree.
@Suite("FLK · A drive a killed test left mounted is detached, a drive in use is left alone", .serialized)
struct FLK_DriveFixtureTests {
    static func isMounted(_ drive: DriveFixture) -> Bool { DriveFixture.mountPoints().contains(drive.mountPoint) }
    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    @Test("A drive whose test process is gone is detached and its folder removed — but not before it is a few minutes old")
    func anAbandonedDriveIsSweptOnceItIsOldEnough() throws {
        let drive = try DriveFixture.attach()
        defer { drive.delete() }
        try "x".write(toFile: drive.path("report.txt"), atomically: true, encoding: .utf8)
        #expect(Self.isMounted(drive))
        #expect(drive.volumeName.hasPrefix("SEDrive-") && drive.volumeName.count > 8, "a volume name of its own: \(drive.volumeName)")

        drive.abandon()  // what a killed process leaves: mounted, and nobody holds the owner lock
        // young: its owner may be between "folder made" and "lock taken"
        #expect(DriveFixture.sweepStale(only: drive.work.path).isEmpty)
        #expect(Self.isMounted(drive) && Self.exists(drive.path("report.txt")), "a drive made a moment ago is left alone")

        #expect(DriveFixture.sweepStale(abandonedAfter: 0, only: drive.work.path) == [drive.mountPoint])
        #expect(!Self.isMounted(drive), "the image is detached")
        #expect(!Self.exists(drive.work.path), "and its folder — image, mount point, lock — is gone")
    }

    @Test("A drive whose test is still running is never touched, however old it is")
    func aDriveInUseIsLeftAlone() throws {
        let drive = try DriveFixture.attach()
        defer { drive.delete() }
        try "x".write(toFile: drive.path("report.txt"), atomically: true, encoding: .utf8)
        #expect(DriveFixture.sweepStale(abandonedAfter: 0, unmarkedAfter: 0, only: drive.work.path).isEmpty)
        #expect(Self.isMounted(drive) && Self.exists(drive.path("report.txt")))
        // ejected by the test, folder still there, owner alive: still not the sweep's
        #expect(drive.eject())
        #expect(DriveFixture.sweepStale(abandonedAfter: 0, unmarkedAfter: 0, only: drive.work.path).isEmpty)
        #expect(Self.exists(drive.work.path))
        drive.delete()
        #expect(!Self.exists(drive.work.path))
    }

    /// The fixture as it was before the owner lock: nobody can tell whose it is, so only a long time makes it stale.
    @Test("A drive folder without an owner lock is only stale after an hour")
    func aDriveFromBeforeTheLockIsSweptByAgeAlone() throws {
        let drive = try DriveFixture.attach()
        defer { drive.delete() }
        drive.abandon()
        try FileManager.default.removeItem(atPath: drive.work.path("owner.lock"))
        #expect(DriveFixture.sweepStale(abandonedAfter: 0, only: drive.work.path).isEmpty, "not an hour old")
        #expect(Self.isMounted(drive))
        #expect(DriveFixture.sweepStale(abandonedAfter: 0, unmarkedAfter: 0, only: drive.work.path) == [drive.mountPoint])
        #expect(!Self.isMounted(drive) && !Self.exists(drive.work.path))
    }

    @Test("A drive that is busy is not forced off: it stays, folder and all, for the next sweep")
    func aBusyAbandonedDriveIsNotForced() throws {
        let drive = try DriveFixture.attach()
        defer { drive.delete() }
        try "x".write(toFile: drive.path("report.txt"), atomically: true, encoding: .utf8)
        let busy = try #require(FileHandle(forReadingAtPath: drive.path("report.txt")))  // an open file keeps a volume busy
        drive.abandon()
        #expect(DriveFixture.sweepStale(abandonedAfter: 0, only: drive.work.path).isEmpty, "a plain detach is refused")
        #expect(Self.isMounted(drive) && Self.exists(drive.path("report.txt")), "nothing was removed from the drive")
        try busy.close()
        #expect(DriveFixture.sweepStale(abandonedAfter: 0, only: drive.work.path) == [drive.mountPoint])
        #expect(!Self.exists(drive.work.path))
    }

    @Test("The sweep's reach: mounts below /private/tmp/se-fixture-drive-* and nothing else")
    func onlyOurMountsAreOurs() {
        #expect(DriveFixture.isOurs(mountPoint: "/private/tmp/se-fixture-drive-1a2b3c4d/Drive"))
        for foreign in [
            "/", "/Volumes/Backup", "/System/Volumes/Data", "/private/tmp", "/private/tmp/se-fixture-drive-1a2b3c4d",
            "/private/tmp/se-fixture-drive-/Drive", "/private/tmp/se-fixture-1a2b3c4d/Drive", "/private/tmp/se-D1-mnt-1a2b3c",
            "/private/tmp/se-fixture-drive-1a2b3c4d/..", "/private/tmp/se-fixture-drive-1a2b3c4d/Drive/deeper",
            "/tmp/se-fixture-drive-1a2b3c4d/Drive", "/Volumes/se-fixture-drive-1a2b3c4d/Drive", "private/tmp/se-fixture-drive-1a2b3c4d/Drive",
            "/private/tmp/../tmp/se-fixture-drive-1a2b3c4d/Drive", "/private/tmp/se-fixture-drive-1a2b3c4d/",
        ] {
            #expect(!DriveFixture.isOurs(mountPoint: foreign), "\(foreign)")
        }
        #expect(DriveFixture.mountPoints().contains("/"), "the mount table is read")
    }
}
