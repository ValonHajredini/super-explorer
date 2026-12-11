import AppKit

/// Windows that are not browser windows but that a test wants to LOOK at (a popover): a feature registers one by name, and the driver's
/// `screenshot {target: "<name>"}` captures it. The driver walks browser windows only (it cannot click a popover), so this is the one way
/// to see such a window in a screenshot.
@MainActor
enum E2EAuxiliaryWindows {
    private static var providers: [String: @MainActor () -> NSWindow?] = [:]

    /// `window` answers the window while it exists (`nil` while it is closed).
    static func register(_ name: String, window: @escaping @MainActor () -> NSWindow?) { providers[name] = window }

    static func window(named name: String) -> NSWindow? { providers[name]?() }
}
