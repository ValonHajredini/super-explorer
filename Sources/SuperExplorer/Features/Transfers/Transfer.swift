import AppKit
import Observation
import SuperExplorerCore

/// One copy, move or duplicate as the UI knows it: what the popover row shows, what the toolbar ring adds up, what the test driver
/// reports. The counters live in the `TransferTracker` (written by the copying thread); the transfer centre looks at them ~8 times a
/// second and this object keeps the last look — so SwiftUI and the toolbar refresh a few times a second, not per chunk.
@Observable
final class Transfer: Identifiable {
    let id = UUID()
    let kind: TransferKind
    /// How many items the user asked to transfer.
    let itemCount: Int
    /// The folder the items go to (a duplicate: the folder they are in).
    let destination: URL
    @ObservationIgnored let tracker: TransferTracker
    /// The window that asked: the popover opens there.
    @ObservationIgnored weak var window: NSWindow?

    /// The last look at the counters.
    private(set) var snapshot = TransferTracker.Snapshot()
    /// Has it run long enough to be shown (`TransferText.showAfter`)? A transfer over sooner never appears.
    private(set) var isVisible = false
    /// Cancel was pressed: the row says so until the transfer ends.
    private(set) var isCancelling = false
    /// "about 2 min left" — only once there is a rate worth trusting and a total to count down to.
    private(set) var timeLeft: String?
    /// "12 MB/s" — Super Drop transfers only (NB4).
    private(set) var speed: String?
    /// Super Drop (NB8): the road the lines of this transfer run on (the best one), and how many lines carry it; the speed line says "over Cable".
    var road: SuperDropRoadKind?
    var lineCount = 1
    /// A send that stands in line behind another one to the same computer (NB4): its row says so until it starts.
    var waitsInLine = false
    /// Super Drop (NB5): the names the receiving system changed, and the computer's name for the row's line ("2 names were changed on OFFICE-PC" + Show).
    var changedNames: SuperDropNamesReport?
    var changedNamesComputer = ""
    /// Super Drop (NB6): the line broke and the transfer waits for the other computer, or has waited too long. The row says so, the bar stays where it stopped,
    /// and the ring does not turn for it.
    enum Pause: Equatable {
        case waiting(computer: String)
        case noContact(computer: String)
        /// NB9 (§16.4): this Mac is hidden from that computer (Nobody, or Only computers I trust and it is not one), so the transfer waits until it is visible again.
        case hidden(computer: String)
    }
    var pause: Pause?
    var isPaused: Bool { pause != nil }
    /// The row's "Try again" and "Remove" (only while no contact has been made for the limit) and what ⌘Q does with it: `true` = put away, not cancelled.
    @ObservationIgnored var onTryAgain: (() -> Void)?
    @ObservationIgnored var onRemove: (() -> Void)?
    @ObservationIgnored var onQuit: (() -> Bool)?

    @ObservationIgnored let startedAt: TimeInterval
    @ObservationIgnored private var rate = TransferRate()
    @ObservationIgnored private(set) var publisher: TransferProgressPublisher?
    /// Claimed in order, at the moment the user acted (`TransferLanes.arrive`).
    @ObservationIgnored let arrival: TransferLanes.Arrival?
    /// A title of its own (Super Drop's: the file and the computer, not a folder).
    @ObservationIgnored let titleOverride: String?
    /// A network transfer shows a question first and is no file operation for the system: nothing is published to it.
    @ObservationIgnored let publishes: Bool
    init(
        kind: TransferKind, itemCount: Int, destination: URL, tracker: TransferTracker, arrival: TransferLanes.Arrival?, window: NSWindow?,
        titleOverride: String? = nil
    ) {
        self.titleOverride = titleOverride
        self.publishes = arrival != nil
        self.kind = kind
        self.itemCount = itemCount
        self.destination = destination
        self.tracker = tracker
        self.arrival = arrival
        self.window = window
        self.startedAt = ProcessInfo.processInfo.systemUptime
        publisher = publishes ? TransferProgressPublisher(kind: kind, destination: destination) { [tracker] in tracker.cancel() } : nil
    }

