import Observation
import SwiftUI

/// Which sidebar sections the user collapsed (Finder's "Hide" / "Show" on a header). One state for the whole app, kept in
/// settings namespace `sidebar` = `{ collapsed: [section id] }`, so every window and the next launch agree.
@Observable
final class SidebarState {
    static let shared = SidebarState()

    struct File: Codable, Equatable { var collapsed: [String] = [] }

    private(set) var collapsed: Set<String>
    /// How often the sidebars of all tabs were made anew (the test state: at rest this stands still — every one costs a list of rows).
    @ObservationIgnored var rebuilds = 0

    private init() {
        collapsed = Set(AppServices.shared.settings.get("sidebar", as: File.self)?.collapsed ?? [])
    }

    func isExpanded(_ sectionID: String) -> Bool { !collapsed.contains(sectionID) }

    func setExpanded(_ expanded: Bool, _ sectionID: String) {
        guard expanded != isExpanded(sectionID) else { return }
        if expanded { collapsed.remove(sectionID) } else { collapsed.insert(sectionID) }
        try? AppServices.shared.settings.set("sidebar", File(collapsed: collapsed.sorted()))
    }

    func binding(for sectionID: String) -> Binding<Bool> {
        Binding(get: { self.isExpanded(sectionID) }, set: { self.setExpanded($0, sectionID) })
    }
}

/// **The seam Drag and Drop (D1) plugs into for the sidebar.** Every sidebar row that has a `url` — Favorites, Locations,
/// whatever a later section adds — is a drop target for files and folders once `handler` is set: the row's folder is
/// `SidebarDrop.folder` (the item's `url`, nothing else to look up) and the row highlights while a drag hovers over it.
/// Without a handler rows take no drops. A drop BETWEEN the rows of a section is the section's own `dropURLs`
/// (Favorites pins the folders), never this.
@MainActor
final class SidebarDropSeam {
    static let shared = SidebarDropSeam()

    struct SidebarDrop {
        let urls: [URL]
        /// The folder the row stands for.
        let folder: URL
        let window: WindowContext
    }

    /// Return true when the drop was accepted (the row's highlight and the drag image then settle like a drop).
    var handler: (@MainActor (SidebarDrop) -> Bool)?

    /// Optional, and preferred over `handler` when set: the row's `DropDelegate`, for a drop site that wants to REFUSE a drag (no
    /// highlight where the items already are), say move or copy (the cursor's badge) and spring open on a hover (D1). Given the row's
    /// folder and the window.
    var delegate: (@MainActor (_ folder: URL, _ window: WindowContext) -> any DropDelegate)?
}
