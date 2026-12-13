import Foundation

/// Where "move to the Trash" puts an item. The system one is `FileManager.trashItem(at:resultingItemURL:)` (it tells where the
/// Trash put the item, which a put-back needs); `folder(_:)` stands in for the Trash in e2e (`SE_TRASH_DIR`), so a test never
/// touches the developer's real Trash.
public struct Trasher: Sendable {
    /// Move one item to the Trash; answers where it is now (`nil` when the system does not say).
    public var trash: @Sendable (URL) throws -> URL?

    public init(_ trash: @escaping @Sendable (URL) throws -> URL?) { self.trash = trash }

    public static let system = Trasher { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    /// Move items into `directory` (numbered when a name is taken, never overwriting) instead of the real Trash.
    public static func folder(_ directory: URL) -> Trasher {
        Trasher { url in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let isDir = FileSystem.linkInfo(url).map(FileSystem.isDirectory) ?? false
            return try FileSystem.claimName(
                in: directory, nameAt: { FileNaming.pasteName(url.lastPathComponent, isDirectory: isDir, n: $0) },
                create: { try FileSystem.moveWithoutReplacing(url, to: $0) })
        }
    }
}

public enum PasteMode: Sendable, Equatable { case copy, move }

/// What a paste did. `moved` / `copied` are the items that landed (`from` → `to`, in the order given); a move that had to copy
/// (another disk) and could not remove the original is in `copied` AND has an `.originalKept` failure.
public struct PasteResult: Sendable, Equatable {
    public var moved: [JournalItem] = []
    public var copied: [JournalItem] = []
    public var failures: [FileOpFailure] = []
    /// Sources a move left alone because they already are in the destination folder.
    public var skipped: [URL] = []
    /// The user cancelled the transfer and it stopped early: what is in `moved` / `copied` finished before that (and stays), the item
    /// in progress is gone again, and the rest was never started. A cancel that came after the last item changes nothing: `false`.
    public var cancelled = false

    /// Where everything landed, in order.
    public var landed: [URL] { (moved + copied).compactMap(\.to) }
}

/// What a duplicate or a trash did.
public struct OperationResult: Sendable, Equatable {
    public var items: [JournalItem] = []
    public var failures: [FileOpFailure] = []
    /// A duplicate the user cancelled: `items` finished before that and stay (see `PasteResult.cancelled`).
    public var cancelled = false
    public var landed: [URL] { items.compactMap(\.to) }
}

/// Every operation that changes what a folder holds: paste (copy / move), duplicate, new folder / file, rename, trash. Plain
/// blocking functions over the file system (call them off the main thread); failures are values (`FileOpFailure`) with plain
/// words, never thrown at the caller. **Nothing here ever overwrites**: a name is taken with one atomic system call
/// (`FileSystem.claimName`), and a copy is made under a hidden name and renamed into place, so an item never shows up half-written.
/// The app records what happened in the `FileJournal` and shows the failures; this layer knows neither.
public struct FileOperations: Sendable {
    /// A rename that fails with `EEXIST` rather than replace (replaceable so a test can make it say `EXDEV`).
    public var moveWithoutReplacing: @Sendable (URL, URL) throws -> Void = { try FileSystem.moveWithoutReplacing($0, to: $1) }
    /// The one function bytes are copied by (`CopyEngine`).
    public var copy: @Sendable (URL, URL) throws -> Void = { try CopyEngine.copy(from: $0, to: $1) }
    /// `copy` while a transfer is watching (it counts the bytes and stops when cancelled). Replaceable like `copy`.
    public var copyWatched: @Sendable (URL, URL, TransferTracker) throws -> Void = { try CopyEngine.copy(from: $0, to: $1, tracker: $2) }
    /// What makes the archive of `compress` (replaceable so a test can stand in a tool that fails or never ends).
    public var compressTool = URL(fileURLWithPath: "/usr/bin/ditto")
    public var trasher: Trasher
    /// Folders that must never go to the Trash, and neither may anything holding one of them (the home folder).
    public var protectedFolders: [URL]
    /// Where copies in progress are written down, so a run that died half-way is cleaned up after at the next launch
    /// (`StagingLedger`); `nil` = not written down (tests).
    public var ledger: StagingLedger?

