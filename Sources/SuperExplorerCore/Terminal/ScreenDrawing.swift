/// When a terminal's screen is drawn (X28).
///
/// AppKit draws a window that is not on screen like one in front: an agent at work in a tab behind another one had every line painted, which
/// was 95 % of what it cost the app (6 – 8 % of a core each). So a screen that is not shown is drawn at most every `pause` seconds; the moment
/// it is shown everything that was left out is drawn at once.
///
/// It is always drawn within `pause` seconds after its last change, shown or not: what the tab overview shows and the first moment of a tab that
/// comes forward are never older than that, and nothing stays wrong should the news that the window shows not come.
public struct ScreenDrawing: Equatable, Sendable {
    /// What to do about a change.
    public enum Answer: Equatable, Sendable {
        /// Draw the part that changed.
        case part
        /// Draw everything: changes before this one were not drawn.
        case all
        /// Not now; ask `due` in so many seconds.
        case later(Double)
    }

    /// The least time between two drawings of a screen that is not shown, in seconds.
    public static let pause = 2.0

    /// Something has changed that is not drawn yet.
    public private(set) var isOwed = false
    private var lastHidden: Double?

    public init() {}

    /// The screen changed.
    public mutating func changed(isShown: Bool, now: Double) -> Answer {
        if !isShown {
            let wait = wait(now)
            guard wait <= 0 else {
                isOwed = true
                return .later(wait)
            }
            lastHidden = now
        }
        defer { isOwed = false }
        return isOwed || !isShown ? .all : .part
    }

    /// The window came on screen, or a wait is over: what about the changes that are not drawn yet (`nil`: there are none)?
    public mutating func due(isShown: Bool, now: Double) -> Answer? {
        isOwed ? changed(isShown: isShown, now: now) : nil
    }

    /// How long a screen that is not shown has to wait for its next drawing.
    private func wait(_ now: Double) -> Double {
        guard let lastHidden, now >= lastHidden else { return 0 }
        return lastHidden + Self.pause - now
    }
}
