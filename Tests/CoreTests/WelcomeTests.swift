import Foundation
import SuperExplorerCore
import Testing

@Suite("ON1 · Welcome: first run, record, steps, folder access")
struct WelcomeTests {
    @Test("a Mac where nobody used the app shows Welcome")
    func firstRun() {
        #expect(FirstRun.decide(record: nil, hasSession: false, hasPreferences: false) == .show)
    }

    @Test("somebody who already uses the app (a session or preferences exist) gets a record and sees nothing")
    func existingUser() {
        #expect(FirstRun.decide(record: nil, hasSession: true, hasPreferences: false) == .recordExistingUser)
        #expect(FirstRun.decide(record: nil, hasSession: false, hasPreferences: true) == .recordExistingUser)
        #expect(FirstRun.decide(record: nil, hasSession: true, hasPreferences: true) == .recordExistingUser)
    }

    @Test("once there is a record nothing is shown again, whatever else exists")
    func recordDecidesOnce() {
        for origin in [WelcomeRecord.Origin.firstRun, .existingUser] {
            let record = WelcomeRecord(origin: origin)
            #expect(FirstRun.decide(record: record, hasSession: false, hasPreferences: false) == .nothing)
            #expect(FirstRun.decide(record: record, hasSession: true, hasPreferences: true) == .nothing)
        }
    }

    @Test("a test run that does not ask for the rule never shows it, and writes nothing")
    func testRunsStayQuiet() {
        #expect(FirstRun.decide(record: nil, hasSession: false, hasPreferences: false, rulesApply: false) == .nothing)
        #expect(FirstRun.decide(record: nil, hasSession: true, hasPreferences: false, rulesApply: false) == .nothing)
    }

    @Test("SE_FIRST_RUN counts only under SE_E2E")
    func environment() {
        let home = URL(fileURLWithPath: "/tmp/h")
        #expect(AppEnvironment(env: ["SE_HOME": "/tmp/h", "SE_FIRST_RUN": "1"], realHome: home).firstRun == false)
        #expect(AppEnvironment(env: ["SE_HOME": "/tmp/h", "SE_E2E": "1"], realHome: home).firstRun == false)
        #expect(AppEnvironment(env: ["SE_HOME": "/tmp/h", "SE_E2E": "1", "SE_FIRST_RUN": "1"], realHome: home).firstRun)
    }

    @Test("five steps: Continue and Back stop at the ends, the dots count from 1")
    func steps() {
        #expect(WelcomeStep.count == 5)
        #expect(WelcomeStep.welcome.isFirst && WelcomeStep.welcome.previous == nil && WelcomeStep.welcome.number == 1)
        #expect(WelcomeStep.makeItYours.isLast && WelcomeStep.makeItYours.next == nil && WelcomeStep.makeItYours.number == 5)
        var step = WelcomeStep.welcome
        var seen = [step]
        while let next = step.next { step = next; seen.append(step) }
        #expect(seen == WelcomeStep.allCases)
        #expect(WelcomeStep.seeAFile.previous == .goStraightToIt)
    }

