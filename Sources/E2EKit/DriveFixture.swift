import Darwin
import Foundation

/// A drive of the test's own: a small HFS+ disk image, attached hidden from Finder (`-nobrowse`) at a folder of a fixture —
/// `/private/tmp/se-fixture-drive-<id>/Drive`. It stands in for a USB stick: plug it in (`attach`), write to it, `eject()` it.
///
///     let drive = try DriveFixture.attach()
///     defer { drive.delete() }
///     try "x".write(toFile: drive.path("report.txt"), atomically: true, encoding: .utf8)
///     #expect(drive.eject())        // a plain `hdiutil detach`: it fails while something keeps the drive busy
///
/// **A drive outlives the process that mounted it.** A test process that is killed mid-test (an agent stopped, a timeout) runs no
/// `defer`, so its image stayed mounted for good — and every later run, in every worktree, met a volume that looks exactly like its
/// own (same volume name, same files, same file IDs). So:
/// - every fixture keeps `<work>/owner.lock` locked (`flock`) for as long as it lives. The kernel drops that lock when the process
///   dies, however it dies, so "is the owner still there?" needs no process id (ids are reused) — only "can I take the lock?";
/// - `attach` first runs `sweepStale()`: a `se-fixture-drive-*` folder whose owner is gone and that is older than two minutes has its
///   image detached — a plain `hdiutil detach`, never forced — and is removed. One made before the lock existed (no `owner.lock`)
///   is nobody's for certain only after an hour (a test may wait 45 minutes for an e2e slot with its drive mounted);
/// - the volume name is unique per fixture unless the test asks for one (a test about look-alike drives does).
///
/// The sweep touches nothing but mounts below `/private/tmp/se-fixture-drive-*`: `isOurs(mountPoint:)` is asked before every detach.
public final class DriveFixture: @unchecked Sendable {
    /// The folders this type makes and sweeps: `/private/tmp/se-fixture-drive-<id>`.
    public static let folderPrefix = "se-fixture-drive-"
    static let root = "/private/tmp"
    static let lockName = "owner.lock"

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    /// The folder that holds the image, the mount point and the owner lock.
    public let work: Fixture
    /// Where the drive is mounted (`<work>/Drive`): the folder a pane opens, the path `hdiutil detach` takes.
    public let mountPoint: String
    public let volumeName: String

    private let state = NSLock()
    private var ownerFD: Int32
    private var mounted = true

    private init(work: Fixture, mountPoint: String, volumeName: String, ownerFD: Int32) {
        self.work = work
        self.mountPoint = mountPoint
        self.volumeName = volumeName
        self.ownerFD = ownerFD
    }

    /// Make an image of `megabytes` and mount it. `volumeName`: `nil` = one of its own (`SEDrive-<id>`); two fixtures given the same
    /// name and the same files are look-alikes — which is what a bookmark confuses (see `GetInfoLocator`).
    ///
    /// `fileSystem` is what `hdiutil create -fs` takes: `"HFS+"` (default), or `"MS-DOS FAT32"` for a memory stick's volume, which holds no file over 4 GiB − 1
    /// (a FAT volume name is at most 11 capitals, and it needs about 40 MB).
    public static func attach(volumeName: String? = nil, megabytes: Int = 4, fileSystem: String = "HFS+") throws -> DriveFixture {
        sweepStale()
        let work = try Fixture.make([:], prefix: String(folderPrefix.dropLast()))
        // the lock comes first: from here on the folder says whose it is
        let fd = open(work.path(lockName), O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if fd >= 0 { close(fd) }
            work.delete()
            throw Failure(description: "could not lock \(work.path(lockName)): \(String(cString: strerror(errno)))")
        }
        let name = volumeName ?? "SEDrive-\(work.name.suffix(8))"
        let image = work.path("drive.dmg"), mount = work.path("Drive")
        do {
            try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
            guard hdiutil(["create", "-size", "\(max(1, megabytes))m", "-fs", fileSystem, "-volname", name, "-layout", "NONE", image]) else {
                throw Failure(description: "hdiutil could not create \(image)")
            }
            // -nobrowse: the image never shows in Finder, on the desktop or in a sidebar
            guard hdiutil(["attach", "-nobrowse", "-mountpoint", mount, image]) else {
                throw Failure(description: "hdiutil could not attach \(image) at \(mount)")
            }
        } catch {
            close(fd)
            work.delete()
            throw error
        }
        return DriveFixture(work: work, mountPoint: mount, volumeName: name, ownerFD: fd)
    }

    public func path(_ relative: String) -> String { mountPoint + "/" + relative }

    public var isMounted: Bool { state.withLock { mounted } }

    /// Eject the drive as a user would: a plain `hdiutil detach`, which is refused while a program keeps the drive busy. `true` = gone.
    @discardableResult
    public func eject() -> Bool {
        guard isMounted else { return true }
        let gone = Self.hdiutil(["detach", mountPoint])
        if gone { state.withLock { mounted = false } }
        return gone
    }

