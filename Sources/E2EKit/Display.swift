import CoreGraphics
import Foundation

/// Whether the Mac can show what an e2e test needs to see. With the display asleep or the session locked (an
/// unattended night run), the compositor cannot capture a window and the Quick Look panel never shows: tests that need
/// either skip themselves with `.needsAwakeDisplay` (see `Tests/E2ETests/DisplayTraits.swift`) instead of failing or
/// passing silently, and screenshot tests accept the in-process picture (`Display.flatScreenshotsAllowed`).
public enum Display {
    /// The console session's screen is locked.
    public static var screenIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// The main display is asleep.
    public static var isAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

    /// Nothing can be captured or shown right now.
    public static var isUnavailable: Bool { screenIsLocked || isAsleep }

    /// A screenshot test may accept a flat (in-process) picture: asked for (`SE_ALLOW_FLAT_SCREENSHOTS=1`) or nothing can
    /// be captured. A flat picture has no Liquid Glass, so re-run such tests on an awake, unlocked Mac before trusting
    /// the look.
    public static var flatScreenshotsAllowed: Bool {
        ProcessInfo.processInfo.environment["SE_ALLOW_FLAT_SCREENSHOTS"] == "1" || isUnavailable
    }
}
