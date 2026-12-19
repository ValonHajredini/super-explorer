import Foundation

/// What an undo / redo needs from the outside: the Trash (to send created items to), where the Trash folders are, Finder as the
/// last resort of a put-back, and the two system calls tests replace.
public struct UndoEnvironment: Sendable {
    /// Sends an item to the Trash; answers where it landed (`nil` when the system does not say). `Trasher.folder` stands in for
    /// the real Trash under e2e (`SE_TRASH_DIR`).
    public var trasher: Trasher
    /// The Trash folders an item that was on this URL's volume may be in.
    public var trashFolders: @Sendable (URL) -> [URL]
    /// Have Finder move `source` (in the Trash) into the folder `destination` — the last resort when macOS keeps the Trash from the
    /// app. Answers where the item landed when Finder says; `nil` = no Finder (the put-back then says the Trash is closed).
    public var finderMove: (@Sendable (_ source: URL, _ destination: URL) throws -> URL?)?
    /// A rename that fails with `EEXIST` rather than replace (replaceable so a test can make it say `EXDEV`).
    public var moveWithoutReplacing: @Sendable (URL, URL) throws -> Void
    /// The one function bytes are copied by (a move across disks).
    public var copy: @Sendable (URL, URL) throws -> Void
    /// Where the hidden working folder of a move across disks is written down before it exists (`StagingLedger`), so the next
    /// launch removes it if the app dies mid-copy; `nil` = not written down (tests).
    public var ledger: StagingLedger?

    /// The system's exclusive rename (`renamex_np(RENAME_EXCL)`): fails with `EEXIST` when anything has the destination's name.
    public static let systemMove: @Sendable (URL, URL) throws -> Void = { try FileSystem.moveWithoutReplacing($0, to: $1) }

    public init(
        trasher: Trasher = .system,
        trashFolders: @escaping @Sendable (URL) -> [URL] = { TrashLocator.folders(for: $0, override: nil) },
        finderMove: (@Sendable (URL, URL) throws -> URL?)? = nil,
        moveWithoutReplacing: @escaping @Sendable (URL, URL) throws -> Void = UndoEnvironment.systemMove,
        copy: @escaping @Sendable (URL, URL) throws -> Void = { try CopyEngine.copy(from: $0, to: $1) },
        ledger: StagingLedger? = nil
    ) {
        self.trasher = trasher
        self.trashFolders = trashFolders
        self.finderMove = finderMove
        self.moveWithoutReplacing = moveWithoutReplacing
        self.copy = copy
        self.ledger = ledger
    }
}

/// Finder said no, in one of the ways the put-back cares about.
public enum FinderMoveError: Error, Sendable, Equatable {
    /// The user (or a policy) did not allow the app to control Finder.
    case denied
    /// Finder says the item is not there (any more).
    case noSuchItem
    /// Finder would not put the item there because that name is taken — it never replaces.
    case nameTaken
    case other(String)
}

public struct UndoOutcome: Sendable, Equatable {
    /// The record afterwards: the items that were done stay (the rest are dropped — they cannot be undone, and were reported),
    /// their identities follow the items, and `undone` flips — unless nothing could be done, then it is untouched and a later
    /// attempt (after the user cleared what was in the way) is still possible.
    public var record: UndoRecord
    /// The items that were reversed (undo) or done again (redo), as the operation recorded them.
    public var done: [JournalItem] = []
    /// What could not be done, and why (also what was done with a warning).
    public var failures: [UndoFailure] = []
    /// The Trash could not be read and nothing could be put back.
    public var trashClosed = false
    /// Nothing was done and nothing ever can be: every item is gone, was replaced or has changed. The entry is to be forgotten.
    public var isStale = false
    /// What actually happened on disk, one list per kind — to record as replays (`journal.record(…, isReplay: true)`).
    public var events: [(op: JournalOp, items: [JournalItem])] = []

