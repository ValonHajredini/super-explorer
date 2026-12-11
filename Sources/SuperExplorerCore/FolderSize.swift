import Darwin
import Foundation

/// What a folder holds, counted by walking it: the numbers Get Info's Size line shows ("1.2 GB on disk (3,412 items)").
public struct FolderTotals: Sendable, Equatable {
    /// Files, links and folders inside (not the folder itself) — Finder's "items".
    public var items = 0
    /// The bytes of every file's data, as `ls -l` would add them up (Finder's "(1,234,567 bytes)").
    public var logicalBytes: Int64 = 0
    /// What the folder takes on the disk: allocated blocks of everything inside (and the folder itself), a hard-linked file once.
    /// Compressed and sparse files weigh what they really occupy.
    public var allocatedBytes: Int64 = 0
    /// Folders the walk was not allowed to read (their contents are not in the numbers).
    public var unreadableFolders = 0

    public init() {}
    public init(items: Int, logicalBytes: Int64, allocatedBytes: Int64, unreadableFolders: Int = 0) {
        self.items = items
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.unreadableFolders = unreadableFolders
    }

    /// Some of the folder could not be read, so the numbers are a floor.
    public var isPartial: Bool { unreadableFolders > 0 }
}

/// Walks a folder and everything below it with `fts(3)` — one `lstat` per entry, nothing followed (a link counts as the link), nothing
/// outside the folder's own volume. Blocking: call it off the main thread (`@concurrent`), poll `isCancelled` to stop it.
///
/// **The app's one folder walker** — the walk behind Get Info's live folder size and the summary window's total. FS1 (the list's
/// Size column, the disk card, the status bar's `FolderSizeSource`) measures with it too; never write a second one.
public enum FolderSize {
    /// `nil` when `isCancelled` said so. `progress` hears the running totals about every `progressInterval` seconds (and never
    /// after the walk is over): the window shows "Calculating… 1,234 items" from it. A folder that cannot be opened at all
    /// answers a total with `unreadableFolders == 1`.
    public static func measure(
        _ folder: URL, progressInterval: TimeInterval = 0.15,
        isCancelled: () -> Bool = { false }, progress: (FolderTotals) -> Void = { _ in }
    ) -> FolderTotals? {
        var totals = FolderTotals()
        guard let root = strdup(folder.path) else { return totals }
        defer { free(root) }
        var roots: [UnsafeMutablePointer<CChar>?] = [root, nil]
        // FTS_PHYSICAL: links are entries, not what they point to; FTS_COMFOLLOW only for the folder we were handed;
        // FTS_NOCHDIR: never change the process's working directory (we are one thread of many); FTS_XDEV: stay on this volume
        let options = Int32(FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR | FTS_XDEV)
        guard let stream = fts_open(&roots, options, nil) else {
            totals.unreadableFolders = 1
            return totals
        }
        defer { fts_close(stream) }

        var seenLinks = Set<FileIdentity>()
        var sinceCheck = 0
        var lastReport = Date.timeIntervalSinceReferenceDate
        while let entry = fts_read(stream) {
            sinceCheck += 1
            if sinceCheck >= 64 {
                sinceCheck = 0
                if isCancelled() { return nil }
                let now = Date.timeIntervalSinceReferenceDate
                if now - lastReport >= progressInterval {
                    lastReport = now
                    progress(totals)
                }
            }
            let record = entry.pointee
            let isRoot = record.fts_level == 0
            switch Int32(record.fts_info) {
            case FTS_D:
                if !isRoot { totals.items += 1 }
                add(record.fts_statp, to: &totals, seen: &seenLinks, countsData: false)
            case FTS_DP:
                break  // the same folder again, after its contents
            case FTS_DNR, FTS_ERR:
                // a folder fts could not open comes back a second time (after its FTS_D, which counted it) with this flag
                if S_ISDIR(record.fts_statp?.pointee.st_mode ?? 0) || isRoot { totals.unreadableFolders += 1 }
            case FTS_NS, FTS_NSOK:
                // the folder itself is not there, or something vanished while we walked (counted, size unknown)
                if isRoot { totals.unreadableFolders += 1 } else { totals.items += 1 }
            default:  // FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT
                if !isRoot { totals.items += 1 }
                add(record.fts_statp, to: &totals, seen: &seenLinks, countsData: true)
            }
        }
        return isCancelled() ? nil : totals
    }

    private struct FileIdentity: Hashable {
        let device: Int32
        let inode: UInt64
    }

    private static func add(
        _ pointer: UnsafeMutablePointer<stat>?, to totals: inout FolderTotals, seen: inout Set<FileIdentity>, countsData: Bool
    ) {
        guard let st = pointer?.pointee else { return }
        // a file with several names takes its blocks once
        if st.st_nlink > 1, !S_ISDIR(st.st_mode) {
            guard seen.insert(FileIdentity(device: st.st_dev, inode: st.st_ino)).inserted else { return }
        }
        totals.allocatedBytes += Int64(st.st_blocks) * 512
        if countsData, S_ISREG(st.st_mode) { totals.logicalBytes += Int64(st.st_size) }
    }
}

// `S_ISDIR` / `S_ISREG` are C macros Swift does not import.
private func S_ISDIR(_ mode: mode_t) -> Bool { mode & S_IFMT == S_IFDIR }
private func S_ISREG(_ mode: mode_t) -> Bool { mode & S_IFMT == S_IFREG }
