import Foundation
import Testing

@testable import SuperExplorerCore

/// X10 — a folder taken over from Finder opens where Finder's window was, at its size: the window seems to turn into Super Explorer
/// instead of a small window giving way to a bigger one somewhere else.
@Suite("X10 · window in Finder's place")
struct WindowInPlaceTests {
    /// A primary display of 3200 × 1800 points (visible: under a 30-point menu bar, over a 101-point Dock) and a second one to its left.
    private let primary = SessionFrame(x: 0, y: 101, width: 3200, height: 1669)
    private let left = SessionFrame(x: -1728, y: -397, width: 1728, height: 1085)
    private var screens: [SessionFrame] { [primary, left] }

    @Test func theWindowServersRectangleIsTurnedIntoAppKitCoordinates() {
        // a Finder window 920 × 436 whose top-left corner is 300 points below the primary display's top
        let rect = SessionFrame(x: 400, y: 300, width: 920, height: 436)
        #expect(WindowPlacement.appKitFrame(fromWindowServer: rect, primaryHeight: 1800) == SessionFrame(x: 400, y: 1064, width: 920, height: 436))
        // on a display BELOW the primary one (window-server y beyond its height): AppKit y is negative
        let below = SessionFrame(x: -1255, y: 1337, width: 820, height: 400)
        #expect(WindowPlacement.appKitFrame(fromWindowServer: below, primaryHeight: 1800) == SessionFrame(x: -1255, y: 63, width: 820, height: 400))
    }

    @Test func finderWindowsFrameIsKeptAsItIs() {
        let finder = SessionFrame(x: 400, y: 1064, width: 920, height: 436)
        #expect(WindowPlacement.replacing(finder, screens: screens) == finder)
        // on the second display too
        let second = SessionFrame(x: -1255, y: 63, width: 820, height: 500)
        #expect(WindowPlacement.replacing(second, screens: screens) == second)
    }

    @Test func aWindowSmallerThanTheMinimumGrowsDownAndRightFromItsTopLeftCorner() {
        let tiny = SessionFrame(x: 500, y: 1200, width: 500, height: 300)   // top edge at 1500
        let placed = WindowPlacement.replacing(tiny, screens: screens, minSize: (640, 400))
        #expect(placed == SessionFrame(x: 500, y: 1100, width: 640, height: 400))
        #expect(placed.maxY == tiny.maxY, "the title bar stays where Finder's was")
    }

    @Test func aWindowPartlyUnderTheMenuBarIsMovedBelowIt() {
        let high = SessionFrame(x: 200, y: 1390, width: 900, height: 400)   // top at 1790, 20 points above the visible top (1770)
        let placed = WindowPlacement.replacing(high, screens: screens)
        #expect(placed == SessionFrame(x: 200, y: 1370, width: 900, height: 400))
    }

    @Test func aFrameThatIsNowhereOnScreenIsPlacedLikeAnyOtherWindow() {
        let lost = SessionFrame(x: 9000, y: 9000, width: 920, height: 436)
        let placed = WindowPlacement.replacing(lost, screens: screens)
        #expect(WindowPlacement.reachableScreen(for: placed, in: screens) == primary)
        #expect(placed.width == 920 && placed.height == 436)
    }

    @Test func anUnusableFrameFallsBackToANewWindowsPlace() {
        let empty = SessionFrame(x: 0, y: 0, width: 0, height: 0)
        let placed = WindowPlacement.replacing(empty, screens: screens)
        #expect(placed.width == 1400 && placed.height == 700)
    }

    @Test func finderSaysWhereItsWindowIsBeforeThePath() {
        // `ok<TAB>l,t,r,b<TAB>path`: AppleScript bounds are left, top, right, bottom
        #expect(FinderWindowAnswer.parse("ok\t-1400,1250,-480,1686\t/Users/me/Desktop/a b/")
            == FinderWindowAnswer(path: "/Users/me/Desktop/a b/", bounds: SessionFrame(x: -1400, y: 1250, width: 920, height: 436)))
        // no bounds from Finder: the path still reads
        #expect(FinderWindowAnswer.parse("ok\t\t/Users/me/x/") == FinderWindowAnswer(path: "/Users/me/x/"))
        // no folder, no bounds
        #expect(FinderWindowAnswer.parse("ok\t\t") == FinderWindowAnswer(path: nil))
        // a tab inside the path stays in the path
        #expect(FinderWindowAnswer.parse("ok\t1,2,901,402\t/a\tb/") == FinderWindowAnswer(path: "/a\tb/", bounds: SessionFrame(x: 1, y: 2, width: 900, height: 400)))
        // the older answer `ok<TAB>path` still reads, a tab in its path too
        #expect(FinderWindowAnswer.parse("ok\t/a\tb/") == FinderWindowAnswer(path: "/a\tb/"))
        #expect(FinderWindowAnswer.parse("error\t-1712") == nil)
    }

    @Test func boundsThatAreNoFrameAreLeftOut() {
        #expect(FinderWindowAnswer.parseBounds("10,10,10,300") == nil, "no width")
        #expect(FinderWindowAnswer.parseBounds("10,10,5,300") == nil, "right of left")
        #expect(FinderWindowAnswer.parseBounds("1,2,3") == nil)
        #expect(FinderWindowAnswer.parseBounds("a,b,c,d") == nil)
        #expect(FinderWindowAnswer.parseBounds(" 0, 30, 920, 466") == SessionFrame(x: 0, y: 30, width: 920, height: 436))
        // a field that is not bounds before a path is part of an old-style path
        #expect(FinderWindowAnswer.parse("ok\t/x/\t/y/") == FinderWindowAnswer(path: "/x/\t/y/"))
    }

    @Test func aTargetCarriesTheWindowItReplacesThroughTheQueue() {
        var queue = OpenQueue()
        let place = ReplacedWindow(number: 801, frame: SessionFrame(x: 1, y: 2, width: 900, height: 500))
        let target = OpenTarget(folder: URL(fileURLWithPath: "/tmp/Alpha"), inNewWindow: true, replacing: place)
        #expect(queue.submit([target]).isEmpty, "held until the session is back")
        #expect(queue.markReady() == [target])
        #expect(queue.markReady().isEmpty)
    }
}
