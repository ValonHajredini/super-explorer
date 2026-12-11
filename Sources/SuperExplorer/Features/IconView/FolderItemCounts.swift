import Foundation
import SuperExplorerCore

/// "12 items" under a folder tile. Counted off the main thread (a folder of 100,000 entries takes a moment), at most a few
/// folders at a time and the newest tile first, and remembered together with the folder's modification time: a tile that
/// comes back on screen shows the remembered count at once and recounts only when the stamp says the folder changed.
final class FolderItemCounts {
    static let shared = FolderItemCounts()

    struct Counted {
        var count: Int?
        var stamp: Date?
    }

    private var counted: [String: Counted] = [:]
    private let gate = LIFOGate(limit: 4)
    /// How many folders were actually read (the benchmark and the tests use it to see that a revisit costs nothing).
    private(set) var countsPerformed = 0
    private let capacity = 5000

    /// What is remembered for this folder (possibly out of date).
    func remembered(_ url: URL) -> Counted? { counted[url.path] }

    /// The folder's item count: the remembered one when the folder has not changed since it was counted, else counted now.
    /// `nil` = unreadable (the tile shows nothing). A cancelled caller gets what was remembered.
    func count(for url: URL) async -> Int? {
        let key = url.path
        let stamp = await DirectoryLister.stampOf(url)
        if let known = counted[key], let stamp, known.stamp == stamp { return known.count }
        do { try await gate.acquire() } catch { return counted[key]?.count }
        let measured = await Self.measure(url)
        await gate.release()
        if counted.count >= capacity { counted.removeAll(keepingCapacity: true) }
        counted[key] = Counted(count: measured.count, stamp: measured.stamp)
        countsPerformed += 1
        return measured.count
    }

    /// The stamp is taken BEFORE the count, so a change made while counting leaves the stamp older than the folder and the
    /// next check recounts (the same reasoning as `DirectoryVerify`).
    @concurrent
    private static func measure(_ url: URL) async -> Counted {
        let stamp = DirectoryLister.modificationStamp(of: url)
        return Counted(count: FolderItemCounter.count(in: url), stamp: stamp)
    }
}
