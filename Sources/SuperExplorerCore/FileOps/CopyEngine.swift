import Foundation

/// THE place where bytes are copied. Every copy of the app — paste, duplicate, the copy half of a move across disks, and
/// later drag and drop — goes through `copy(from:to:tracker:)`, so progress and Cancel (TR1) need no change in any caller.
///
/// It is `copyfile(3)` — the call `FileManager.copyItem` is built on — with the flags Finder's copy uses, so it keeps exactly what
/// Finder keeps (measured, see `CopyEngineTests` and `FileOperationsTests`): data, Finder tags and every other extended attribute,
/// resource forks, quarantine, ACLs, the hidden flag, creation and modification dates, permissions; links are copied as links; and
/// on APFS a copy is a `clonefile` (instant, no extra space). What `FileManager` does not give is a callback, which `copyfile` does:
/// `COPYFILE_STATE_STATUS_CB` is called after every chunk (1 MiB) and at the start and end of every file of a folder, which is where
/// the bytes are counted and where a Cancel is noticed (the callback answers `COPYFILE_QUIT` and the copy stops, promptly, in the
/// middle of a file).
///
/// Five things `copyfile` does that a caller would not expect, each handled here:
/// - with `COPYFILE_RECURSIVE` an existing destination is **skipped without an error** (`COPYFILE_EXCL` is not honoured), so the
///   "nothing is there yet" check is ours, and a single file is copied without `COPYFILE_RECURSIVE` (then `EXCL` is atomic);
/// - an error while copying a file of a folder reaches the callback as `COPYFILE_ERR`; if the callback does not answer `QUIT` the
///   error is ignored and the call returns 0 with a folder that is missing files — so every error stops the copy;
/// - a cloned file reports no progress at all (nothing is read), so its size is counted when it finishes;
/// - a read-only (or locked, `uchg`) folder is created with its final mode before its contents are copied into it, which then fails
///   with `EACCES`; `FileManager` lifts the lock for the time the folder is filled, and so does the callback here (`copyfile` puts mode,
///   flags and dates back itself when the folder is complete);
/// - it does not copy the **creation date** unless the file was cloned (`COPYFILE_STAT` is mode, flags, access and modification time —
///   `FileManager.copyItem` has the same gap), so a copy to another disk, and with it a move there, was "created" at its modification
///   date. Finder keeps it; so does `keepCreationDate`, for every file, link and folder as it is finished.
public enum CopyEngine {
    /// Copy `source` (a file, a folder with everything in it, a package, a link) to `destination`, which must NOT exist (`EEXIST`).
    /// On a failure — a cancel included, which throws `TransferCancelled` — a partial `destination` may remain: the caller owns the
    /// place it copies into and removes it (`FileOperations` copies into a private working folder).
    ///
    /// `tracker` counts the bytes and files as they are written, and stops the copy when it is cancelled. With a `throttle` (e2e) every
    /// chunk is followed by a pause, and nothing is cloned.
    public static func copy(from source: URL, to destination: URL, tracker: TransferTracker? = nil) throws {
        try tracker?.throwIfCancelled()
        guard let info = FileSystem.linkInfo(source) else { throw FileSystem.posixError(ENOENT) }
        if FileSystem.exists(destination) { throw FileSystem.posixError(EEXIST) }

        let isFolder = FileSystem.isDirectory(info)
        let throttle = tracker?.throttleMilliseconds ?? 0
        var flags = COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL
        if isFolder { flags |= COPYFILE_RECURSIVE }
        if throttle == 0 { flags |= COPYFILE_CLONE }

        let run = Run(tracker: tracker, throttleMilliseconds: throttle)
        guard let state = copyfile_state_alloc() else { throw FileSystem.posixError(ENOMEM) }
        defer { copyfile_state_free(state) }

        // A C callback cannot capture anything: the context travels as the `COPYFILE_STATE_STATUS_CTX` pointer, which stays valid
        // because `run` outlives the `copyfile` call below.
        let callback: copyfile_callback_t = { what, stage, state, source, destination, context in
            guard let context else { return Int32(COPYFILE_CONTINUE) }
            return Unmanaged<Run>.fromOpaque(context).takeUnretainedValue()
                .handle(what: what, stage: stage, state: state, source: source, destination: destination)
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(run).toOpaque())
        if throttle > 0 {
            var chunk = UInt32(throttledChunkBytes)  // small pieces, so a few megabytes make a bar that visibly moves
            copyfile_state_set(state, UInt32(COPYFILE_STATE_BSIZE), &chunk)
        }

        tracker?.setCurrent(source.lastPathComponent)
        let result = copyfile(source.path, destination.path, state, copyfile_flags_t(flags))
        let code = errno
        guard result == 0 else {
            if run.cancelled { throw TransferCancelled() }
            throw FileSystem.posixError(run.failure != 0 ? run.failure : code)
        }
        // a single file has no "file finished" callback of its own: it is the whole call
        if !isFolder {
            keepCreationDate(from: source.path, to: destination.path)
            run.fileDone(source: source.path, info: info)
        }
    }

