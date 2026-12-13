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
