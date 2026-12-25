import AppKit
import SuperExplorerCore

/// Runs the file operations for the UI. The work (`FileOperations`, Core) happens OFF the main thread; what comes back is
/// recorded in the `FileJournal`, the pane follows it (the new items are selected — Finder does), and failures are shown as
/// sheets in plain words. The commands, the context menu and the responder-chain actions all call these.
@MainActor
enum FileOpsRunner {
    private static var services: AppServices { .shared }

    // MARK: paste

    /// ⌘V (copy, or move for our own cut) and ⌥⌘V (`forceMove`): the file URLs on the pasteboard go into the pane's folder.
    static func paste(_ ctx: CommandContext, forceMove: Bool = false) {
        let clipboard = ClipboardState.shared
        let read = clipboard.readForPaste(forceMove: forceMove)
        guard !read.urls.isEmpty else { return }
        let folder = ctx.path
        let (urls, mode) = (read.urls, read.mode)
        // every paste is a transfer (progress, Cancel, turns between transfers that share folders): `begin` is synchronous so
        // transfers keep the order of the user's actions
        let center = TransferCenter.shared
        let transfer = center.begin(kind: mode == .move ? .move : .copy, sources: urls, destination: folder, window: ctx.window.window)
        Task {
            let result = await center.run(
                transfer, sources: urls, mode: mode,
                work: { ops, tracker in ops.paste(urls, into: folder, mode: mode, transfer: tracker) },
                finished: { result in
                    // before the next transfer in these folders starts: the journal keeps their order
                    services.journal.record(.copy, items: result.copied)
                    services.journal.record(.move, items: result.moved)
                    if mode == .move { afterMove(result, sources: urls, clipboard: clipboard, readAtChangeCount: read.changeCount) }
                })
            FileOpAlerts.shared.showFailures(result.failures, action: mode == .move ? .move : .paste, on: ctx.window.window)
            await follow(result.landed, in: ctx, folder: folder)
        }
    }

    /// A move is over: the cut mark goes (and the stale URLs on the pasteboard, if nobody wrote there since). A move the user cancelled
    /// keeps what was not moved cut, so ⌘V picks it up again where it stopped.
    private static func afterMove(_ result: PasteResult, sources: [URL], clipboard: ClipboardState, readAtChangeCount: Int) {
        guard !result.moved.isEmpty || !result.copied.isEmpty || !result.skipped.isEmpty || result.cancelled else { return }
        guard result.cancelled else {
            clipboard.pasted(.move, readAtChangeCount: readAtChangeCount)
            return
        }
        let remaining = TransferPlan.unfinishedSources(sources, after: result)
        // somebody else wrote to the pasteboard meanwhile: their copy is not ours to take over
        guard clipboard.pasteboard.changeCount == readAtChangeCount else { return }
        if remaining.isEmpty {
            clipboard.pasted(.move, readAtChangeCount: readAtChangeCount)
        } else if remaining.count < sources.count {
            clipboard.cut(remaining)
        }
    }

    // MARK: duplicate

    static func duplicate(_ ctx: CommandContext) {
        let urls = ctx.selection.map(\.url)
        guard !urls.isEmpty else { return }
        let folder = ctx.path
        let center = TransferCenter.shared
        let transfer = center.begin(kind: .duplicate, sources: urls, destination: folder, window: ctx.window.window)
        Task {
            let result = await center.run(
                transfer, sources: urls, mode: .copy,
                work: { ops, tracker in ops.duplicate(urls, transfer: tracker) },
                finished: { result in services.journal.record(.duplicate, items: result.items) })
            FileOpAlerts.shared.showFailures(result.failures, action: .duplicate, on: ctx.window.window)
            await follow(result.landed, in: ctx, folder: folder)
        }
    }

    // MARK: new folder / file (they start in rename mode)

    static func newFolder(_ ctx: CommandContext) {
        create(ctx, make: { ops, folder in ops.newFolder(in: folder) }, op: .newFolder)
    }