    public static func == (a: UndoOutcome, b: UndoOutcome) -> Bool {
        a.record == b.record && a.done == b.done && a.failures == b.failures && a.trashClosed == b.trashClosed && a.isStale == b.isStale
            && a.events.count == b.events.count && zip(a.events, b.events).allSatisfy { $0.op == $1.op && $0.items == $1.items }
    }

    /// Did anything change on disk?
    public var changedAnything: Bool { !done.isEmpty }
}

/// Reversing (and re-doing) a journal entry — plain blocking functions over real files, unit-tested on a scratch folder (Hap's
/// `applyEntry`). The rules, whatever the operation:
///
/// - **Nothing is ever overwritten.** The place an item goes back to must be free (`renamex_np(RENAME_EXCL)`); if it is not, that
///   item is left alone and reported.
/// - **Only the same item is touched.** Every item is checked against the device + inode captured when the operation ran; an item
///   that was replaced or moved since is left alone.
/// - **Nothing is deleted.** Reversing a copy, a duplicate or a new item moves what it made to the Trash; reversing a Trash puts
///   the item back from there.
/// - **Nothing the user changed since goes to the Trash.** An item is only trashed while it holds exactly what it held when the
///   operation (or the undo that put it back) finished — a duplicated folder the user has added work to is left alone (`FileStamp`).
/// - **A change that no longer applies is forgotten.** When every item of an entry is gone, replaced or changed, the outcome is
///   `isStale` and the entry is dropped instead of blocking the history.
/// - **Partial is fine.** Every item is attempted; what could not be done is reported, and the record keeps only the items that
///   were done (those are what a redo would redo).
public enum UndoEngine {
    public static func apply(_ record: UndoRecord, _ direction: UndoDirection, env: UndoEnvironment) -> UndoOutcome {
        var outcome = UndoOutcome(record: record)
        if (direction == .undo) == record.undone {
            let words = direction == .undo ? "That is undone already." : "There is nothing to redo there."
            outcome.failures.append(UndoFailure(.other(nil, words)))
            return outcome
        }
        // a batch rename goes back (and forth) as a batch: a shifted series or swapped names cannot be reversed one by one
        if record.op == .rename, record.items.count > 1 { return applyRenames(record, direction, env: env) }

        var done: [UndoItem] = []
        var failed = 0
        var stale = 0
        var events: [(op: JournalOp, items: [JournalItem])] = []
        func happened(_ op: JournalOp, _ item: JournalItem) {
            if let index = events.firstIndex(where: { $0.op == op }) { events[index].items.append(item) } else { events.append((op, [item])) }
        }

        // Save As is two steps that depend on each other: undo takes the copy away first (that frees the name) and then puts the
        // replaced item back; redo the other way round
        let steps = record.op == .saveAs && direction == .undo ? Array(record.items.reversed()) : record.items
        for var item in steps {
            let label = item.to ?? item.from ?? item.trashedURL
            do {
                var warning: UndoFailure?
                // the item a Save As replaced is undone and redone exactly like a trashed one
                switch item.replaced ? .trash : record.op {
                case .move, .rename:
                    let (source, destination) = direction == .undo ? (item.to, item.from) : (item.from, item.to)
                    guard let source, let destination else { throw UndoFailure(.notRecorded) }
                    warning = try relocate(&item, record.op, from: source, to: destination, env: env)
                    happened(record.op, JournalItem(from: source, to: destination))
                case .trash:
                    guard let original = item.from else { throw UndoFailure(.notRecorded) }
                    if direction == .undo {
                        let back = try fromTrash(&item, destination: original, env: env)
                        warning = back.warning
                        item.from = back.restored  // where it is now (Finder may have had to put it back under its Trash name)
                        happened(.move, JournalItem(from: back.trashed, to: back.restored))
                    } else {
                        try toTrash(&item, at: original, env: env)
                        happened(.trash, JournalItem(from: original, to: item.trashedURL))
                    }
                case .copy, .duplicate, .newFolder, .newFile, .extract, .compress, .trim, .saveAs, .receive:
                    guard let created = item.to else { throw UndoFailure(.notRecorded) }
                    if direction == .undo {
                        try toTrash(&item, at: created, env: env)
                        happened(.trash, JournalItem(from: created, to: item.trashedURL))
                    } else {
                        let back = try fromTrash(&item, destination: created, env: env)
                        warning = back.warning
                        item.to = back.restored
                        happened(.move, JournalItem(from: back.trashed, to: back.restored))
                    }
                }
                done.append(item)
                if let warning { outcome.failures.append(warning) }
            } catch {
                let failure = (error as? UndoFailure) ?? .system(error, url: label)
                failed += 1
                if failure.isStale { stale += 1 }
                outcome.failures.append(failure)
                // a redo of Save As that sent the replaced item to the Trash again and then cannot bring the copy back: put it
                // back, so a failed redo leaves the name as it was
                if record.op == .saveAs, direction == .redo, var old = done.first, old.replaced, let original = old.from,
                    let back = try? fromTrash(&old, destination: original, env: env)
                {
                    done = []
                    happened(.move, JournalItem(from: back.trashed, to: back.restored))
                }
                if failure.isTrashClosed {
                    outcome.trashClosed = true
                    break  // every other item would hit the same wall
                }
                if record.op == .saveAs { break }  // (undo) the second step would find the name still taken
            }
        }

        if record.op == .saveAs, direction == .undo { done.reverse() }  // back to the record's order: replaced, then copy
        if !done.isEmpty {
            outcome.record.items = done
            outcome.record.undone = direction == .undo
        }
        outcome.isStale = done.isEmpty && failed > 0 && stale == failed
        outcome.done = done.map(\.journalItem)
        outcome.events = events
        return outcome
    }

