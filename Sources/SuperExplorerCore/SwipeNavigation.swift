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

    /// A swipe EVENT (`NSEvent.EventType.swipe`, `swipe(with:)`): `deltaX` is **+1 for "swipe left" and that means Back**, −1
    /// ("swipe right") means Forward — the convention since the three-finger swipe of Mac OS X 10.5, kept by every browser.
    /// Two things send it:
    /// - the trackpad's three-finger swipe, when macOS is set to "swipe between pages with three fingers" (the system picks
    ///   left / right from the fingers and the "natural scrolling" setting, so the sign already means Back / Forward);
    /// - **a mouse's Back / Forward buttons under a driver** — Logi Options+ ("Back" = its `OSX_GESTURE_BACK`), Mac Mouse Fix,
    ///   LinearMouse and SensibleSideButtons all post this gesture instead of a button press: Back is a navigation swipe
    ///   LEFT (`kIOHIDSwipeLeft`, `deltaX` +1), Forward one to the RIGHT (`deltaX` −1). (Read off Logi Options+ itself, MS1:
    ///   its `back_forward(back)` posts the gesture with swipe mask 4 = left for Back and 8 = right for Forward.)
    /// N1 had the sign the other way round, so on such a mouse Back asked for Forward (nothing, with no forward history).
    /// A driver posts a "began" event first whose `deltaX` is 0: that one goes nowhere.
    public static func direction(swipeDeltaX: Double) -> Direction? {
        if swipeDeltaX > 0 { return .back }
        if swipeDeltaX < 0 { return .forward }
        return nil
    }

    /// The mouse's extra buttons as macOS reports them with no driver in between: button 3 (the one under the thumb, "back")
    /// and 4 ("forward") — USB HID buttons 4 and 5. Other numbers are not guessed at: a mouse that reports its side buttons
    /// as 5 / 6, or the other way round, is told apart in the app's log (`features.navigation.mouse.log` under e2e, the
    /// unified log's `mouse` category otherwise), not by a mapping that would misfire on the mice that are right.
    public static func direction(mouseButton: Int) -> Direction? {
        switch mouseButton {
        case backMouseButton: return .back
        case forwardMouseButton: return .forward
        default: return nil
        }
    }

    public static let backMouseButton = 3
    public static let forwardMouseButton = 4
}
