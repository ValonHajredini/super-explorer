import Foundation

/// The first seconds of a first launch (ON1): AppKit ends the Welcome window's key status at the app's first event, and the first browser
/// window may be made key a moment later, so the window may ask for the keyboard back — but only while the user has not taken over.
/// This is the rule, free of AppKit: it is up for a short time, ends for good at the first thing the user does (a mouse-down or a key-down
/// in any of our windows, a menu opening) or when the app stops being the active one, and never lets the window come forward while the
/// app is not active.
public struct WelcomeKeyGuard: Equatable, Sendable {
    public static let maxReclaims = 6

    public let deadline: Date
    public private(set) var isUp = true
    public private(set) var reclaims = 0

    public init(until deadline: Date) { self.deadline = deadline }

    /// The user clicked, pressed a key or opened a menu: whatever is in front now is theirs.
    public mutating func userActed() { isUp = false }

    /// Another app came forward (or this one was hidden).
    public mutating func appResignedActive() { isUp = false }

    /// The window closed.
    public mutating func end() { isUp = false }

    /// May the window ask for the keyboard back now? Counts the ask when it says yes.
    public mutating func mayReclaim(now: Date, appIsActive: Bool) -> Bool {
        guard isUp else { return false }
        guard now < deadline else {
            isUp = false
            return false
        }
        guard appIsActive, reclaims < Self.maxReclaims else { return false }
        reclaims += 1
        return true
    }

    /// The ask is about to be carried out (a moment later, on the next turn of the run loop): still allowed?
    public func stillAllowed(now: Date, appIsActive: Bool) -> Bool { isUp && now < deadline && appIsActive }
}