    // MARK: a batch rename

    /// Undo / redo of a batch rename (I2). Items that are gone or replaced are left out; the rest are renamed together
    /// (`RenameRunner`: all or nothing). A name somebody else took since drops that item and the others go again — as much as can
    /// be done is done, and nothing is overwritten.
    private static func applyRenames(_ record: UndoRecord, _ direction: UndoDirection, env: UndoEnvironment) -> UndoOutcome {
        var outcome = UndoOutcome(record: record)
        var failed = 0
        var stale = 0
        func refuse(_ failure: UndoFailure) {
            failed += 1
            if failure.isStale { stale += 1 }
            outcome.failures.append(failure)
        }

        var candidates: [(item: UndoItem, pair: RenamePair)] = []
        for item in record.items {
            let (source, destination) = direction == .undo ? (item.to, item.from) : (item.from, item.to)
            do {
                guard let source, let destination else { throw UndoFailure(.notRecorded) }
                try expectItem(source, item.node)
                candidates.append((item, RenamePair(from: source, to: destination)))
            } catch {
                refuse((error as? UndoFailure) ?? .system(error, url: source))
            }
        }

        var done: [(item: UndoItem, pair: RenamePair)] = []
        while !candidates.isEmpty {
            do {
                try RenameRunner.run(candidates.map(\.pair), move: env.moveWithoutReplacing)
                done = candidates
                break
            } catch let blocked as RenameRunner.Failure {
                let pair = candidates[blocked.index].pair
                if !blocked.stranded.isEmpty {
                    // they did move: whoever remembers their paths follows, even though nothing counts as undone
                    outcome.events = [(.rename, blocked.stranded)]
                    for left in blocked.stranded {
                        let words = "It could not be put back and is now called “\(left.to?.lastPathComponent ?? "")”."
                        refuse(UndoFailure(.other(left.from, words)))
                    }
                    break
                }
                switch blocked.failure.reason {
                case .nameTaken: refuse(UndoFailure(.nameTaken(pair.to)))
                default: refuse(UndoFailure(.other(pair.from, blocked.failure.reason.sentence)))
                }
                candidates.remove(at: blocked.index)
            } catch {
                refuse(.system(error, url: candidates[0].pair.from))
                break
            }
        }

        if !done.isEmpty {
            var items: [UndoItem] = []
            for entry in done {
                var item = entry.item
                item.node = FileNode.of(entry.pair.to) ?? item.node
                items.append(item)
            }
            outcome.record.items = items
            outcome.record.undone = direction == .undo
            outcome.done = items.map(\.journalItem)
            // ONE event with every item: followers apply the moves together, so a shifted series is not followed twice
            outcome.events = [(.rename, done.map { JournalItem(from: $0.pair.from, to: $0.pair.to) })]
        }
        outcome.isStale = done.isEmpty && failed > 0 && stale == failed
        return outcome
    }

