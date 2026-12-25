import Foundation
import Testing

@testable import SuperExplorerCore

/// TM6 · what a terminal is doing, for its setup's chip: the status reports a program sends (OSC 7501 — the texts below are the ones
/// Claude Code 2.1.352 sent, recorded off a pseudo-terminal), the title's glyph, and what runs.
@Suite("TM6 · Terminal activity")
struct TerminalActivityTests {
    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    private func report(_ text: String) -> AgentReport? {
        if case .report(let report) = AgentStatus.parse(bytes(text)) { return report }
        return nil
    }

    // MARK: the reports

    @Test("The query is a question mark, and the answer is the query back")
    func query() {
        #expect(AgentStatus.parse(bytes("?")) == .query)
        #expect(AgentStatus.reply == [0x1B, 0x5D] + bytes("7501;?") + [0x1B, 0x5C])
    }

    @Test("Claude Code's own reports are read: idle, working, blocked on a question or a permission, done, clear")
    func recordedReports() {
        #expect(report("state=idle:app=claude-code") == AgentReport(state: .idle, app: "claude-code"))
        #expect(report("state=working:app=claude-code") == AgentReport(state: .working, app: "claude-code"))
        #expect(
            report("state=working:app=claude-code:msg=U2xlZXBpbmcgMyBzZWNvbmRzIHRoZW4gZWNobyBvaw==")
                == AgentReport(state: .working, app: "claude-code", message: "Sleeping 3 seconds then echo ok"))
        #expect(
            report("state=blocked:app=claude-code:kind=question:msg=YW5zd2VyOiBEbyB5b3UgcHJlZmVyIHRlYSBvciBjb2ZmZWU/IChUZWEgwrcgQ29mZmVlKQ==")
                == AgentReport(
                    state: .blocked, app: "claude-code", kind: "question", message: "answer: Do you prefer tea or coffee? (Tea · Coffee)"))
        #expect(report("state=blocked:app=claude-code:kind=permission")?.kind == "permission")
        #expect(report("state=done:app=claude-code") == AgentReport(state: .done, app: "claude-code"))
        #expect(report("state=clear") == AgentReport(state: .clear))
    }

    @Test("What is not a report is ignored: no state, an unknown state, an empty or an endless payload")
    func notAReport() {
        #expect(AgentStatus.parse(bytes("")) == nil)
        #expect(AgentStatus.parse(bytes("app=claude-code")) == nil)
        #expect(AgentStatus.parse(bytes("state=exploding:app=x")) == nil)
        #expect(AgentStatus.parse(bytes("??")) == nil)
        #expect(AgentStatus.parse(bytes("state=working:msg=" + String(repeating: "QUFB", count: 2000))) == nil)
        // the first `state` counts: a later one cannot take a word back
        #expect(report("state=working:state=done")?.state == .working)
    }

    @Test("A program's words are made harmless: one plain line, no control or invisible characters, cut short, names of plain letters")
    func hostileWords() {
        func message(_ text: String) -> String { AgentStatus.readable(Data(text.utf8).base64EncodedString()) }
        #expect(message("line one\nline\ttwo\r\n  three") == "line one line two three")
        #expect(message("bell\u{07} esc\u{1B}[31mred") == "bell esc [31mred")
        #expect(message("right\u{202E}to left\u{200B}!") == "right to left !")
        #expect(message(String(repeating: "a", count: 500)).count == AgentStatus.maximumMessage + 1)
        #expect(message(String(repeating: "a", count: 500)).hasSuffix("…"))
        #expect(AgentStatus.readable("not base64 !!") == "")
        #expect(AgentStatus.readable(nil) == "")
        #expect(AgentStatus.word("claude-code") == "claude-code")
        #expect(AgentStatus.word("per mission\n<b>") == "permissionb")
        #expect(AgentStatus.word(String(repeating: "x", count: 90)).count == 40)
    }

    // MARK: a program that reports

    @Test("A program that rests at its own prompt is not working — the complaint this story answers")
    func anAgentAtItsPromptIsIdle() {
        var shell = ShellActivity()
        shell.observe(job: .interactive, now: 0)
        // it draws its screen, then says it is idle
        shell.output(now: 0.1)
        shell.reported(AgentReport(state: .idle, app: "claude-code"), now: 0.2)
        for second in 1...120 {
            shell.observe(job: .interactive, now: Double(second))
            #expect(shell.activity(now: Double(second)) == .idle)
        }
    }

    @Test("Working spins, a question waits, and done in a tab nobody looks at is finished until it is seen")
    func theWholeTurn() {
        var shell = ShellActivity()
        shell.observe(job: .interactive, now: 0)
        shell.reported(AgentReport(state: .idle), now: 0)
        shell.seen(now: 1)

        shell.reported(AgentReport(state: .working), now: 2)
        #expect(shell.activity(now: 2) == .working)
        shell.reported(AgentReport(state: .blocked, kind: "permission", message: "approve Write: notes.txt"), now: 5)
        #expect(shell.activity(now: 5) == .waiting)
        #expect(shell.agentMessage == "approve Write: notes.txt")
        #expect(shell.agentKind == "permission")
        // a question waits for as long as it takes, looked at or not
        shell.seen(now: 6)
        #expect(shell.activity(now: 600) == .waiting)

        shell.reported(AgentReport(state: .working), now: 601)
        #expect(shell.activity(now: 601) == .working)
        #expect(shell.agentMessage == "")
        shell.reported(AgentReport(state: .done), now: 610)
        #expect(shell.activity(now: 610) == .finished, "nobody has looked since")
        #expect(shell.activity(now: 5000) == .finished, "it stays until the tab is opened")
        shell.seen(now: 5001)
        #expect(shell.activity(now: 5001) == .idle)
        #expect(shell.activity(now: 9000) == .idle)
    }

    @Test("Done under the user's eyes is never shown as finished")
    func doneWhileLookedAt() {
        var shell = ShellActivity()
        shell.observe(job: .interactive, now: 0)
        shell.reported(AgentReport(state: .working), now: 1)
        shell.reported(AgentReport(state: .done), now: 4)
        // whoever looks marks the tab as seen first, then asks (`TerminalSetupsModel.refresh`)
        shell.seen(now: 4.1)
        #expect(shell.activity(now: 4.1) == .idle)
    }

    @Test("An interrupted program is idle, not finished; one that leaves is forgotten")
    func interruptedAndGone() {
        var shell = ShellActivity()
        shell.observe(job: .interactive, now: 0)
        shell.seen(now: 0)
        shell.reported(AgentReport(state: .working), now: 1)
        shell.reported(AgentReport(state: .idle), now: 2)
        #expect(shell.activity(now: 2) == .idle)

        shell.reported(AgentReport(state: .blocked, kind: "question", message: "tea?"), now: 3)
        shell.reported(AgentReport(state: .clear), now: 4)
        #expect(shell.reportedState == "")
        #expect(shell.agentMessage == "")
        #expect(shell.activity(now: 4) == .idle)
    }

    @Test("A program that dies in the middle of its work leaves a finished behind; one that was resting does not")
    func theProgramEnds() {
        var working = ShellActivity()
        working.seen(now: 0)
        working.observe(job: .interactive, now: 0)
        working.reported(AgentReport(state: .working), now: 1)
        working.observe(job: .none, now: 30)
        #expect(working.reportedState == "", "what it said is over with it")
        #expect(working.activity(now: 30) == .finished)

        var resting = ShellActivity()
        resting.seen(now: 0)
        resting.observe(job: .interactive, now: 0)
        resting.reported(AgentReport(state: .idle), now: 1)
        resting.observe(job: .none, now: 30)
        #expect(resting.activity(now: 30) == .idle)
    }

    // MARK: the title

    @Test("Without reports the title's glyph says it: ✳ rests, a turning circle works, and the end of work is finished")
    func titleGlyphs() {
        #expect(ShellActivity.titleGlyph("✳ Claude Code") == false)
        #expect(ShellActivity.titleGlyph("◐ Sleep and echo probe") == true)
        #expect(ShellActivity.titleGlyph("◑ Sleep and echo probe") == true)
        #expect(ShellActivity.titleGlyph("⠐ Fix the bug") == true)
        #expect(ShellActivity.titleGlyph("Claude Code") == nil)
        #expect(ShellActivity.titleGlyph("") == nil)

        var shell = ShellActivity()
        shell.seen(now: 0)
        shell.observe(job: .interactive, now: 0)
        shell.titled("✳ Claude Code", now: 0.1)
        #expect(shell.activity(now: 50) == .idle)
        shell.titled("◐ Claude Code", now: 51)
        #expect(shell.activity(now: 51) == .working)
        shell.titled("◑ Sleep and echo probe", now: 52)
        #expect(shell.activity(now: 52) == .working)
        shell.titled("✳ Sleep and echo probe", now: 58)
        #expect(shell.activity(now: 58) == .finished)
        shell.seen(now: 59)
        #expect(shell.activity(now: 59) == .idle)
    }

    @Test("A program that reports is believed over its title")
    func reportsBeatTheTitle() {
        var shell = ShellActivity()
        shell.observe(job: .interactive, now: 0)
        shell.reported(AgentReport(state: .idle), now: 0)
        shell.titled("◐ still turning", now: 1)
        #expect(shell.activity(now: 1) == .idle)
    }

    // MARK: what runs

    @Test("A plain command works while it shows it; one that does nothing rests after ten seconds, and is finished when it ends unseen")
    func aPlainCommand() {
        var shell = ShellActivity()
        shell.seen(now: 0)
        #expect(shell.activity(now: 0) == .idle)
        shell.observe(job: .command, now: 1)
        #expect(shell.activity(now: 1) == .working, "whatever was just started works, `sleep 5` too")
        shell.observe(job: .command, now: 10)
        #expect(shell.activity(now: 10) == .working)
        for second in 11...600 {
            shell.observe(job: .command, now: Double(second))
            #expect(shell.activity(now: Double(second)) == .idle, "`sleep 600` prints nothing and does nothing (second \(second))")
        }
        shell.observe(job: .none, now: 601)
        #expect(shell.activity(now: 601) == .finished)
        shell.seen(now: 700)
        #expect(shell.activity(now: 700) == .idle)
    }

    /// Looks at a plain command once a second, as the footer does. `line` = does it print in that second, `share` = its processor use.
    private func watch(
        _ shell: inout ShellActivity, _ seconds: ClosedRange<Int>, used: inout Double, share: Double, group: Int32 = 100,
        prints: (Int) -> Int = { _ in 0 }
    ) -> [TerminalActivity] {
        seconds.map { second in
            let lines = prints(second)
            for line in 0..<lines { shell.output(now: Double(second) - 1 + Double(line) / Double(lines)) }
            used += share
            shell.observe(job: .command, processor: .init(group: group, seconds: used), now: Double(second))
            return shell.activity(now: Double(second))
        }
    }

    @Test("A dev server: it spins while it builds, rests while it waits, does not wake for a request in its log, and spins for a rebuild")
    func aDevServer() {
        var shell = ShellActivity()
        var used = 0.0
        shell.seen(now: 0)
        // half a minute of compiling, a progress line ten times a second
        #expect(watch(&shell, 1...30, used: &used, share: 1.8, prints: { _ in 10 }).allSatisfy { $0 == .working })
        // "listening on 4200" — then a day of waiting, the processor at the 0.2 % a real one was measured at
        let waiting = watch(&shell, 31...86_400, used: &used, share: 0.002)
        #expect(waiting.prefix(9).allSatisfy { $0 == .working })
        #expect(waiting.dropFirst(10).allSatisfy { $0 == .idle }, "it does not spin for ever")
        // a page that asks every three seconds, each a line in the log
        let requests = watch(&shell, 86_401...87_000, used: &used, share: 0.01, prints: { $0 % 3 == 0 ? 1 : 0 })
        #expect(requests.allSatisfy { $0 == .idle })
        // a file was saved: it compiles for four seconds
        let rebuild = watch(&shell, 87_001...87_004, used: &used, share: 1.2, prints: { _ in 5 })
        #expect(rebuild.suffix(3).allSatisfy { $0 == .working })
        let after = watch(&shell, 87_005...87_100, used: &used, share: 0.002)
        #expect(after.last == .idle)
        #expect(!after.contains(.finished), "a server is not finished, it waits")
        // …and when it goes away unseen, that is news
        shell.observe(job: .none, now: 87_200)
        #expect(shell.activity(now: 87_200) == .finished)
    }

    @Test("A compiler that prints nothing for an hour works: it uses the processor")
    func aSilentCompiler() {
        var shell = ShellActivity()
        var used = 0.0
        #expect(watch(&shell, 1...3600, used: &used, share: 0.9).allSatisfy { $0 == .working })
        // …and one that is polled for changes does not
        let polling = watch(&shell, 3601...4000, used: &used, share: 0.08)
        #expect(polling.last == .idle)
    }

    @Test("A progress line once a second is work, whatever it costs (a download); one every few seconds is not")
    func aSlowTalker() {
        var shell = ShellActivity()
        var used = 0.0
        #expect(watch(&shell, 1...300, used: &used, share: 0.01, prints: { _ in 1 }).allSatisfy { $0 == .working })
        let sparse = watch(&shell, 301...600, used: &used, share: 0.01, prints: { $0 % 5 == 0 ? 1 : 0 })
        #expect(sparse.last == .idle)
    }

    @Test("A loop runs one command after the other: each is a group of its own, and a small number after a big one is no work")
    func aLoop() {
        var shell = ShellActivity()
        shell.seen(now: 0)
        for second in 1...60 {
            shell.observe(job: .command, processor: .init(group: Int32(200 + second), seconds: second % 2 == 0 ? 0.001 : 500), now: Double(second))
        }
        #expect(shell.activity(now: 60) == .idle)
        // the processes' total may fall (one of a pipeline ended): that is no work either
        shell.observe(job: .command, processor: .init(group: 300, seconds: 90), now: 61)
        shell.observe(job: .command, processor: .init(group: 300, seconds: 5), now: 62)
        #expect(shell.activity(now: 62) == .idle)
        shell.observe(job: .command, processor: .init(group: 300, seconds: 5.5), now: 63)
        #expect(shell.activity(now: 63) == .working)
    }

    @Test("Many looks in one second do not make a server's little use look like work")
    func quickLooks() {
        var shell = ShellActivity()
        shell.observe(job: .command, processor: .init(group: 7, seconds: 0), now: 0)
        var now = 0.0
        var used = 0.0
        for look in 1...600 {
            now += 0.05
            // one short spike a second: 40 ms of work, 4 % of a core — but 80 % of the 50 ms between two looks
            if look % 20 == 0 { used += 0.04 }
            shell.observe(job: .command, processor: .init(group: 7, seconds: used), now: now)
        }
        #expect(shell.activity(now: now) == .idle)
    }

    @Test("A command that is over in a blink leaves nothing behind")
    func aShortCommand() {
        var shell = ShellActivity()
        shell.observe(job: .command, now: 10)
        shell.observe(job: .none, now: 10.3)
        #expect(shell.activity(now: 10.3) == .idle)
    }

    @Test("A program that takes the keys is working only while it keeps printing on its own")
    func aQuietScreenProgram() {
        var shell = ShellActivity()
        shell.seen(now: 0)
        shell.observe(job: .interactive, now: 0)
        // an editor that sits there
        #expect(shell.activity(now: 30) == .idle)
        // one redraw (the window was resized) is not work
        shell.output(now: 31)
        shell.output(now: 31.05)
        shell.observe(job: .interactive, now: 31.1)
        #expect(shell.activity(now: 31.1) == .idle)
        shell.observe(job: .interactive, now: 40)
        #expect(shell.activity(now: 40) == .idle, "and leaves no finished behind")

        // a spinner that turns ten times a second for five seconds
        var now = 50.0
        while now < 55 {
            shell.output(now: now)
            now += 0.1
        }
        shell.observe(job: .interactive, now: 55)
        #expect(shell.activity(now: 55) == .working)
        // …then quiet
        shell.observe(job: .interactive, now: 57)
        #expect(shell.activity(now: 57) == .finished)
        shell.seen(now: 58)
        #expect(shell.activity(now: 58) == .idle)
    }

    @Test("Typing into an editor is not the editor working: the echo of a key does not count")
    func echoIsNotWork() {
        var shell = ShellActivity()
        shell.seen(now: 0)
        shell.observe(job: .interactive, now: 0)
        var now = 1.0
        // twenty seconds of typing, five keys a second, each echoed at once
        while now < 21 {
            shell.typed(now: now)
            shell.output(now: now + 0.02)
            shell.observe(job: .interactive, now: now + 0.03)
            #expect(shell.activity(now: now + 0.03) == .idle)
            now += 0.2
        }
        shell.observe(job: .interactive, now: 30)
        #expect(shell.activity(now: 30) == .idle)
    }

    @Test("A screen that refreshes now and then (a monitor every two seconds) is not working")
    func periodicRefresh() {
        var shell = ShellActivity()
        shell.observe(job: .interactive, now: 0)
        for tick in 0..<30 {
            shell.output(now: Double(tick) * 2)
            shell.observe(job: .interactive, now: Double(tick) * 2 + 0.5)
            #expect(shell.activity(now: Double(tick) * 2 + 0.5) == .idle)
        }
    }

    // MARK: the chip

    @Test("A chip shows the strongest of its shells: a question, then work, then what finished")
    func combined() {
        #expect(TerminalActivity.combined([]) == .idle)
        #expect(TerminalActivity.combined([.idle, .finished]) == .finished)
        #expect(TerminalActivity.combined([.finished, .working, .idle]) == .working)
        #expect(TerminalActivity.combined([.working, .waiting, .finished]) == .waiting)
    }
}
