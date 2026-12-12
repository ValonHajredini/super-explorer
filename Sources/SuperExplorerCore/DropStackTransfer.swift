import Foundation

// What "Move all to…" / "Copy all to…" did to the stack (DS1): which items arrived and where, which were already in the folder, which
// failed and why — read off the file operation's own `PasteResult` (by `from` → `to`, never by guessing names, so "name 2" and a
// moved-by-someone-else item are both told right) — and what is left in the stack afterwards.

public enum DropStackMode: Sendable, Equatable {
    case move, copy

    var verb: String { self == .move ? String(localized: "Moved") : String(localized: "Copied") }
    var infinitive: String { self == .move ? String(localized: "moved") : String(localized: "copied") }
}

public struct DropStackOutcome: Equatable, Sendable {
    public enum Result: Equatable, Sendable {
        /// Now at this path.
        case arrived(String)
        /// A move whose item already lives in the destination folder: nothing to do, and nothing wrong.
        case alreadyThere
        /// Could not be done (the reason is in the file operation's own words).
        case failed(FileOpFailure.Reason)
        /// The operation never got to it.
        case untouched
    }

    /// Every item of the stack with what happened to it, in the stack's order.
    public private(set) var results: [(path: String, result: Result)]
    /// The user cancelled the transfer (TR1): the items it never finished are `untouched` — they stay in the stack, no error.
    public private(set) var cancelled = false

    public static func == (a: Self, b: Self) -> Bool {
        a.cancelled == b.cancelled && a.results.count == b.results.count
            && zip(a.results, b.results).allSatisfy { $0.path == $1.path && $0.result == $1.result }
    }

    /// The top-most items: what is handed to the file operation. An item inside another item of the stack travels with it (a folder
    /// is moved whole, and moving its child first would only take the child out of it); the result of the outer one applies to it.
    public static func roots(of paths: [String]) -> [String] {
        let keys = Set(paths.map(DropStack.key))
        return paths.filter { DropStack.nearestAncestor(of: DropStack.key($0), in: keys) == nil }
    }

    /// `stack` = every path in the stack; `result` = what `FileOperations.paste` answered for `roots(of: stack)`.
    public init(stack: [String], result: PasteResult) {
        cancelled = result.cancelled
        var arrived: [String: String] = [:]
        for item in result.moved + result.copied {
            guard let from = item.from?.path, let to = item.to?.path else { continue }
            arrived[DropStack.key(from)] = to
        }
        var failed: [String: FileOpFailure.Reason] = [:]
        for failure in result.failures where failed[DropStack.key(failure.url.path)] == nil {
            failed[DropStack.key(failure.url.path)] = failure.reason
        }
        let already = Set(result.skipped.map { DropStack.key($0.path) })
        // the roots never hold one another, so the one an item travels with is the only root among the item and the folders above it
        var rootByKey: [String: String] = [:]
        for root in Self.roots(of: stack) { rootByKey[DropStack.key(root)] = root }
        let rootKeys = Set(rootByKey.keys)
        results = stack.map { path in
            // the root this item travels with (itself when it is one)
            let key = DropStack.key(path)
            let rootKey = rootKeys.contains(key) ? key : (DropStack.nearestAncestor(of: key, in: rootKeys) ?? key)
            let root = rootByKey[rootKey] ?? path
            // a failure wins over an arrival: a move across disks that copied but could not remove the original ("originalKept")
            // left the item where it was
            if let reason = failed[rootKey] { return (path, .failed(reason)) }
            if let to = arrived[rootKey] { return (path, .arrived(DropStackMoves.rebase(path, [(root, to)]))) }
            if already.contains(rootKey) { return (path, .alreadyThere) }
            return (path, .untouched)
        }
    }

    public var arrivedCount: Int { results.filter { if case .arrived = $0.result { true } else { false } }.count }
    public var alreadyCount: Int { results.filter { $0.result == .alreadyThere }.count }
    public var failedCount: Int { results.filter { if case .failed = $0.result { true } else { false } }.count }
    public var untouchedCount: Int { results.filter { $0.result == .untouched }.count }

    /// What one item of the stack becomes: itself (unchanged), its new place, or `nil` (it leaves the stack).
    private func replacement(of path: String, _ result: Result, mode: DropStackMode, keep: Bool) -> String? {
        guard mode == .move else { return path }
        switch result {
        case .arrived(let new): return keep ? new : nil
        case .alreadyThere: return keep ? path : nil
        case .failed, .untouched: return path
        }
    }

