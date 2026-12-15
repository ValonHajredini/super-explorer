import Foundation

/// Extracting a ZIP archive, in two steps that never mix:
///
/// 1. **`plan`** reads the table of contents and refuses the archive as a whole — before a single byte is written — when any entry
///    could land outside the folder (`../evil`, `/etc/x`, a NUL in a name), runs through a symbolic link the archive itself makes,
///    is a symbolic link that points out, is password-protected, or uses a method this reader does not know. The names it checks are
///    the names it later writes: both come from the central directory, so no second parser can disagree with the first.
/// 2. **`write`** unpacks into a fresh folder, with every folder opened by `openat(…, O_NOFOLLOW)` from a descriptor of the root — so even
///    a folder swapped for a link while it runs (or a case the planner missed) cannot lead out; files are made with `O_EXCL`.
///
/// Why our own and not `ditto -x -k` (the other candidate): `ditto` reads the archive from the *local* headers, our check would have
/// to read it from the *central* directory — two parsers that can be made to disagree (a differential, the classic way past an
/// "is this safe?" check); it cannot be told to refuse a link that points out, and it reports neither bytes nor a cancel. Reading a
/// ZIP is a few fixed-size records; the system's `zlib` does the one hard part.
public enum ZipExtractor {
    /// One entry, checked and ready to be written.
    public struct Item: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case directory, file, symlink(target: String) }
        /// The path below the extraction root.
        public var components: [String]
        public var kind: Kind
        public var entry: ZipEntry
    }

    /// What `plan` found out: the checked entries and where they go.
    public struct Plan: Sendable, Equatable {
        public var items: [Item]
        /// The name the extracted folder first asks for: the archive's only top-level folder, or the archive's own name.
        public var folderName: String
        /// The archive holds exactly one top-level folder and that folder IS the result (`fonts.zip` holding `fonts/…` → `fonts`,
        /// never `fonts/fonts`); otherwise a new folder named after the archive holds everything.
        public var isLoneFolder: Bool
        /// Bytes the files will take when unpacked, and how many files and links there are (progress and the free-space check).
        public var totalBytes: UInt64
        public var fileCount: Int
    }

    /// The folder name for an archive with several top-level items: `fonts.zip` → `fonts`, `Site.v2.zip` → `Site.v2`.
    public static func folderName(forArchive name: String) -> String {
        let ext = (name as NSString).pathExtension
        var base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        base = base.trimmingCharacters(in: .whitespaces)
        if base.isEmpty || base.hasPrefix(".") { return String(localized: "Archive") }
        return base
    }

    /// The most symbolic links one archive may hold: each one's target is read (up to 4 KB) and kept before anything is written.
    static let linkLimit = 100_000

    // MARK: planning

    public static func plan(_ source: any ZipByteSource, archiveName: String, tracker: TransferTracker? = nil) throws -> Plan {
        let all = try ZipReader.readAll(source).filter { !$0.isMacMetadata }

        var items: [Item] = []
        items.reserveCapacity(all.count)
        var linkCount = 0
        for (number, entry) in all.enumerated() {
            if number & 255 == 0 { try tracker?.throwIfCancelled() }
            if entry.isEncrypted { throw ZipError.encrypted(entry.name) }
            if !entry.isDirectory, entry.method != 0, entry.method != 8 {
                throw ZipError.unsupportedMethod(method: entry.method, entry: entry.name)
            }
            switch ZipPaths.components(of: entry.name) {
            case .failure(let reason):
                throw ZipError.unsafe(entry: entry.name, reason: reason)
            case .success(let components):
                if components.isEmpty { continue }  // "./"
                if components.count > ZipPaths.depthLimit || components.joined(separator: "/").utf8.count > ZipPaths.lengthLimit {
                    throw failure(entry.name, ENAMETOOLONG)
                }
                if entry.isDirectory {
                    items.append(Item(components: components, kind: .directory, entry: entry))
                } else if entry.isSymlink {
                    linkCount += 1
                    if linkCount > linkLimit { throw ZipError.tooManyEntries(linkLimit) }
                    // a link's target is its data: small, read now so the whole archive can be judged before anything is written. A target
                    // no path can hold could not be made anyway, and judging one costs the square of its length
                    if entry.size >= UInt64(PATH_MAX) { throw failure(entry.name, ENAMETOOLONG) }
                    let data = try ZipEntryData.bytes(of: entry, from: source, limit: Int(PATH_MAX))
                    let target = String(decoding: data, as: UTF8.self)
                    items.append(Item(components: components, kind: .symlink(target: target), entry: entry))
                } else {
                    items.append(Item(components: components, kind: .file, entry: entry))
                }
            }
        }

        try refuseSharedData(items)

        // every link of the archive, and what each may point at
        var links = Set<String>()
        var kinds: [String: Bool] = [:]  // key → is a link, to catch a name used for both
        for item in items {
            let key = ZipPaths.key(item.components)
            let isLink: Bool = { if case .symlink = item.kind { return true } else { return false } }()
            if let known = kinds[key], known != isLink {
                throw ZipError.unsafe(entry: item.entry.name, reason: .writesThroughLink)
            }
            kinds[key] = isLink
            if isLink { links.insert(key) }
        }
        // the lone top-level folder rule (what Finder's Archive Utility and Hap do). The names are compared exactly: `Fonts/` next to
        // `fonts/` is two folders on a case-sensitive volume, and only one of them would be kept.
        var tops = Set<String>()
        var topIsFolder = true
        for item in items {
            tops.insert(item.components[0])
            if item.components.count == 1, item.kind != .directory { topIsFolder = false }
        }
        let loneName = tops.count == 1 ? tops.first : nil
        let isLone = loneName != nil && topIsFolder && !(loneName!.hasPrefix("."))

        for (number, item) in items.enumerated() {
            if number & 255 == 0 { try tracker?.throwIfCancelled() }
            if !links.isEmpty, ZipPaths.runsThroughLink(item.components, links: links) {
                throw ZipError.unsafe(entry: item.entry.name, reason: .writesThroughLink)
            }
            if case .symlink(let target) = item.kind,
                let reason = ZipPaths.linkProblem(target: target, link: item.components, links: links, floor: isLone ? 1 : 0)
            {
                throw ZipError.unsafe(entry: item.entry.name, reason: reason)
            }
        }

        var bytes: UInt64 = 0
        var files = 0
        for item in items where item.kind != .directory {
            if item.kind == .file { bytes = ZipSizes.add(bytes, item.entry.size) }  // a link's few bytes are no transfer
            files += 1
        }
        return Plan(
            items: items, folderName: isLone ? loneName! : folderName(forArchive: archiveName), isLoneFolder: isLone, totalBytes: bytes,
            fileCount: files)
    }

    /// No two files may claim the same bytes of the archive: a few kilobytes listed a thousand times over unpack to a thousand times
    /// their size (an overlapping "zip bomb"), and only the free space would stop it. No archiver writes one. A data's start is at least
    /// its local header's 30 bytes on, so this never refuses entries that merely follow each other.
    private static func refuseSharedData(_ items: [Item]) throws {
        let spans = items.filter { $0.kind != .directory }.map { ($0.entry.localHeaderOffset, $0.entry.packedSize, $0.entry.name) }
            .sorted { $0.0 < $1.0 }
        for (first, second) in zip(spans, spans.dropFirst()) where second.0 < ZipSizes.add(ZipSizes.add(first.0, 30), first.1) {
            throw ZipError.damaged("“\(second.2)” shares its data with another entry")
        }
    }

    // MARK: writing

    /// Unpack `plan` into the existing, empty folder `holder`. Answers the folder that holds the result (`holder/<folderName>`).
    /// Stops with `TransferCancelled` when `tracker` is cancelled; whatever was written stays for the caller to remove with `holder`.
    /// `quarantine` is the archive's own `com.apple.quarantine` value: every file and folder made gets it, so what came out of a
    /// downloaded archive is still a download to Gatekeeper (as with Archive Utility and `ditto`).
    public static func write(
        _ plan: Plan, from source: any ZipByteSource, into holder: URL, tracker: TransferTracker?, quarantine: [UInt8]? = nil
    ) throws -> URL {
        let rootFd = open(holder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFd >= 0 else { throw ZipError.cannotWrite(entry: holder.lastPathComponent, message: String(cString: strerror(errno)), diskFull: false) }
        defer { close(rootFd) }

        let result = holder.appendingPathComponent(plan.folderName, isDirectory: true)
        var baseFd = rootFd
        if !plan.isLoneFolder {
            guard mkdirat(rootFd, plan.folderName, 0o777) == 0 else { throw failure(plan.folderName, errno) }
            baseFd = openat(rootFd, plan.folderName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard baseFd >= 0 else { throw failure(plan.folderName, errno) }
            mark(baseFd, quarantine: quarantine)
        }
        defer { if baseFd != rootFd { close(baseFd) } }

        let walker = Walker(base: baseFd, onCreate: { mark($0, quarantine: quarantine) })
        defer { walker.release() }
        var finals: [(components: [String], mode: UInt16?, modified: Date?)] = []

        tracker?.setTotals(bytes: Int64(clamping: plan.totalBytes), files: plan.fileCount)
        for item in plan.items {
            try tracker?.throwIfCancelled()
            let name = item.entry.name
            switch item.kind {
            case .directory:
                _ = try walker.directory(item.components[...], create: true, entry: name)
                finals.append((item.components, item.entry.unixMode, item.entry.modified))
            case .symlink(let target):
                let parent = try walker.directory(item.components.dropLast(), create: true, entry: name)
                let leaf = item.components[item.components.count - 1]
                try removeEarlier(leaf, in: parent, entry: name)
                guard symlinkat(target, parent, leaf) == 0 else { throw failure(name, errno) }
                tracker?.fileFinished()
            case .file:
                let parent = try walker.directory(item.components.dropLast(), create: true, entry: name)
                let leaf = item.components[item.components.count - 1]
                try removeEarlier(leaf, in: parent, entry: name)
                tracker?.setCurrent(leaf)
                let fd = openat(parent, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw failure(name, errno) }
                defer { close(fd) }
                try ZipEntryData.stream(item.entry, from: source, tracker: tracker) { bytes in
                    var done = 0
                    while done < bytes.count {
                        let n = Darwin.write(fd, bytes.baseAddress! + done, bytes.count - done)
                        if n < 0 {
                            if errno == EINTR { continue }
                            throw failure(name, errno)
                        }
                        done += n
                    }
                }
                mark(fd, quarantine: quarantine)  // while the file is still ours to write
                // never writable by others, and never setuid / setgid / sticky, whatever the archive says
                let stored = item.entry.unixMode.map { UInt16($0 & 0o755) }
                fchmod(fd, mode_t((stored ?? 0o644) | 0o400))
                if let date = item.entry.modified { setTimes(fd, date) }
                tracker?.fileFinished()
            }
        }
        try verifyLinks(plan, under: baseFd)
        // folders last: writing inside one changes its date, and a read-only folder could not be filled
        for final in finals.reversed() {
            guard let fd = try? walker.directory(final.components[...], create: false, entry: "") else { continue }
            if let mode = final.mode { fchmod(fd, mode_t((mode & 0o755) | 0o700)) }
            if let date = final.modified { setTimes(fd, date) }
        }
        return result
    }

    // MARK: details

    /// The links again, now that they are on disk: walked the way the kernel would, so that however the volume compares names (the
    /// planner's folding is its best guess) a link never climbs above the extracted folder and never passes through another link.
    static func verifyLinks(_ plan: Plan, under base: Int32) throws {
        let floor = plan.isLoneFolder ? 1 : 0
        for item in plan.items {
            guard case .symlink(let target) = item.kind else { continue }
            let out = ZipError.unsafe(entry: item.entry.name, reason: .linkPointsOut(target: target))
            var stack = Array(item.components.dropLast())
            let parts = target.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
            for (index, part) in parts.enumerated() {
                if part == ".." {
                    guard stack.count > floor else { throw out }
                    stack.removeLast()
                } else {
                    stack.append(String(part))
                    // every earlier part was checked, so only this one can be a link on the way
                    var info = stat()
                    if index < parts.count - 1, fstatat(base, stack.joined(separator: "/"), &info, AT_SYMLINK_NOFOLLOW) == 0,
                        (info.st_mode & S_IFMT) == S_IFLNK
                    {
                        throw out
                    }
                }
            }
        }
    }

    private static func mark(_ fd: Int32, quarantine: [UInt8]?) {
        guard let quarantine else { return }
        _ = quarantine.withUnsafeBytes { fsetxattr(fd, quarantineAttribute, $0.baseAddress, $0.count, 0, 0) }  // a volume without attributes keeps none
    }

    static let quarantineAttribute = "com.apple.quarantine"

    /// The quarantine value of a file, or nil when it has none.
    static func quarantine(of url: URL) -> [UInt8]? {
        var value = [UInt8](repeating: 0, count: 4096)
        let length = getxattr(url.path, quarantineAttribute, &value, value.count, 0, 0)
        return length > 0 ? Array(value.prefix(length)) : nil
    }

    /// An earlier entry of the same name in the same folder is replaced (the later one is what the archive leaves, as with `unzip`).
    private static func removeEarlier(_ leaf: String, in parent: Int32, entry: String) throws {
        var info = stat()
        guard fstatat(parent, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return }
        if (info.st_mode & S_IFMT) == S_IFDIR { throw ZipError.damaged("“\(entry)” is both a folder and a file") }
        guard unlinkat(parent, leaf, 0) == 0 else { throw failure(entry, errno) }
    }

    private static func setTimes(_ fd: Int32, _ date: Date) {
        let seconds = date.timeIntervalSince1970
        let stamp = timespec(tv_sec: Int(seconds.rounded(.down)), tv_nsec: 0)
        var times = [stamp, stamp]
        futimens(fd, &times)
    }

    static func failure(_ entry: String, _ code: Int32) -> ZipError {
        .cannotWrite(entry: entry, message: String(cString: strerror(code)), diskFull: code == ENOSPC || code == EDQUOT)
    }

    /// Opens the folders of a path one component at a time, each with `O_NOFOLLOW` relative to the one before — never by a path
    /// string — and remembers the last one: archives list a folder's files together.
    private final class Walker {
        let base: Int32
        private let onCreate: (Int32) -> Void
        private var cachedPath: [String] = []
        private var cachedFd: Int32 = -1

        init(base: Int32, onCreate: @escaping (Int32) -> Void) {
            self.base = base
            self.onCreate = onCreate
        }

        func release() {
            if cachedFd >= 0 { close(cachedFd) }
            cachedFd = -1
        }

        /// The descriptor of the folder at `path` below the base (made when `create`). Valid until the next call.
        func directory(_ path: ArraySlice<String>, create: Bool, entry: String) throws -> Int32 {
            let components = Array(path)
            if components.isEmpty { return base }
            if components == cachedPath, cachedFd >= 0 { return cachedFd }
            var fd = base
            var start = 0
            if cachedFd >= 0, components.starts(with: cachedPath) {
                fd = cachedFd
                start = cachedPath.count
            }
            var opened: Int32 = -1  // the last one we opened ourselves
            defer { if opened >= 0 && opened != fd { close(opened) } }
            var current = fd
            for index in start..<components.count {
                var next = openat(current, components[index], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if next < 0, errno == ENOENT, create {
                    if mkdirat(current, components[index], 0o777) != 0, errno != EEXIST { throw ZipExtractor.failure(entry, errno) }
                    next = openat(current, components[index], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    if next >= 0 { onCreate(next) }
                }
                if next < 0 {
                    let code = errno
                    if opened >= 0, opened != fd { close(opened) }
                    opened = -1
                    switch code {
                    case ELOOP: throw ZipError.unsafe(entry: entry, reason: .writesThroughLink)
                    case ENOTDIR: throw ZipError.damaged("“\(components[index])” is both a file and a folder")
                    case ENOENT: throw ZipError.damaged("“\(entry)” has no folder to go in")
                    default: throw ZipExtractor.failure(entry, code)
                    }
                }
                if opened >= 0 { close(opened) }
                opened = next
                current = next
            }
            // `opened` is the answer: it becomes the cached one
            if cachedFd >= 0, cachedFd != opened { close(cachedFd) }
            cachedFd = opened
            cachedPath = components
            opened = -1
            return cachedFd
        }
    }
}
