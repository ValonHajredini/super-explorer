import Foundation
import Testing

@testable import SuperExplorerCore

extension TakeoverPlanner {
    /// Every listed window is on screen (the usual case in these tests).
    fileprivate mutating func decide(_ windows: [FinderWindowInfo], now: Date) -> [(id: Int, verdict: TakeoverVerdict)] {
        decide(windows, onScreen: Set(windows.map(\.id)), now: now)
    }
}

/// X8 — which Finder window is taken over (the pure rules; the feature only asks Finder and acts).
@Suite("X8 · Finder takeover rules")
struct FinderTakeoverRulesTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func window(_ id: Int, _ path: String? = "/Users/me/Desktop/Folder/") -> FinderWindowInfo { .init(id: id, path: path) }

    private func planner(watermark: Int = 100) -> TakeoverPlanner {
        var p = TakeoverPlanner()
        p.begin(watermark: watermark)
        p.applyBaseline([], onScreen: [])
        return p
    }

    // MARK: which window is new

    @Test func aWindowAboveTheWatermarkOnARealFolderIsTaken() {
        var p = planner()
        let decisions = p.decide([window(101)], now: t0)
        #expect(decisions.count == 1)
        #expect(decisions[0].id == 101)
        #expect(decisions[0].verdict == .take(path: "/Users/me/Desktop/Folder/"))
    }

    @Test func windowsThatWereThereWhenTheWatchBeganAreNeverTouched() {
        var p = planner(watermark: 100)
        // behind others, minimised, on another Space: all have lower numbers than anything made after the watch began
        #expect(p.decide([window(100), window(42), window(7)], now: t0).isEmpty)
        #expect(!p.hasNewWindow(among: [100, 42, 7]))
    }

    @Test func nothingIsTakenBeforeAWatchBegan() {
        var p = TakeoverPlanner()
        #expect(p.decide([window(5_000)], now: t0).isEmpty)
        #expect(!p.hasNewWindow(among: [5_000]))
    }

    @Test func aWindowIsDecidedOnlyOnce() {
        var p = planner()
        #expect(p.decide([window(101)], now: t0).count == 1)
        #expect(p.decide([window(101)], now: t0).isEmpty)
        #expect(!p.hasNewWindow(among: [101]))
    }

    @Test func aWindowThatIsNotOnScreenUnderThatNumberIsNeverTaken() {
        var p = planner(watermark: 100)
        // listed by Finder above the watermark, but the window server shows no window with that number: minimised, another Space,
        // or Finder's id and the window number disagree — either way it is left alone, and it is not "used up": it can still be taken
        // once it shows (a number that proves new)
        #expect(p.decide([window(101)], onScreen: [], now: t0).isEmpty)
        #expect(p.decide([window(101)], onScreen: [999], now: t0).isEmpty)
        #expect(p.decide([window(101)], onScreen: [101], now: t0).count == 1)
    }

    @Test func nothingIsDecidedBeforeTheBaselineIsIn() {
        var p = TakeoverPlanner()
        p.begin(watermark: 100)
        #expect(!p.baselineApplied)
        #expect(p.decide([window(101)], now: t0).isEmpty)
        p.applyBaseline([], onScreen: [])
        #expect(p.decide([window(101)], now: t0).count == 1)
    }

    @Test func aWindowHiddenWhenTheWatchBeganStaysKnownWhenItShowsLater() {
        // the newest window of all, minimised before the watch: its number is above the highest VISIBLE number (the watermark)
        var p = TakeoverPlanner()
        p.begin(watermark: 100)
        p.applyBaseline([window(150)], onScreen: [])
        #expect(p.decided == [150])
        // the user un-minimises it while Finder is in front
        #expect(p.decide([window(150)], now: t0).isEmpty)
        // a window that really is new, in the same list
        #expect(p.decide([window(150), window(151)], now: t0).map(\.id) == [151])
    }

    @Test func aWindowThatShowedBeforeTheBaselineCameBackIsNew() {
        // `open <folder>` from a shell: the window shows while the first Apple event of the watch is still on its way
        var p = TakeoverPlanner()
        p.begin(watermark: 100)
        p.observe(onScreen: [101])
        p.applyBaseline([window(101), window(150)], onScreen: [101])
        #expect(p.decided == [150])
        #expect(p.decide([window(101), window(150)], now: t0).map(\.id) == [101])
    }

    @Test func aWindowThatShowsInTheMomentTheBaselineLandsIsNew() {
        var p = TakeoverPlanner()
        p.begin(watermark: 100)
        p.applyBaseline([window(101)], onScreen: [101])   // the window server's look at the moment the list came back
        #expect(p.decide([window(101)], now: t0).map(\.id) == [101])
    }

    @Test func theBaselineIsTakenOncePerWatch() {
        var p = TakeoverPlanner()
        p.begin(watermark: 100)
        p.applyBaseline([], onScreen: [])
        p.applyBaseline([window(101)], onScreen: [])   // a second one would hide a window that is new
        #expect(p.decide([window(101)], now: t0).map(\.id) == [101])
        p.begin(watermark: 200)
        #expect(!p.baselineApplied)
        #expect(p.seen.isEmpty)
    }

    // MARK: every failure takes nothing ("everything is new" must never happen)

    @Test func aWatermarkTheWindowServerDidNotReallyGiveIsNone() {
        #expect(TakeoverPlanner.validWatermark(nil, finderOnScreen: []) == nil, "the list failed")
        #expect(TakeoverPlanner.validWatermark(0, finderOnScreen: []) == nil, "an empty list would make every window new")
        #expect(TakeoverPlanner.validWatermark(-5, finderOnScreen: []) == nil)
        #expect(TakeoverPlanner.validWatermark(100, finderOnScreen: [120]) == nil, "a Finder window on screen is above it: the list is partial")
        #expect(TakeoverPlanner.validWatermark(100, finderOnScreen: [90, 100]) == 100)
        #expect(TakeoverPlanner.validWatermark(100, finderOnScreen: []) == 100)
    }

    @Test func aWatchWithoutAWatermarkTakesNothing() {
        // the feature does not even start a watch then; and a planner that never began decides nothing, whatever it is told
        var p = TakeoverPlanner()
        p.applyBaseline([], onScreen: [])
        #expect(p.watermark == nil && p.decide([window(1), window(5_000)], now: t0).isEmpty)
        #expect(!p.hasNewWindow(among: [1, 5_000]))
    }

    @Test func aWatermarkOfZeroIsNeverUsedByTheFeatureButEvenThenTheBaselineHoldsBack() {
        // belt and braces: with a zero watermark the baseline still marks every window that is not on screen as known
        var p = TakeoverPlanner()
        p.begin(watermark: 0)
        p.applyBaseline([window(10), window(22_331, "/Volumes/Super Explorer 0.1.0/")], onScreen: [])
        #expect(p.decide([window(10), window(22_331, "/Volumes/Super Explorer 0.1.0/")], now: t0).isEmpty)
    }

    @Test func theFloorKeepsAMinimisedWindowOld() {
        // a Finder window seen on screen in an earlier watch, minimised since: newer than everything else in the system
        var p = TakeoverPlanner()
        p.begin(watermark: 100)
        p.observe(onScreen: [150])               // seen during the first watch
        p.applyBaseline([], onScreen: [150])
        #expect(p.floor == 150)
        p.begin(watermark: 120)                  // the second watch: the window server's highest is lower than the minimised window
        #expect(p.watermark == 150)
        p.applyBaseline([window(150)], onScreen: [])
        #expect(p.decide([window(150)], onScreen: [150], now: t0).isEmpty, "un-minimised during the second watch: still old")
    }

    @Test func theFloorRisesFromAListOfAnIdleMomentAndNeverFalls() {
        var p = TakeoverPlanner()
        p.raiseFloor(listed: [window(22_325), window(22_331), window(10_825)])
        #expect(p.floor == 22_331)
        p.raiseFloor(listed: [])               // a list that failed is not "no windows"
        p.raiseFloor(listed: [window(5)])
        #expect(p.floor == 22_331)
        p.begin(watermark: 20_000)             // the visible world's highest is below the minimised disk image window
        #expect(p.watermark == 22_331)
        p.applyBaseline([], onScreen: [])
        #expect(p.decide([window(22_331, "/Volumes/Super Explorer 0.1.0/")], now: t0).isEmpty)
    }

    @Test func aFailedBaselineDecidesNothing() {
        // the feature does not call `applyBaseline` when Finder did not answer
        var p = TakeoverPlanner()
        p.begin(watermark: 100)
        #expect(!p.baselineApplied)
        #expect(p.decide([window(101), window(150)], now: t0).isEmpty)
        #expect(p.decided.isEmpty, "nothing was used up either")
    }

    @Test func aListIsReadStrictly() {
        #expect(FinderWindowList.parse("") == [])
        #expect(FinderWindowList.parse("101\t/a/b/\n102\t\n") == [FinderWindowInfo(id: 101, path: "/a/b/"), FinderWindowInfo(id: 102, path: nil)])
        #expect(FinderWindowList.parse("103\n") == [FinderWindowInfo(id: 103, path: nil)])
        #expect(FinderWindowList.parse("101\t/a\tb/\n") == [FinderWindowInfo(id: 101, path: "/a\tb/")], "a tab inside a path stays in the path")
        // a line that does not parse makes the whole list unusable: a list with a hole would shrink what is known
        #expect(FinderWindowList.parse("101\t/a/\nnonsense\n102\t/b/\n") == nil)
        #expect(FinderWindowList.parse("0\t/a/\n") == nil)
        #expect(FinderWindowList.parse("-3\t/a/\n") == nil)
        #expect(FinderWindowList.parse("missing value\n") == nil)
    }

    @Test func aWatchStartsFromTheWindowsOfThatMoment() {
        var p = planner(watermark: 100)
        _ = p.decide([window(101)], now: t0)
        p.begin(watermark: 150)   // Finder came to the front again
        p.applyBaseline([], onScreen: [])
        #expect(p.decide([window(101), window(150)], now: t0).isEmpty)
        #expect(p.decide([window(151)], now: t0).count == 1)
    }

    @Test func onlyUndecidedNumbersAboveTheWatermarkAskForAList() {
        var p = planner(watermark: 100)
        #expect(p.hasNewWindow(among: [90, 101]))
        p.markChecked([101])   // a Get Info panel: no folder window behind the number
        #expect(!p.hasNewWindow(among: [90, 101]))
        #expect(p.hasNewWindow(among: [90, 101, 102]))
    }

    // MARK: one window at a time (X9)

    @Test func theNumbersToAskAboutAreTheNewOnesOldestFirst() {
        var p = planner(watermark: 100)
        #expect(p.newNumbers(among: [90, 105, 101, 103, 100]) == [101, 103, 105], "above the watermark only, oldest first")
        p.markChecked([103])
        #expect(p.newNumbers(among: [90, 105, 101, 103]) == [101, 105], "one that was decided is not asked about again")
        #expect(TakeoverPlanner().newNumbers(among: [5_000]).isEmpty, "before a watch begins nothing is new")
    }

    @Test func aSingleWindowAnswerIsReadStrictly() {
        #expect(FinderWindowAnswer.parse("ok\t/Users/me/Desktop/a b/") == FinderWindowAnswer(path: "/Users/me/Desktop/a b/"))
        #expect(FinderWindowAnswer.parse("ok\t") == FinderWindowAnswer(path: nil), "no folder behind the window (Recents, AirDrop) or no such window")
        #expect(FinderWindowAnswer.parse("ok") == FinderWindowAnswer(path: nil))
        #expect(FinderWindowAnswer.parse("ok\t/a\tb/") == FinderWindowAnswer(path: "/a\tb/"), "a tab inside a path stays in the path")
        // anything else is no answer at all, and no answer takes nothing
        #expect(FinderWindowAnswer.parse(nil) == nil)
        #expect(FinderWindowAnswer.parse("") == nil)
        #expect(FinderWindowAnswer.parse("none") == nil)
        #expect(FinderWindowAnswer.parse("missing value") == nil)
        #expect(FinderWindowAnswer.parse("okay\t/a/") == nil)
        #expect(FinderWindowAnswer.parse("OK\t/a/") == nil)
        #expect(FinderWindowAnswer.parse("error\t-1712") == nil, "Finder busy, gone or not allowed: no answer, never \"no folder\"")
    }

    @Test func aSingleWindowIsDecidedByTheSameRules() {
        // what the feature does now: one `decide` per answered window, with the window server's on-screen numbers
        var p = planner(watermark: 100)
        let taken = p.decide([window(101, "/Users/me/Desktop/Beta")], onScreen: [101], now: t0)
        #expect(taken.map(\.verdict) == [.take(path: "/Users/me/Desktop/Beta")])
        #expect(p.decide([window(101, "/Users/me/Desktop/Beta")], onScreen: [101], now: t0).isEmpty, "decided once")
        // below the watermark, not on screen, in the Trash, wanted by the app, ⌥ held: all stay in Finder
        #expect(p.decide([window(99, "/a")], onScreen: [99], now: t0).isEmpty)
        #expect(p.decide([window(102, "/a")], onScreen: [], now: t0).isEmpty)
        #expect(p.decide([window(103, "/Users/me/.Trash")], onScreen: [103], now: t0).map(\.verdict) == [.leave(.trash)])
        p.expected.expect(["/Users/me/Gamma"], now: t0)
        #expect(p.decide([window(104, "/Users/me/Gamma")], onScreen: [104], now: t0).map(\.verdict) == [.leave(.requestedByApp)])
        p.option.note(held: true, at: t0)
        #expect(p.decide([window(105, "/Users/me/Delta")], onScreen: [105], now: t0).map(\.verdict) == [.leave(.optionHeld)])
    }

    @Test func onlyATakenFolderAsksForAWindowOfItsOwn() {
        // Dock drops, `open -a` and Open With stay tabs (R1): the flag is off unless the takeover sets it
        #expect(!OpenTarget(folder: URL(fileURLWithPath: "/a")).inNewWindow)
        #expect(OpenTarget(folder: URL(fileURLWithPath: "/a"), inNewWindow: true).inNewWindow)
        #expect(OpenPaths.classify([URL(fileURLWithPath: "/tmp")]).allSatisfy { !$0.inNewWindow })
    }

    @Test func theWatchLooksOften() {
        // a window is found, on average, half a tick after it shows: a tick must be short, and it stays cheap (no Apple event)
        #expect(TakeoverWatchRules.tick <= 0.02 && TakeoverWatchRules.tick > 0)
    }

    // MARK: what stays in Finder

    @Test func windowsWithNoRealFolderStayInFinder() {
        var p = planner()
        let decisions = p.decide([window(101, nil), window(102, ""), window(103, "relative/path")], now: t0)
        #expect(decisions.map(\.verdict) == [.leave(.noFolder), .leave(.noFolder), .leave(.noFolder)])
    }

    @Test func theTrashStaysInFinder() {
        var p = planner()
        let decisions = p.decide([window(101, "/Users/me/.Trash/"), window(102, "/Volumes/Disk/.Trashes/501/")], now: t0)
        #expect(decisions.map(\.verdict) == [.leave(.trash), .leave(.trash)])
        #expect(TakeoverPlanner.isTrash("/Users/me/Documents/Trash notes/") == false)
    }

    @Test func aFolderOpenedWithOptionHeldStaysInFinder() {
        var p = planner()
        p.option.note(held: true, at: t0)
        let decisions = p.decide([window(101)], now: t0.addingTimeInterval(0.6))
        #expect(decisions[0].verdict == .leave(.optionHeld))
    }

    @Test func optionReleasedLongBeforeTheWindowAppearedDoesNotCount() {
        var p = planner()
        p.option.note(held: true, at: t0)
        p.option.note(held: false, at: t0.addingTimeInterval(0.5))
        let late = t0.addingTimeInterval(OptionHistory.grace + 0.1)
        #expect(p.decide([window(101)], now: late)[0].verdict == .take(path: "/Users/me/Desktop/Folder/"))
    }

    @Test func optionIsRememberedForAMomentAfterTheFingerLeaves() {
        var history = OptionHistory()
        #expect(!history.wasHeld(at: t0))
        history.note(held: true, at: t0)
        #expect(history.wasHeld(at: t0.addingTimeInterval(1.0)))
        #expect(!history.wasHeld(at: t0.addingTimeInterval(OptionHistory.grace + 0.01)))
    }

    // MARK: windows the app asked for itself

    @Test func aWindowThatSuperExplorerAskedForStaysInFinder() {
        var p = planner()
        p.expected.expect(["/Users/me/Desktop/Folder"], now: t0)   // no trailing slash: the same folder
        let decisions = p.decide([window(101)], now: t0.addingTimeInterval(1))
        #expect(decisions[0].verdict == .leave(.requestedByApp))
    }

    @Test func anExpectedWindowIsUsedUpByTheWindowThatMatches() {
        var p = planner()
        p.expected.expect(["/Users/me/Desktop/Folder"], now: t0)
        #expect(p.decide([window(101)], now: t0)[0].verdict == .leave(.requestedByApp))
        #expect(p.decide([window(102)], now: t0)[0].verdict == .take(path: "/Users/me/Desktop/Folder/"))
    }

    @Test func anExpectationTimesOut() {
        var p = planner()
        p.expected.expect(["/Users/me/Desktop/Folder"], now: t0)
        let late = t0.addingTimeInterval(ExpectedFinderPaths.timeout + 0.1)
        #expect(p.decide([window(101)], now: late)[0].verdict == .take(path: "/Users/me/Desktop/Folder/"))
        #expect(p.expected.count == 0)
    }

    @Test func anExpectationForAnotherFolderChangesNothing() {
        var p = planner()
        p.expected.expect(["/Users/me/Documents"], now: t0)
        #expect(p.decide([window(101)], now: t0)[0].verdict == .take(path: "/Users/me/Desktop/Folder/"))
        #expect(p.expected.count == 1)
    }

    @Test func revealingItemsExpectsTheFoldersAboveThem() {
        let folders = TakeoverPlanner.windowFolders(revealing: ["/a/b/c.txt", "/a/b/d.txt", "/a/e/", "/top"])
        #expect(folders == ["/a/b", "/a", "/"])
    }

    // MARK: a double-click that makes Finder open two windows

    @Test func theSameFolderOpensOnceInAMoment() {
        var p = planner()
        let first = p.shouldOpen("/Users/me/Desktop/Folder/", now: t0)
        let again = p.shouldOpen("/Users/me/Desktop/Folder", now: t0.addingTimeInterval(0.5))
        let other = p.shouldOpen("/Users/me/Desktop/Other/", now: t0.addingTimeInterval(0.5))
        let later = p.shouldOpen("/Users/me/Desktop/Folder/", now: t0.addingTimeInterval(TakeoverPlanner.duplicateWindow + 0.1))
        #expect(first)
        #expect(!again)
        #expect(other)
        #expect(later)
    }

    // MARK: the saved setting

    @Test func theSettingIsOffByDefaultAndSurvivesAFile() throws {
        #expect(AppPreferences().takesOverFinderFolders == false)
        #expect(try JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8)).takesOverFinderFolders == false)
        var on = AppPreferences()
        on.takesOverFinderFolders = true
        let back = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(on))
        #expect(back.takesOverFinderFolders)
        #expect(try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"takesOverFinderFolders":"yes"}"#.utf8)).takesOverFinderFolders == false)
    }
}

