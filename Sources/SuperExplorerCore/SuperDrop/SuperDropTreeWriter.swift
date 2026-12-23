import Foundation

/// Writes the received tree into the working folder (NB4, rule book §9.10 rule 5). **Never builds a path by joining strings**: every folder is
/// made with `mkdirat` and every file opened with `openat(O_CREAT | O_EXCL | O_NOFOLLOW)` relative to a directory this writer itself opened
/// (`O_DIRECTORY | O_NOFOLLOW`), and a component is one name (the list was checked, it has no `/`). So nothing a list says can name a place
/// outside `root`, and nothing is ever replaced. Since NB5b it makes symbolic links (`symlinkat`, the target text as the list checked it, never followed)
/// and applies what a Mac keeps about an item (`SuperDropMacApplication`, rule book §12.7). NB8: the lines of one transfer write at the same time, each into its own slot, so
/// the descriptor tables are kept under a lock (a write itself runs outside it).
public final class SuperDropTreeWriter: @unchecked Sendable {
    public enum Failure: Error, Equatable { case cannotOpenRoot, cannotMake, cannotWrite }

    /// `O_RESOLVE_BENEATH` (macOS 15): the kernel itself refuses any lookup that leaves the directory. Extra, the names are single components anyway.
    private static let resolveBeneath: Int32 = 0x1000

    private let lock = NSLock()
    private var rootFD: Int32
    private var directories: [String: Int32] = [:]
    /// The file being written on each line (NB8: a transfer on several lines has one open file per line; slot 0 is the first line's, and everything that
    /// does not name a slot uses it).
    private var fileFDs: [Int: Int32] = [:]
    private static let cacheLimit = 64

