import SuperExplorerCore
import SwiftUI

extension EnvironmentValues {
    /// Which wording the status bar wants from its items right now (`StatusFit`, decided from measured widths). An item with a
    /// long and a short form reads it: `\.statusWording.left` for the left region, `.right` for the right one — `.hidden` means
    /// "leave your text out". An item with one wording ignores it (the icon-size slider does).
    @Entry var statusWording: StatusFit.Wording = .full

    /// This copy of the item is only there to be measured (`StatusBarLayout.measuring`): nobody sees or reaches it. An item that holds an
    /// AppKit control puts an empty space of the same size there instead (X28: every copy made a slider of its own, and AppKit keeps some
    /// memory for each control that leaves a window).
    @Entry var statusIsMeasured = false
}
