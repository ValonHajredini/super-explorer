import AppKit
import SuperExplorerCore

/// Every folder remembers how you looked at it. Choose icons (⌘1, the view switch) in a folder and it opens as icons next
/// time — whatever view the pane was in before — while another folder keeps its own choice. A folder nobody chose a view for
/// leaves the pane in the view it already has. Works for every registered view, so the list and the columns use it too.
///
/// No shared file is edited for it: each window gets one invisible `overlays` contribution that watches the window's panes.
final class FolderViewMemoryFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.overlays.add(
            OverlayContribution(id: "folder-views.memory", order: 1000) { ctx in FolderViewMemoryController(context: ctx) })
    }
}

/// The remembered choices, shared by every window and stored in settings namespace `folder-views`.
final class FolderViewStore {
    static let shared = FolderViewStore()
    private(set) var memory: FolderViewMemory

    private init() {
        memory = AppServices.shared.settings.get(FolderViewMemory.namespace, fallback: FolderViewMemory())
    }

    func mode(for folder: URL) -> String? { memory.mode(for: folder) }

    /// A folder that was renamed or moved keeps its view under the new path (`FollowMoves`, U1).
    func followMoves(_ moves: [PathMove]) {
        var next = memory
        next.followMoves(moves)
        guard next != memory else { return }
        memory = next
        try? AppServices.shared.settings.set(FolderViewMemory.namespace, memory)
    }

    func remember(_ mode: String, for folder: URL) {
        guard memory.mode(for: folder) != mode else { return }
        memory.remember(mode, for: folder)
        try? AppServices.shared.settings.set(FolderViewMemory.namespace, memory)
    }
}

final class FolderViewMemoryController: NSViewController {
    private let context: WindowContext
    private var loop: ObservationLoop?
    /// What each pane showed the last time we looked: the folder and the view.
    private var seen: [PaneID: (path: URL, mode: String)] = [:]

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Draws nothing and takes no click.
    override func loadView() { view = PassthroughView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.look() }
    }

    private func look() {
        let panes = context.model.state.tabs.flatMap(\.filePanes)  // a terminal has no view of a folder
        let ids = Set(panes.map(\.id))
        seen = seen.filter { ids.contains($0.key) }
        for pane in panes {
            let before = seen[pane.id]
            if before == nil || before?.path != pane.path {
                // arrived in a folder (or the pane is new): show the view that folder remembers, if there is a usable one
                if let wanted = FolderViewStore.shared.mode(for: pane.path), wanted != pane.viewMode,
                    context.registry.view(for: wanted)?.isPlaceholder == false
                {
                    seen[pane.id] = (pane.path, wanted)
                    context.model.setViewMode(pane.id, wanted, remembered: true)
                    continue
                }
            } else if before?.mode != pane.viewMode {
                // the user chose another view in this very folder
                FolderViewStore.shared.remember(pane.viewMode, for: pane.path)
            }
            seen[pane.id] = (pane.path, pane.viewMode)
        }
    }
}
