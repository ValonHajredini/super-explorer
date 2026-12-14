import AppKit
import SuperExplorerCore

/// Opening a `.dmg` (X15): the image is attached out of sight; with exactly one app in it, the app is copied to Applications, the
/// image ejected and the new app selected. Replacing an installed app is asked about first, and the old one goes to the Trash.
/// Whatever cannot be installed that way (a licence to agree to, a password, several apps, plain files) opens as it always did.
@MainActor
final class DiskImageInstaller {
    static let shared = DiskImageInstaller()

    private var busy: Set<URL> = []
    /// What was installed and what was left to the system, for the e2e (`features.diskimage`).
    private(set) var installed: [String] = []
    private(set) var passedOn: [String] = []
    var isBusy: Bool { !busy.isEmpty }

    private var services: AppServices { .shared }

    func open(_ image: URL, in ctx: CommandContext) {
        guard busy.insert(image).inserted else { return }  // a second double-click while the first is at work
        let mounts = FileManager.default.temporaryDirectory.appendingPathComponent("se-dmg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        Task {
            defer { busy.remove(image) }
            let (volumes, plan) = await Task.detached { () -> ([URL], DiskImage.Plan) in
                guard DiskImage.canAttachQuietly(image) else { return ([], .browse) }
                let volumes = DiskImage.attach(image, under: mounts)
                return (volumes, DiskImage.plan(roots: volumes))
            }.value
            switch plan {
            case .install(let app):
                await install(app, from: image, in: ctx)
                await detach(volumes, mounts)
            case .runInstaller(let package):
                passedOn.append(package.lastPathComponent)
                services.opener.open(package)  // Installer reads from the image, which stays attached
            case .browse:
                await detach(volumes, mounts)
                passedOn.append(image.lastPathComponent)
                services.opener.open(image)
            }
        }
    }

    private func detach(_ volumes: [URL], _ mounts: URL) async {
        await Task.detached {
            DiskImage.detach(volumes)
            // only ever the empty folder of this run: a volume still attached keeps it
            rmdir(mounts.path)
        }.value
    }

    private func install(_ app: URL, from image: URL, in ctx: CommandContext) async {
        let folder = services.environment.applicationsDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = app.lastPathComponent
        let destination = folder.appendingPathComponent(name, isDirectory: true)
        let title = app.deletingPathExtension().lastPathComponent
        let ops = services.fileOperations

        var replaced: JournalItem?
        if FileManager.default.fileExists(atPath: destination.path) {
            if isRunning(destination) {
                alert(
                    String(localized: "“\(title)” is open, so it can’t be replaced."),
                    String(localized: "Quit it, then open the disk image again."), in: ctx)
                return
            }
            guard await confirmReplace(title, old: destination, new: app, in: ctx) else { return }
            let result = await Task.detached { ops.trash([destination]) }.value
            guard let item = result.items.first else {
                FileOpAlerts.shared.showFailures(result.failures, action: .trash, on: ctx.window.window)
                return
            }
            replaced = item
        }

        let center = TransferCenter.shared
        let transfer = center.begin(kind: .copy, sources: [app], destination: folder, window: ctx.window.window)
        let old = replaced
        let result = await center.run(
            transfer, sources: [app], mode: .copy,
            work: { ops, tracker in ops.paste([app], into: folder, mode: .copy, transfer: tracker) },
            finished: { result in
                guard !result.copied.isEmpty else { return }
                // two steps of the history: ⌘Z takes the new app away, ⌘Z again brings the old one back
                if let old { AppServices.shared.journal.record(.trash, items: [old]) }
                AppServices.shared.journal.record(.copy, items: result.copied)
            })
        FileOpAlerts.shared.showFailures(result.failures, action: .paste, on: ctx.window.window)

        guard let landed = result.copied.first?.to else {
            // cancelled or failed: the app that was there goes back where it was
            if let old, let was = old.from, let now = old.to, (try? FileManager.default.moveItem(at: now, to: was)) == nil {
                AppServices.shared.journal.record(.trash, items: [old])
                alert(
                    String(localized: "“\(title)” is in the Trash."),
                    String(localized: "The new version couldn’t be installed. Choose Edit ▸ Undo to put the old one back."), in: ctx)
            }
            return
        }
        DiskImage.keepQuarantine(from: image, on: landed)
        installed.append(landed.path)
        services.directories.refresh(folder)
        ctx.model.navigate(ctx.paneID, to: folder, select: [landed])
    }

    private func isRunning(_ app: URL) -> Bool {
        let path = app.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().path == path }
    }

    private func confirmReplace(_ title: String, old: URL, new: URL, in ctx: CommandContext) async -> Bool {
        let versions = [(old, String(localized: "Installed")), (new, String(localized: "On the disk image"))]
            .compactMap { url, label in version(url).map { "\(label): \($0)" } }
        let detail = (versions + [String(localized: "The installed one is moved to the Trash.")]).joined(separator: "\n")
        return await withCheckedContinuation { done in
            FileOpAlerts.shared.show(
                title: String(localized: "Replace “\(title)” in Applications?"), detail: detail,
                buttons: [String(localized: "Replace"), String(localized: "Cancel")], on: ctx.window.window
            ) { done.resume(returning: $0 == 0) }
        }
    }

    private func version(_ app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let info = NSDictionary(contentsOf: plist)
        return info?["CFBundleShortVersionString"] as? String
    }

    private func alert(_ title: String, _ detail: String, in ctx: CommandContext) {
        FileOpAlerts.shared.show(title: title, detail: detail, on: ctx.window.window)
    }
}
