import AppKit

/// Edit ▸ Cut / Copy / Paste for the file panes, routed to COMMANDS.
///
/// Those menu lines are responder-chain items (`cut:` `copy:` `paste:`): a text field that is being edited answers them
/// itself, natively. When no view in the chain does — the list, the icon grid or the columns have the keyboard — the
/// action arrives here, at the window controller (the end of the window's responder chain), and runs the command with
/// the matching id:
///
///     cut: → `edit.cut`      copy: → `edit.copy`      paste: → `edit.paste`
///
/// So the feature that owns the clipboard only registers those three commands — WITHOUT a `menu:` placement and without
/// `keys` (the Edit menu already has the lines, with ⌘X ⌘C ⌘V) — and they work in every view, present and future; no view
/// implements `copy:` itself. The menu line is dimmed while the command is missing or its `when` says no.
extension BrowserWindowController: NSMenuItemValidation {
    /// Responder-chain selector → command id.
    static let editCommandIDs: [Selector: String] = [
        #selector(cut(_:)): "edit.cut",
        #selector(copy(_:)): "edit.copy",
        #selector(paste(_:)): "edit.paste",
    ]

    @objc func cut(_ sender: Any?) { runEditCommand(#selector(cut(_:))) }
    @objc func copy(_ sender: Any?) { runEditCommand(#selector(copy(_:))) }
    @objc func paste(_ sender: Any?) { runEditCommand(#selector(paste(_:))) }

    private func runEditCommand(_ action: Selector) {
        guard let id = Self.editCommandIDs[action] else { return }
        CommandDispatcher.shared.run(commandID: id, in: context.commandContext())
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action, let id = Self.editCommandIDs[action] else { return true }
        guard let command = context.registry.command(id) else { return false }
        return CommandDispatcher.shared.isEnabled(command, in: context.commandContext())
    }
}
