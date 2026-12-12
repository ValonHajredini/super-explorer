import E2EKit
import Foundation
import Testing

/// FLK — a screenshot never hangs a test. The system's `screencapture` can hang for good while the display sleeps or the session is
/// locked (a night gate stood still for 3.5 h on it). The app waits for it with a deadline (15 s) and ends it by its own pid; these
/// tests stand a program in for it (`SE_SCREENCAPTURE_PATH`, honoured only under `SE_E2E=1`) that records its pid and then sleeps
/// for ever — the same thing a hung `screencapture` does to its caller — and shorten the deadline (`SE_SCREENCAPTURE_TIMEOUT_MS`).
@Suite("FLK · A screenshot never hangs a test", .serialized)
struct FLK_ScreenshotHangTests {
    /// A capture stand-in: records its pid in `capture.pid` (an `exec` keeps it, so it is the sleeper's pid), then never ends.
    struct StandIn {
        let script: String
        let pidFile: String

        var pid: Int32? { (try? String(contentsOfFile: pidFile, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        var isRunning: Bool {
            guard let pid else { return false }
            return kill(pid, 0) == 0
        }

        /// Ends what a failing test left running — only the pid this stand-in wrote itself, and only while it is still our `sleep`.
        func endLeftover() {
            guard let pid, isRunning else { return }
            let ps = Process()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps")
            ps.arguments = ["-o", "command=", "-p", "\(pid)"]
            let out = Pipe()
            ps.standardOutput = out
            guard (try? ps.run()) != nil else { return }
            let command = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            ps.waitUntilExit()
            if command.contains("/bin/sleep 100000") { kill(pid, SIGKILL) }
        }
    }

    static func makeStandIn(in fx: Fixture) throws -> StandIn {
        let pidFile = fx.path("capture.pid")
        let script = fx.path("fake-screencapture")
        try "#!/bin/sh\necho $$ > '\(pidFile)'\nexec /bin/sleep 100000\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        return StandIn(script: script, pidFile: pidFile)
    }

    @Test("A capture that never finishes is ended at its deadline: the picture falls back to the in-process one and the note says why")
    func aHangingCaptureIsEndedAndTheScreenshotFallsBack() async throws {
        let fx = try Fixture.make(["a.txt": "a"])
        let home = try Fixture.makeHome()
        let standIn = try Self.makeStandIn(in: fx)
        defer {
            standIn.endLeftover()
            fx.delete()
            home.delete()
        }
        try await SuperExplorerApp.withApp(
            startPath: fx.path, home: home.path, env: ["SE_SCREENCAPTURE_PATH": standIn.script, "SE_SCREENCAPTURE_TIMEOUT_MS": "1500"]
        ) { app in
            let started = Date()
            let picture = try await app.screenshot("FLK-hang-probe")
            defer { try? FileManager.default.removeItem(at: picture) }
            let took = Date().timeIntervalSince(started)

            #expect(took < 20, "the request returned after \(took) s — the app waited for the capture")
            let pid = try #require(standIn.pid, "the stand-in capture was started (the compositor path ran)")
            #expect(!standIn.isRunning, "the capture helper (pid \(pid)) was ended, not left sleeping")
            #expect(await app.lastScreenshotMethod == .inProcess, "no compositor picture: the flat one is what comes back")
            let note = await app.lastScreenshotNote ?? ""
            #expect(note.contains("did not finish within 1.5 s"), "the note names the hang: \(note)")
            #expect(note.contains("the display is") || note.contains("the screen is locked"), "the note names the display state: \(note)")
            #expect(note.contains("pid \(pid)"), "and the process that was ended: \(note)")
            // a hang is not asked again (8 tries × 15 s would be a quarter of an hour): the stand-in ran once
            let size = (try? FileManager.default.attributesOfItem(atPath: picture.path)[.size] as? NSNumber)?.intValue ?? 0
            #expect(size > 2_000, "the fallback picture is a real PNG (\(size) bytes)")
            // and the app is still answering
            _ = try await app.state()
        }
    }

    @Test("A driver request that holds the app's main thread ends at the test client's 60 s answer timeout, with a reason — not never")
    func aRequestBlockingTheMainThreadEndsAtTheClientsAnswerTimeout() async throws {
        let fx = try Fixture.make(["a.txt": "a"])
        let home = try Fixture.makeHome()
        let standIn = try Self.makeStandIn(in: fx)
        defer {
            standIn.endLeftover()
            fx.delete()
            home.delete()
        }
        // a 10-minute deadline stands for "the capture hangs and the app does not end it": the main thread stays held
        try await SuperExplorerApp.withApp(
            startPath: fx.path, home: home.path, env: ["SE_SCREENCAPTURE_PATH": standIn.script, "SE_SCREENCAPTURE_TIMEOUT_MS": "600000"]
        ) { app in
            let started = Date()
            do {
                let picture = try await app.screenshot("FLK-hang-probe")
                try? FileManager.default.removeItem(at: picture)
                Issue.record("the screenshot answered although its capture never ends")
            } catch {
                let took = Date().timeIntervalSince(started)
                #expect(took > 55 && took < 90, "the client gave up after \(took) s, not at its 60 s limit")
                #expect("\(error)".contains("did not answer its test driver within 60 s"), "the reason is given: \(error)")
            }
            #expect(standIn.pid != nil, "the app really was waiting on the capture helper")
        }
        // the app was ended by its own pid (quit): the helper it had started is left, and ended here by the pid it wrote
        standIn.endLeftover()
        for _ in 0..<40 where standIn.isRunning { try await Task.sleep(for: .milliseconds(50)) }  // launchd reaps it
        #expect(!standIn.isRunning)
    }
}
