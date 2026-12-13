import AppKit
import SuperExplorerCore

/// Remembers how each folder is sorted, for every pane of a window, whichever view the pane shows (the icon view sorts too).
/// A pane that arrives in a folder gets that folder's remembered sort — or the last one the user chose anywhere; when the user
/// changes the sort of a pane, that choice is remembered for the folder.
///
/// Installed as a (hidden) `overlays` contribution: it is the one per-window hook the registry offers, and it needs no edit
/// of the shell. It follows the model with an observation loop, so a pane shows the old sort for at most one main-actor turn
/// after it arrives.
final class FolderMemoryController: NSViewController {
    private let context: WindowContext
    private var seen: [PaneID: (path: URL, sort: SortSpec)] = [:]
    private var loop: ObservationLoop?

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let host = NSView()
        host.isHidden = true  // never in the way of a click
        view = host
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    private func sync() {
        let store = ListSettingsStore.shared
        var live = Set<PaneID>()
        for tab in context.model.state.tabs {
            for pane in tab.panes where pane.listsFolder {  // a terminal is in a folder, it does not show it
                live.insert(pane.id)
                if let before = seen[pane.id], before.path == pane.path {
                    if before.sort != pane.sort {  // the user changed it here
                        seen[pane.id] = (pane.path, pane.sort)
                        store.remember(sort: pane.sort, for: pane.path)
                    }
                } else {  // arrived in a folder (a new pane, or navigation)
                    let wanted = store.settings.sort(for: pane.path.path)
                    seen[pane.id] = (pane.path, wanted)
                    if wanted != pane.sort { context.model.setSort(pane.id, wanted) }
                }
            }
        }
        for id in seen.keys where !live.contains(id) { seen[id] = nil }
    }
}
