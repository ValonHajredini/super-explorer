import AppKit
import SwiftUI

/// The Settings window (App menu ▸ Settings…, ⌘,): the system's toolbar-tabbed settings window, one tab per `settingsPanes`
/// contribution. One window per app, reused.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private let tabs = NSTabViewController()
    private var hasBeenShown = false

    private init() {
        tabs.tabStyle = .toolbar
        // the window keeps its own name while the tabs change, as Finder's settings do
        tabs.canPropagateSelectedChildViewControllerTitle = false
        for pane in AppRegistry.shared.settingsPanes.items {
            let hosting = NSHostingController(rootView: pane.view())
            hosting.sizingOptions = [.preferredContentSize]  // the window takes each pane's size
            let item = NSTabViewItem(viewController: hosting)
            item.identifier = pane.id
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        let window = SettingsWindow(contentViewController: tabs)
        window.title = String(localized: "Settings")
        // as the system's settings windows: minimise and zoom stay dimmed
        window.styleMask = [.titled, .closable]
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.setAccessibilityIdentifier("settings-window")
        super.init(window: window)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The id of the pane on screen.
    var selectedPaneID: String? {
        let index = tabs.selectedTabViewItemIndex
        return tabs.tabViewItems.indices.contains(index) ? tabs.tabViewItems[index].identifier as? String : nil
    }

    /// Show the window on the pane with this id (the App menu's Check for Updates… opens Updates); an unknown id leaves the pane as it is.
    func show(paneID: String) {
        if let index = tabs.tabViewItems.firstIndex(where: { $0.identifier as? String == paneID }) { tabs.selectedTabViewItemIndex = index }
        show()
    }

    func show() {
        for pane in AppRegistry.shared.settingsPanes.items { pane.willShow?() }
        showWindow(nil)
        // centred the first time, then wherever the user left it
        if !hasBeenShown { window?.center() }
        hasBeenShown = true
        window?.makeKeyAndOrderFront(nil)
    }
}

/// The window handles ⌘W itself: the menu's Close Window belongs to a browser window and is dimmed while none is open.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(KeyChord.relevantModifiers) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "w"
        {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
