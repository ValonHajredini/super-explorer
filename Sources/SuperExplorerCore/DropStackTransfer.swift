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

    public static func == (a: Self, b: Self) -> Bool {
        a.results.count == b.results.count && zip(a.results, b.results).allSatisfy { $0.path == $1.path && $0.result == $1.result }
    }

    /// The top-most items: what is handed to the file operation. An item inside another item of the stack travels with it (a folder
    /// is moved whole, and moving its child first would only take the child out of it); the result of the outer one applies to it.
    public static func roots(of paths: [String]) -> [String] {
        let keys = paths.map(DropStack.key)
        return paths.enumerated().filter { index, _ in
            !keys.enumerated().contains { other, key in other != index && keys[index].hasPrefix(key + "/") }
        }.map(\.element)
    }

    /// `stack` = every path in the stack; `result` = what `FileOperations.paste` answered for `roots(of: stack)`.
    public init(stack: [String], result: PasteResult) {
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
        let roots = Self.roots(of: stack)
        results = stack.map { path in
            // the root this item travels with (itself when it is one)
            let key = DropStack.key(path)
            let root = roots.first { key == DropStack.key($0) || key.hasPrefix(DropStack.key($0) + "/") } ?? path
            let rootKey = DropStack.key(root)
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
    /// "Copied 3 items to Documents. 1 item could not be copied." · "Nothing was moved. 2 items could not be moved."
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
