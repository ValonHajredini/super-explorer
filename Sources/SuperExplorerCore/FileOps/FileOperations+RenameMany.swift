import Foundation

/// One rename of a batch: `from` becomes `to`, in the same folder.
public struct RenamePair: Sendable, Equatable {
    public var from: URL
    public var to: URL

    public init(from: URL, to: URL) {
        self.from = from.fileNormalized
        self.to = to.fileNormalized
    }
}

/// What a batch rename did. All or nothing: with a failure, `items` is empty and every item has its old name again — except what
/// `stranded` names (the roll back itself was refused), which the user has to be told about.
public struct BatchRenameResult: Sendable, Equatable {
    public var items: [JournalItem] = []
    public var failures: [FileOpFailure] = []
    /// Items that could not be put back: `from` is what it was called, `to` where it is now.
    public var stranded: [JournalItem] = []
}

/// Renaming several items at once, safely: a shifted series (`Photo 1…3` → `Photo 2…4`) and a swap both work, nothing is ever
/// overwritten (every step is an exclusive rename), and a step that fails takes all the earlier ones back.
///
/// The items are renamed one after another, whoever has a free name first — so nothing is ever hidden or out of place while it
/// runs. Only a ring (two items swapping names) needs one item to step aside, under a **visible** name ("a (renaming 1f3a9c2e).txt"):
/// should the app die in that instant, the file is there to be seen.
enum RenameRunner {
    struct Failure: Error {
        /// Which pair could not be renamed.
        var index: Int
        var failure: FileOpFailure
        var stranded: [JournalItem]
    }

    private struct Pending {
        var index: Int
        var pair: RenamePair
        /// Where the item is now.
        var at: URL
        var info: stat
    }

    /// Blocking. `move` is an exclusive rename (fails with `EEXIST` rather than replace).
    static func run(_ pairs: [RenamePair], move: (URL, URL) throws -> Void) throws {
        var pending: [Pending] = []
        for (index, pair) in pairs.enumerated() {
            guard let info = FileSystem.linkInfo(pair.from) else {
                throw Failure(index: index, failure: FileOpFailure(url: pair.from, reason: .notFound), stranded: [])
            }
            pending.append(Pending(index: index, pair: pair, at: pair.from, info: info))
        }

        /// Every step taken, to take back in reverse order.
        var made: [(index: Int, from: URL, to: URL)] = []
        func rename(_ source: URL, to target: URL) throws {
            if let occupant = FileSystem.linkInfo(target) {
                // a change of case or of Unicode form only names the same item on APFS: a plain rename
                guard let own = FileSystem.linkInfo(source), FileSystem.sameNode(occupant, own),
                    FileOperations.comparable(target.lastPathComponent) == FileOperations.comparable(source.lastPathComponent)
                else { throw FileSystem.posixError(EEXIST) }
                if Darwin.rename(source.path, target.path) != 0 { throw FileSystem.posixError() }
            } else {
                try move(source, target)
            }
        }
        func fail(_ item: Pending, _ failure: FileOpFailure) -> Failure {
            var stranded: [Int: URL] = [:]
            for step in made.reversed() {
                if stranded[step.index] != nil { continue }  // a later step of this item could not be taken back
                do { try rename(step.to, to: step.from) } catch { stranded[step.index] = step.to }
            }
            return Failure(
                index: item.index, failure: failure,
                stranded: stranded.sorted { $0.key < $1.key }.map { JournalItem(from: pairs[$0.key].from, to: $0.value) })
        }

        /// The item of the batch that has the name `target` now, if the occupant is one of them.
        func holder(of target: URL, _ occupant: stat) -> Int? {
            pending.firstIndex {
                FileSystem.sameNode($0.info, occupant) && $0.at.parentFolder == target.parentFolder
                    && FileOperations.comparable($0.at.lastPathComponent) == FileOperations.comparable(target.lastPathComponent)
            }
        }

        while !pending.isEmpty {
            var progressed = false
            var i = 0
            while i < pending.count {
                let item = pending[i]
                do {
                    try rename(item.at, to: item.pair.to)
                    made.append((item.index, item.at, item.pair.to))
                    pending.remove(at: i)
                    progressed = true
                } catch let error as POSIXError where error.code == .EEXIST {
                    i += 1  // the name is not free (yet)
                } catch {
                    throw fail(item, FileOpFailure(url: item.pair.from, error: error))
                }
            }
            if progressed { continue }
            // every name that is left is occupied: by an item still waiting (a ring), or by something that is not ours
            var ring: Int?
            for item in pending {
                guard let occupant = FileSystem.linkInfo(item.pair.to), let other = holder(of: item.pair.to, occupant) else {
                    throw fail(item, FileOpFailure(url: item.pair.to, reason: .nameTaken))
                }
                ring = ring ?? other
            }
            guard let ring else { break }
            let item = pending[ring]
            let aside = item.at.parentFolder.appendingPathComponent(asideName(item.at.lastPathComponent)).fileNormalized
            do {
                try rename(item.at, to: aside)
            } catch {
                throw fail(item, FileOpFailure(url: item.pair.from, error: error))
            }
            made.append((item.index, item.at, aside))
            pending[ring].at = aside
        }
    }

    /// "a (renaming 1f3a9c2e).txt", cut to what a file system takes.
    static func asideName(_ name: String) -> String {
        let mark = " (renaming \(UUID().uuidString.prefix(8).lowercased()))"
        let ext = String(FileNaming.extname(name).suffix(20))
        var base = String(name.dropLast(ext.count))
        while base.utf8.count + mark.utf8.count + ext.utf8.count > FileNaming.maxNameBytes { base.removeLast() }
        return base + mark + ext
    }
}

extension FileOperations {
    /// Rename every pair, or none (`RenameRunner`). Checked before anything is touched: each name is usable, each item stays in its
    /// folder, no item and no new name appears twice, and no item lies inside another. Pairs whose name stays are left out.
    public func renameMany(_ pairs: [RenamePair]) -> BatchRenameResult {
        var result = BatchRenameResult()
        var wanted: [RenamePair] = []
        var sources = Set<String>()
        var targets = Set<String>()
        for pair in pairs where pair.from.path != pair.to.path {
            let name = pair.to.lastPathComponent
            var refusal: String?
            if let problem = FileNaming.problem(with: name) {
                refusal = problem.message(for: name)
            } else if pair.from.parentFolder != pair.to.parentFolder {
                refusal = "An item can only be renamed inside its folder."
            } else if !sources.insert(pair.from.path).inserted {
                refusal = "It is in the list twice."
            } else if !targets.insert(pair.to.parentFolder.path + "/" + Self.comparable(name)).inserted {
                refusal = "More than one item would be called “\(name)”."
            }
            if let refusal {
                result.failures.append(FileOpFailure(url: pair.from, reason: .other(refusal)))
                return result
            }
            wanted.append(pair)
        }
        if wanted.isEmpty { return result }
        if !BatchRename.canRenameTogether(wanted.map(\.from)) {
            result.failures.append(FileOpFailure(url: wanted[0].from, reason: .other("A folder can’t be renamed together with an item inside it.")))
            return result
        }
        do {
            try RenameRunner.run(wanted, move: moveWithoutReplacing)
            result.items = wanted.map { JournalItem(from: $0.from, to: $0.to) }
        } catch let failed as RenameRunner.Failure {
            result.failures.append(failed.failure)
            result.stranded = failed.stranded
        } catch {
            result.failures.append(FileOpFailure(url: wanted[0].from, error: error))
        }
        return result
    }
}
