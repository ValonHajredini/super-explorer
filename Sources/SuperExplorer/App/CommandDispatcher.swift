import AppKit

/// Runs commands for menu items, toolbar buttons and the key router. Menus and toolbars carry only a command id; the
/// command's `when` decides whether the item is enabled, `checked` whether it shows a checkmark.
final class CommandDispatcher: NSObject, NSMenuItemValidation {
    static let shared = CommandDispatcher()

    // MARK: context

    /// The context of the window menus and shortcuts mean (the key window, else the last focused).
    func currentContext() -> CommandContext? {
        // a window that is not a browser window (the picture viewer, X17) is key: the menus mean IT, never the browser behind it
        if KeyWindowCommands.current != nil { return nil }
        return AppServices.shared.windows.focused?.context.commandContext()
    }

    func isEnabled(_ command: Command, in context: CommandContext?) -> Bool {
        guard let context else { return command.runWithoutWindow != nil }
        // a sheet is modal for its WINDOW: nothing the user can reach for that window (a menu line, a shortcut) runs behind it (⌘↑
        // typed into Go to Folder's field must not leave the folder). Not blocked: a command with neither — the test driver's, it
        // presses an alert's buttons — and an app-wide one that needs no window (File ▸ New Window works behind a sheet, as in
        // every document app).
        let userReachable = command.menu != nil || command.keys != nil || !command.extraKeys.isEmpty
        if userReachable, command.runWithoutWindow == nil, context.window.window?.attachedSheet != nil { return false }
        return command.when?(context) ?? true
    }

    /// Run a command if it exists and is enabled. Returns whether it ran.
    @discardableResult
    func run(commandID: String, in context: CommandContext? = nil) -> Bool {
        guard let command = AppRegistry.shared.command(commandID) else { return false }
        if context == nil, let window = KeyWindowCommands.current, window.answers(commandID) {
            guard window.isEnabled(commandID) else { return false }
            window.run(commandID)
            return true
        }
        guard let ctx = context ?? currentContext() else {
            // no window open: only a command that says it can run without one
            guard let runWithoutWindow = command.runWithoutWindow else { return false }
            runWithoutWindow()
            return true
        }
        guard isEnabled(command, in: ctx) else { return false }
        command.run(ctx)
        return true
    }

    // MARK: actions (menu items and toolbar buttons)

    @objc func performMenuCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        run(commandID: id)
    }

    @objc func performToolbarCommand(_ sender: NSToolbarItem) {
        // the toolbar belongs to one window: run against THAT window, whichever is focused
        let controller = AppServices.shared.windows.controllers.first { $0.window?.toolbar === sender.toolbar }
        run(commandID: sender.itemIdentifier.rawValue, in: controller?.context.commandContext())
    }

    // MARK: validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let id = item.representedObject as? String, let command = AppRegistry.shared.command(id) else { return true }
        if let window = KeyWindowCommands.current, window.answers(id) {
            if let title = window.menuTitle(for: id) { item.title = title }
            if let checked = window.isChecked(id) { item.state = checked ? .on : .off }
            return window.isEnabled(id)
        }
        let ctx = currentContext()
        if let ctx, let checked = command.checked { item.state = checked(ctx) ? .on : .off }
        if let menuTitle = command.menuTitle { item.title = ctx.map(menuTitle) ?? command.title }
        if let menuHidden = command.menuHidden { item.isHidden = ctx.map(menuHidden) ?? false }
        return isEnabled(command, in: ctx)
    }
}
