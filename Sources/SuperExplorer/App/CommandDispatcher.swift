import AppKit

/// Runs commands for menu items, toolbar buttons and the key router. Menus and toolbars carry only a command id; the
/// command's `when` decides whether the item is enabled, `checked` whether it shows a checkmark.
final class CommandDispatcher: NSObject, NSMenuItemValidation {
    static let shared = CommandDispatcher()

    // MARK: context

    /// The context of the window menus and shortcuts mean (the key window, else the last focused).
    func currentContext() -> CommandContext? {
        AppServices.shared.windows.focused?.context.commandContext()
    }

    func isEnabled(_ command: Command, in context: CommandContext?) -> Bool {
        guard let context else { return command.runWithoutWindow != nil }
        return command.when?(context) ?? true
    }

    /// Run a command if it exists and is enabled. Returns whether it ran.
    @discardableResult
    func run(commandID: String, in context: CommandContext? = nil) -> Bool {
        guard let command = AppRegistry.shared.command(commandID) else { return false }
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
        let ctx = currentContext()
        if let ctx, let checked = command.checked { item.state = checked(ctx) ? .on : .off }
        if let menuTitle = command.menuTitle { item.title = ctx.map(menuTitle) ?? command.title }
        if let menuHidden = command.menuHidden { item.isHidden = ctx.map(menuHidden) ?? false }
        return isEnabled(command, in: ctx)
    }
}
