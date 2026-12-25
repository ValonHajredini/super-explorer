import Foundation
import Observation

// What folders hold, as far as the launcher's "show when" conditions ask (LB1, X28): Xcode only where there is a project. The
// folder is read off the main thread and only the answer is kept; the bars follow it.
//
// **Forgetting a folder must never be something a bar can see (X28).** The answers used to be ONE observed dictionary of 64
// folders: every bar in every tab ran again on any change to it, and a new folder pushed an arbitrary old one out. Once that hit
// two folders that were both on screen, each one's bar read its folder again, which pushed the other out, for ever: a full core
// for days and gigabytes of memory. Here every folder's answers are an object of their own, a bar holds the one it shows and
// reads only that one, and `LauncherFits` forgets folders without changing anything anybody looks at.

/// One folder's answers: the patterns that were checked against its names, and the ones that matched (never the names themselves: a
/// 100,000-file folder costs two small sets).
@MainActor
@Observable
public final class LauncherFolderFit {
    public let folder: URL
    /// The patterns checked so far. It only grows, so a pattern is never "not checked yet" a second time.
    public fileprivate(set) var evaluated: Set<String> = []
    public fileprivate(set) var matched: Set<String> = []

    /// Everything that was ever asked about this folder: a new read checks all of it.
    @ObservationIgnored fileprivate var asked: Set<String> = []
    @ObservationIgnored fileprivate var isReading = false
    /// The folder changed, or more was asked, while it was being read.
    @ObservationIgnored fileprivate var again = false

    fileprivate init(folder: URL) { self.folder = folder }

    /// Has a read finished that checked all of `patterns`?
    public func covers(_ patterns: Set<String>) -> Bool { patterns.isSubset(of: evaluated) }
}

/// The folders' answers, shared by every bar and by the ⌥1…⌥9 commands (a number on a button is always the key that does it).
@MainActor
public final class LauncherFits {
    public typealias Read = @Sendable (URL, Set<String>) async -> Set<String>

    private struct Known { weak var fit: LauncherFolderFit? }

    private let capacity: Int
    private let pause: Duration
    private let read: Read
    /// Every answer somebody still holds — a bar, or `recent` — by folder path.
    private var known: [String: Known] = [:]
    /// The folders asked about last, newest at the end: Back shows its apps at once. Only this list is bounded; what a bar shows is
    /// held by the bar.
    private var recent: [LauncherFolderFit] = []
    /// How many folders were read so far (tests; the test driver).
    public private(set) var reads = 0

    /// - pause: the least time between two reads of one folder that keeps changing: a build that writes a file every few
    ///   milliseconds costs two reads a second, not one per change.
    public init(capacity: Int = 64, pause: Duration = .milliseconds(500), read: @escaping Read) {
        self.capacity = max(1, capacity)
        self.pause = pause
        self.read = read
    }

    /// The folder's answers: the same object for everybody who asks while anybody holds it. Empty until the first read is over.
    public func fit(for folder: URL) -> LauncherFolderFit {
        let path = folder.path
        let fit: LauncherFolderFit
        if let there = known[path]?.fit {
            fit = there
        } else {
            fit = LauncherFolderFit(folder: folder)
            if known.count >= 2 * capacity { known = known.filter { $0.value.fit != nil } }
            known[path] = Known(fit: fit)
        }
        if recent.last !== fit {
            recent.removeAll { $0 === fit }
            recent.append(fit)
            if recent.count > capacity { recent.removeFirst() }
        }
        return fit
    }

    /// See to it that `patterns` are checked in the folder. Nothing happens when they were, or are being checked right now.
    public func want(_ patterns: Set<String>, in fit: LauncherFolderFit) {
        guard !patterns.isSubset(of: fit.asked) else { return }
        fit.asked.formUnion(patterns)
        start(fit)
    }

    /// The folder may hold other things than when it was read (its listing changed, a pane came back to it): check everything that
    /// was asked again. Until the answer is there the old one stands, so nothing flickers.
    public func readAgain(_ fit: LauncherFolderFit) {
        guard !fit.asked.isEmpty else { return }
        start(fit)
    }

    private func start(_ fit: LauncherFolderFit) {
        guard !fit.isReading else { return fit.again = true }
        fit.isReading = true
        Task { [read, pause, weak self] in
            repeat {
                fit.again = false
                let asked = fit.asked
                self?.reads += 1
                let matched = await read(fit.folder, asked)
                // only a different answer is written: an observer that hears of nothing new asks for nothing new
                if fit.matched != matched { fit.matched = matched }
                if fit.evaluated != asked { fit.evaluated = asked }
                // what was never checked is checked at once; a folder that keeps changing waits a moment
                if fit.again, fit.covers(fit.asked) { try? await Task.sleep(for: pause) }
            } while fit.again
            fit.isReading = false
        }
    }
}