/// X8b — Finder's launch date is `nil` on a real Mac; the kernel's process start time stands in.
@Suite("X8b · Process start time")
struct ProcessStartTests {
    @Test func theTestProcessStartedRecentlyButBeforeNow() throws {
        let start = try #require(ProcessStart.date(of: getpid()))
        let age = Date().timeIntervalSince(start)
        #expect(age > 0 && age < 6 * 3600, "started \(age) s ago")
    }

    @Test func aParentStartedNoLaterThanItsChild() throws {
        let parent = try #require(ProcessStart.date(of: getppid()))
        let me = try #require(ProcessStart.date(of: getpid()))
        #expect(parent <= me)
    }

    @Test func aProcessThatIsNotThereHasNoStart() {
        #expect(ProcessStart.date(of: 0x7FFF_FFF0) == nil)
        #expect(ProcessStart.date(of: -1) == nil)
    }

    @Test func theReportedLaunchDateWinsAndTheKernelFillsIn() {
        let reported = Date(timeIntervalSince1970: 100), kernel = Date(timeIntervalSince1970: 200)
        #expect(ProcessStart.effective(reportedLaunchDate: reported, processStart: kernel) == reported)
        #expect(ProcessStart.effective(reportedLaunchDate: nil, processStart: kernel) == kernel)
        #expect(ProcessStart.effective(reportedLaunchDate: nil, processStart: nil) == nil, "neither known: the takeover takes nothing")
    }
}
