/// Slows down updates that would never end (X28).
///
/// A view that follows the model is updated again whenever something it read has changed (`ObservationLoop`). When the update changes what
/// it reads itself, or what another view reads that changes the first one's again, they keep each other going for as long as the app runs: a
/// full core, and whatever an update leaves behind piles up. (The launcher bars did that for days, until the app held 40 GB.) That is a
/// mistake to be fixed where it is made; this keeps one that was not found from taking the whole Mac with it.
///
/// It watches the updates made at ONE place in the code, however many views run them (thirteen tabs have thirteen bars). Once they have
/// taken a fifth of the main thread for two whole minutes — nothing a person does with the app lasts like that — each has to wait its
/// turn, so that a few percent are left to them. It lets go by itself as soon as updates are asked for more slowly than that.
public struct LoopFuse: Sendable, Equatable {
    /// The share of the main thread that is too much for one place.
    public static let limit = 0.2
    /// How long it has to last, in seconds.
    public static let patience = 120.0
    /// The share that is left to it while it is slowed.
    public static let leftover = 0.03
    /// The share is worked out over spans this long.
    static let span = 10.0

    private var spanStart: Double?
    private var work = 0.0
    private var runs = 0
    private var busySince: Double?
    private var lastEnd = 0.0
    private var nextStart = 0.0
    /// How long an update has to wait for the one before it. 0 = not slowed.
    public private(set) var pause = 0.0

    public init() {}

    public var isSlowing: Bool { pause > 0 }

    /// An update ran. Answers whether this was the one that made the fuse act (once: that is the moment to write it down).
    @discardableResult
    public mutating func ran(from start: Double, to end: Double) -> Bool {
        let from = spanStart ?? start
        spanStart = from
        work += end - start
        runs += 1
        lastEnd = end
        guard end - from >= Self.span else { return false }
        defer {
            spanStart = end
            work = 0
            runs = 0
        }
        guard !isSlowing else { return false }
        guard work / (end - from) >= Self.limit else {
            busySince = nil
            return false
        }
        let since = busySince ?? from
        busySince = since
        guard end - since >= Self.patience else { return false }
        pause = work / Double(runs) / Self.leftover
        nextStart = end + pause
        return true
    }

    /// An update is asked for: how long it has to wait (0 = it runs at once).
    public mutating func wait(at now: Double) -> Double {
        guard isSlowing else { return 0 }
        // nothing was asked for while the pause went by, and nobody is waiting: what drove them is over
        if now > max(nextStart, lastEnd + pause) {
            self = LoopFuse()
            return 0
        }
        let start = max(now, nextStart)
        nextStart = start + pause
        return start - now
    }
}
