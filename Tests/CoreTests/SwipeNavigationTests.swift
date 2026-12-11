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

    @Test func threeFingerSwipeRightGoesBack() {
        #expect(SwipeNavigation.direction(swipeDeltaX: -1) == .back)
        #expect(SwipeNavigation.direction(swipeDeltaX: 1) == .forward)
        #expect(SwipeNavigation.direction(swipeDeltaX: 0) == nil)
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
        #expect(SwipeNavigation.direction(mouseButton: 0) == nil)
    }
}