    public init(trasher: Trasher = .system, protectedFolders: [URL] = [], ledger: StagingLedger? = nil) {
        self.trasher = trasher
        self.protectedFolders = protectedFolders
        self.ledger = ledger
    }

    /// The id of a new copy operation that will make working folders in `folders` (written down in the ledger until `endStaging`).
    func beginStaging(in folders: [URL]) -> String { ledger?.begin(in: folders) ?? UUID().uuidString }
    func endStaging(_ operation: String) { ledger?.end(operation) }

    // MARK: paste

    /// Copy or move `sources` into `folder`. Every source is attempted; a failure of one never stops the others.
    ///
    /// `transfer` (TR1) watches the work: it counts bytes and files, and when it is cancelled the copy in progress stops at its next
    /// chunk and is removed again, the items not yet started are left alone, and what already finished stays — the result says
    /// `cancelled`. A move on the same disk is a rename: it counts nothing and cannot be cancelled half-way.
    public func paste(_ sources: [URL], into folder: URL, mode: PasteMode, transfer: TransferTracker? = nil) -> PasteResult {
        var result = PasteResult()
        let destination = folder.fileNormalized
        guard let destInfo = FileSystem.info(destination), FileSystem.isDirectory(destInfo) else {
            let reason: FileOpFailure.Reason = FileSystem.exists(destination) ? .notAFolder : .notFound
            for source in Self.unique(sources) { result.failures.append(FileOpFailure(url: source, reason: reason)) }
            return result
        }
        let operation = beginStaging(in: [destination])
        defer { endStaging(operation) }
        for source in Self.unique(sources) {
            if transfer?.isCancelled == true {
                result.cancelled = true
                break
            }
            guard let info = FileSystem.linkInfo(source) else {
                result.failures.append(FileOpFailure(url: source, reason: .notFound))
                continue
            }
            let isDir = FileSystem.isDirectory(info)
            if isDir, FileSystem.isSameOrInside(destination, of: info) {
                result.failures.append(FileOpFailure(url: source, reason: .folderIntoItself))
                continue
            }
            let name = source.lastPathComponent
            let nameAt = { (n: Int) in FileNaming.pasteName(name, isDirectory: isDir, n: n) }
            do {
                switch mode {
                case .copy:
                    let landed = try copyBesideAndLand(source, into: destination, nameAt: nameAt, operation: operation, transfer: transfer)
                    result.copied.append(JournalItem(from: source, to: landed))
                case .move:
                    if let parent = FileSystem.info(source.deletingLastPathComponent()), FileSystem.sameNode(parent, destInfo) {
                        result.skipped.append(source)  // it is already there
                        continue
                    }
                    try move(source, into: destination, nameAt: nameAt, operation: operation, transfer: transfer, result: &result)
                }
            } catch is TransferCancelled {
                result.cancelled = true  // the item in progress is gone again; nothing after it is started
                break
            } catch {
                result.failures.append(FileOpFailure(url: source, error: error))
            }
        }
        return result
    }

    /// A move: a rename onto the first free name; across disks (`EXDEV`) a copy, a check that the copy is complete, then the
    /// original is removed — any doubt keeps it.
    private func move(
        _ source: URL, into destination: URL, nameAt: (Int) -> String, operation: String, transfer: TransferTracker?, result: inout PasteResult
    ) throws {
        do {
            let landed = try land(source, in: destination, nameAt: nameAt)
            result.moved.append(JournalItem(from: source, to: landed))
            return
        } catch let error as POSIXError where error.code == .EXDEV {
            // another disk: fall through to copy + delete
        }
        let landed = try copyBesideAndLand(source, into: destination, nameAt: nameAt, operation: operation, transfer: transfer)
        result.copied.append(JournalItem(from: source, to: landed))
        guard Self.isCompleteCopy(source, landed) else {
            result.failures.append(FileOpFailure(url: source, reason: .changedWhileCopying))
            return
        }
        do {
            try FileManager.default.removeItem(at: source)
            result.copied.removeLast()
            result.moved.append(JournalItem(from: source, to: landed))
        } catch {
            let why = FileOpFailure(url: source, error: error).reason.sentence.lowercased().replacingOccurrences(of: ".", with: "")
            result.failures.append(FileOpFailure(url: source, reason: .originalKept(why)))
        }
    }

