import AppKit

/// Shortcuts that are not menu key equivalents: a command's `extraKeys` and the `keys` of a command with no menu line
/// (Hap's `commands` slot). Called from `SuperExplorerApplication.sendEvent` and from the test driver, so both take the
/// same path. Skipped while a text field is being edited, so Return in the rename field never "opens" anything.
enum KeyRouter {
    /// Returns whether the event was consumed.
    static func handle(_ event: NSEvent, window: NSWindow?) -> Bool {
        guard event.type == .keyDown else { return false }
        if let responder = window?.firstResponder, responder is NSText { return false }
        let mods = event.modifierFlags.intersection(KeyChord.relevantModifiers)
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else { return false }
        for command in AppRegistry.shared.commands.items {
            var chords = command.extraKeys
            if command.menu == nil, let keys = command.keys { chords.append(keys) }
            guard chords.contains(where: { $0.key == chars && $0.modifiers.intersection(KeyChord.relevantModifiers) == mods }) else { continue }
            let controller = window?.windowController as? BrowserWindowController
            let ctx = controller?.context.commandContext() ?? CommandDispatcher.shared.currentContext()
            if CommandDispatcher.shared.isEnabled(command, in: ctx), let ctx {
                command.run(ctx)
                return true
            }
        }
        return false
    }
}
