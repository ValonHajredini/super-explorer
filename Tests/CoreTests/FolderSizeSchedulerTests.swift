import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("FS1 · which folders get measured, and when")
struct FolderSizeSchedulerTests {
    private func folder(_ name: String) -> URL { PathUtil.url("/tmp/fs1/\(name)") }
    private func folders(_ n: Int) -> [URL] { (0..<n).map { folder(String(format: "dir-%04d", $0)) } }
    private func totals(_ bytes: Int64, items: Int = 1) -> FolderTotals {
        FolderTotals(items: items, logicalBytes: bytes, allocatedBytes: bytes)
    }

    /// Plans at `now`, "starts" what was asked and returns what it started.
    private func start(_ s: inout FolderSizeScheduler, at now: TimeInterval) -> [URL] { s.plan(now: now).start }

    @Test func nothingStartsBeforeTheRowHasBeenWantedForAMoment() {
        var s = FolderSizeScheduler()
        s.setPane(owner: "p", visible: folders(3), now: 0)
        let early = s.plan(now: 0.05)
        #expect(early.start.isEmpty, "skimming past a row measures nothing")
        #expect(early.wakeAt == 0.15, "…but the scheduler asks to be woken when the first one is due")
        #expect(start(&s, at: 0.15).count == 3)
    }

    @Test func atMostThreeWalksRunAtOnce() {
        var s = FolderSizeScheduler()
        let rows = folders(10)
        s.setPane(owner: "p", visible: rows, now: 0)
        let first = start(&s, at: 1)
        #expect(first == Array(rows.prefix(3)), "top row first")
        #expect(start(&s, at: 1.1).isEmpty, "all three slots are busy")
        s.finished(rows[1], totals: totals(10), now: 1.2)
        #expect(start(&s, at: 1.2) == [rows[3]], "the next row takes the free slot")
        #expect(s.running.count == 3)
    }

    @Test func aRowThatScrolledAwayIsCancelledAndOneThatScrolledInGoesFirst() {
        var s = FolderSizeScheduler()
        let rows = folders(20)
        s.setPane(owner: "p", visible: Array(rows[0..<10]), now: 0)
        #expect(start(&s, at: 1) == Array(rows[0..<3]))
        // the user scrolls: rows 0…2 leave, rows 10…19 are on screen
        s.setPane(owner: "p", visible: Array(rows[10..<20]), now: 2)
        let plan = s.plan(now: 2)
        #expect(Set(plan.cancel) == Set(rows[0..<3]), "the walks for rows nobody sees any more are cancelled")
        #expect(plan.start.isEmpty, "the new rows are still settling")
        #expect(plan.wakeAt == 2.15)
        #expect(start(&s, at: 2.15) == Array(rows[10..<13]))
    }

