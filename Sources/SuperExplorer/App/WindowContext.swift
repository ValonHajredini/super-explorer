import AppKit
import SuperExplorerCore

/// Everything a contribution of one window needs: its model, the registry, and the window itself.
final class WindowContext {
    let model: BrowserModel
    let registry: AppRegistry
    let services: AppServices
    weak var controller: BrowserWindowController?

    init(model: BrowserModel, registry: AppRegistry, services: AppServices) {
        self.model = model
        self.registry = registry
        self.services = services
    }

    var window: NSWindow? { controller?.window }

    /// The context commands run against (the active pane unless `paneID` says another).
    func commandContext(paneID: PaneID? = nil) -> CommandContext {
        let id = paneID ?? model.activePane.id
        return CommandContext(window: self, paneID: id)
    }

    func paneContext(_ id: PaneID) -> PaneContext { PaneContext(window: self, paneID: id) }
}

/// The pane a view or contribution works for.
struct PaneContext {
    let window: WindowContext
    let paneID: PaneID
    var model: BrowserModel { window.model }
    var pane: PaneState { model.pane(paneID) ?? model.activePane }
    /// Is this the pane the user is in (SP1)? A pane's view takes the keyboard on its own only then: in a split tab the view of
    /// another pane that appears (a new pane, the grid rebuilt around it) must not take it away from the active one.
    var isActivePane: Bool { model.activeTab.activePaneID == paneID }
}

extension PaneContext {
    /// The pane's view has appeared: `view` in it gets the keyboard, so arrows and Return work without a click. Only in the active pane
    /// (`isActivePane`), and never from somebody who is typing (`isTyping`): a view appears by itself, too — the last letter of a search was
    /// deleted, an agent renamed the folder while the user typed an address, or the terminal beside it closed while they typed a file's
    /// name (X28). Who did ask for it — went to a folder, chose another view — is done typing: `BrowserModel.journeys`.
    func giveKeyboard(to view: NSView) {
        guard isActivePane, !window.isTyping else { return }
        view.window?.makeFirstResponder(view)
    }
}

/// What a command (and a context-menu item) runs against: window, pane, folder and selection.
struct CommandContext {
    let window: WindowContext
    let paneID: PaneID

    var model: BrowserModel { window.model }
    var registry: AppRegistry { window.registry }
    var services: AppServices { window.services }
    var pane: PaneState { model.pane(paneID) ?? model.activePane }
    var path: URL { pane.path }
    /// The selected entries the pane shows, in display order.
    var selection: [FileEntry] { model.selectedEntries(paneID) }
}
