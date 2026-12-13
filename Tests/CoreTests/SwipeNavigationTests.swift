import Testing

@testable import SuperExplorerCore

@Suite("N1 · swipes and mouse buttons mean Back and Forward")
struct SwipeNavigationTests {
    @Test func fingersMovingRightGoBackAndLeftGoForwardOnlyForAFullSwipe() {
        #expect(SwipeNavigation.direction(gestureAmount: 1) == .back)
        #expect(SwipeNavigation.direction(gestureAmount: -1) == .forward)
        #expect(SwipeNavigation.direction(gestureAmount: 0) == nil, "a swipe let go of halfway settles back to 0")
        #expect(SwipeNavigation.direction(gestureAmount: 0.4) == nil)
        #expect(SwipeNavigation.direction(gestureAmount: -0.4) == nil)
    }

    /// MS1: a swipe event's `deltaX` is +1 for "swipe left", and left is Back — for the trackpad's three-finger swipe and for
    /// the gesture a mouse driver posts for its Back button (Logi Options+: swipe mask 4 = left). N1 had it the other way round.
    @Test func aSwipeEventLeftIsBackAndRightIsForward() {
        #expect(SwipeNavigation.direction(swipeDeltaX: 1) == .back, "swipe left (deltaX +1): what a driver posts for the Back button")
        #expect(SwipeNavigation.direction(swipeDeltaX: -1) == .forward)
        #expect(SwipeNavigation.direction(swipeDeltaX: 0) == nil, "the gesture's first event (began) and an up / down swipe carry no deltaX")
    }

    @Test func aSidewaysSwipeMustBeMostlySideways() {
        #expect(SwipeNavigation.isHorizontal(deltaX: 30, deltaY: 5))
        #expect(!SwipeNavigation.isHorizontal(deltaX: 30, deltaY: 20), "a diagonal scroll is not a swipe")
        #expect(!SwipeNavigation.isHorizontal(deltaX: 0, deltaY: 0))
    }

    @Test func mouseButtonsThreeAndFourAreBackAndForward() {
        #expect(SwipeNavigation.direction(mouseButton: 3) == .back)
        #expect(SwipeNavigation.direction(mouseButton: 4) == .forward)
        #expect(SwipeNavigation.direction(mouseButton: 2) == nil, "the middle button is not navigation")
        // MS1: other numbers are logged, never guessed at (a mapping for 5 / 6 would misfire on mice that use them for something else)
        for other in [0, 1, 5, 6, 7, 31] { #expect(SwipeNavigation.direction(mouseButton: other) == nil, "button \(other)") }
        #expect(SwipeNavigation.direction(mouseButton: 0) == nil)
    }
}