    /// The end of the fixture: the drive goes whatever holds it (it is this test's own image, so this one detach may be forced),
    /// then the folder, then the lock. Call it in a `defer`.
    public func delete() {
        if isMounted {
            if !Self.hdiutil(["detach", mountPoint]) { Self.hdiutil(["detach", "-force", mountPoint]) }
            state.withLock { mounted = false }
        }
        // never remove the folder with the volume still in it: that would empty the drive instead
        if !Self.mountPoints().contains(where: { $0.hasPrefix(work.path + "/") }) { work.delete() }
        releaseOwnerLock()
    }

    /// What a killed test process leaves behind: the image stays mounted and nobody holds the owner lock any more. For the sweep's
    /// own tests — after this the fixture is `sweepStale`'s to clean up (or `delete()`'s).
    public func abandon() { releaseOwnerLock() }

    private func releaseOwnerLock() {
        state.withLock {
            guard ownerFD >= 0 else { return }
            flock(ownerFD, LOCK_UN)
            close(ownerFD)
            ownerFD = -1
        }
    }

    deinit { releaseOwnerLock() }

    // MARK: what a killed test left behind

    /// How old a drive folder must be before its owner being gone counts (the moment between "folder made" and "lock taken" is
    /// far shorter; a few minutes is the margin).
    public static let abandonedAfter: TimeInterval = 120
    /// A drive folder without an owner lock (made by a test from before the lock): nobody can say whose it is, so only its age
    /// counts — longer than the 45 minutes a test may wait for an e2e slot with its drive already mounted.
    public static let unmarkedAfter: TimeInterval = 3600

    /// Detach and remove the drives no test owns any more (see the type's comment). Returns the mount points it detached.
    /// `only`: look at this one work folder instead of all of them — the sweep's own tests pass their fixture, so that a test with
    /// a zero age never judges another worktree's drive.
    @discardableResult
    public static func sweepStale(
        abandonedAfter: TimeInterval = abandonedAfter, unmarkedAfter: TimeInterval = unmarkedAfter, only: String? = nil
    ) -> [String] {
        let fm = FileManager.default
        let names: [String]
        if let only {
            names = [(only as NSString).lastPathComponent]
        } else {
            names = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted()
        }
        var detached: [String] = []
        for name in names where name.hasPrefix(folderPrefix) && name.count > folderPrefix.count {
            let work = root + "/" + name
            guard let claim = claimIfAbandoned(work, abandonedAfter: abandonedAfter, unmarkedAfter: unmarkedAfter) else { continue }
            defer { if claim >= 0 { close(claim) } }  // closing drops the lock
            var clean = true
            for mount in mountPoints() where mount.hasPrefix(work + "/") && isOurs(mountPoint: mount) {
                if hdiutil(["detach", mount]) { detached.append(mount) } else { clean = false }  // busy: left for the next sweep
            }
            // with a volume still below it, removing the folder would empty that volume
            if clean, !mountPoints().contains(where: { $0.hasPrefix(work + "/") }) { try? fm.removeItem(atPath: work) }
        }
        return detached
    }

    /// The only mounts the sweep may detach: `/private/tmp/se-fixture-drive-<id>/<folder>`, spelled exactly so.
    public static func isOurs(mountPoint: String) -> Bool {
        let parts = mountPoint.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0].isEmpty, parts[1] == "private", parts[2] == "tmp" else { return false }
        guard parts[3].hasPrefix(folderPrefix), parts[3].count > folderPrefix.count else { return false }
        return !parts[4].isEmpty && parts[4] != "." && parts[4] != ".."
    }

    /// Is `work` nobody's? Answers the owner lock's descriptor, **held** (the caller closes it; two sweeps never clean one folder
    /// at the same time), `-1` for a folder that never had a lock and is old enough, `nil` for one that is in use, too young, or
    /// not a folder of this user at all.
    private static func claimIfAbandoned(_ work: String, abandonedAfter: TimeInterval, unmarkedAfter: TimeInterval) -> Int32? {
        var info = stat()
        guard lstat(work, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return nil }
        let age = Date().timeIntervalSince1970 - TimeInterval(info.st_birthtimespec.tv_sec)
        let fd = open(work + "/" + lockName, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            // no lock file (it lives beside the mount point, never inside the volume): a folder from before the lock
            return errno == ENOENT && age >= unmarkedAfter ? -1 : nil
        }
        guard age >= abandonedAfter, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil  // its test process is alive (or it was made a moment ago)
        }
        return fd
    }

    /// Where file systems are mounted right now (`getfsstat`: every mount, the hidden ones included).
    public static func mountPoints() -> [String] {
        let count = Int(getfsstat(nil, 0, MNT_NOWAIT))
        guard count > 0 else { return [] }
        let capacity = count + 8  // a volume may arrive between the two calls
        let buffer = UnsafeMutablePointer<statfs>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        let filled = Int(getfsstat(buffer, Int32(MemoryLayout<statfs>.stride * capacity), MNT_NOWAIT))
        guard filled > 0 else { return [] }
        return (0..<min(filled, capacity)).map { index in
            withUnsafeBytes(of: buffer[index].f_mntonname) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    /// Runs `hdiutil` with an argument array (never through a shell) and says whether it worked.
    @discardableResult
    static func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
