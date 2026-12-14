import AppKit

/// A window that is **not** a browser window but answers some menu lines and shortcuts itself while it is the key window (the picture
/// viewer, X17). While one is key the menus and shortcuts mean it, never the browser window behind: `CommandDispatcher.currentContext()`
/// is `nil` (so every browser command is dimmed and does nothing), and the lines this window `answers` are enabled, titled, checked and
/// run by it.
protocol CommandHandlingWindow: AnyObject {
    /// Whether this window answers the menu line / shortcut of the command `id` (View ▸ Zoom In, File ▸ Close Window…).
    func answers(_ id: String) -> Bool
    func isEnabled(_ id: String) -> Bool
    /// The line's text while this window is key, when it differs from the command's own (`Show Filmstrip` / `Hide Filmstrip`).
    func menuTitle(for id: String) -> String?
    func isChecked(_ id: String) -> Bool?
    func run(_ id: String)
}

enum KeyWindowCommands {
    /// e2e only: an e2e app is never active and so has no key window; a test says "this window is key" with a driver command.
    static weak var simulated: (any CommandHandlingWindow)?

    /// The window the menus and shortcuts mean right now when it is not a browser window.
    static var current: (any CommandHandlingWindow)? {
        if let key = NSApp.keyWindow?.windowController as? any CommandHandlingWindow { return key }
        return AppServices.shared.environment.isE2E ? simulated : nil
    }
}