    @Test func aFolderThatIsWantedAgainWaitsForItsOwnSettleTime() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "p", visible: [a], now: 0)
        #expect(start(&s, at: 1) == [a])
        s.setPane(owner: "p", visible: [], now: 2)
        _ = s.plan(now: 2)  // cancelled
        s.setPane(owner: "p", visible: [a], now: 10)
        #expect(start(&s, at: 10.05).isEmpty)
        #expect(start(&s, at: 10.15) == [a])
    }

    @Test func theSelectionComesBeforeTheRowsAndWaitsLonger() {
        var s = FolderSizeScheduler()
        let rows = folders(5)
        s.setPane(owner: "p", visible: rows, now: 0)
        s.setSelected(owner: "w", [rows[4]], now: 0)
        #expect(start(&s, at: 0.2) == Array(rows[0..<3]), "the selected folder is still settling (0.3 s), the rows are due")
        s.finished(rows[0], totals: totals(1), now: 0.3)
        #expect(start(&s, at: 0.3) == [rows[4]], "…and once due it goes before the rows that are still waiting")
    }

    @Test func theRestOfTheListWaitsForTheRowsAndGoesNearestFirst() {
        var s = FolderSizeScheduler()
        let all = folders(100)
        s.setPane(owner: "p", visible: Array(all[40..<42]), listed: all, focus: 40, now: 0)
        #expect(start(&s, at: 0.1).isEmpty, "background walks are not started while a visible row still waits for its first walk")
        let first = start(&s, at: 0.15)
        #expect(first == [all[40], all[41]] + [all[39]], "the two rows, then the folder nearest to them")
        s.finished(all[40], totals: totals(1), now: 0.2)
        s.finished(all[41], totals: totals(1), now: 0.2)
        s.finished(all[39], totals: totals(1), now: 0.2)
        #expect(start(&s, at: 0.2) == [all[42], all[38], all[43]], "outwards from the visible rows")
    }

    @Test func aFinishedAnswerIsKeptAndNotMeasuredAgain() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "p", visible: [a], now: 0)
        #expect(start(&s, at: 1) == [a])
        s.finished(a, totals: totals(42), now: 1.5)
        #expect(s.result(of: a)?.bytes == 42)
        #expect(s.plan(now: 2).isEmpty)
        s.setPane(owner: "p", visible: [], now: 3)
        #expect(s.result(of: a)?.bytes == 42, "still known when nobody wants it — a folder opened again shows it at once")
    }

    @Test func aCancelledWalkRecordsNothing() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "p", visible: [a], now: 0)
        _ = start(&s, at: 1)
        #expect(s.finished(a, totals: nil, now: 1.1) == false)
        #expect(s.result(of: a) == nil && !s.isRunning(a))
    }

    @Test func aChangedFolderIsMeasuredAgainAfterAQuietMomentAndTheOldAnswerStaysUntilThen() {
        var s = FolderSizeScheduler()
        let parent = folder("p"), child = folder("p/c"), other = folder("other")
        s.setPane(owner: "w", visible: [parent, child, other], now: 0)
        _ = start(&s, at: 1)
        for url in [parent, child, other] { s.finished(url, totals: totals(100), now: 1) }  // (instant walks: the pause is the bare 0.5 s)
        s.invalidate(under: child, now: 5)
        #expect(s.result(of: parent)?.isStale == true && s.result(of: child)?.isStale == true, "the folder and the ones above it")
        #expect(s.result(of: other)?.isStale == false)
        #expect(s.result(of: child)?.bytes == 100, "the old size is shown until the new one is in")
        #expect(s.plan(now: 5.2).isEmpty)
        let due = s.plan(now: 5.2).wakeAt
        #expect(due == 5.5, "debounced: 0.5 s of quiet")
        #expect(Set(start(&s, at: 5.5)) == Set([parent, child]), "only the changed folders are walked, not everything")
    }

    @Test func eachChangePushesTheRefreshOutButNotForever() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "w", visible: [a], now: 0)
        _ = start(&s, at: 1)
        s.finished(a, totals: totals(1), now: 1)
        s.invalidate(under: a, now: 10)
        s.invalidate(under: a, now: 10.4)
        #expect(s.result(of: a)?.refreshAt == 10.9, "a new change restarts the quiet period")
        for t in stride(from: 11.0, through: 60, by: 0.4) { s.invalidate(under: a, now: t) }
        #expect((s.result(of: a)?.refreshAt ?? 0) <= 10 + 30 + 0.001, "a build folder that never rests is measured again 30 s after its first change")
    }

    @Test func aWalkThatWasRunningWhenTheFolderChangedIsFollowedByAnother() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "w", visible: [a], now: 0)
        _ = start(&s, at: 1)
        s.invalidate(under: a, now: 1)  // no result yet: nothing to mark, the running walk is dirty
        s.finished(a, totals: totals(5), now: 1)
        #expect(s.result(of: a)?.isStale == true)
        #expect(start(&s, at: 1.4).isEmpty, "after the quiet moment, not at once")
        #expect(start(&s, at: 1.5) == [a])
    }

    @Test func aChangedFolderNobodyWantsIsNotWalked() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "w", visible: [a], now: 0)
        _ = start(&s, at: 1)
        s.finished(a, totals: totals(1), now: 1.1)
        s.setPane(owner: "w", visible: [], now: 2)
        s.invalidate(under: a, now: 3)
        #expect(s.plan(now: 100).isEmpty, "no walk for a folder that is not on screen")
        s.setPane(owner: "w", visible: [a], now: 200)
        #expect(start(&s, at: 200.1).isEmpty, "…but it is measured again the moment it is wanted (stale answers wait for their settle time)")
        #expect(start(&s, at: 200.2) == [a])
    }

    @Test func anAnswerIsTrustedForFiveMinutesThenMeasuredAgain() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "w", visible: [a], now: 0)
        _ = start(&s, at: 1)
        s.finished(a, totals: totals(1), now: 1.1)
        #expect(s.plan(now: 200).isEmpty)
        #expect(start(&s, at: 302) == [a])
    }

    @Test func aSlowWalkIsRefreshedLessOften() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "w", visible: [a], now: 0)
        _ = start(&s, at: 1)
        s.finished(a, totals: totals(1), now: 21)  // took 20 s
        s.invalidate(under: a, now: 30)
        let refreshAt = s.result(of: a)?.refreshAt ?? 0
        #expect(abs(refreshAt - 230) < 0.001, "ten times as long as the walk took (\(refreshAt))")
        #expect(start(&s, at: 100).isEmpty)
        #expect(start(&s, at: 230) == [a])
    }

    @Test func aWindowThatClosesWantsNothing() {
        var s = FolderSizeScheduler()
        let a = folder("a"), b = folder("b")
        s.setSelected(owner: "w1", [a], now: 0)
        s.setSelected(owner: "w2", [b], now: 0)
        #expect(Set(start(&s, at: 0.5)) == Set([a, b]))
        s.removeOwner("w1", now: 1)
        let plan = s.plan(now: 1)
        #expect(plan.cancel == [a] && s.isRunning(b))
    }

    @Test func aFolderTwoPanesShowIsWantedUntilTheLastLetsGo() {
        var s = FolderSizeScheduler()
        let a = folder("a")
        s.setPane(owner: "p1", visible: [a], now: 0)
        s.setPane(owner: "p2", visible: [a], now: 0)
        _ = start(&s, at: 1)
        s.removeOwner("p1", now: 2)
        #expect(s.plan(now: 2).cancel.isEmpty)
        s.removeOwner("p2", now: 3)
        #expect(s.plan(now: 3).cancel == [a])
    }

    @Test func forgettingAFolderDropsItsDescendants() {
        var s = FolderSizeScheduler()
        let a = folder("a"), inner = folder("a/inner"), b = folder("b")
        s.setPane(owner: "w", visible: [a, inner, b], now: 0)
        _ = start(&s, at: 1)
        for url in [a, inner, b] { s.finished(url, totals: totals(1), now: 1.1) }
        s.forget(under: a)
        #expect(s.result(of: a) == nil && s.result(of: inner) == nil && s.result(of: b) != nil)
    }

    @Test func nearestFirstWalksOutwardsFromTheFocus() {
        #expect(FolderSizeScheduler.nearestFirst(count: 6, focus: 2) == [2, 3, 1, 4, 0, 5])
        #expect(FolderSizeScheduler.nearestFirst(count: 4, focus: 0) == [0, 1, 2, 3])
        #expect(FolderSizeScheduler.nearestFirst(count: 4, focus: 99) == [3, 2, 1, 0])
        #expect(FolderSizeScheduler.nearestFirst(count: 0, focus: 0).isEmpty)
    }

    @Test func aBigListIsPlannedWithoutScanningItAgainForEveryAnswer() {
        var s = FolderSizeScheduler()
        let all = folders(20_000)
        s.setPane(owner: "p", visible: [], listed: all, focus: 0, now: 0)
        var finished = 0
        var now = 1.0
        let began = Date()
        while finished < 3_000 {
            let batch = s.plan(now: now).start
            #expect(!batch.isEmpty)
            for url in batch { s.finished(url, totals: totals(1), now: now) }
            finished += batch.count
            now += 0.001
        }
        #expect(Date().timeIntervalSince(began) < 5, "the cursor skips what is settled; planning does not walk the settled part again")
    }

    @Test func whatIsBelowAFolderNobodyWatchesAnyMoreIsMeasuredAgainWhenNextWanted() {
        var s = FolderSizeScheduler()
        let a = folder("p/a"), deep = folder("p/kept/b"), away = folder("q/c")
        s.setPane(owner: "w", visible: [a, deep, away], now: 0)
        _ = start(&s, at: 1)
        for url in [a, deep, away] { s.finished(url, totals: totals(1), now: 1.1) }
        s.setPane(owner: "w", visible: [], now: 2)  // the pane leaves
        s.distrust(under: folder("p"), watched: [folder("p/kept")])
        #expect(s.result(of: a)?.isStale == true, "nobody watches it any more")
        #expect(s.result(of: deep)?.isStale == false, "still under a watched folder")
        #expect(s.result(of: away)?.isStale == false, "outside the folder that was let go")
        s.setPane(owner: "w", visible: [a, deep, away], now: 10)
        #expect(start(&s, at: 10.2) == [a], "shown from memory, and walked again; the others are trusted")
        #expect(s.result(of: a) != nil)
    }

    @Test func aListThatOnlyScrolledIsStillSettledAndAChangeInItIsStillFound() {
        var s = FolderSizeScheduler()
        let all = folders(50)
        s.setPane(owner: "p", visible: [], listed: all, focus: 0, now: 0)
        var now = 1.0
        while true {
            let batch = s.plan(now: now).start
            if batch.isEmpty { break }
            for url in batch { s.finished(url, totals: totals(1), now: now) }
            now += 0.001
        }
        s.setPane(owner: "p", visible: Array(all[20..<25]), listed: all, focus: 20, now: now)
        #expect(s.plan(now: now + 1).isEmpty)
        s.invalidate(under: all[40], now: now + 1)
        #expect(start(&s, at: now + 5) == [all[40]])
    }

    @Test func aRowThatScrollsOutOfViewBeforeItsWalkIsStillMeasuredForASortedList() {
        var s = FolderSizeScheduler()
        let all = folders(10)
        s.setPane(owner: "p", visible: [all[0], all[1], all[2], all[3]], listed: all, focus: 0, now: 0)
        var walked: Set<URL> = []
        var now = 1.0
        var batch = start(&s, at: now)
        // the view scrolls down while the first walks run: all[3], on screen until now, has not been walked
        s.setPane(owner: "p", visible: [all[8], all[9]], listed: all, focus: 8, now: now)
        for _ in 0..<20 {
            for url in batch where s.running[url] != nil {
                s.finished(url, totals: totals(1), now: now)
                walked.insert(url)
            }
            now += 1
            batch = start(&s, at: now)
        }
        #expect(walked.isSuperset(of: all.dropFirst(3)), "everything the list holds is measured in the end")
    }

    @Test func aListTooBigForTheMemoryOfAnswersKeepsThemAllWhileItIsWanted() {
        var options = FolderSizeScheduler.Options()
        options.maxResults = 100
        var s = FolderSizeScheduler(options: options)
        let all = folders(400)
        s.setPane(owner: "p", visible: [], listed: all, focus: 0, now: 0)
        var now = 1.0
        while true {
            let batch = s.plan(now: now).start
            if batch.isEmpty { break }
            for url in batch { s.finished(url, totals: totals(1), now: now) }
            now += 0.001
        }
        #expect(s.results.count == 400, "what is wanted is never dropped (and never walked twice)")
        s.removeOwner("p", now: now)
        s.setPane(owner: "p", visible: [folder("z")], now: now)
        _ = start(&s, at: now + 1)
        for _ in 0..<60 { s.finished(folder("z"), totals: totals(1), now: now + 2) }
        #expect(s.results.count <= 401)
    }

    @Test func scrollingAndSelectingInAHugeSortedListStaysCheap() {
        var s = FolderSizeScheduler()
        let all = folders(100_000)
        s.setPane(owner: "p", visible: Array(all[0..<40]), listed: all, focus: 0, now: 0)
        _ = s.plan(now: 1)
        let began = Date()
        for i in 1...50 {
            s.setPane(owner: "p", visible: Array(all[i..<(i + 40)]), listed: all, focus: i, now: 1 + Double(i) / 100)
            s.setSelected(owner: "w", [all[i]], now: 1 + Double(i) / 100)
            _ = s.plan(now: 1 + Double(i) / 100)
        }
        let each = Date().timeIntervalSince(began) / 50
        print("FS1 scheduler: a scroll and a selection in a list of 100,000 folders: \(each * 1000) ms")
        #expect(each < 0.05, "no set of 100,000 folders is rebuilt per scroll or arrow key")
    }
}