    /// Give `destination` the creation date of `source` (see the type's comment). Nothing is followed; a locked (`uchg`) copy is unlocked
    /// for the moment it takes. Best effort: a volume that keeps no creation date says no, and the copy is no worse for it.
    static func keepCreationDate(from source: UnsafePointer<CChar>, to destination: UnsafePointer<CChar>) {
        var original = stat()
        var copy = stat()
        guard lstat(source, &original) == 0, lstat(destination, &copy) == 0 else { return }
        var created = original.st_birthtimespec
        guard created.tv_sec != copy.st_birthtimespec.tv_sec || created.tv_nsec != copy.st_birthtimespec.tv_nsec else { return }  // a clone
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        let locked = (copy.st_flags & UInt32(UF_IMMUTABLE)) != 0
        if locked { lchflags(destination, copy.st_flags & ~UInt32(UF_IMMUTABLE)) }
        _ = setattrlist(destination, &wanted, &created, MemoryLayout<timespec>.size, UInt32(FSOPT_NOFOLLOW))
        if locked { lchflags(destination, copy.st_flags) }
    }

    /// With a throttle a chunk is this big (the system default is 1 MiB).
    static let throttledChunkBytes = 256 * 1024

    /// What one `copyfile` call knows while it runs (the callback's context).
    private final class Run {
        let tracker: TransferTracker?
        let throttleMilliseconds: Int
        /// Bytes `copyfile` reported for the file it is on (`COPYFILE_STATE_COPIED` counts from the start of each file).
        private var countedInFile: Int64 = 0
        /// The error the callback saw (`errno` while it was called) — the one that stopped the copy.
        private(set) var failure: Int32 = 0
        private(set) var cancelled = false

        init(tracker: TransferTracker?, throttleMilliseconds: Int) {
            self.tracker = tracker
            self.throttleMilliseconds = throttleMilliseconds
        }

        func handle(
            what: Int32, stage: Int32, state: copyfile_state_t?, source: UnsafePointer<CChar>?, destination: UnsafePointer<CChar>?
        ) -> Int32 {
            if let tracker, tracker.isCancelled {
                cancelled = true
                return Int32(COPYFILE_QUIT)
            }
            if stage == COPYFILE_ERR {
                failure = errno
                return Int32(COPYFILE_QUIT)
            }
            // the folder exists with its final mode now: let us put things into it
            if what == COPYFILE_RECURSE_DIR, stage == COPYFILE_FINISH, let destination { Self.makeWritable(destination) }
            // a file, a link or a whole folder is complete (its mode, flags and other dates are on it): now its creation date
            if stage == COPYFILE_FINISH, what == COPYFILE_RECURSE_FILE || what == COPYFILE_RECURSE_DIR_CLEANUP, let source, let destination {
                CopyEngine.keepCreationDate(from: source, to: destination)
            }
            guard let tracker else { return Int32(COPYFILE_CONTINUE) }
            switch (what, stage) {
            case (COPYFILE_RECURSE_FILE, COPYFILE_START):
                countedInFile = 0
                if let source { tracker.setCurrent(Self.lastComponent(of: source)) }
            case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
                if let source { fileDone(source: String(cString: source), info: nil) }
            case (COPYFILE_COPY_DATA, COPYFILE_PROGRESS):
                var copied: off_t = 0
                if let state { copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) }
                tracker.add(bytes: Int64(copied) - countedInFile)
                countedInFile = Int64(copied)
                if throttleMilliseconds > 0, !pause(for: throttleMilliseconds, while: tracker) {
                    cancelled = true
                    return Int32(COPYFILE_QUIT)
                }
            default:
                break
            }
            return Int32(COPYFILE_CONTINUE)
        }

        /// A copied folder that is read-only or locked cannot be filled: lift that until `copyfile` finishes the folder (it then applies the
        /// source's mode, flags and dates again).
        private static func makeWritable(_ path: UnsafePointer<CChar>) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return }
            if (info.st_mode & 0o700) != 0o700 { chmod(path, (info.st_mode & 0o7777) | 0o700) }
            if (info.st_flags & UInt32(UF_IMMUTABLE)) != 0 { lchflags(path, info.st_flags & ~UInt32(UF_IMMUTABLE)) }
        }

        /// A file or link is complete. A file that was cloned (or empty) reported no data progress: count its size now.
        func fileDone(source: String, info known: stat?) {
            guard let tracker else { return }
            if countedInFile == 0, let info = known ?? FileSystem.linkInfo(URL(fileURLWithPath: source)), FileSystem.isRegular(info), info.st_size > 0 {
                tracker.add(bytes: Int64(info.st_size))
            }
            countedInFile = 0
            tracker.fileFinished()
        }

        /// Sleep `milliseconds`, in slices short enough that a Cancel is noticed at once. `false` = cancelled meanwhile.
        private func pause(for milliseconds: Int, while tracker: TransferTracker) -> Bool {
            var left = milliseconds
            while left > 0 {
                if tracker.isCancelled { return false }
                let slice = min(left, 10)
                usleep(UInt32(slice) * 1000)
                left -= slice
            }
            return !tracker.isCancelled
        }

        private static func lastComponent(of path: UnsafePointer<CChar>) -> String {
            let full = String(cString: path)
            guard let slash = full.lastIndex(of: "/") else { return full }
            return String(full[full.index(after: slash)...])
        }
    }
}
