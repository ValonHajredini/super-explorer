import Foundation

/// What a transfer is, for its wording.
public enum TransferKind: String, Sendable, Equatable {
    case copy, move, duplicate
    /// Unpacking an archive (P4): the bar counts the bytes written, its total is the unpacked size the archive's table of contents gives.
    case extract
    /// Making a ZIP (I2). `ditto` says nothing about how far it is: the bar is indeterminate.
    case compress
    /// A file going to another computer over Super Drop (NB2); the bar counts the bytes sent.
    case send
    /// A file coming from another computer over Super Drop (NB2); the bar counts the bytes received.
    case receive
}

/// The words and numbers of a transfer row, pure so they are unit-tested (Hap's `features/transfers/logic.ts`): the title, the bar's
/// fraction, the line under it ("1.2 GB of 4.8 GB — about 2 min left"), the time left. Sizes come from the system's byte formatter,
/// every phrase goes through `String(localized:)`.
public enum TransferText {
    /// A transfer that is over sooner than this never shows (it would only flicker).
    public static let showAfter: TimeInterval = 0.4
    /// No "time left" until a transfer has run this long: the first seconds say nothing.
    public static let etaAfter: TimeInterval = 1.5

    /// "Copying 3 items to “Downloads”" · "Moving 1 item to “Documents”" · "Duplicating 2 items" — Finder's words, the folder in its quotes.
    public static func title(kind: TransferKind, items: Int, destinationName: String) -> String {
        let count = Formatting.itemCount(items)
        switch kind {
        case .copy: return String(localized: "Copying \(count) to “\(destinationName)”")
        case .move: return String(localized: "Moving \(count) to “\(destinationName)”")
        case .duplicate: return String(localized: "Duplicating \(count)")
        case .extract: return String(localized: "Extracting \(count) to “\(destinationName)”")
        case .compress: return String(localized: "Compressing \(count)")
        case .send: return String(localized: "Sending \(count) to “\(destinationName)”")
        case .receive: return String(localized: "Receiving \(count) from “\(destinationName)”")
        }
    }

    /// "Sending “Report.pdf” to “OFFICE-PC”" (NB2).
    public static func sendTitle(file: String, computer: String) -> String { String(localized: "Sending “\(file)” to “\(computer)”") }
    /// "Receiving “Report.pdf” from “Maya’s MacBook Pro”" (NB2).
    public static func receiveTitle(file: String, computer: String) -> String { String(localized: "Receiving “\(file)” from “\(computer)”") }
    /// "Sending 1,000 items to “OFFICE-PC”" (NB4: files and folders; `items` = files plus folders, rule book §9.4).
    public static func sendTitle(items: Int, computer: String) -> String {
        String(localized: "Sending \(Formatting.itemCount(items)) to “\(computer)”")
    }
    /// "Receiving 1,000 items from “Maya’s MacBook Pro”" (NB4).
    public static func receiveTitle(items: Int, computer: String) -> String {
        String(localized: "Receiving \(Formatting.itemCount(items)) from “\(computer)”")
    }
    /// The line of a send that takes its turn after another one to the same computer (NB4).
    public static var waitingForEarlierSend: String { String(localized: "Waiting for the transfer before it…") }

    /// The line of a transfer that takes its turn after another one in the same folders.
    public static var waiting: String { String(localized: "Waiting for another transfer to finish…") }

    /// How far along it is, 0…1 — or `nil` when that is not known: the pre-walk has no total (yet), or more bytes have been written
    /// than it counted (the folder grew), so no honest percentage exists. A tree of empty files has no bytes to go by; its files are
    /// the measure.
    public static func fraction(_ s: TransferTracker.Snapshot) -> Double? {
        guard let total = s.bytesTotal else { return nil }
        if total == 0 {
            guard let files = s.filesTotal, files > 0 else { return nil }
            return min(1, Double(s.filesDone) / Double(files))
        }
        if s.bytesDone > total { return nil }
        return Double(s.bytesDone) / Double(total)
    }