    // MARK: the three things an undo does

    /// Is the item at `url` still the one with identity `node`? Throws `notThere` / `replaced` when not.
    @discardableResult
    static func expectItem(_ url: URL, _ node: FileNode?) throws -> stat {
        guard let info = FileSystem.linkInfo(url) else { throw UndoFailure(.notThere(url)) }
        guard let node, node == FileNode(info) else { throw UndoFailure(.replaced(url)) }
        return info
    }

    /// Move `source` to `destination` — a rename keeps its folder. Never over anything. Answers a warning, if any.
    static func relocate(_ item: inout UndoItem, _ op: JournalOp, from source: URL, to destination: URL, env: UndoEnvironment) throws -> UndoFailure? {
        let info = try expectItem(source, item.node)
        var warning: UndoFailure?
        if op == .rename {
            try renameInPlace(source, info: info, to: destination, env: env)
        } else {
            warning = try moveInto(source, info: info, to: destination, env: env)
        }
        item.node = FileNode.of(destination) ?? item.node
        return warning
    }

    /// A rename to a free name in the same folder. A change of case or of Unicode form only (`a.txt` ↔ `A.txt`) names the same item
    /// on APFS and is a plain rename; any other occupant refuses.
    private static func renameInPlace(_ source: URL, info: stat, to destination: URL, env: UndoEnvironment) throws {
        do {
            if let occupant = FileSystem.linkInfo(destination) {
                guard FileSystem.sameNode(occupant, info),
                    FileOperations.comparable(destination.lastPathComponent) == FileOperations.comparable(source.lastPathComponent)
                else { throw UndoFailure(.nameTaken(destination)) }
                if Darwin.rename(source.path, destination.path) != 0 { throw FileSystem.posixError() }
            } else {
                try env.moveWithoutReplacing(source, destination)
            }
        } catch let error as POSIXError where error.code == .EEXIST {
            throw UndoFailure(.nameTaken(destination))
        }
    }

    /// Move `source` onto the free name `destination`; across disks (`EXDEV`) a copy, a check that it is complete, then the
    /// original is removed — any doubt keeps it. Answers a warning when the original could not be removed.
    private static func moveInto(_ source: URL, info: stat, to destination: URL, env: UndoEnvironment) throws -> UndoFailure? {
        let folder = destination.parentFolder
        guard let folderInfo = FileSystem.info(folder), FileSystem.isDirectory(folderInfo) else { throw UndoFailure(.folderGone(folder)) }
        if FileSystem.exists(destination) { throw UndoFailure(.nameTaken(destination)) }
        do {
            try env.moveWithoutReplacing(source, destination)
            return nil
        } catch let error as POSIXError where error.code == .EEXIST {
            throw UndoFailure(.nameTaken(destination))
        } catch let error as POSIXError where error.code == .EXDEV {
            // another disk: fall through to copy + delete
        }
        // the hidden working folder is written down first, like a paste's: an app that dies mid-copy leaves nothing for ever
        let operation = env.ledger?.begin(in: [folder]) ?? UUID().uuidString
        defer { env.ledger?.end(operation) }
        let holder = folder.appendingPathComponent(StagingLedger.holderName(operation: operation), isDirectory: true)
        try FileSystem.makeDirectoryExclusively(holder)
        defer { FileOperations.removeTree(holder) }
        let staged = holder.appendingPathComponent(source.lastPathComponent)
        try env.copy(source, staged)
        do {
            try env.moveWithoutReplacing(staged, destination)
        } catch let error as POSIXError where error.code == .EEXIST {
            throw UndoFailure(.nameTaken(destination))
        }
        guard FileOperations.isCompleteCopy(source, destination) else {
            // the copy cannot be trusted: take it away again and leave the original
            FileOperations.removeTree(destination)
            throw UndoFailure(.other(source, "It changed while it was being copied, so the original was kept."))
        }
        do {
            try FileManager.default.removeItem(at: source)
            return nil
        } catch {
            let why = FileOpFailure(url: source, error: error).reason.sentence.lowercased().replacingOccurrences(of: ".", with: "")
            return UndoFailure(.other(destination, "It is back, but the original could not be removed (\(why))."))
        }
    }

