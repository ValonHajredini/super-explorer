import Foundation
import SuperExplorerCore

/// What an operation brings is selected when it is over, as in Finder: the copies, the archive, the file with its new name. But the user may
/// have gone on by then — a big copy takes minutes, and a click on another file is one way to finish a name — and what they have picked since
/// stays selected. It used to jump to what had just arrived, and a ⌘⌫ meant for the picked file hit the copies (X28).
///
/// Make one when the operation begins, in the same turn as what the user did:
///
///     let arrivals = Arrivals()
///     … the work, off the main thread …
///     await arrivals.select(landed, in: folder, pane: ctx.paneID)
@MainActor
struct Arrivals {
    /// How often the user had picked something in each pane when the operation began (`BrowserModel.picks`).
    private let picks: [PaneID: Int]

    init() {
        var picks: [PaneID: Int] = [:]
        for model in Self.models {
            for pane in model.state.tabs.flatMap(\.panes) { picks[pane.id] = model.picks(in: pane.id) }
        }
        self.picks = picks
    }

    /// Wait until `folder`'s listing shows `urls`, then select them in pane `only` — or (`nil`) in every pane of every window — if it still
    /// shows the folder (not a search or a tag's files over it) and the user has picked nothing else there. `evenIfPicked`: a new folder,
    /// whose name opens for editing next.
    func select(_ urls: [URL], in folder: URL, pane only: PaneID? = nil, evenIfPicked: Bool = false) async {
        let folder = folder.fileNormalized
        let here = urls.filter { $0.parentFolder == folder }
        guard !here.isEmpty, !places(in: folder, only, evenIfPicked).isEmpty else { return }
        await ListingWaiter.wait(for: here, in: folder)
        for (model, id) in places(in: folder, only, evenIfPicked) { model.setSelection(id, here, byUser: false) }
    }

    private func places(in folder: URL, _ only: PaneID?, _ evenIfPicked: Bool) -> [(BrowserModel, PaneID)] {
        Self.models.flatMap { model in
            model.state.tabs.flatMap(\.panes)
                .filter { ($0.id == only || only == nil) && $0.listsFolder && !$0.hasOverlay && $0.path == folder }
                .filter { evenIfPicked || model.picks(in: $0.id) == picks[$0.id] ?? 0 }
                .map { (model, $0.id) }
        }
    }

    private static var models: [BrowserModel] { AppServices.shared.windows.controllers.map(\.context.model) }
}
