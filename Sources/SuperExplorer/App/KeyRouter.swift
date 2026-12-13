import AppKit

/// A first responder that is no text view but takes typed keys itself (the terminal, TM1). The keys are its own: only chords
/// with ⌘, and ⌃Tab / ⌃⇧Tab (the tab switch, as in Terminal.app), are still routed to commands.
protocol RawKeyResponder: NSResponder {
    /// A chord the responder wants before the menu bar sees it (⌘K, ⌘←). Returns whether it took the event.
    func takeKey(_ event: NSEvent) -> Bool
}

/// Shortcuts that are not menu key equivalents: a command's `extraKeys` and the `keys` of a command with no menu line
/// (Hap's `commands` slot). Called from `SuperExplorerApplication.sendEvent` and from the test driver, so both take the
/// same path. Skipped while a text field is being edited, so Return in the rename field never "opens" anything.
enum KeyRouter {
    /// What a shifted key reports → the key's own character (US layout: the punctuation and digit rows).
    static let unshiftedCharacter: [String: String] = [
        "{": "[", "}": "]", "<": ",", ">": ".", "?": "/", ":": ";", "\"": "'", "|": "\\", "_": "-", "+": "=", "~": "`",
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
    ]

    /// Returns whether the event was consumed. `window` is the window the key is meant for (the key window; the test driver
    /// names its target). Only a browser window's keys are routed: Return in an alert, in Settings, in a sheet over the
    /// browser or in an open/save panel belongs to that window — routed, it would "open" the selection of the browser
    /// window behind and the alert would never see its Return.
    static func handle(_ event: NSEvent, window: NSWindow?) -> Bool {
        guard event.type == .keyDown, let window, let controller = window.windowController as? BrowserWindowController,
            window.attachedSheet == nil
        else { return false }
        if window.firstResponder is NSText { return false }
        let mods = event.modifierFlags.intersection(KeyChord.relevantModifiers)
        if let raw = window.firstResponder as? RawKeyResponder {
            if raw.takeKey(event) { return true }
            // by key code: with Shift the Tab key reports "backtab", not a tab
            guard mods.contains(.command) || (mods.contains(.control) && event.keyCode == 48) else { return false }
        }
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else { return false }
        // with Shift held a real key event reports the SHIFTED character ("{" for ⇧⌘[): a chord is spelled with the key's own
        // character ("cmd+shift+["), so match that too
        let unshifted = mods.contains(.shift) ? Self.unshiftedCharacter[chars] : nil
        for command in AppRegistry.shared.commands.items {
            var chords = command.extraKeys
            if command.menu == nil, let keys = command.keys { chords.append(keys) }
            guard
                chords.contains(where: {
                    ($0.key == chars || $0.key == unshifted) && $0.modifiers.intersection(KeyChord.relevantModifiers) == mods
                })
            else { continue }
            let ctx = controller.context.commandContext()
            if CommandDispatcher.shared.isEnabled(command, in: ctx) {
                command.run(ctx)
                return true
            }
        }
        return false
    }
}
