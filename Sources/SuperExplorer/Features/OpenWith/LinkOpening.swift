import AppKit
import SuperExplorerCore

/// What "Open" (⌘O, ⌘↓, double-click, the menu line) does with a selection once aliases and symbolic links are in it: a link opens
/// what it points at — a folder link goes into the folder, a file link opens the file — and a link whose original is gone says so in plain
/// words. The decision is `OpenPlan` (Core, tested); this resolves the links off the main thread and carries the steps out.
enum LinkOpening {
    static func open(_ entries: [FileEntry], in ctx: CommandContext) {
        guard entries.contains(where: \.isLink) else {
            // no link, nothing to wait for: the steps are known now (and a double-click stays as quick as it always was)
            apply(OpenPlan.steps(for: entries, resolve: { _ in .notALink }), in: ctx)
            return
        }
        Task {
            var resolved: [URL: FileLinks.Resolution] = [:]
            for entry in entries where entry.isLink { resolved[entry.url] = await FileLinks.resolveAsync(entry.url) }
            apply(OpenPlan.steps(for: entries, resolve: { resolved[$0.url] ?? .notALink }), in: ctx)
        }
    }

    /// Show Original (⌘R): go to the folder the original is in and select it.
    static func showOriginal(of entry: FileEntry, in ctx: CommandContext) {
        Task {
            switch await FileLinks.resolveAsync(entry.url) {
            case .target(let url, _): ctx.model.navigate(ctx.paneID, to: url.parentFolder, select: [url])
            case .broken: brokenAlert(name: entry.name, in: ctx)
            case .notALink: break
            }
        }
    }

    private static func apply(_ steps: [OpenStep], in ctx: CommandContext) {
        // X17: pictures go to the picture viewer, all together (the setting is on by default); the rest opens as before
        let viewed = ImageViewerCoordinator.shared.take(steps, in: ctx)
        for step in steps {
            switch step {
            case .open(let url) where viewed.contains(url): break
            case .enter(let url): ctx.model.navigate(ctx.paneID, to: url)
            case .open(let url) where DiskImage.isDiskImage(url): DiskImageInstaller.shared.open(url, in: ctx)  // X15
            case .open(let url): ctx.services.opener.open(url)
            case .broken(let name, _): brokenAlert(name: name, in: ctx)
            }
        }
    }

    /// Finder's wording: "The alias “x” can’t be opened because the original item can’t be found."
    private static func brokenAlert(name: String, in ctx: CommandContext) {
        FileOpAlerts.shared.show(
            title: String(localized: "The alias “\(name)” can’t be opened because the original item can’t be found."),
            detail: String(localized: "It may have been moved, renamed or deleted, or its disk is not connected."),
            on: ctx.window.window)
    }
}
