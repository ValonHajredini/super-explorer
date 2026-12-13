import AppKit

/// The sheet the palette lives in. A sheet, so AppKit does the rest: nothing on the menu bar or the keyboard acts on the window
/// behind it (`CommandDispatcher` dims every command of a window with a sheet), and it looks like Finder's Go to Folder.
///
/// It adds the chords that are the palette's own: ⌘K and ⌘W close it (`CloseableAuxiliaryWindow`: ⌘W never reaches the tab
/// behind), ⌘. cancels as everywhere, ⌘↩ opens a folder in a new tab.
final class PalettePanel: NSPanel, CloseableAuxiliaryWindow {
    var onClose: () -> Void = {}
    var onOpenInNewTab: () -> Void = {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(KeyChord.relevantModifiers)
        if modifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k", "w", ".":
                onClose()
                return true
            case "\r", "\u{3}":
                onOpenInNewTab()
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onClose() }
    override func performClose(_ sender: Any?) { onClose() }
}
