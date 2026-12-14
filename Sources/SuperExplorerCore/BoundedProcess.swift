import Darwin
import Foundation

/// Runs a helper program and waits for it **with a deadline**. `Process.waitUntilExit()` has none: a helper that never ends (the
/// system's `screencapture` while the display is asleep or the session locked) would hold its caller for ever — on the main thread of
/// an app under test that is a whole e2e gate stuck for hours. Here a helper that is still running at the deadline is ended by its
/// OWN pid (`Process.terminate()` = SIGTERM, then SIGKILL after `grace`), never by a name or a pattern, and the caller is told so.
///
/// Only Foundation, so it is unit-tested in `BoundedProcessTests` with real helpers (`/bin/sleep`, a shell that ignores SIGTERM).
public enum BoundedProcess {
    public struct Outcome: Sendable, Equatable {
        public enum End: Sendable, Equatable {
            /// The helper finished by itself, with this exit status (a signal that killed it is the status too).
            case exited(Int32)
            /// It could not be started at all (`Process.run()` threw).
            case cannotStart(String)
            /// It was still running at the deadline and was ended: `escalated` = it ignored SIGTERM and needed SIGKILL; `gone` = it
            /// has really ended by the time this returns (a process stuck in the kernel can outlive even SIGKILL for a while).
            case timedOut(escalated: Bool, gone: Bool)
        }
        public var end: End
        /// What the helper wrote to its standard error (trimmed, at most ~4 KB).
        public var standardError: String
        /// The helper's process id (nil when it never started) — a test uses it to prove the helper is gone.
        public var pid: Int32?
        /// What it wrote to its standard output — only when the caller asked (`captureOutput`), empty otherwise.
        public var output = Data()

        public var timedOut: Bool {
            if case .timedOut = end { return true }
            return false
        }
        /// `exited(0)`.
        public var succeeded: Bool { end == .exited(0) }
    }

    /// Start `executable` with `arguments` (an array, never a shell line) and wait at most `timeout` seconds.
    /// - `grace`: how long a helper that was sent SIGTERM may take to end before it gets SIGKILL (and how long we then wait for that).
    /// - `pumpRunLoop`: wait the way `waitUntilExit` does, running the calling thread's run loop meanwhile (a main thread that must
    ///   keep committing its Core Animation transactions, answering XPC…). Off, the calling thread just sleeps in short slices.
    public static func run(
        executable: URL, arguments: [String], timeout: TimeInterval, grace: TimeInterval = 2, pumpRunLoop: Bool = false,
        captureOutput: Bool = false
    ) -> Outcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // nothing to read: a helper that asks a question gets the end of the input, never an answer
        process.standardInput = FileHandle.nullDevice
        // captured output goes to a file, as standard error does, and for the same reason
        let outputFile = FileManager.default.temporaryDirectory.appendingPathComponent("se-bounded-\(UUID().uuidString.prefix(8)).out")
        if captureOutput { FileManager.default.createFile(atPath: outputFile.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let outputHandle = captureOutput ? try? FileHandle(forWritingTo: outputFile) : nil
        process.standardOutput = outputHandle ?? FileHandle.nullDevice
        // stderr goes to a file, not a pipe: reading a pipe to its end would wait for every process that inherited it, deadline or not
        let errorFile = FileManager.default.temporaryDirectory.appendingPathComponent("se-bounded-\(UUID().uuidString.prefix(8)).err")
        FileManager.default.createFile(atPath: errorFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let errorHandle = try? FileHandle(forWritingTo: errorFile)
        process.standardError = errorHandle ?? FileHandle.nullDevice
        defer {
            try? errorHandle?.close()
            try? outputHandle?.close()
            try? FileManager.default.removeItem(at: outputFile)
            try? FileManager.default.removeItem(at: errorFile)
        }

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            return Outcome(end: .cannotStart("\(error)"), standardError: "", pid: nil)
        }
        let pid = process.processIdentifier

        /// Waits until the helper has ended or `deadline` passed; true = ended. Polls the semaphore, so the thread can pump its run loop.
        func wait(until deadline: Date) -> Bool {
            while true {
                if finished.wait(timeout: .now()) == .success { return true }
                let now = Date()
                if now >= deadline { return false }
                let slice = min(deadline, now.addingTimeInterval(0.02))
                if pumpRunLoop { RunLoop.current.run(mode: .default, before: slice) }
                // the run loop returns at once when it has nothing to wait for (a thread without sources): sleep the rest of the slice
                let rest = slice.timeIntervalSinceNow
                if rest > 0 { Thread.sleep(forTimeInterval: rest) }
            }
        }
        func said() -> String {
            let data = (try? Data(contentsOf: errorFile)) ?? Data()
            return String(decoding: data.prefix(4_096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if wait(until: Date().addingTimeInterval(timeout)) {
            let output = captureOutput ? ((try? Data(contentsOf: outputFile)) ?? Data()) : Data()
            return Outcome(end: .exited(process.terminationStatus), standardError: said(), pid: pid, output: output)
        }
        // still running: end THIS process (its own pid, as Foundation knows it), politely first
        if process.isRunning { process.terminate() }
        var escalated = false
        var gone = wait(until: Date().addingTimeInterval(grace))
        if !gone {
            escalated = true
            if process.isRunning { kill(pid, SIGKILL) }
            gone = wait(until: Date().addingTimeInterval(grace))
        }
        return Outcome(end: .timedOut(escalated: escalated, gone: gone), standardError: said(), pid: pid)
    }

    /// Does a process with this id still exist (alive or a zombie nobody has reaped)? For tests.
    public static func exists(pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
}