    public init(root: URL) throws {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.cannotOpenRoot }
        rootFD = fd
    }

    deinit { close() }

    /// Make the folder `components` (its parent exists: the list says folders come first).
    public func makeFolder(_ components: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        let parent = try directory(Array(components.dropLast()))
        guard let name = components.last, mkdirat(parent, name, 0o755) == 0 else { throw Failure.cannotMake }
        // mark it as downloaded from outside (§10.5), through the fd of the folder just made
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 {
            SuperDropQuarantine.mark(fd: fd)
            Darwin.close(fd)
        }
    }

    /// Apply a folder's Mac data (its dates are right only once everything in it is made: call this last, children first).
    public func finishFolder(_ components: [String], applying application: SuperDropMacApplication) {
        lock.lock()
        defer { lock.unlock() }
        guard let fd = try? directory(components) else { return }
        application.apply(fd: fd, isFolder: true)
    }

    /// Make a symbolic link `components` pointing at `target` (the text as the list gave it; it is never followed or resolved). Its parent exists.
    public func makeLink(_ components: [String], target: String, applying application: SuperDropMacApplication? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        let parent = try directory(Array(components.dropLast()))
        guard let name = components.last, symlinkat(target, parent, name) == 0 else { throw Failure.cannotMake }
        if let application {
            let fd = openat(parent, name, O_RDONLY | O_SYMLINK | O_CLOEXEC)
            if fd >= 0 {
                application.apply(fd: fd, isFolder: false, isLink: true)
                Darwin.close(fd)
            }
        }
    }

    /// Make a small file `components` that stands for a link on a system that cannot make one (the Windows stand-in): `application` carries the stream with the target.
    public func makeLinkStandIn(_ components: [String], applying application: SuperDropMacApplication) throws {
        try beginFile(components)
        finishFile(applying: application)
    }

    /// Open file `components` for writing (created now; fails if anything has the name).
    public func beginFile(_ components: [String], slot: Int = 0) throws {
        lock.lock()
        defer { lock.unlock() }
        endFileQuietly(slot)
        let parent = try directory(Array(components.dropLast()))
        guard let name = components.last else { throw Failure.cannotMake }
        let fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | Self.resolveBeneath, 0o644)
        guard fd >= 0 else { throw Failure.cannotMake }
        fileFDs[slot] = fd
    }

    /// Open file `components` again to continue it (NB6, rule book §13.4): the file this writer's earlier run made in the working place — never a file that was
    /// not made by it, because the working place is ours alone — is cut (or, when it is missing, made) so that exactly `length` bytes of it are kept, and the next
    /// write goes after them. Still `O_NOFOLLOW` and beneath the root: a link planted where the file was is refused. `length` 0 = start the file over.
    public func resumeFile(_ components: [String], keeping length: Int64, slot: Int = 0) throws {
        lock.lock()
        defer { lock.unlock() }
        endFileQuietly(slot)
        let parent = try directory(Array(components.dropLast()))
        guard let name = components.last else { throw Failure.cannotMake }
        var fd = openat(parent, name, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | Self.resolveBeneath, 0o644)
        if fd < 0, errno == EACCES {
            // a file that was finished (and made read-only by its Mac data) before the record caught up: it is ours, make it writable again
            _ = fchmodat(parent, name, 0o644, AT_SYMLINK_NOFOLLOW)
            fd = openat(parent, name, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | Self.resolveBeneath, 0o644)
        }
        guard fd >= 0 else { throw Failure.cannotMake }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= length, ftruncate(fd, off_t(length)) == 0,
            lseek(fd, off_t(length), SEEK_SET) == off_t(length)
        else {
            Darwin.close(fd)
            throw Failure.cannotWrite
        }
        fileFDs[slot] = fd
    }

    /// Take away what is held of file `components` (a file the receiver will not take after all, §13.6). A missing file is fine.
    public func removeFile(_ components: [String]) {
        lock.lock()
        defer { lock.unlock() }
        guard let parent = try? directory(Array(components.dropLast())), let name = components.last else { return }
        unlinkat(parent, name, 0)
    }

    /// The first `count` bytes of file `components`, fed to `update` (the hash of what a continued file already holds). Reads through a descriptor of its own.
    public func readBack(_ components: [String], count: Int64, into update: (Data) -> Void) throws {
        lock.lock()
        let parentFD = try? directory(Array(components.dropLast()))
        var fd: Int32 = -1
        if let parentFD, let name = components.last { fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | Self.resolveBeneath) }
        lock.unlock()
        guard parentFD != nil, components.last != nil else { throw Failure.cannotMake }
        guard fd >= 0 else { throw Failure.cannotWrite }
        defer { Darwin.close(fd) }
        var remaining = count
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while remaining > 0 {
            let want = Int(min(Int64(buffer.count), remaining))
            let got = Darwin.read(fd, &buffer, want)
            if got < 0 {
                if errno == EINTR { continue }
                throw Failure.cannotWrite
            }
            if got == 0 { throw Failure.cannotWrite }  // shorter than what was promised
            update(Data(buffer[0..<got]))
            remaining -= Int64(got)
        }
    }

    /// What is written so far is on the disk (not only in the system's cache): the point from which a continued transfer may start (rule book §13.5).
    public func sync() {
        lock.lock()
        let fds = Array(fileFDs.values)
        lock.unlock()
        for fd in fds { fsync(fd) }
    }

    /// Fsync each finished file when set (a transfer that can be continued): a file the record calls whole must be whole after a power cut. Off for a transfer that cannot.
    public var durable = false

    public func write(_ data: Data, slot: Int = 0) throws {
        try data.withUnsafeBytes { try write(bytes: $0, slot: slot) }
    }

    /// Write `buffer` to the file open in `slot` (NB8: no copy of a frame's bytes on their way to the disk).
    public func write(bytes buffer: UnsafeRawBufferPointer, slot: Int = 0) throws {
        lock.lock()
        let held = fileFDs[slot]
        lock.unlock()
        guard let fileFD = held else { throw Failure.cannotWrite }
        var offset = 0
        while offset < buffer.count {
            let written = Darwin.write(fileFD, buffer.baseAddress! + offset, buffer.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                throw Failure.cannotWrite
            }
            offset += written
        }
    }

    /// The file is complete: apply its Mac data (§12.7), mark it (§10.5) and close it.
    public func finishFile(applying application: SuperDropMacApplication? = nil, slot: Int = 0) {
        lock.lock()
        let held = fileFDs[slot]
        fileFDs[slot] = nil
        lock.unlock()
        guard let fileFD = held else { return }
        if let application { application.apply(fd: fileFD, isFolder: false) }
        SuperDropQuarantine.mark(fd: fileFD)
        if durable { fsync(fileFD) }
        Darwin.close(fileFD)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        for slot in Array(fileFDs.keys) { endFileQuietly(slot) }
        for fd in directories.values { Darwin.close(fd) }
        directories = [:]
        // closed once: a second close of a number the system has handed out again would close somebody else's descriptor
        if rootFD >= 0 {
            Darwin.close(rootFD)
            rootFD = -1
        }
    }

    private func endFileQuietly(_ slot: Int = 0) {
        if let fd = fileFDs[slot] {
            Darwin.close(fd)
            fileFDs[slot] = nil
        }
    }

    /// The fd of the folder `components` below the root, opened from its parent (cached; the cache is small and starts over when full).
    private func directory(_ components: [String]) throws -> Int32 {
        guard rootFD >= 0 else { throw Failure.cannotOpenRoot }
        if components.isEmpty { return rootFD }
        let key = components.joined(separator: "/")
        if let fd = directories[key] { return fd }
        let parent = try directory(Array(components.dropLast()))
        let fd = openat(parent, components[components.count - 1], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.cannotMake }
        if directories.count >= Self.cacheLimit {
            for cached in directories.values { Darwin.close(cached) }
            directories = [:]
        }
        directories[key] = fd
        return fd
    }
}
