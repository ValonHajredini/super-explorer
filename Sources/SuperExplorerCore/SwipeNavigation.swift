import Foundation

/// What a trackpad swipe means for Back / Forward (Hap's P2, read from `NSEvent`s by the app layer). Pure, so the sign
/// conventions are pinned by tests: a mix-up here would make every swipe go the wrong way.
public enum SwipeNavigation {
    public enum Direction: String, Sendable { case back, forward }

    /// A two-finger swipe is a mostly sideways scroll: sideways travel must beat sideways-or-up/down travel by this factor.
    public static let dominance = 2.0

    public static func isHorizontal(deltaX: Double, deltaY: Double) -> Bool {
        abs(deltaX) > dominance * abs(deltaY)
    }

    /// The two-finger "swipe between pages" gesture as `NSEvent.trackSwipeEvent` reports it: the gesture amount runs from -1
    /// to 1 and is POSITIVE for fingers moving right. Like Safari and Finder, fingers moving right go Back and left go
    /// Forward, whatever the "natural scrolling" setting is (AppKit already accounts for it). Anything short of a full
    /// swipe (the amount settles back to 0) goes nowhere.
    public static func direction(gestureAmount: Double) -> Direction? {
        if gestureAmount >= 1 { return .back }
        if gestureAmount <= -1 { return .forward }
        return nil
    }

    /// The three-finger swipe (`swipe(with:)`, when macOS is set to "swipe between pages with three fingers"): Apple's
    /// `deltaX` is +1 for a swipe LEFT and -1 for a swipe RIGHT, so a swipe right goes Back.
    public static func direction(swipeDeltaX: Double) -> Direction? {
        if swipeDeltaX < 0 { return .back }
        if swipeDeltaX > 0 { return .forward }
        return nil
    }

    /// The mouse's extra buttons: button 3 (the one under the thumb, "back") and 4 ("forward").
    public static func direction(mouseButton: Int) -> Direction? {
        switch mouseButton {
        case 3: return .back
        case 4: return .forward
        default: return nil
        }
    }
}