    static func newFile(_ kind: FileNaming.NewFileKind, _ ctx: CommandContext) {
        create(ctx, make: { ops, folder in ops.newFile(kind, in: folder) }, op: .newFile)
    }

    private static func create(
        _ ctx: CommandContext, make: @escaping @Sendable (FileOperations, URL) -> Result<URL, FileOpFailure>, op: JournalOp
    ) {
        let folder = ctx.path
        let ops = services.fileOperations
        Task {
            let result = await Task.detached { make(ops, folder) }.value
            switch result {
            case .success(let url):
                services.journal.record(op, items: [JournalItem(from: nil, to: url)])
                await follow([url], in: ctx, folder: folder)
                ctx.window.beginRename(url, in: ctx.paneID)
            case .failure(let failure):
                FileOpAlerts.shared.showFailures([failure], action: .create, on: ctx.window.window)
            }
        }
    }

    // MARK: rename

    /// Return / File ▸ Rename / a slow click: edit the name of the selected item in place. With several items selected, "Rename N
    /// Items" (I2) instead, as in Finder.
    static func beginRename(_ ctx: CommandContext) {
        if ctx.selection.count > 1 {
            BatchRenamePresenter.present(ctx)
            return
        }
        guard let entry = ctx.selection.first else { return }
        ctx.window.beginRename(entry.url, in: ctx.paneID)
    }

    /// The field ended with `outcome`: apply Finder's rules, then rename. `text` is what to show in the field if the user has to try again.
    static func finishRename(_ outcome: InlineRename.Outcome, url: URL, isFolder: Bool, ctx: CommandContext) {
        guard case .commit(let typed) = outcome else { return }
        let old = url.lastPathComponent
        let name = typed
        if name == old { return }
        if let problem = FileNaming.problem(with: name) {
            if problem == .empty { return }  // nothing typed: Finder puts the old name back
            FileOpAlerts.shared.show(title: problem.message(for: name), on: ctx.window.window) { _ in
                retryRename(url, typed: name, ctx: ctx)
            }
            return
        }
        // a dot in front hides the item: ask before it vanishes from the list (Cancel gives the field back)
        if let hiding = FileNaming.hidingName(from: old, to: name, showsHidden: ctx.pane.showHidden) {
            FileOpAlerts.shared.show(
                title: hiding.question, detail: hiding.detail, buttons: [hiding.useTitle, hiding.cancelTitle], on: ctx.window.window
            ) { button in
                if button == 0 {
                    askAboutExtensionThenRename(url, to: name, isFolder: isFolder, ctx: ctx)
                } else {
                    retryRename(url, typed: name, ctx: ctx)
                }
            }
            return
        }
        askAboutExtensionThenRename(url, to: name, isFolder: isFolder, ctx: ctx)
    }

    /// Finder's question before a rename changes or drops the extension, then the rename. As in Finder, "Keep .pdf" is the
    /// default button (Return never changes what a file opens with by accident) and "Use .txt" the other one.
    private static func askAboutExtensionThenRename(_ url: URL, to name: String, isFolder: Bool, ctx: CommandContext) {
        let old = url.lastPathComponent
        if let change = FileNaming.extensionChange(from: old, to: name, isFolder: isFolder) {
            FileOpAlerts.shared.show(
                title: change.question, detail: change.detail, buttons: [change.keepTitle, change.useTitle], escapeIsLast: false,
                style: .informational, on: ctx.window.window
            ) { button in
                if button == 0 {
                    let kept = FileNaming.keepingExtension(of: old, in: name)
                    if kept != old { performRename(url, to: kept, ctx: ctx) }
                } else {
                    performRename(url, to: name, ctx: ctx)
                }
            }
            return
        }
        performRename(url, to: name, ctx: ctx)
    }

