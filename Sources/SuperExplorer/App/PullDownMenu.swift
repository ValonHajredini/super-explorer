import AppKit

extension NSMenu {
    /// For the menu of a toolbar pull-down (an `NSMenuToolbarItem` with no action: a press anywhere opens the menu). Call it after
    /// every change that can put ANOTHER item at the top of the menu.
    ///
    /// Measured on macOS 27.2 (a probe app, SDK stamp 26.0 and 27, unified and expanded toolbars): the toolbar's control is a pull-down
    /// `NSPopUpButton` that shares our menu, and a pull-down takes the menu's first item for its title — so the moment the item at
    /// index 0 is another object (the menu was emptied and refilled, an item was inserted before it, the old first one was removed)
    /// AppKit sets `isHidden` on the new first item, at once, and the open menu starts with the second line. The View and layout
    /// menu lost "as Icons" that way, the viewer's Open With menu its default app. The toolbar item shows every line of the menu it is
    /// GIVEN (`item.menu = …` with the items already in it), and an item that is changed in place stays; showing the first item again
    /// right after the change holds, too. A menu that can keep its items updates them in place (`ViewLayoutMenu.fill`); this is for
    /// the ones that cannot, and the net under the ones that can. None of these menus hides a line of its own.
    func showFirstItemOfPullDown() {
        if let first = items.first, first.isHidden { first.isHidden = false }
    }
}
