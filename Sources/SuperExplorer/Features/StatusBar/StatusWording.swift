import SuperExplorerCore
import SwiftUI

extension EnvironmentValues {
    /// Which wording the status bar wants from its items right now (`StatusFit`, decided from measured widths). An item with a
    /// long and a short form reads it: `\.statusWording.left` for the left region, `.right` for the right one — `.hidden` means
    /// "leave your text out". An item with one wording ignores it (the icon-size slider does).
    @Entry var statusWording: StatusFit.Wording = .full
}