    /// The stack afterwards, for the items of this outcome. A **copy** never changes it. A **move**: with `keep` the items follow to where
    /// they are now (so the stack still points at them — they were moved, not removed); without it the items that arrived or were already
    /// there leave it. An item that failed (or was never reached) always stays, where it is, for another try.
    public func remaining(mode: DropStackMode, keep: Bool) -> [String] {
        results.compactMap { replacement(of: $0.path, $0.result, mode: mode, keep: keep) }
    }

    /// The whole `stack` afterwards, in its own order: the items of this outcome as `remaining` says, every other item (one the transfer
    /// was not handed — a missing one, one on a disk that is away) untouched.
    public func updated(stack: [String], mode: DropStackMode, keep: Bool) -> [String] {
        var changes: [String: String?] = [:]
        for (path, result) in results { changes[DropStack.key(path)] = replacement(of: path, result, mode: mode, keep: keep) }
        return stack.compactMap { path in changes[DropStack.key(path)] ?? path }
    }

    /// The items that stay marked with a reason on the card: path and plain-words sentence.
    public var failures: [(path: String, sentence: String)] {
        results.compactMap { path, result in
            if case .failed(let reason) = result { return (path, reason.sentence) }
            return nil
        }
    }

    /// Where an item went, by its (old) path.
    public func arrival(of path: String) -> String? {
        for (p, result) in results where DropStack.key(p) == DropStack.key(path) {
            if case .arrived(let to) = result { return to }
        }
        return nil
    }

    /// Where everything that arrived is now (for selecting it in the pane).
    public var arrivedPaths: [String] {
        results.compactMap { if case .arrived(let to) = $0.result { to } else { nil } }
    }

    /// "Moved 4 items to Documents." · "Moved “a.txt” to Documents." · "“a.txt” is already in Documents." ·
    /// "Copied 3 items to Documents. 1 item could not be copied." · "Nothing was moved. 2 items could not be moved." ·
    /// "Moved 2 items to Documents. Cancelled: 3 items not moved." · "Cancelled: nothing was copied."
    public func message(mode: DropStackMode, destination: String) -> String {
        let arrived = arrivedCount, already = alreadyCount, failed = failedCount
        var parts: [String] = []
        if arrived > 0 {
            let what = arrived == 1 ? "“\(Self.firstName(of: results, where: { if case .arrived = $0 { true } else { false } }))”" : Formatting.itemCount(arrived)
            parts.append(String(localized: "\(mode.verb) \(what) to \(destination)."))
        }
        if already > 0 {
            if already == 1 {
                let name = Self.firstName(of: results, where: { $0 == .alreadyThere })
                parts.append(String(localized: "“\(name)” is already in \(destination)."))
            } else {
                parts.append(String(localized: "\(already) items are already in \(destination)."))
            }
        }
        if failed > 0 {
            if arrived == 0 && already == 0 { parts.append(String(localized: "Nothing was \(mode.infinitive).")) }
            let count = Formatting.itemCount(failed)
            parts.append(String(localized: "\(count) could not be \(mode.infinitive)."))
        }
        if cancelled {
            if parts.isEmpty {
                parts.append(String(localized: "Cancelled: nothing was \(mode.infinitive)."))
            } else if untouchedCount > 0 {
                parts.append(String(localized: "Cancelled: \(Formatting.itemCount(untouchedCount)) not \(mode.infinitive)."))
            }
        }
        if parts.isEmpty { parts.append(String(localized: "Nothing was \(mode.infinitive).")) }
        return parts.joined(separator: " ")
    }

    private static func firstName(of results: [(path: String, result: Result)], where match: (Result) -> Bool) -> String {
        guard let first = results.first(where: { match($0.result) }) else { return "" }
        return (first.path as NSString).lastPathComponent
    }
}

extension DropStack {
    /// "Documents" for `/Users/me/Documents/a.txt` — the folder an item comes from, as the row's second line shows it ("/" for the top).
    public static func sourceFolderName(of path: String) -> String {
        let parent = PathUtil.normalize((path as NSString).deletingLastPathComponent)
        return parent == "/" ? "/" : (parent as NSString).lastPathComponent
    }

    /// The folders worth watching for changes under the stack's items (each once, in the order the items come), at most `limit`.
    public func watchedFolders(limit: Int) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for path in paths {
            let parent = PathUtil.normalize((path as NSString).deletingLastPathComponent)
            guard seen.insert(Self.key(parent)).inserted else { continue }
            out.append(parent)
            if out.count == limit { break }
        }
        return out
    }
}

