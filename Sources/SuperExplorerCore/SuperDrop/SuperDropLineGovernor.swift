import Foundation

/// How many lines one transfer uses at once (NB8, rule book §15.4), decided by measuring and never by a guess about the network. **Pure: the clock and the numbers are handed in.**
///
/// The rule: begin with one line. When `startAfter` seconds have passed, files that nobody began are left and what is left would still take longer than `minRemaining`
/// seconds at the speed measured, add a line. `interval` seconds after each added line, compare the speed of all lines with the speed just before it: when it grew by
/// at least `minGain` (10 %) keep the line (and add the next one at once while the same conditions hold, up to `maxLines`); when it did not, take that line away again and
/// settle — no line is added for the rest of the transfer (unless the road changes: `reset`). Taking away a line never loses a file (§15.5).
public struct SuperDropLineGovernor: Sendable {
    public enum Decision: Sendable, Equatable { case hold, add, dropLast }

    public let maxLines: Int
    public let startAfter: Double
    public let interval: Double
    public let minGain: Double
    public let minRemaining: Double

    /// A line was taken away because it did not help: nothing is added any more.
    public private(set) var settled = false
    private var begin: Double?
    /// The moment and byte count the current measuring window began at.
    private var markTime = 0.0
    private var markBytes: Int64 = 0
    /// The speed measured just before the line under test was added.
    private var rateBefore = 0.0
    private var testing = false

    public init(maxLines: Int = 4, startAfter: Double = 0.5, interval: Double = 1.0, minGain: Double = 0.10, minRemaining: Double = 1.0) {
        self.maxLines = max(1, min(4, maxLines))
        self.startAfter = startAfter
        self.interval = interval
        self.minGain = minGain
        self.minRemaining = minRemaining
    }

    /// Start measuring again (a better road came or one went): a line count that was right for the old road says nothing about the new one.
    public mutating func reset(now: Double, bytes: Int64) {
        settled = false
        testing = false
        begin = now
        markTime = now
        markBytes = bytes
        rateBefore = 0
    }

    /// Called about every 0.25 s while the files go out. `lines`: lines carrying the transfer now. `bytes`: all bytes sent so far on every line. `unstartedFiles`: files no line has begun.
    /// `remainingBytes`: bytes still to send (the files under way included).
    public mutating func tick(now: Double, lines: Int, bytes: Int64, unstartedFiles: Int, remainingBytes: Int64) -> Decision {
        if begin == nil { reset(now: now, bytes: bytes) }
        guard maxLines > 1 else { return .hold }
        let elapsed = now - markTime
        let rate = elapsed > 0 ? Double(bytes - markBytes) / elapsed : 0
        if testing {
            guard elapsed >= interval else { return .hold }
            testing = false
            if rate >= rateBefore * (1 + minGain) { return add(now: now, lines: lines, rate: rate, bytes: bytes, unstarted: unstartedFiles, remaining: remainingBytes) }
            settled = true
            markTime = now
            markBytes = bytes
            return .dropLast
        }
        guard !settled else { return .hold }
        if lines == 1, now - (begin ?? now) < startAfter { return .hold }
        if lines > 1, elapsed < interval { return .hold }
        return add(now: now, lines: lines, rate: rate, bytes: bytes, unstarted: unstartedFiles, remaining: remainingBytes)
    }

    private mutating func add(now: Double, lines: Int, rate: Double, bytes: Int64, unstarted: Int, remaining: Int64) -> Decision {
        guard lines < maxLines, unstarted >= 1, rate > 0 else {
            markTime = now
            markBytes = bytes
            return .hold
        }
        // a transfer that is nearly over gains nothing from one more connection
        guard Double(remaining) / rate >= minRemaining else { return .hold }
        rateBefore = rate
        testing = true
        markTime = now
        markBytes = bytes
        return .add
    }

    /// The caller reports the moment a line really came up (the connection takes a moment), so the window starts there.
    public mutating func lineAdded(now: Double, bytes: Int64) {
        markTime = now
        markBytes = bytes
    }
}
