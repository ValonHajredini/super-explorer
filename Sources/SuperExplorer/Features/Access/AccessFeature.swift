import AppKit
import SuperExplorerCore

/// A folder you may not read says so in plain words (R1; Hap's Q2.4): the pane shows a native empty state instead of its view —
/// "Super Explorer can’t open “Documents” because macOS hasn’t given it access." with an **Open Privacy Settings** button,
/// "You don’t have permission to see the contents of “X”.", "“X” no longer exists." The words are Core's `describeFolderError`;
/// `FolderErrorViewController` (a `paneOverrides` contribution) draws them in every view alike.
///
/// Test seam: `SE_FAKE_EPERM=<folder>[:<folder>…]` (only with `SE_E2E=1`) makes listing that folder, or anything in it, fail with the
/// `EPERM` macOS gives an app the user has not allowed into Documents / Desktop… — a test cannot make the real prompt say no. It
/// stops failing once `<SE_USER_DATA>/e2e-fake-eperm-lifted` exists (the user gave access), and the command
/// `access.e2e-app-activated` (e2e only) says "the app came forward", which an e2e app never does.
final class AccessFeature: Feature {
    static let openPrivacySettings = "access.open-privacy-settings"

    override class func register(in app: AppRegistry) {
        let environment = AtHomeEnvironment.current
        if !environment.fakePermissionDenied.isEmpty {
            // "the user turned the switch on in System Settings": a test writes this file, and the folders list again from then on
            let lifted = AppServices.shared.environment.userData.appendingPathComponent("e2e-fake-eperm-lifted").path
            AppServices.shared.directories.listFault = { url in
                guard environment.failsWithPermissionDenied(url), !FileManager.default.fileExists(atPath: lifted) else { return nil }
                return AtHomeEnvironment.permissionDeniedError(for: url)
            }
        }

        // Back from System Settings with the switch turned on: nothing on disk changed, so no watcher says so. When the app comes
        // forward, every pane that says "no access" lists its folder again — and puts its view back by itself if it now reads.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FolderErrorViewController.recheckAccess() }
        }
        if AppServices.shared.environment.isE2E {
            // an e2e app is never activated: the test says "the app came forward" itself
            let activated: @MainActor () -> Void = {
                NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            }
            app.commands.add(
                Command(id: "access.e2e-app-activated", order: 951, title: "E2E App Activated", runWithoutWindow: activated, run: { _ in activated() }))
        }

        app.paneOverrides.add(
            PaneOverrideContribution(
                id: "access.folder-error", order: 100, when: { _ in false },
                make: { FolderErrorViewController(context: $0) },
                matches: { context in
                    if case .failed = context.model.paneEntries(context.paneID).loadState { return true }
                    return false
                }))

        // the button of the empty state: System Settings ▸ Privacy & Security on the pane that lets Super Explorer in
        app.commands.add(
            Command(
                id: openPrivacySettings, order: 950, title: String(localized: "Open Privacy Settings"),
                when: { ctx in privacyPane(of: ctx) != nil },
                run: { ctx in privacyPane(of: ctx).map(PrivacySettings.open) }))

        app.testState.add(
            TestStateContribution(id: "access") {
                [
                    "screens": FolderErrorViewController.testScreens,
                    "privacyOpened": PrivacySettings.recorded,
                    "rechecks": FolderErrorViewController.rechecks,
                ] as [String: Any]
            })
    }

    /// The Privacy pane the pane's folder error points to, when it has one.
    private static func privacyPane(of ctx: CommandContext) -> PrivacyPane? {
        guard case .failed(let raw, _) = ctx.model.paneEntries(ctx.paneID).loadState else { return nil }
        return FolderErrorViewController.describe(path: ctx.pane.path, rawMessage: raw).privacy
    }
}