    // MARK: duplicate

    /// Copy each item next to itself as `name copy`, `name copy 2`, … (folders and packages too). `transfer`: see `paste`.
    public func duplicate(_ sources: [URL], transfer: TransferTracker? = nil) -> OperationResult {
        var result = OperationResult()
        let operation = beginStaging(in: Self.unique(sources).map { $0.deletingLastPathComponent() })
        defer { endStaging(operation) }
        for source in Self.unique(sources) {
            if transfer?.isCancelled == true {
                result.cancelled = true
                break
            }
            guard let info = FileSystem.linkInfo(source) else {
                result.failures.append(FileOpFailure(url: source, reason: .notFound))
                continue
            }
            let isDir = FileSystem.isDirectory(info)
            let name = source.lastPathComponent
            do {
                let landed = try copyBesideAndLand(
                    source, into: source.deletingLastPathComponent(),
                    nameAt: { FileNaming.copyName(name, isDirectory: isDir, n: $0) }, operation: operation, transfer: transfer)
                result.items.append(JournalItem(from: source, to: landed))
            } catch is TransferCancelled {
                result.cancelled = true
                break
            } catch {
                result.failures.append(FileOpFailure(url: source, error: error))
            }
        }
        return result
    }

    // MARK: new folder, new file

    /// `untitled folder`, `untitled folder 2`, … in `folder`.
    public func newFolder(in folder: URL) -> Result<URL, FileOpFailure> {
        create(in: folder, nameAt: FileNaming.newFolderName(n:), make: FileSystem.makeDirectoryExclusively)
    }

    /// An empty `untitled.txt` / `untitled.md` (`untitled 2.txt`, …) in `folder`.
    public func newFile(_ kind: FileNaming.NewFileKind, in folder: URL) -> Result<URL, FileOpFailure> {
        create(in: folder, nameAt: { FileNaming.newFileName(kind, n: $0) }, make: FileSystem.makeFileExclusively)
    }

    private func create(in folder: URL, nameAt: (Int) -> String, make: (URL) throws -> Void) -> Result<URL, FileOpFailure> {
        let directory = folder.fileNormalized
        guard let info = FileSystem.info(directory), FileSystem.isDirectory(info) else {
            return .failure(FileOpFailure(url: directory.appendingPathComponent(nameAt(1)).fileNormalized, reason: FileSystem.exists(directory) ? .notAFolder : .notFound))
        }
        do {
            return .success(try FileSystem.claimName(in: directory, nameAt: nameAt, create: make))
        } catch {
            return .failure(FileOpFailure(url: directory.appendingPathComponent(nameAt(1)).fileNormalized, error: error))
        }
    }

    // MARK: rename

    /// Give `url` another name in its own folder. Never replaces: a name another item has fails with `.nameTaken`. A change of
    /// case or of Unicode form only (`a.txt` → `A.txt`) names the same item on APFS and is a plain rename.
    public func rename(_ url: URL, to newName: String) -> Result<URL, FileOpFailure> {
        if let problem = FileNaming.problem(with: newName) {
            return .failure(FileOpFailure(url: url, reason: .other(problem.message(for: newName))))
        }
        if newName == url.lastPathComponent { return .success(url) }
        guard let info = FileSystem.linkInfo(url) else { return .failure(FileOpFailure(url: url, reason: .notFound)) }
        let target = url.deletingLastPathComponent().appendingPathComponent(newName).fileNormalized
        do {
            if let occupant = FileSystem.linkInfo(target) {
                guard FileSystem.sameNode(occupant, info), Self.comparable(newName) == Self.comparable(url.lastPathComponent) else {
                    return .failure(FileOpFailure(url: target, reason: .nameTaken))
                }
                if Darwin.rename(url.path, target.path) != 0 { throw FileSystem.posixError() }
            } else {
                try moveWithoutReplacing(url, target)
            }
            return .success(target)
        } catch let error as POSIXError where error.code == .EEXIST {
            return .failure(FileOpFailure(url: target, reason: .nameTaken))
        } catch {
            return .failure(FileOpFailure(url: url, error: error))
        }
    }

