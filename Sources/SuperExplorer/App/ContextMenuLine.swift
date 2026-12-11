import AppKit

/// One line of a right-click menu, as data. A contribution yields one (its `title` / `run`), or several (`lines`): the
/// Open With ▸ submenu, the view modes of the background menu. The builder turns lines into stock `NSMenuItem`s.
struct ContextMenuLine {
    /// Stable id (the item's `identifier`): `open-with.app:/Applications/Preview.app`.
    var id: String
    var title: String = ""
    /// An SF Symbol (Tahoe's menus carry them).
    var symbol: String?
    /// A bitmap instead of a symbol (an app's icon in Open With ▸).
    var image: NSImage?
    var state: NSControl.StateValue = .off
    var isEnabled = true
    /// A submenu: the lines inside it. A line with a submenu never runs anything itself.
    var submenu: [ContextMenuLine]?
    var isSeparator = false
    var accelerator: KeyChord?
    /// A ready-made native item (Share ▸ from `NSSharingServicePicker`): everything else on the line is ignored.
    var native: NSMenuItem?
    /// Runs while the menu is open / when it closes (Services needs `NSApp.servicesMenu` pointed at its submenu while it shows).
    var menuWillOpen: (@MainActor () -> Void)?
    var menuDidClose: (@MainActor () -> Void)?
    var run: (@MainActor () -> Void)?

    static func separator(id: String = "-") -> ContextMenuLine { ContextMenuLine(id: id, isSeparator: true) }
}

extension ContextMenuContribution {
    /// A contribution whose lines the closure makes when the menu is built (none = the contribution is not in the menu): the
    /// apps of Open With ▸, the view modes, Sort By ▸. `when` still decides whether it is asked at all.
    static func lines(
        id: String, order: Int, group: Int, alternateOf: String? = nil, when: (@MainActor (CommandContext) -> Bool)? = nil,
        _ make: @escaping @MainActor (CommandContext) -> [ContextMenuLine]
    ) -> ContextMenuContribution {
        ContextMenuContribution(id: id, order: order, group: group, title: { _ in "" }, when: when, run: { _ in }, alternateOf: alternateOf, lines: make)
    }

    /// An item that does what the command `commandID` does — and exists only while that command does. How a story whose partner
    /// is not built yet (Get Info = I1, Compress = I2) leaves its place in Finder's menu: the line appears by itself, with no edit
    /// here, the moment the other story registers the command. The line is dimmed while the command's own `when` says no.
    static func forCommand(
        _ commandID: String, id: String, order: Int, group: Int, symbol: String? = nil,
        title: @escaping @MainActor (CommandContext) -> String, when: (@MainActor (CommandContext) -> Bool)? = nil
    ) -> ContextMenuContribution {
        ContextMenuContribution(
            id: id, order: order, group: group, title: title,
            when: { ctx in ctx.registry.command(commandID) != nil && (when?(ctx) ?? true) },
            run: { ctx in CommandDispatcher.shared.run(commandID: commandID, in: ctx) }, symbol: symbol,
            enabled: { ctx in ctx.registry.command(commandID).map { CommandDispatcher.shared.isEnabled($0, in: ctx) } ?? false })
    }
}
