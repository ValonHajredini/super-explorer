import Testing

@testable import SuperExplorerCore

private func frame(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> SessionFrame { SessionFrame(x: x, y: y, width: w, height: h) }

@Suite("Window placement: a frame on a display that is gone")
struct WindowPlacementTests {
    // a laptop screen (primary) and a monitor to its right; the visible frames leave room for the menu bar and the Dock
    private let laptop = frame(0, 80, 1512, 870)
    private let monitor = frame(1512, 0, 2560, 1415)

    @Test func aFrameOnAConnectedScreenStaysWhereItWas() {
        let saved = frame(1700, 200, 1100, 700)
        #expect(WindowPlacement.place(saved, screens: [laptop, monitor]) == saved)
    }

    @Test func aFrameOnAnUnpluggedDisplayMovesOntoTheRemainingScreen() throws {
        let saved = frame(2000, 300, 1100, 700)  // lived on the monitor
        let placed = WindowPlacement.place(saved, screens: [laptop])
        #expect(placed.width == 1100 && placed.height == 700)
        #expect(placed.minX >= laptop.minX && placed.maxX <= laptop.maxX && placed.minY >= laptop.minY && placed.maxY <= laptop.maxY)
        // centred on the primary screen
        #expect(abs(placed.x - (laptop.x + (laptop.width - 1100) / 2)) < 0.5)
        #expect(abs(placed.y - (laptop.y + (laptop.height - 700) / 2)) < 0.5)
    }

    @Test func aWindowTooBigForTheScreenItMovesToIsShrunkToFit() {
        let saved = frame(2000, 0, 2400, 1300)
        let placed = WindowPlacement.place(saved, screens: [laptop])
        #expect(placed.width == laptop.width && placed.height == laptop.height)
        #expect(placed.x == laptop.x && placed.y == laptop.y)
    }

    @Test func aWindowOnlyJustReachableKeepsItsPlace() {
        // most of the window hangs off the left edge, but its title bar is still grabbable
        let saved = frame(-900, 200, 1100, 700)
        #expect(WindowPlacement.place(saved, screens: [laptop]) == saved)
    }

    @Test func aWindowWhoseTitleBarIsOffScreenIsMovedBack() {
        let belowTheScreen = frame(100, -600, 1100, 700)  // its top edge is below the bottom of the screen
        let placed = WindowPlacement.place(belowTheScreen, screens: [laptop])
        #expect(placed.minY >= laptop.minY && placed.maxY <= laptop.maxY)
        #expect(placed != belowTheScreen)
    }

    @Test func aTitleBarUnderTheMenuBarIsPulledDown() {
        let saved = frame(100, 270, 1100, 700)  // its top (970) is above the visible frame's top (950), the menu bar covers it
        let placed = WindowPlacement.place(saved, screens: [laptop])
        #expect(placed.maxY == laptop.maxY && placed.x == 100 && placed.height == 700)
        // all of it above the screen: nothing to grab, so it is moved to the middle instead
        let above = WindowPlacement.place(frame(100, 600, 1100, 700), screens: [laptop])
        #expect(above.maxY <= laptop.maxY && above.minY >= laptop.minY)
    }

    @Test func severalMovedWindowsAreCascadedNotStacked() {
        let a = WindowPlacement.place(frame(5000, 0, 1000, 600), screens: [laptop], cascadeIndex: 0)
        let b = WindowPlacement.place(frame(5000, 0, 1000, 600), screens: [laptop], cascadeIndex: 1)
        let c = WindowPlacement.place(frame(5000, 0, 1000, 600), screens: [laptop], cascadeIndex: 2)
        #expect(b.x == a.x + WindowPlacement.cascadeStep && b.y == a.y - WindowPlacement.cascadeStep)
        #expect(c.x == a.x + 2 * WindowPlacement.cascadeStep)
    }

    @Test func aCascadeNeverLeavesTheScreen() {
        var f = frame(laptop.x + 100, laptop.y + 100, 1000, 600)
        for _ in 0..<60 {
            f = WindowPlacement.cascaded(f, in: laptop)
            #expect(f.minX >= laptop.minX && f.maxX <= laptop.maxX && f.minY >= laptop.minY && f.maxY <= laptop.maxY)
        }
    }

    @Test func nonsenseFramesAndNoScreensAreHandled() {
        let nan = frame(.nan, 0, 800, 600)
        let placed = WindowPlacement.place(nan, screens: [laptop])
        #expect(placed.isUsable && placed.maxX <= laptop.maxX)
        let zero = frame(0, 0, 0, 0)
        #expect(WindowPlacement.place(zero, screens: [laptop]).isUsable)
        let saved = frame(10, 10, 800, 600)
        #expect(WindowPlacement.place(saved, screens: []) == saved)  // headless: nothing to fit to
    }

    @Test func theMinimumSizeIsRespectedWhenItFits() {
        let tiny = frame(100, 200, 100, 80)
        let placed = WindowPlacement.place(tiny, screens: [laptop], minSize: (640, 400))
        #expect(placed.width == 640 && placed.height == 400)
    }

    @Test func aNewWindowKeepsItsDefaultWhereItFitsAndShrinksOnASmallerScreen() {
        // a 13" MacBook Air: 1,470 points wide, menu bar and Dock taken out of the height
        let air = frame(0, 70, 1470, 853)
        let onAir = WindowPlacement.newWindowSize(preferred: (1400, 700), screen: air)
        #expect(onAir.width == 1400 && onAir.height == 700, "fits with room to spare")
        #expect(air.width - onAir.width >= 2 * WindowPlacement.newWindowMargin)
        // "Larger Text" on an older Air (1,280 × 800): cut to the screen, never partly off it
        let small = frame(0, 60, 1280, 715)
        let onSmall = WindowPlacement.newWindowSize(preferred: (1400, 700), screen: small)
        #expect(onSmall.width == 1280 - 2 * WindowPlacement.newWindowMargin)
        #expect(onSmall.height == 715 - 2 * WindowPlacement.newWindowMargin, "and its height, the same margin under the menu bar and over the Dock")
        // a tiny display: the minimum, unless the display is smaller still
        let tiny = WindowPlacement.newWindowSize(preferred: (1400, 700), screen: frame(0, 0, 600, 380))
        #expect(tiny.width == 600 && tiny.height == 380)
        // no screen known: the default as it is
        #expect(WindowPlacement.newWindowSize(preferred: (1400, 700), screen: nil).width == 1400)
    }
}

/// New Window from a window that fills the screen must not lie on top of it.
struct NewWindowPlacementTests {
    let screen = SessionFrame(x: 0, y: 101, width: 3200, height: 1669)
    let preferred = (width: 1400.0, height: 700.0)

    @Test func aWindowWithRoomAroundItIsCascaded() {
        let source = SessionFrame(x: 200, y: 500, width: 1400, height: 700)
        let new = WindowPlacement.newWindow(beside: source, in: screen, preferred: preferred)
        #expect(new == WindowPlacement.cascaded(source, in: screen))
    }

    @Test func overAWindowThatFillsTheScreenTheNewOneIsSmallerAndCentred() {
        let new = WindowPlacement.newWindow(beside: screen, in: screen, preferred: preferred)
        #expect(new == SessionFrame(x: 900, y: 585.5, width: 1400, height: 700))
    }

    @Test func aWindowTiledToHalfTheScreenGetsASmallerOneInsideTheScreen() {
        let left = SessionFrame(x: 0, y: 101, width: 1000, height: 1669)
        let new = WindowPlacement.newWindow(beside: left, in: screen, preferred: preferred)
        #expect(new.width == 1400 && new.height == 700 && new.minX == screen.minX && new.maxY <= screen.maxY)
    }

    @Test func onASmallScreenItIsStillSmallerThanTheOneItCameFrom() {
        let small = SessionFrame(x: 0, y: 0, width: 1280, height: 700)
        let new = WindowPlacement.newWindow(beside: small, in: small, preferred: preferred)
        #expect(new.width < small.width && new.height < small.height && new.minX > 0 && new.minY > 0)
    }
}