    private static func performRename(_ url: URL, to name: String, ctx: CommandContext) {
        let ops = services.fileOperations
        let folder = url.parentFolder
        Task {
            let result = await Task.detached { ops.rename(url, to: name) }.value
            switch result {
            case .success(let renamed):
                services.journal.record(.rename, items: [JournalItem(from: url, to: renamed)])
                await follow([renamed], in: ctx, folder: folder)
            case .failure(let failure):
                FileOpAlerts.shared.showFailures([failure], action: .rename, on: ctx.window.window)
                // the name did not work: the field comes back with what was typed, like Finder
                if case .nameTaken = failure.reason { retryRename(url, typed: name, ctx: ctx) }
            }
        }
    }

    /// Open the field again on the same entry with the text the user had typed.
    private static func retryRename(_ url: URL, typed: String, ctx: CommandContext) {
        InlineRenameDraft.keep(typed, for: url)
        ctx.window.beginRename(url, in: ctx.paneID)
    }

    // MARK: trash

    static func trash(_ ctx: CommandContext) {
        trash(ctx.selection.map(\.url), on: ctx.window.window)
    }

    /// Move `urls` to the Trash the app's way (journal, ⌘Z puts them back, the Trash sound, failures as a sheet on `window`). The picture
    /// viewer (X18) trashes the item on show through this; `completion` gets the items that went.
    static func trash(_ urls: [URL], on window: NSWindow?, completion: (@MainActor ([JournalItem]) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        let ops = services.fileOperations
        Task {
            let result = await Task.detached { ops.trash(urls) }.value
            services.journal.record(.trash, items: result.items)
            if !result.items.isEmpty { TrashSound.shared.play() }
            FileOpAlerts.shared.showFailures(result.failures, action: .trash, on: window)
            completion?(result.items)
        }
    }

    // MARK: following an operation in the pane

    /// Wait until the folder's listing shows `urls`, then select them in the pane (if it still shows that folder).
    private static func follow(_ urls: [URL], in ctx: CommandContext, folder: URL) async {
        guard !urls.isEmpty else { return }
        await ListingWaiter.wait(for: urls, in: folder)
        guard let pane = ctx.model.pane(ctx.paneID), pane.path == folder.fileNormalized else { return }
        let landedHere = urls.filter { $0.parentFolder == folder.fileNormalized }
        if !landedHere.isEmpty { ctx.model.setSelection(ctx.paneID, landedHere) }
    }
}

/// The text a rename field starts with when it is opened again after a refused name: what was typed. Consumed once, and forgotten when the
/// field did not open (the item went meanwhile): the next rename of that name, much later, starts from the name.
@MainActor
enum InlineRenameDraft {
    private static var kept: (url: URL, text: String, until: TimeInterval)?

    static func keep(_ text: String, for url: URL) { kept = (url.fileNormalized, text, ProcessInfo.processInfo.systemUptime + 3) }

    static func isKept(for url: URL) -> Bool {
        guard let kept else { return false }
        return kept.url == url.fileNormalized && kept.until > ProcessInfo.processInfo.systemUptime
    }

    static func take(for url: URL) -> String? {
        guard isKept(for: url) else { return nil }
        defer { kept = nil }
        return kept?.text
    }
}

/// Waits (bounded) until a folder's listing contains given items: the operation has finished on disk, the listing has to catch up
/// before the pane can select or edit them. Asks for a fresh listing, and hears of every finished one.
@MainActor
enum ListingWaiter {
    static func wait(for urls: [URL], in folder: URL, timeout: Duration = .seconds(3)) async {
        let listing = AppServices.shared.directories.listing(for: folder)
        let wanted = Set(urls.map(\.fileNormalized))
        func satisfied() -> Bool { wanted.isSubset(of: Set(listing.entries.map(\.url))) }
        if listing.hasLoaded, satisfied() { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let box = WaitBox(continuation)
            box.subscription = listing.subscribe { if satisfied() { box.finish() } }
            listing.refresh()
            Task {
                try? await Task.sleep(for: timeout)
                box.finish()
            }
        }
    }

    @MainActor
    private final class WaitBox {
        private var continuation: CheckedContinuation<Void, Never>?
        var subscription: DirectoryListing.Subscription?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func finish() {
            guard let continuation else { return }
            self.continuation = nil
            subscription?.cancel()
            subscription = nil
            continuation.resume()
        }
    }
}