    /// A name as the file system compares it (APFS: case-insensitive, canonically-equivalent Unicode is one name).
    static func comparable(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    // MARK: trash

    /// Move each item to the Trash; `items` say where each one went (`to` = where the Trash put it).
    public func trash(_ urls: [URL]) -> OperationResult {
        var result = OperationResult()
        for url in Self.unique(urls) {
            guard let info = FileSystem.linkInfo(url) else {
                result.failures.append(FileOpFailure(url: url, reason: .notFound))
                continue
            }
            if let refusal = trashRefusal(url, info: info) {
                result.failures.append(FileOpFailure(url: url, reason: .refused(refusal)))
                continue
            }
            do {
                result.items.append(JournalItem(from: url, to: try trasher.trash(url)))
            } catch {
                result.failures.append(FileOpFailure(url: url, error: error))
            }
        }
        return result
    }

    /// Why `url` must never go to the Trash, or `nil` when it may: the startup disk, a whole volume, and the home folder or any
    /// folder holding it. A link to one of those is only a link, and may go.
    func trashRefusal(_ url: URL, info: stat) -> String? {
        if url.fileNormalized.path == "/" { return "it is the startup disk" }
        if FileSystem.isSymlink(info) { return nil }
        guard FileSystem.isDirectory(info) else { return nil }
        let parent = url.deletingLastPathComponent()
        if URL(fileURLWithPath: parent.realPath).path == "/Volumes" { return "it is a disk" }
        if let above = FileSystem.info(parent), above.st_dev != info.st_dev { return "it is a disk" }
        for folder in protectedFolders where FileSystem.isSameOrInside(folder, of: info) { return "it holds your home folder" }
        return nil
    }

    // MARK: building blocks

    /// Copy `source` into a private hidden folder inside `destination`, then rename the finished copy onto the first free name.
    /// Why not copy straight to the name: a name taken a moment before could be overwritten, and a half-written item would
    /// show in the folder. The private folder is on the destination's volume, so the final rename is atomic. It is removed
    /// whatever happens; if the app dies first, the `StagingLedger` knows of it and the next launch removes it.
    private func copyBesideAndLand(
        _ source: URL, into destination: URL, nameAt: (Int) -> String, operation: String, transfer: TransferTracker?
    ) throws -> URL {
        let holder = destination.appendingPathComponent(StagingLedger.holderName(operation: operation), isDirectory: true)
        try FileSystem.makeDirectoryExclusively(holder)
        defer { Self.removeTree(holder) }  // a cancelled or failed copy takes its half-written item with it
        let finished = holder.appendingPathComponent(source.lastPathComponent)
        let copy = copier(for: transfer)
        try copy(source, finished)
        do {
            return try land(finished, in: destination, nameAt: nameAt)
        } catch let error as POSIXError where error.code == .EACCES || error.code == .EPERM {
            // `copyfile` copies what the original has, and some of it makes a rename between folders refuse: a locked item
            // (`uchg`, Finder's "Locked"), a read-only folder, an ACL that denies delete. Lift the first two for the moment of
            // the rename; for anything else copy straight to the name (a copy never replaces: it fails with `EEXIST`).
            if let landed = try? landLifting(finished, in: destination, nameAt: nameAt) { return landed }
            return try FileSystem.claimName(in: destination, nameAt: nameAt, create: { try copyStraight(source, to: $0, copy: copy) })
        }
    }

    /// Copy `source` straight to the name `target` — only for the copy that cannot be renamed out of the working folder. A taken
    /// name is `EEXIST` (so the caller tries the next number, like every other copy), and a copy that fails half-way takes its
    /// own half-made item away again: nothing half-written keeps the final name.
    private func copyStraight(_ source: URL, to target: URL, copy: (URL, URL) throws -> Void) throws {
        if FileSystem.exists(target) { throw FileSystem.posixError(EEXIST) }
        do {
            try copy(source, target)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw FileSystem.posixError(EEXIST)  // taken in the moment between the look and the copy: not ours, left alone
        } catch let error as POSIXError where error.code == .EEXIST {
            throw error  // the engine's own "something is there": not ours, left alone
        } catch {
            Self.removeTree(target)
            throw error
        }
    }

    /// The copy function a transfer uses: `copy` as it is, or `copyWatched` with the tracker bound.
    private func copier(for transfer: TransferTracker?) -> (URL, URL) throws -> Void {
        guard let transfer else { return copy }
        let watched = copyWatched
        return { try watched($0, $1, transfer) }
    }

    /// Rename `item` onto the first free name `nameAt` gives in `destination`.
    func land(_ item: URL, in destination: URL, nameAt: (Int) -> String) throws -> URL {
        try FileSystem.claimName(in: destination, nameAt: nameAt, create: { try moveWithoutReplacing(item, $0) })
    }

    /// `land`, with the locks a copy brought along lifted for the rename and put back on the result.
    private func landLifting(_ item: URL, in destination: URL, nameAt: (Int) -> String) throws -> URL {
        guard let info = FileSystem.linkInfo(item) else { throw FileSystem.posixError(ENOENT) }
        let mode = info.st_mode & 0o7777
        let readOnlyFolder = FileSystem.isDirectory(info) && (mode & 0o200) == 0
        let locked = (info.st_flags & UInt32(UF_IMMUTABLE)) != 0
        if readOnlyFolder { chmod(item.path, mode | 0o200) }
        if locked { lchflags(item.path, info.st_flags & ~UInt32(UF_IMMUTABLE)) }
        func restore(_ url: URL) {
            if readOnlyFolder { chmod(url.path, mode) }
            if locked { lchflags(url.path, info.st_flags) }
        }
        do {
            let landed = try land(item, in: destination, nameAt: nameAt)
            restore(landed)
            return landed
        } catch {
            restore(item)
            throw error
        }
    }

    /// Remove a folder we made, lifting the locks `copyfile` copies along (`uchg`, a read-only folder) so it really goes.
    static func removeTree(_ url: URL) {
        if (try? FileManager.default.removeItem(at: url)) != nil { return }
        _ = Self.run("/usr/bin/chflags", ["-R", "nouchg", url.path])
        _ = Self.run("/bin/chmod", ["-R", "-N", url.path])  // an ACL that denies delete
        _ = Self.run("/bin/chmod", ["-R", "u+rwx", url.path])
        try? FileManager.default.removeItem(at: url)
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The same list without repeats (by normalised path), in order.
    static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.map(\.fileNormalized).filter { seen.insert($0.path).inserted }
    }

    // MARK: checking a copy

    /// Is `copy` a complete copy of `original`? Same kinds, the same names in every folder, the same sizes, the same link targets.
    /// Cheap (metadata only): the last check before a move across disks deletes the original.
    public static func isCompleteCopy(_ original: URL, _ copy: URL) -> Bool {
        guard let a = FileSystem.linkInfo(original), let b = FileSystem.linkInfo(copy) else { return false }
        if FileSystem.isDirectory(a) {
            guard FileSystem.isDirectory(b),
                let ours = try? FileManager.default.contentsOfDirectory(atPath: original.path),
                let all = try? FileManager.default.contentsOfDirectory(atPath: copy.path)
            else { return false }
            // a volume without extended attributes keeps them in `._name` files it makes by itself: only the ones the
            // original has count
            let own = Set(ours.map(\.precomposedStringWithCanonicalMapping))
            let theirs = all.filter { !$0.hasPrefix("._") || own.contains($0.precomposedStringWithCanonicalMapping) }
            guard ours.count == theirs.count else { return false }
            let have = Set(theirs.map(\.precomposedStringWithCanonicalMapping))
            for name in ours {
                guard have.contains(name.precomposedStringWithCanonicalMapping) else { return false }
                // the copy may store the name in another Unicode form: find it
                let match = theirs.first { $0.precomposedStringWithCanonicalMapping == name.precomposedStringWithCanonicalMapping } ?? name
                if !isCompleteCopy(original.appendingPathComponent(name), copy.appendingPathComponent(match)) { return false }
            }
            return true
        }
        if FileSystem.isSymlink(a) {
            return FileSystem.isSymlink(b)
                && (try? FileManager.default.destinationOfSymbolicLink(atPath: original.path))
                    == (try? FileManager.default.destinationOfSymbolicLink(atPath: copy.path))
        }
        return FileSystem.isRegular(b) && a.st_size == b.st_size
    }
}
