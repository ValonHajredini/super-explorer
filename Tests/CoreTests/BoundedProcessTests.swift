import Foundation
import Testing

@testable import SuperExplorerCore

/// FLK — a helper program that never ends (the system's `screencapture` on a sleeping display) must not hold its caller for ever:
/// `BoundedProcess` ends it by its own pid at a deadline. These tests run REAL helpers (`/bin/sleep`, `/bin/sh`), nothing is faked.
@Suite("FLK · A helper that never ends is ended at its deadline, by its own pid")
struct BoundedProcessTests {
    static let sleep = URL(fileURLWithPath: "/bin/sleep")
    static let sh = URL(fileURLWithPath: "/bin/sh")

    @Test func aHelperThatFinishesReturnsItsStatusAndWhatItSaid() {
        let said = BoundedProcess.run(executable: Self.sh, arguments: ["-c", "echo could not create image >&2; exit 3"], timeout: 10)
        #expect(said.end == .exited(3))
        #expect(said.standardError == "could not create image")
        #expect(!said.timedOut && !said.succeeded)
        #expect(BoundedProcess.run(executable: Self.sh, arguments: ["-c", "exit 0"], timeout: 10).succeeded)
    }

    @Test func aHelperThatCannotStartIsSaidSoAndNeverWaitedFor() {
        let out = BoundedProcess.run(executable: URL(fileURLWithPath: "/nonexistent/screencapture"), arguments: [], timeout: 10)
        guard case .cannotStart = out.end else { Issue.record("expected cannotStart, got \(out.end)"); return }
        #expect(out.pid == nil)
    }

    @Test func aHelperThatSleepsForeverIsEndedAtTheDeadlineAndIsGone() throws {
        let started = Date()
        let out = BoundedProcess.run(executable: Self.sleep, arguments: ["100000"], timeout: 0.4)
        let took = Date().timeIntervalSince(started)
        #expect(out.end == .timedOut(escalated: false, gone: true), "SIGTERM is enough for a sleeping helper")
        #expect(took >= 0.4 && took < 5, "returned after \(took) s")
        let pid = try #require(out.pid)
        #expect(!BoundedProcess.exists(pid: pid), "the helper is really gone, not left running")
    }

    @Test func aHelperThatIgnoresSigtermGetsSigkill() throws {
        // `exec` keeps the pid, and an ignored signal stays ignored across exec: this is a plain `sleep` that shrugs off SIGTERM
        let out = BoundedProcess.run(
            executable: Self.sh, arguments: ["-c", "trap '' TERM; exec /bin/sleep 30"], timeout: 0.4, grace: 0.4)
        #expect(out.end == .timedOut(escalated: true, gone: true))
        #expect(!BoundedProcess.exists(pid: try #require(out.pid)))
    }

    @Test func theDeadlineHoldsOnTheMainThreadToo() async throws {
        // the app waits for its helpers on the main thread, with the run loop pumped like `waitUntilExit` does
        let out = await MainActor.run {
            let started = Date()
            let out = BoundedProcess.run(executable: Self.sleep, arguments: ["100000"], timeout: 0.4, pumpRunLoop: true)
            return (out, Date().timeIntervalSince(started))
        }
        #expect(out.0.end == .timedOut(escalated: false, gone: true))
        #expect(out.1 < 5, "returned after \(out.1) s")
        #expect(!BoundedProcess.exists(pid: try #require(out.0.pid)))
    }

    @Test func aHelperThatFinishesInTimeOnTheMainThreadIsNotMistakenForATimeout() async {
        let out = await MainActor.run {
            BoundedProcess.run(executable: Self.sh, arguments: ["-c", "sleep 0.2; echo done >&2"], timeout: 10, pumpRunLoop: true)
        }
        #expect(out.succeeded)
        #expect(out.standardError == "done")
    }

    @Test func aGrandchildHoldingTheErrorStreamDoesNotHoldTheCaller() throws {
        // a helper that exits while a child it started still has its stderr: a pipe read to EOF would wait for that child
        let started = Date()
        let out = BoundedProcess.run(executable: Self.sh, arguments: ["-c", "/bin/sleep 3 & exit 0"], timeout: 10)
        #expect(out.succeeded)
        #expect(Date().timeIntervalSince(started) < 2.5, "did not wait for the child's stderr")
    }

    @Test func theCaptureSeamsAreHonouredOnlyUnderE2E() {
        let home = URL(fileURLWithPath: "/private/tmp/se-flk-home")
        let env = ["SE_SCREENCAPTURE_PATH": "/private/tmp/fake-capture", "SE_SCREENCAPTURE_TIMEOUT_MS": "1500"]
        // a stray variable cannot point a real run at another program or shorten its deadline
        let real = AppEnvironment(env: env, realHome: home)
        #expect(real.screencaptureExecutable == nil && real.screencaptureTimeoutSeconds == nil)
        let e2e = AppEnvironment(env: env.merging(["SE_E2E": "1"]) { $1 }, realHome: home)
        #expect(e2e.screencaptureExecutable == URL(fileURLWithPath: "/private/tmp/fake-capture"))
        #expect(e2e.screencaptureTimeoutSeconds == 1.5)
        let bare = AppEnvironment(env: ["SE_E2E": "1"], realHome: home)
        #expect(bare.screencaptureExecutable == nil && bare.screencaptureTimeoutSeconds == nil, "unset = the real screencapture, 15 s")
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_SCREENCAPTURE_TIMEOUT_MS": "0"], realHome: home).screencaptureTimeoutSeconds == 0.05)
    }
}
