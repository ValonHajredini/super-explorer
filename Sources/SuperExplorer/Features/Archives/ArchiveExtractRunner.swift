import AppKit
import SuperExplorerCore

/// Extract Here / Extract To… for the UI. Every extraction is a TR1 transfer (a card with progress and Cancel once it has run ~0.4 s,
/// turns with the other transfers in the same folders); the work is `FileOperations.extract` (Core, off the main thread), the result
/// is journaled as `.extract` — so ⌘Z moves the extracted folder to the Trash — and failures are shown as a sheet in plain words.
@MainActor
enum ArchiveExtractRunner {
    private static var services: AppServices { .shared }

    /// An archive the app can extract (by extension, like the preview): a file, never a folder or a package.
    static func isArchive(_ entry: FileEntry) -> Bool { !entry.isDirectoryOnDisk && ZipNames.isArchiveExtension(entry.ext) }

    /// The archives of a selection when it holds nothing else, else nothing (Extract is offered for archives only).
    static func archives(in selection: [FileEntry]) -> [URL] {
        guard !selection.isEmpty, selection.allSatisfy(isArchive) else { return [] }
        return selection.map(\.url)
    }

    // MARK: Extract Here

    /// Each archive into the folder it lies in, as a new folder (the archive's own top folder, or one named after the archive).
    static func extractHere(_ archives: [URL], ctx: CommandContext) {
        for archive in archives {
            extract(archive, into: archive.deletingLastPathComponent().fileNormalized, ctx: ctx)
        }
    }

    // MARK: Extract To…

    /// The system's folder chooser (a sheet on the window, starting in the archive's folder), then each archive into the folder chosen.
    static func extractTo(_ archives: [URL], ctx: CommandContext) {
        guard let first = archives.first else { return }
        ArchivePicker.chooseFolder(for: archives, startingIn: first.deletingLastPathComponent(), window: ctx.window.window) { folder in
            guard let folder else { return }
            for archive in archives { extract(archive, into: folder.fileNormalized, ctx: ctx) }
        }
    }

    // MARK: the work

    static func extract(_ archive: URL, into folder: URL, ctx: CommandContext) {
        let center = TransferCenter.shared
        // `begin` is synchronous: transfers keep the order of the user's actions
        let transfer = center.begin(kind: .extract, sources: [archive], destination: folder, window: ctx.window.window)
        ArchiveStats.shared.extractionsStarted += 1
        Task {
            let result = await center.run(
                transfer, sources: [archive], mode: .copy, measure: false,
                work: { ops, tracker in ops.extract(archive, into: folder, transfer: tracker) },
                // before the next transfer in these folders starts: the journal keeps their order
                finished: { result in services.journal.record(.extract, items: result.items) })
            ArchiveStats.shared.extractionsFinished += 1
            if result.cancelled { ArchiveStats.shared.extractionsCancelled += 1 }
            FileOpAlerts.shared.showFailures(result.failures, action: .extract, on: ctx.window.window)
            await follow(result.landed, ctx: ctx, folder: folder)
        }
    }

    /// The new folder is selected in the pane that shows the folder it landed in (Finder selects what it just made).
    private static func follow(_ urls: [URL], ctx: CommandContext, folder: URL) async {
        guard !urls.isEmpty else { return }
        await ListingWaiter.wait(for: urls, in: folder)
        guard let pane = ctx.model.pane(ctx.paneID), pane.path == folder.fileNormalized else { return }
        ctx.model.setSelection(ctx.paneID, urls.filter { $0.parentFolder == folder.fileNormalized })
    }
}

/// What the archive features did, for the test driver (`features.archives`).
@MainActor
final class ArchiveStats {
    static let shared = ArchiveStats()
    var listings = 0
    var listingsCancelled = 0
    var extractionsStarted = 0
    var extractionsFinished = 0
    var extractionsCancelled = 0
    /// The folder chooser: how often it was asked for, where it started, and what the last answer was (`nil` = cancelled).
    var pickerAsked = 0
    var pickerStart: String?
    var pickerAnswer: String?
    /// How many archive renderers are alive (the pane must let go of the ones the selection stepped past).
    var liveRenderers = 0
}

/// The folder chooser of Extract To…. Under `SE_E2E=1` a test hands the choice over in `<SE_USER_DATA>/e2e-extract-pick.json`
/// (`{"path": "…"}` or `{"cancel": true}`) — the system's panel is out of the driver's reach (Groups' picker does the same).
@MainActor
enum ArchivePicker {
    static func chooseFolder(for archives: [URL], startingIn start: URL, window: NSWindow?, completion: @escaping (URL?) -> Void) {
        let stats = ArchiveStats.shared
        stats.pickerAsked += 1
        stats.pickerStart = start.path
        func finish(_ url: URL?) {
            stats.pickerAnswer = url?.path
            completion(url)
        }
        let env = AppServices.shared.environment
        if env.isE2E {
            let file = env.userData.appendingPathComponent("e2e-extract-pick.json")
            if let data = try? Data(contentsOf: file), let job = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                try? FileManager.default.removeItem(at: file)
                finish((job["path"] as? String).map { PathUtil.url($0) })
                return
            }
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = start
        panel.prompt = String(localized: "Extract")
        panel.message =
            archives.count == 1
            ? String(localized: "Choose where to extract “\(archives[0].lastPathComponent)”.")
            : String(localized: "Choose where to extract \(archives.count) archives.")
        guard let window else {
            finish(panel.runModal() == .OK ? panel.url?.fileNormalized : nil)
            return
        }
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { finish(response == .OK ? panel.url?.fileNormalized : nil) }
        }
    }
}
