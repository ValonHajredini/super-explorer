import AppKit
import Observation
import SuperExplorerCore

/// What one window's disk card shows: the folder it follows (the one folder selected in the active pane, else the pane's own folder)
/// and whether that folder is one the app never measures on its own (a volume's root: the card offers "Calculate"). The window's
/// `FolderSizeDemandController` keeps it up to date; the card's SwiftUI views read it.
@Observable
final class FolderSizeWindowState {
    private static let states = NSMapTable<WindowContext, FolderSizeWindowState>.weakToStrongObjects()

    static func state(for context: WindowContext) -> FolderSizeWindowState {
        if let existing = states.object(forKey: context) { return existing }
        let state = FolderSizeWindowState()
        states.setObject(state, forKey: context)
        return state
    }

    static func existing(for context: WindowContext) -> FolderSizeWindowState? { states.object(forKey: context) }

    /// The folder the card names (nil until the window has told).
    private(set) var target: FolderSizePolicy.Target?
    /// The target is a volume's root: not measured until "Calculate" is pressed.
    private(set) var targetIsManualOnly = false
    /// "Calculate" was pressed for `target` (it is then measured like any other folder, until the card follows another folder).
    private(set) var manualRequest: URL?
    /// The pane's folder is on the card's volume: a folder on another volume is no slice of its bar.
    private(set) var onCardVolume = true

    func update(target: FolderSizePolicy.Target, manualOnly: Bool, onCardVolume: Bool) {
        if self.target != target { self.target = target }
        if targetIsManualOnly != manualOnly { targetIsManualOnly = manualOnly }
        if self.onCardVolume != onCardVolume { self.onCardVolume = onCardVolume }
        if let manualRequest, manualRequest != target.url { self.manualRequest = nil }
    }

    func clearTarget() {
        if target != nil { target = nil }
        manualRequest = nil
    }

    /// The "Calculate" button.
    func calculate() {
        guard let target else { return }
        manualRequest = target.url
    }

    /// The target is measured: it is an ordinary folder, or "Calculate" was pressed for it.
    var targetIsMeasured: Bool {
        guard let target else { return false }
        return !targetIsManualOnly || manualRequest == target.url
    }
}