    /// Send the item at `url` to the Trash — only while it is the very item the operation left there (inode) AND still holds
    /// exactly what it held then (stamp): whatever the user added to, removed from or edited in it since is theirs, and ⌘Z must not
    /// take it away. No stamp = cannot tell = no. Remembers where it landed (`trashedURL`), so putting it back again needs no search.
    static func toTrash(_ item: inout UndoItem, at url: URL, env: UndoEnvironment) throws {
        try expectItem(url, item.node)
        guard let stamp = item.stamp, FileStamp.of(url) == stamp else { throw UndoFailure(.changed(url)) }
        try expectItem(url, item.node)  // once more, right before acting: reading a big folder takes a while
        item.trashedURL = try env.trasher.trash(url)
    }

    // MARK: putting back from the Trash

    private static func isDenied(_ code: Int32) -> Bool { code == EPERM || code == EACCES }

    /// `url` as an item of the Trash — it must still be `node`; `denied` when macOS will not say.
    private enum Probe { case found(URL, stat), denied, none }

    private static func probe(_ url: URL, node: FileNode) -> Probe {
        var info = stat()
        if lstat(url.path, &info) != 0 { return isDenied(errno) ? .denied : .none }
        // a name in the Trash is never trusted, only the inode
        return FileNode(info) == node ? .found(url, info) : .none
    }

    /// Put the trashed `item` at `destination`; answers where it was found in the Trash and where it is now (`destination`, unless
    /// Finder had to put it back under another name), for the replay.
    ///
    /// Where to look, in this order — a path lookup needs no listing of the Trash (macOS forbids that without Full Disk Access), so
    /// it comes first:
    /// 1. the exact `trashedURL` recorded when it went (verified by inode);
    /// 2. a search of the Trash folders by inode;
    /// 3. when the Trash cannot be listed and no place was recorded: under its own name in each Trash folder — where it is unless
    ///    the Trash had to rename it — again a path lookup, verified by inode;
    /// 4. when macOS keeps the Trash from the app: Finder, given the recorded (or that likely) path — the item that arrives is
    ///    checked by inode, and a stranger goes straight back to the Trash.
    static func fromTrash(_ item: inout UndoItem, destination: URL, env: UndoEnvironment) throws -> (trashed: URL, restored: URL, warning: UndoFailure?) {
        guard let node = item.node else { throw UndoFailure(.notRecorded) }

        var denied = false  // macOS kept us from looking at (or touching) the Trash
        var found: (URL, stat)?
        if let recorded = item.trashedURL {
            switch probe(recorded, node: node) {
            case .denied: denied = true
            case .found(let url, let info): found = (url, info)
            case .none: break
            }
        }
        var likely: URL?  // where the item most probably is, when nobody could say
        if found == nil {
            let folders = env.trashFolders(destination)
            switch TrashLocator.find(node, in: folders) {
            case .unreadable:
                denied = true
                if item.trashedURL == nil {
                    for folder in folders {
                        let guess = folder.appendingPathComponent(destination.lastPathComponent)
                        switch probe(guess, node: node) {
                        case .denied: likely = likely ?? guess
                        case .found(let url, let info):
                            found = (url, info)
                        case .none: break
                        }
                        if found != nil { break }
                    }
                }
            case .found(let url):
                switch probe(url, node: node) {  // the identity again, on the stat the move works with
                case .denied: denied = true
                case .found(let url, let info): found = (url, info)
                case .none: break
                }
            case .notThere: break
            }
        }

        var restored: URL?
        var warning: UndoFailure?
        if let (url, info) = found {
            do {
                warning = try moveInto(url, info: info, to: destination, env: env)
                restored = destination
            } catch let failure as UndoFailure {
                throw failure
            } catch {
                // the Trash could be looked at but not changed — and the way is not simply the folder's own
                let code = (error as? POSIXError)?.code.rawValue
                guard let code, isDenied(code), access(destination.parentFolder.path, W_OK) == 0 else { throw error }
                denied = true
            }
        }
        let source = found?.0 ?? item.trashedURL ?? likely
        if restored == nil {
            guard denied else { throw UndoFailure(.notInTrash(destination)) }
            guard let source, env.finderMove != nil else { throw UndoFailure(.trashClosed) }
            (restored, warning) = try viaFinder(node: node, source: source, destination: destination, env: env)
        }
        let back = restored ?? destination
        item.node = FileNode.of(back) ?? node
        item.stamp = FileStamp.of(back)  // what a later redo / undo may send to the Trash again
        item.trashedURL = nil
        return (source ?? destination, back, warning)
    }

