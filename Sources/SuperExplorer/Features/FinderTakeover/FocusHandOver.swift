import AppKit

/// Bringing Super Explorer in front after a takeover — the heart of X8: a folder that opens BEHIND Finder looks like "nothing happened".
///
/// Measured on macOS 27.2 with Finder truly in front (4 + 5 takeovers each, `NSWorkspace.frontmostApplication` read every 25 ms):
/// - `NSApp.activate()` and `NSRunningApplication.activate(options:)` from the background: 0 of 4 — macOS's cooperative activation
///   refuses an app that nobody yielded to;
/// - **`NSRunningApplication.current.activate(from: Finder, options: [])`: 9 of 9**, Super Explorer in front about 0.4 s after Finder's
///   window appeared, right behind the takeover itself. No Apple event, no permission beyond the one the takeover already has.
/// - an Apple event `tell application id "<ours>" to activate` also worked (4 of 4), but it needs a round trip and gives no better
///   result, so it is not used.
/// It is asked for only while Finder is still the frontmost app: if the user has moved on to another app meanwhile, nothing steals
/// their focus.
enum FocusHandOver {
    /// - Returns: whether activation was asked for.
    @discardableResult
    static func bringForward(finder: NSRunningApplication?) -> Bool {
        guard !AppServices.shared.environment.isE2E else { return true }
        guard let finder else {
            NSApp.activate()
            return true
        }
        // somebody else is in front by now (the user was quick): leave it
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != finder.processIdentifier,
            front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            return false
        }
        NSRunningApplication.current.activate(from: finder, options: [])
        return true
    }
}