// MARK: - dragging the stack out

/// Was a move the DROP of the stack's own drag (DS1)? The stack learns what a drop did from the journal, which says only "these files
/// moved". A move is taken for the stack's drop — so that, with "Keep the stack after moving" off, its items leave the stack — only when
/// it cannot be anything else:
/// - the drag is still in flight (AppKit hands the drop to the destination before it tells the source the drag ended), or it ended a
///   moment ago (`graceSeconds`, or while the DROP's transfer is still at work — one begun since the drag began and before the grace ran
///   out: `dropTransferRunning`) WITH a move — a cancelled drag, a copy (⌥, another disk, the card itself), a link or the Dock's Trash has
///   no move to match;
/// - no other drag has begun since ours — while it is in flight too: the system-wide drag pasteboard still has the `changeCount` our
///   session left (every drag that starts, in any app, rewrites it — D1's rule for its own drags, `FileDrop.isOwn(urls:)`), so a Finder
///   drag of the same files, or a later drag of them in a pane, is never ours;
/// - every file that moved is one the drag carried.
/// Anything else (⌘X ⌘V of the same files a second later, an undo, a rename) is followed like any move: the items stay, at their new place.
public struct DropStackDrag: Equatable, Sendable {
    public static let graceSeconds: TimeInterval = 6

    /// What the drag carries (`DropStack.key`s).
    public let keys: Set<String>
    /// The drag pasteboard's `changeCount` once our session had written to it.
    public let changeCount: Int
    /// When the drag ended with a move (nil = still in flight).
    public private(set) var endedAt: Date?
    /// The transfers (TR1 ids) that were already running when the drag began: none of them can be its drop.
    public let transfersBefore: Set<UUID>
    /// The transfers that may be the drop's, fixed once the grace is over (`closeGrace`): a transfer begun later is somebody else's.
    public private(set) var dropTransfers: Set<UUID>?

    public init(carrying paths: [String], changeCount: Int, transfersRunning: Set<UUID> = []) {
        keys = Set(paths.map(DropStack.key))
        self.changeCount = changeCount
        transfersBefore = transfersRunning
    }

    /// Is the drop's own transfer still at work, among the transfers `running` now? Only one begun since the drag began counts — a long
    /// copy that was already running, or (once the grace is over) one begun later, never keeps the moment open, so a move made meanwhile
    /// (⌘X ⌘V of the same files) is not taken for the drop.
    public func dropTransferRunning(among running: Set<UUID>) -> Bool {
        if let dropTransfers { return !running.isDisjoint(with: dropTransfers) }
        return !running.subtracting(transfersBefore).isEmpty
    }

    /// The grace after the drag ended is over: the drop began its transfer by now (D1 begins it at the drop; a sidebar drop a moment
    /// later, once it has read the URLs), so the transfers that can be the drop's are the ones `running` now that began since the drag did.
    public mutating func closeGrace(running: Set<UUID>) {
        dropTransfers = running.subtracting(transfersBefore)
    }

    /// AppKit says the drag ended; `moved` = its operation holds a move (or the generic one Finder may answer). `false` = no drop of this
    /// drag can move anything any more: forget it.
    public mutating func ended(moved: Bool, at date: Date) -> Bool {
        guard moved else { return false }
        endedAt = date
        return true
    }

    public enum Verdict: Equatable, Sendable {
        /// The drop of this drag.
        case ours
        /// Some other move; the drag may still drop.
        case notOurs
        /// Too late, or another drag began since: forget the drag.
        case expired
    }

    /// `froms` = where the moved files were; `changeCount` = the drag pasteboard's now; `transferRunning` = the drop's transfer (TR1) is
    /// still at work (`dropTransferRunning`) — a big drop journals its move only when its transfer is done, minutes later perhaps, so the
    /// moment lasts while it runs.
    public func judge(froms: [String], now: Date, changeCount current: Int, transferRunning: Bool = false) -> Verdict {
        // another drag began since ours — in flight or ended, ours is over (one pointer drags one thing at a time): this is also what
        // ends a drag whose "ended" AppKit never delivered, so it can never stay "in flight" and claim some later move
        if current != changeCount { return .expired }
        if let endedAt, !transferRunning, now.timeIntervalSince(endedAt) > Self.graceSeconds { return .expired }
        let moved = Set(froms.map(DropStack.key))
        return !moved.isEmpty && moved.isSubset(of: keys) ? .ours : .notOurs
    }
}