    /// Have Finder put the item at `source` (in the Trash) next to where it was, then make it `destination`. Finder never replaces
    /// anything, and we check first that nothing is in the way; afterwards the item must be the very one that went to the Trash
    /// (inode), else it goes back to the Trash.
    private static func viaFinder(node: FileNode, source: URL, destination: URL, env: UndoEnvironment) throws -> (URL, UndoFailure?) {
        let folder = destination.parentFolder
        guard let folderInfo = FileSystem.info(folder), FileSystem.isDirectory(folderInfo) else { throw UndoFailure(.folderGone(folder)) }
        if FileSystem.exists(destination) { throw UndoFailure(.nameTaken(destination)) }
        // Finder puts the item there under the name it has in the Trash: that place must be free as well (Finder would refuse
        // anyway) — so whatever is there afterwards is what Finder brought.
        let expected = folder.appendingPathComponent(source.lastPathComponent)
        if expected != destination, FileSystem.exists(expected) { throw UndoFailure(.nameTaken(expected)) }
        var reported: URL?
        do {
            reported = try env.finderMove?(source, folder)
        } catch let error as FinderMoveError {
            switch error {
            case .denied: throw UndoFailure(.finderDenied)
            case .noSuchItem: throw UndoFailure(.notInTrash(destination))
            case .nameTaken: throw UndoFailure(.nameTaken(expected))
            case .other: throw UndoFailure(.trashClosed)
            }
        } catch {
            throw UndoFailure(.trashClosed)
        }
        let landed = (reported ?? expected).fileNormalized
        guard let info = FileSystem.linkInfo(landed), node == FileNode(info) else {
            // Finder moved something else: the Trash cannot be read, so the name was all there was to go by. Put it back where it
            // came from (the Trash — nothing is deleted) and leave the item alone.
            if FileSystem.exists(landed) { _ = try? env.trasher.trash(landed) }
            throw UndoFailure(.notInTrash(destination))
        }
        if landed == destination.fileNormalized { return (destination, nil) }
        // The Trash had renamed the item (a name clash there): give it its own name back, if that is free.
        do {
            try renameInPlace(landed, info: info, to: destination, env: env)
            return (destination, nil)
        } catch {
            let why = (error as? UndoFailure)?.sentence ?? "something went wrong"
            return (landed, UndoFailure(.other(landed, "It is back, but could not get its old name. \(why)")))
        }
    }
}