    /// "a few seconds left" · "about 35 sec left" · "about 2 min left" · "about 3 hr left".
    public static func timeLeft(seconds: Double) -> String {
        if seconds < 10 { return String(localized: "a few seconds left") }
        if seconds < 55 {
            let rounded = Int((seconds / 5).rounded()) * 5
            return String(localized: "about \(rounded) sec left")
        }
        if seconds < 5400 {
            let minutes = max(1, Int((seconds / 60).rounded()))
            return String(localized: "about \(minutes) min left")
        }
        let hours = Int((seconds / 3600).rounded())
        return String(localized: "about \(hours) hr left")
    }

    /// The line under the bar: "1.2 GB of 4.8 GB — about 2 min left". Without a total it can only say what has been done so far
    /// ("1.2 GB copied").
    /// With a `speed` ("12 MB/s", NB4) it reads "1.2 GB of 4.8 GB — 12 MB/s — about 2 min left"; without one nothing changes.
    public static func progressLine(_ s: TransferTracker.Snapshot, kind: TransferKind, timeLeft: String?, speed: String? = nil) -> String {
        if s.isWaiting { return waiting }
        if kind == .compress { return String(localized: "Compressing…") }
        guard let total = s.bytesTotal, s.bytesDone <= total else {
            if s.bytesDone == 0 { return String(localized: "Preparing…") }
            switch kind {
            case .move: return String(localized: "\(size(s.bytesDone)) moved")
            case .extract: return String(localized: "\(size(s.bytesDone)) extracted")
            case .copy, .duplicate, .compress: return String(localized: "\(size(s.bytesDone)) copied")
            case .send: return String(localized: "\(size(s.bytesDone)) sent")
            case .receive: return String(localized: "\(size(s.bytesDone)) received")
            }
        }
        var base = String(localized: "\(size(s.bytesDone)) of \(size(total))")
        if let speed { base = String(localized: "\(base) — \(speed)") }
        guard let timeLeft else { return base }
        return String(localized: "\(base) — \(timeLeft)")
    }

    /// "12 MB/s" — the smoothed rate in the system's units; `nil` while there is no estimate (under 1 byte a second counts as none).
    public static func speed(bytesPerSecond: Double) -> String? {
        guard bytesPerSecond >= 1 else { return nil }
        return String(localized: "\(size(Int64(bytesPerSecond)))/s")
    }

    /// A size as the row writes it: "0 KB" rather than "Zero bytes".
    public static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        formatter.includesActualByteCount = false
        if bytes <= 0 { formatter.allowedUnits = [.useKB] }
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

/// A smoothed speed, for "about 2 min left": an exponential moving average of the speed between two looks, whose weight grows with the
/// time between them, so a burst of quick looks never outweighs a slow stretch.
public struct TransferRate: Sendable, Equatable {
    /// The rate forgets its past with this time constant (seconds).
    public static let timeConstant: TimeInterval = 4

    private var lastTime: TimeInterval?
    private var lastBytes: Int64 = 0
    /// Bytes per second, smoothed; 0 = no estimate yet.
    public private(set) var bytesPerSecond: Double = 0

    public init() {}

    /// Look at the transfer: `bytes` done at time `now` (seconds, any monotonic clock).
    public mutating func add(bytes: Int64, at now: TimeInterval) {
        defer { lastBytes = bytes }
        guard let last = lastTime else {
            lastTime = now
            return
        }
        let dt = now - last
        guard dt > 0 else {
            lastBytes = max(lastBytes, bytes)
            return
        }
        let instant = Double(max(0, bytes - lastBytes)) / dt
        bytesPerSecond = bytesPerSecond == 0 ? instant : bytesPerSecond + (1 - exp(-dt / Self.timeConstant)) * (instant - bytesPerSecond)
        lastTime = now
    }

    /// Seconds to go for `remaining` bytes at the smoothed rate, or `nil` without an estimate.
    public func secondsLeft(remaining: Int64) -> Double? {
        guard bytesPerSecond > 0, remaining > 0 else { return nil }
        return Double(remaining) / bytesPerSecond
    }
}
