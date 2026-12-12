import AppKit
import SuperExplorerCore

/// Why a capture of a window made no picture. `timedOut` = the capture helper did not finish by its deadline and was ended (it hangs,
/// it does not merely fail): asking again would only wait again.
struct CaptureFailure: Error, CustomStringConvertible {
    let description: String
    let timedOut: Bool
    init(_ description: String, timedOut: Bool = false) {
        self.description = description
        self.timedOut = timedOut
    }
}

/// What the Mac's screen is doing, in words — the first thing to read when a capture fails: with the display asleep or the session
/// locked the compositor has nothing to capture (E2EKit's `Display` makes the tests skip or accept a flat picture in that state).
enum DisplayState {
    static var isAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    static var screenIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static var description: String {
        let asleep = isAsleep
        let locked = screenIsLocked
        if asleep && locked { return "the display is asleep and the screen is locked" }
        if asleep { return "the display is asleep" }
        if locked { return "the screen is locked" }
        return "the display is awake and the screen unlocked"
    }
}

/// The system's `screencapture -x -o -l<window number>` — one window of THIS app by its number, never the screen — with a deadline.
///
/// `screencapture` can hang for good while the display sleeps or the session is locked, and every caller used to wait for it with
/// `waitUntilExit()`: the app's main thread stuck, the driver unanswering, a test gate held for hours. Now the helper gets
/// `defaultTimeoutSeconds` (15 s); at the deadline it is ended by its own pid (`BoundedProcess`) and the caller gets a
/// `CaptureFailure` that says so and names the display state. Under `SE_E2E=1` a test may stand another program in for it
/// (`SE_SCREENCAPTURE_PATH`) and shorten the deadline (`SE_SCREENCAPTURE_TIMEOUT_MS`).
enum WindowCapture {
    static let defaultTimeoutSeconds: TimeInterval = 15

    /// Capture window `windowNumber` into the PNG `path`. Success only means the helper finished with status 0: the caller still
    /// checks that the file is a usable picture.
    static func run(windowNumber: Int, to path: String) -> Result<Void, CaptureFailure> {
        let environment = AppServices.shared.environment
        let executable = environment.screencaptureExecutable ?? URL(fileURLWithPath: "/usr/sbin/screencapture")
        let timeout = environment.screencaptureTimeoutSeconds ?? defaultTimeoutSeconds
        // wait the way `waitUntilExit` did, with the main run loop turning (Core Animation commits, XPC answers)
        let outcome = BoundedProcess.run(
            executable: executable, arguments: ["-x", "-o", "-l\(windowNumber)", path], timeout: timeout, pumpRunLoop: true)
        let said = outcome.standardError.isEmpty ? "" : " (\(outcome.standardError))"
        switch outcome.end {
        case .exited(0): return .success(())
        case .exited(let status):
            return .failure(CaptureFailure("screencapture exited \(status)\(said); \(DisplayState.description)"))
        case .cannotStart(let why):
            return .failure(CaptureFailure("cannot start screencapture: \(why)"))
        case .timedOut(let escalated, let gone):
            let ended = gone ? (escalated ? "was ended with SIGKILL" : "was ended") : "was sent SIGKILL and has still not exited"
            return .failure(
                CaptureFailure(
                    "screencapture did not finish within \(String(format: "%g", timeout)) s and \(ended) (pid \(outcome.pid.map(String.init) ?? "?"))\(said); \(DisplayState.description)",
                    timedOut: true))
        }
    }
}
