import Testing

@testable import SuperExplorerCore

@Suite("TM9 · a running program survives closing its window")
struct WindowKeeperTests {
    @Test func aProgramInTheForegroundPutsTheWindowAway() {
        #expect(WindowKeeperRules.closeDecision(runningPrograms: 1) == .putAway)
        #expect(WindowKeeperRules.closeDecision(runningPrograms: 3) == .putAway)
        #expect(WindowKeeperRules.closeDecision(runningPrograms: 0) == .close)
    }

    @Test func theDockIconBringsPutAwayWindowsBackBeforeMakingANewOne() {
        // nothing open, something put away: that, not a new window
        #expect(WindowKeeperRules.reopenAction(hasVisibleWindows: false, openWindows: 0, putAway: 2) == .bringBack)
        // nothing open, nothing put away: a new window, as before
        #expect(WindowKeeperRules.reopenAction(hasVisibleWindows: false, openWindows: 0, putAway: 0) == .newWindow)
        // a window is on screen: the click does nothing
        #expect(WindowKeeperRules.reopenAction(hasVisibleWindows: true, openWindows: 1, putAway: 2) == .nothing)
        // only minimised windows (AppKit says "no visible window"): as before a new window — unless something is put away
        #expect(WindowKeeperRules.reopenAction(hasVisibleWindows: false, openWindows: 1, putAway: 0) == .newWindow)
        #expect(WindowKeeperRules.reopenAction(hasVisibleWindows: false, openWindows: 1, putAway: 1) == .bringBack)
        // a visible flag with no browser window of ours (the picture viewer is open): not "something is open"
        #expect(WindowKeeperRules.reopenAction(hasVisibleWindows: true, openWindows: 0, putAway: 0) == .newWindow)
    }

    @Test func theWindowThatWasInFrontComesBackInFront() {
        var list = PutAwayList()
        list.put(10, recency: 4)
        list.put(11, recency: 9)
        list.put(12, recency: 2)
        #expect(list.backToFront == [12, 10, 11])
        #expect(list.frontmost == 11)
        #expect(list.menuOrder == [11, 10, 12])
    }

    @Test func equalRecencyKeepsTheOrderTheyWerePutAwayIn() {
        var list = PutAwayList()
        for id in [5, 3, 8] { list.put(id, recency: 0) }
        #expect(list.backToFront == [5, 3, 8])
    }

    @Test func aWindowIsPutAwayOnceAndRemovedWhenItComesBack() {
        var list = PutAwayList()
        list.put(1, recency: 1)
        list.put(1, recency: 7)
        #expect(list.count == 1 && list.entries.first?.recency == 7)
        list.put(1, recency: 3)  // a lower number never takes the place back
        #expect(list.entries.first?.recency == 7)
        list.remove(1)
        #expect(list.isEmpty && list.frontmost == nil && !list.contains(1))
    }
}
