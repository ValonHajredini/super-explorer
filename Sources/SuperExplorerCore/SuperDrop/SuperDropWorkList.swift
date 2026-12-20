import Foundation
import Synchronization

/// The files of one transfer that no line has begun (NB8, rule book §15.4): every line takes the next one when it is free, so a fast line carries more files than a slow one and no
/// file is sent twice. A file a lost line had under way goes back and is taken first. Thread-safe: the lines work on queues of their own.
public final class SuperDropWorkList: Sendable {
    private struct State {
        var next: Int
        var end: Int
        var isFile: [Bool]
        var skipped: Set<Int> = []
        var givenBack: [Int] = []
        var taken = 0
    }

    private let state: Mutex<State>

    /// `isFile[i]`: the list's entry `i` is a file; the work is the files from `first` on (a resumed transfer starts at `first`).
    public init(isFile: [Bool], first: Int = 0) {
        state = Mutex(State(next: max(0, first), end: isFile.count, isFile: isFile))
    }

    /// The next file nobody has begun, or `nil` when there is none.
    public func take() -> Int? {
        state.withLock {
            if !$0.givenBack.isEmpty {
                let index = $0.givenBack.removeFirst()
                $0.taken += 1
                return index
            }
            while $0.next < $0.end, !$0.isFile[$0.next] || $0.skipped.contains($0.next) { $0.next += 1 }
            guard $0.next < $0.end else { return nil }
            defer { $0.next += 1 }
            $0.taken += 1
            return $0.next
        }
    }

    /// A line was lost with `index` under way: it is taken again, before the others (§15.5).
    public func giveBack(_ index: Int) {
        state.withLock {
            guard !$0.givenBack.contains(index) else { return }
            $0.givenBack.append(index)
            $0.givenBack.sort()
            $0.taken -= 1
        }
    }

    /// The receiver will not take this file (§13.6): it is not sent.
    public func skip(_ index: Int) { state.withLock { _ = $0.skipped.insert(index) } }

    /// Files nobody has begun (what the governor asks).
    public var unstarted: Int {
        state.withLock {
            var count = $0.givenBack.count
            var index = $0.next
            while index < $0.end {
                if $0.isFile[index], !$0.skipped.contains(index) { count += 1 }
                index += 1
            }
            return count
        }
    }

    /// No file is left to begin.
    public var isEmpty: Bool { state.withLock { $0.givenBack.isEmpty && !Self.hasMore($0) } }

    private static func hasMore(_ state: State) -> Bool {
        var index = state.next
        while index < state.end {
            if state.isFile[index], !state.skipped.contains(index) { return true }
            index += 1
        }
        return false
    }
}
