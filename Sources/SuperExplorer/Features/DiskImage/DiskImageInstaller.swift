import AppKit
import SuperExplorerCore

/// Opening a `.dmg` (X15): the image is attached out of sight; with exactly one app in it, the app is copied to Applications, the
/// image ejected and the new app selected. Replacing an installed app is asked about first, and the old one goes to the Trash.
/// Whatever cannot be installed that way (a licence to agree to, a password, several apps, plain files) opens as it always did.
/// **Only an app macOS can vouch for is copied without a person deciding (H2, `AppTrust`)**; any other is left on the image.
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
                let showImage = await install(app, from: image, in: ctx)
                await detach(volumes, mounts)
                if showImage { passOn(image) }
            case .runInstaller(let package):
                passedOn.append(package.lastPathComponent)
                services.opener.open(package)  // Installer reads from the image, which stays attached
            case .browse:
                await detach(volumes, mounts)
                passOn(image)
            }
        }
    }

    /// The image as macOS shows it: a window in Finder, where the person decides what to do with what is on it.
    private func passOn(_ image: URL) {
        passedOn.append(image.lastPathComponent)
        services.opener.open(image)
    }

    private func detach(_ volumes: [URL], _ mounts: URL) async {
        await Task.detached {
            DiskImage.detach(volumes)
            // only ever the empty folder of this run: a volume still attached keeps it
            rmdir(mounts.path)
        }.value
    }

    /// An intact signature and Gatekeeper's yes, both read off the main thread.
    private func isTrusted(_ app: URL) async -> Bool {
        // e2e only: the bundle identifiers that stand in for Gatekeeper's yes (a fixture can not be notarized). The seal
        // is still checked for real.
        let standIn =
            services.environment.isE2E ? ProcessInfo.processInfo.environment["SE_GATEKEEPER_ACCEPTS"]?.split(separator: ",").map(String.init) : nil
        return await Task.detached {
            guard AppTrust.sealIsIntact(app) else { return false }
            guard let standIn else { return AppTrust.gatekeeperAccepts(app) }
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            return standIn.contains(info?["CFBundleIdentifier"] as? String ?? "")
        }.value
    }

    /// `true` = the person asked to see the disk image instead.
    private func install(_ app: URL, from image: URL, in ctx: CommandContext) async -> Bool {
        guard await isTrusted(app) else { return await explainUntrusted(app, in: ctx) }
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
                return false
            }
            guard await confirmReplace(title, old: destination, new: app, in: ctx) else { return false }
            let result = await Task.detached { ops.trash([destination]) }.value
            guard let item = result.items.first else {
                FileOpAlerts.shared.showFailures(result.failures, action: .trash, on: ctx.window.window)
                return false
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
            return false
        }
        DiskImage.keepQuarantine(from: image, on: landed)
        installed.append(landed.path)
        services.directories.refresh(folder)
        ctx.model.navigate(ctx.paneID, to: folder, select: [landed], byUser: false)  // it took a while: whoever types an address by now goes on
        return false
    }

    /// Nothing is copied: say why, and offer the image itself, where Gatekeeper still checks whatever the person drags out.
    private func explainUntrusted(_ app: URL, in ctx: CommandContext) async -> Bool {
        let title = app.deletingPathExtension().lastPathComponent
        return await ask(
            String(localized: "“\(title)” wasn’t installed."),
            String(
                localized:
                    "macOS can’t verify it: it isn’t signed and notarized by a developer Apple knows, or it was changed after signing. Nothing in Applications was changed."
            ),
            buttons: [String(localized: "Show Disk Image"), String(localized: "Cancel")], in: ctx) == 0
    }

    private func isRunning(_ app: URL) -> Bool {
        let path = app.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().path == path }
    }

    private func identity(_ app: URL) async -> AppIdentity {
        let e2e = services.environment.isE2E
        return await Task.detached {
            var identity = AppTrust.identity(of: app)
            // e2e only: a fixture can not be signed by a team, so its Info.plist names the one it stands for
            if e2e, let team = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["SEFixtureTeam"] as? String {
                (identity.teamID, identity.developer) = (team, team)
            }
            return identity
        }.value
    }

    /// The same app is replaced on a plain "Replace?". Another one under the same name is said to be another one; there
    /// Return does nothing (AppKit gives a first button titled Cancel Esc only), so replacing it takes a click.
    private func confirmReplace(_ title: String, old: URL, new: URL, in ctx: CommandContext) async -> Bool {
        let installed = await identity(old), incoming = await identity(new)
        guard installed.isSameApp(as: incoming) else {
            let sides = [(old, installed, String(localized: "Installed")), (new, incoming, String(localized: "On the disk image"))]
                .map { url, who, label in
                    let developer =
                        who.isApple ? "Apple" : who.developer ?? String(localized: "unknown developer")
                    let facts = [developer, who.bundleID, version(url)].compactMap { $0 }.joined(separator: " · ")
                    return "\(label): \(facts)"
                }
            let detail = (sides + [String(localized: "If you replace it, the installed one is moved to the Trash.")]).joined(separator: "\n")
            return await ask(
                String(localized: "A different app named “\(title)” is in Applications."), detail,
                buttons: [String(localized: "Cancel"), String(localized: "Replace Anyway")], escapeIsLast: false, in: ctx) == 1
        }
        let versions = [(old, String(localized: "Installed")), (new, String(localized: "On the disk image"))]
            .compactMap { url, label in version(url).map { "\(label): \($0)" } }
        let detail = (versions + [String(localized: "The installed one is moved to the Trash.")]).joined(separator: "\n")
        return await ask(
            String(localized: "Replace “\(title)” in Applications?"), detail,
            buttons: [String(localized: "Replace"), String(localized: "Cancel")], in: ctx) == 0
    }

    /// The pressed button's index; -1 (= nobody said yes) when the window was closed while the image was being read — the
    /// alert has nowhere to show, and `FileOpAlerts` would answer it with its first button, "Replace".
    private func ask(_ title: String, _ detail: String, buttons: [String], escapeIsLast: Bool = true, in ctx: CommandContext) async -> Int {
        guard ctx.window.window != nil else { return -1 }
        return await withCheckedContinuation { done in
            FileOpAlerts.shared.show(
                title: title, detail: detail, buttons: buttons, escapeIsLast: escapeIsLast, on: ctx.window.window
            ) { done.resume(returning: $0) }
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
