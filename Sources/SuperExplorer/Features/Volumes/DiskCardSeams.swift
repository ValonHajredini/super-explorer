import SwiftUI
import SuperExplorerCore

/// What other stories add to the sidebar's disk card — set once from your own `Feature.register(in:)`, nothing else to edit. Both closures
/// run inside the card's SwiftUI body, so whatever `@Observable` state they read keeps the card live.
///
/// - **FS1 (folder sizes)** sets both: `bar` draws the usage bar with the selected (or current) folder as a light slice of it, `footer`
///   adds "Selected folder · Documents · 3.2 GB" and "Light blue in the bar = Documents" under the caption.
final class DiskCardSeams {
    static let shared = DiskCardSeams()
    private init() {}

    /// The usage bar for `volume` in place of the stock gauge; `nil` = the gauge.
    var bar: ((WindowContext, VolumeInfo) -> AnyView?)?
    /// Rows under the caption; `nil` = nothing.
    var footer: ((WindowContext, VolumeInfo) -> AnyView?)?
}