    @Test("the record survives a round trip and a damaged file never throws it away")
    func record() throws {
        var record = WelcomeRecord(origin: .firstRun)
        record.gettingStarted.start()
        record.gettingStarted.tick(.search)
        let back = try JSONDecoder().decode(WelcomeRecord.self, from: JSONEncoder().encode(record))
        #expect(back == record)
        // an origin nobody knows = decided already; a checklist that cannot be read starts over
        let odd = try JSONDecoder().decode(WelcomeRecord.self, from: Data(#"{"origin":"from-the-future","gettingStarted":7}"#.utf8))
        #expect(odd.origin == .existingUser && odd.gettingStarted == GettingStartedState())
        let empty = try JSONDecoder().decode(WelcomeRecord.self, from: Data("{}".utf8))
        #expect(empty.origin == .existingUser)
    }

    @Test("macOS's refusals are EPERM and EACCES; reading the folder is a yes; a folder that is not there is neither")
    func access() {
        #expect(FolderAccessAnswer.from(posixError: nil) == .allowed)
        #expect(FolderAccessAnswer.from(posixError: EPERM) == .refused)
        #expect(FolderAccessAnswer.from(posixError: EACCES) == .refused)
        #expect(FolderAccessAnswer.from(posixError: ENOENT) == .unknown, "a folder that is not there is not claimed as allowed")
        #expect(FolderAccessAnswer.from(posixError: ENOTDIR) == .unknown)
        #expect(FolderAccessAnswer.from(posixError: EIO) == .unknown)
        #expect(!FolderAccessAnswer.unknown.isShown && FolderAccessAnswer.allowed.isShown && FolderAccessAnswer.refused.isShown)
    }

    @Test("the three folders, in the order macOS is asked, and their lines")
    func folders() {
        let home = URL(fileURLWithPath: "/Users/demo", isDirectory: true)
        #expect(WelcomeFolders.urls(home: home).map(\.path) == ["/Users/demo/Desktop", "/Users/demo/Documents", "/Users/demo/Downloads"])
        #expect(WelcomeFolders.line(name: "Desktop", answer: .allowed) == "Desktop — Allowed")
        #expect(WelcomeFolders.line(name: "Documents", answer: .refused) == "Documents — Not allowed")
    }
}

@Suite("ON2 · Getting Started: the checklist")
struct GettingStartedTests {
    @Test("nothing ticks and no capsule shows until Start Exploring")
    func notStarted() {
        var state = GettingStartedState()
        let early = state.tick(.search)
        #expect(!state.showsCapsule && !early && state.doneCount == 0)
        state.start()
        let ticked = state.tick(.search)
        #expect(state.showsCapsule && ticked && state.doneCount == 1)
        #expect(state.progressText == "1 of 6 done" && state.capsuleCount == "1 of 6")
    }

    @Test("a line that is ticked stays ticked, and ticking twice changes nothing")
    func tickTwice() {
        var state = GettingStartedState()
        state.start()
        let first = state.tick(.palette)
        let second = state.tick(.palette)
        #expect(first && !second && state.doneCount == 1)
    }

    @Test("hidden: no capsule, no ticking; Help brings it back with what was ticked")
    func hideAndBringBack() {
        var state = GettingStartedState()
        state.start()
        state.tick(.typePath)
        state.hide()
        let whileHidden = state.tick(.search)
        #expect(!state.showsCapsule && !whileHidden && state.ticked == [.typePath])
        state.bringBack()
        let after = state.tick(.search)
        #expect(state.showsCapsule && after && state.ticked == [.typePath, .search])
    }

    @Test("all six: the list says so, Done takes the capsule away for good; Help brings it back")
    func allDone() {
        var state = GettingStartedState()
        state.start()
        for item in GettingStartedItem.allCases { state.tick(item) }
        #expect(state.isAllDone && state.showsCapsule)
        state.finish()
        #expect(state.phase == .finished && !state.showsCapsule)
        state.start()  // Start Exploring in a Welcome opened from Help must not bring a finished list back
        #expect(state.phase == .finished)
        state.bringBack()
        #expect(state.showsCapsule && state.isAllDone)
    }

    @Test("Done before all six are ticked does nothing")
    func finishNeedsAll() {
        var state = GettingStartedState()
        state.start()
        state.tick(.search)
        state.finish()
        #expect(state.phase == .active)
    }

    @Test("an unknown line in the file loses only itself; a damaged one starts over")
    func lossyDecode() throws {
        let data = Data(#"{"phase":"active","ticked":["search","from-the-future","palette"],"introduced":true}"#.utf8)
        let state = try JSONDecoder().decode(GettingStartedState.self, from: data)
        #expect(state.phase == .active && state.ticked == [.search, .palette] && state.introduced)
        let bad = try JSONDecoder().decode(GettingStartedState.self, from: Data(#"{"phase":42,"ticked":"x"}"#.utf8))
        #expect(bad == GettingStartedState())
        let again = try JSONDecoder().decode(GettingStartedState.self, from: JSONEncoder().encode(state))
        #expect(again == state)
    }

    @Test("a line ticks on a change, never because it was already so")
    func watchTransitions() {
        let quiet = GettingStartedSignals()
        #expect(GettingStartedWatch.done(from: quiet, to: quiet).isEmpty)
        #expect(GettingStartedWatch.done(from: quiet, to: .init(isEditingPath: true)) == [.typePath])
        #expect(GettingStartedWatch.done(from: quiet, to: .init(isSearching: true)) == [.search])
        #expect(GettingStartedWatch.done(from: quiet, to: .init(isQuickLookOpen: true)) == [.quickLook])
        #expect(GettingStartedWatch.done(from: quiet, to: .init(paneCount: 2)) == [.twoPanes])
        #expect(GettingStartedWatch.done(from: quiet, to: .init(paneCount: 4)) == [.twoPanes])
        #expect(GettingStartedWatch.done(from: quiet, to: .init(dropStackCount: 1)) == [.dropStack])
        #expect(GettingStartedWatch.done(from: quiet, to: .init(isPaletteOpen: true)) == [.palette])
        // already so at the start: nothing
        let busy = GettingStartedSignals(
            isEditingPath: true, isSearching: true, isQuickLookOpen: true, paneCount: 2, dropStackCount: 3, isPaletteOpen: true)
        #expect(GettingStartedWatch.done(from: busy, to: busy).isEmpty)
        // 2 panes → 4 panes is not "opened two folders side by side" again; the stack shrinking is not collecting
        #expect(GettingStartedWatch.done(from: .init(paneCount: 2), to: .init(paneCount: 4)).isEmpty)
        #expect(GettingStartedWatch.done(from: .init(dropStackCount: 3), to: .init(dropStackCount: 2)).isEmpty)
        // two lines in one look
        #expect(GettingStartedWatch.done(from: quiet, to: .init(isSearching: true, paneCount: 2)) == [.search, .twoPanes])
    }
}

@Suite("ON1 · the first-seconds key guard")
struct WelcomeKeyGuardTests {
    let start = Date(timeIntervalSince1970: 1_000)

    /// Ask at `start + seconds`.
    func ask(_ rule: inout WelcomeKeyGuard, _ seconds: Double, active: Bool = true) -> Bool {
        rule.mayReclaim(now: start.addingTimeInterval(seconds), appIsActive: active)
    }

    @Test func asksWhileUpAndActive() {
        var guardRule = WelcomeKeyGuard(until: start.addingTimeInterval(2))
        #expect(ask(&guardRule, 0.1))
        #expect(guardRule.reclaims == 1 && guardRule.isUp)
    }

    @Test func neverWhileTheAppIsNotActive() {
        var guardRule = WelcomeKeyGuard(until: start.addingTimeInterval(2))
        #expect(!ask(&guardRule, 0.1, active: false))
        #expect(guardRule.reclaims == 0)
        #expect(!guardRule.stillAllowed(now: start.addingTimeInterval(0.1), appIsActive: false))
    }

    @Test func aClickOrAKeyOrAMenuEndsItForGood() {
        var guardRule = WelcomeKeyGuard(until: start.addingTimeInterval(2))
        guardRule.userActed()
        #expect(!guardRule.isUp)
        #expect(!ask(&guardRule, 0.2))
        #expect(!guardRule.stillAllowed(now: start.addingTimeInterval(0.2), appIsActive: true), "an ask already on its way is dropped too")
        #expect(guardRule.reclaims == 0)
    }

    @Test func leavingTheAppEndsItForGood() {
        var guardRule = WelcomeKeyGuard(until: start.addingTimeInterval(2))
        #expect(ask(&guardRule, 0.1))
        guardRule.appResignedActive()
        // coming back later does not bring it back
        #expect(!ask(&guardRule, 0.5))
    }

    @Test func endsAtTheDeadlineAndAfterSixAsks() {
        var guardRule = WelcomeKeyGuard(until: start.addingTimeInterval(2))
        for _ in 0..<WelcomeKeyGuard.maxReclaims { let yes = ask(&guardRule, 0.1); #expect(yes) }
        #expect(!ask(&guardRule, 0.1), "no more than six")
        var late = WelcomeKeyGuard(until: start.addingTimeInterval(2))
        #expect(!ask(&late, 2))
        #expect(!late.isUp)
    }

    @Test func closingEndsIt() {
        var guardRule = WelcomeKeyGuard(until: start.addingTimeInterval(2))
        guardRule.end()
        #expect(!ask(&guardRule, 0))
    }
}
