import Foundation

/// Writes the received tree into the working folder (NB4, rule book §9.10 rule 5). **Never builds a path by joining strings**: every folder is
/// made with `mkdirat` and every file opened with `openat(O_CREAT | O_EXCL | O_NOFOLLOW)` relative to a directory this writer itself opened
/// (`O_DIRECTORY | O_NOFOLLOW`), and a component is one name (the list was checked, it has no `/`). So nothing a list says can name a place
/// outside `root`, and nothing is ever replaced. The writer makes no link. Confined to one queue (the line's).
public final class SuperDropTreeWriter: @unchecked Sendable {
    public enum Failure: Error, Equatable { case cannotOpenRoot, cannotMake, cannotWrite }

    /// `O_RESOLVE_BENEATH` (macOS 15): the kernel itself refuses any lookup that leaves the directory. Extra, the names are single components anyway.
    private static let resolveBeneath: Int32 = 0x1000

    private var rootFD: Int32
    private var directories: [String: Int32] = [:]
    private var fileFD: Int32 = -1
    private static let cacheLimit = 64

    public init(root: URL) throws {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.cannotOpenRoot }
        rootFD = fd
    }

    deinit { close() }

    /// Make the folder `components` (its parent exists: the list says folders come first).
    public func makeFolder(_ components: [String]) throws {
        let parent = try directory(Array(components.dropLast()))
        guard let name = components.last, mkdirat(parent, name, 0o755) == 0 else { throw Failure.cannotMake }
        // mark it as downloaded from outside (§10.5), through the fd of the folder just made
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 {
            SuperDropQuarantine.mark(fd: fd)
            Darwin.close(fd)
        }
    }

    /// Open file `components` for writing (created now; fails if anything has the name).
    public func beginFile(_ components: [String]) throws {
        endFileQuietly()
        let parent = try directory(Array(components.dropLast()))
        guard let name = components.last else { throw Failure.cannotMake }
        let fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | Self.resolveBeneath, 0o644)
        guard fd >= 0 else { throw Failure.cannotMake }
        fileFD = fd
    }

    public func write(_ data: Data) throws {
        guard fileFD >= 0 else { throw Failure.cannotWrite }
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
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
    }

    /// The file is complete: mark it (§10.5) and close it.
    public func finishFile() {
        guard fileFD >= 0 else { return }
        SuperDropQuarantine.mark(fd: fileFD)
        Darwin.close(fileFD)
        fileFD = -1
    }

    public func close() {
        endFileQuietly()
        for fd in directories.values { Darwin.close(fd) }
        directories = [:]
        // closed once: a second close of a number the system has handed out again would close somebody else's descriptor
        if rootFD >= 0 {
            Darwin.close(rootFD)
            rootFD = -1
        }
    }

    private func endFileQuietly() {
        if fileFD >= 0 {
            Darwin.close(fileFD)
            fileFD = -1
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
