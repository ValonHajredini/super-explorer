import Foundation
import Observation
import SuperExplorerCore

/// What later stories plug into the status bar — set once from your `Feature.register(in:)` (or any time later: the bar follows),
/// nothing else to edit.
///
/// - **G1 (folder groups)** sets `groupCount`: the left text becomes "7 items, 3 groups".
/// - **FS1 (folder sizes)** sets `folderSizes`: the selection's total counts the folders it has measured ("1 selected (3.2 GB)").
///   Until then a selection of folders says "(—)" and a mixed one adds up its files only.
@Observable
final class StatusBarSeams {
    static let shared = StatusBarSeams()
    private init() {}

    /// How many groups the pane's folder shows (0 = say nothing). Called inside the status bar's SwiftUI body, so whatever
    /// `@Observable` state the closure reads keeps the text live. The short wording ("7 items") leaves the groups out.
    var groupCount: ((PaneContext) -> Int)?

    /// What FS1 has measured, and the place to ask for more (`FolderSizeSource`, Core). Read off the main thread, so keep the
    /// object `Sendable` and `measuredSize` a lookup in memory.
    var folderSizes: (any FolderSizeSource)?

    /// Does a feature put something of its own in the centre (TM5's setup chips)? Then the centre is "used" even while no path is shown
    /// there, and the two sides give way to it before it is squeezed out (`StatusFit`). Read inside the SwiftUI body, so `@Observable`
    /// state keeps it live.
    var centerContent: ((WindowContext) -> Bool)?

    /// Post this (any thread) whenever `folderSizes` has new numbers: the status bar adds the selection up again.
    nonisolated static let folderSizesDidChange = Notification.Name("SuperExplorer.StatusBar.folderSizesDidChange")
}
