import AppKit
import SuperExplorerCore

/// Opening pictures in the viewer (X17). One viewer window, reused: the next picture opened shows in it and brings it to the front.
/// "Open" reaches it through `LinkOpening.apply` (as X15's disk images do) — the double-click, ⌘O, ⌘↓ and the menu line all end there.
final class ImageViewerCoordinator {
    static let shared = ImageViewerCoordinator()

    private(set) var controller: ImageViewerWindowController?
    /// What the viewer was asked to open (the test state): the pictures of each request.
    private(set) var requests: [[String]] = []

    /// What the viewer shows `url` as (a picture, a video, or nothing).
    static func kind(of url: URL) -> ViewerItemKind? { ViewerKinds.kind(url: url, size: size(ifMTS: url)) }

    /// `.mts` is a camcorder's clip or a TypeScript module: the size tells them apart (the only extension that needs it).
    static func size(ifMTS url: URL) -> Int64? {
        guard url.pathExtension.lowercased() == "mts" else { return nil }
        return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    /// Pictures and videos among `steps` that the viewer takes — all of them at once, so several selected pictures are ONE sequence — and whether
    /// the viewer took them (the setting is on). Returns the urls it took; "Open" carries out the rest.
    func take(_ steps: [OpenStep], in ctx: CommandContext) -> Set<URL> {
        guard PreferencesStore.shared.preferences.opensPicturesInViewer else { return [] }
        let pictures = steps.compactMap { step -> URL? in
            if case .open(let url) = step, Self.kind(of: url) != nil { return url }
            return nil
        }
        guard !pictures.isEmpty else { return [] }
        open(pictures, in: ctx)
        return Set(pictures)
    }

    /// Show `opened` (the first on show) in the viewer: with one picture, the pictures of the folder the pane shows, in the pane's
    /// order; with several, exactly those.
    func open(_ opened: [URL], in ctx: CommandContext) {
        let model = ctx.model
        guard let pane = model.pane(ctx.paneID) else { return }
        let shown = model.paneEntries(ctx.paneID)
        let displayed = ViewerKinds.items(in: shown.entries)
        guard let sequence = ImageSequence.opening(opened, displayed: displayed) else { return }
        if AppServices.shared.environment.isE2E { requests.append(opened.map(\.path)) }  // the test state only (never grows in a real run)
        // a folder's pictures follow that folder; a selection, a search's hits, a tag's files are a set of their own
        let inFolder = opened.count == 1 && !pane.hasOverlay && !shown.hasOverride
            && sequence.items.allSatisfy { $0.parentFolder.fileNormalized == pane.path }
        let source: ImageViewerSource = inFolder ? .folder(pane) : .fixed
        let viewer = controller ?? ImageViewerWindowController()
        controller = viewer
        viewer.open(sequence, source: source, model: model, paneID: ctx.paneID)
        let host = ctx.window.window
        Task { await viewer.present(near: host) }
    }

    func closed(_ viewer: ImageViewerWindowController) {
        if controller === viewer { controller = nil }
    }
}