    // MARK: what a row says

    var title: String {
        if let titleOverride { return titleOverride }
        return TransferText.title(kind: kind, items: itemCount, destinationName: PathUtil.folderTitle(destination, rootName: String(localized: "Macintosh HD")))
    }
    /// 0…1, or `nil` when no honest percentage exists (an indeterminate bar).
    var fraction: Double? { TransferText.fraction(snapshot) }
    /// "1.2 GB of 4.8 GB — about 2 min left" · "Waiting for another transfer to finish…"
    var line: String {
        if isCancelling { return String(localized: "Cancelling…") }
        if waitsInLine { return TransferText.waitingForEarlierSend }
        switch pause {
        case .waiting(let computer): return String(localized: "Paused — waiting for \(computer)")
        case .noContact(let computer): return String(localized: "No contact with \(computer) for 24 hours")
        case .hidden(let computer): return String(localized: "Paused — this Mac is hidden. Waiting until it is visible to \(computer)")
        case nil: break
        }
        return TransferText.progressLine(snapshot, kind: kind, timeLeft: timeLeft, speed: speed)
    }
    /// The file being written right now.
    var currentName: String { snapshot.currentName }
    var isWaiting: Bool { snapshot.isWaiting || waitsInLine }

    // MARK: acting

    /// The Cancel button: stop it. The copy in progress is removed again, what finished stays.
    func cancel() {
        guard !isCancelling else { return }
        isCancelling = true
        tracker.cancel()
    }

    // MARK: the centre's look

    /// Take a look at the counters. `now` is a monotonic clock in seconds.
    func refresh(now: TimeInterval) {
        // cancelled from outside the popover (Finder's × on the published progress, the quit): the row says so too
        if !isCancelling, tracker.isCancelled { isCancelling = true }
        let current = tracker.snapshot()
        if current != snapshot { snapshot = current }
        rate.add(bytes: current.bytesDone, at: now)
        let elapsed = now - startedAt

        var left: String?
        if let total = current.bytesTotal, elapsed >= TransferText.etaAfter, current.bytesDone > 0, current.bytesDone <= total,
            let seconds = rate.secondsLeft(remaining: total - current.bytesDone)
        {
            left = TransferText.timeLeft(seconds: seconds)
        }
        if left != timeLeft { timeLeft = left }
        var speedText: String?
        if !publishes, elapsed >= TransferText.etaAfter, current.bytesDone > 0 { speedText = TransferText.speed(bytesPerSecond: rate.bytesPerSecond).map { SuperDropRoads.line(speed: $0, road: road) } }
        if speedText != speed { speed = speedText }

        if !isVisible, elapsed >= TransferText.showAfter {
            isVisible = true
            publisher?.publish()  // the system hears of it when the user can see it too
        }
        if isVisible {
            publisher?.update(current, bytesPerSecond: rate.bytesPerSecond, secondsLeft: rate.secondsLeft(remaining: max(0, (current.bytesTotal ?? 0) - current.bytesDone)))
        }
    }

    /// The transfer is over: take it off the system's list.
    func finish() {
        publisher?.unpublish()
        publisher = nil
    }

    /// What the test driver is told.
    var testState: [String: Any] {
        [
            "id": id.uuidString, "kind": kind.rawValue, "items": itemCount, "destination": destination.path, "title": title,
            "visible": isVisible, "waiting": isWaiting, "cancelling": isCancelling, "line": line, "current": currentName,
            "bytesDone": snapshot.bytesDone, "bytesTotal": snapshot.bytesTotal.map { $0 as Any } ?? NSNull(),
            "filesDone": snapshot.filesDone, "filesTotal": snapshot.filesTotal.map { $0 as Any } ?? NSNull(),
            "fraction": fraction.map { $0 as Any } ?? NSNull(), "speed": speed ?? "", "road": road?.token ?? "", "lines": lineCount, "inLine": waitsInLine, "published": publisher != nil && isVisible,
            "paused": pause.map { p -> String in if case .waiting = p { return "waiting" } else { return "noContact" } } ?? "",
        ]
    }
}
