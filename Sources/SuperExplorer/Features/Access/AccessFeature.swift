import AppKit
import SuperExplorerCore

/// A folder you may not read says so in plain words (R1; Hap's Q2.4): the pane shows a native empty state instead of its view —
/// "Super Explorer can’t open “Documents” because macOS hasn’t given it access." with an **Open Privacy Settings** button,
/// "You don’t have permission to see the contents of “X”.", "“X” no longer exists." The words are Core's `describeFolderError`;
/// `FolderErrorViewController` (a `paneOverrides` contribution) draws them in every view alike.
///
/// Test seam: `SE_FAKE_EPERM=<folder>[:<folder>…]` (only with `SE_E2E=1`) makes listing that folder, or anything in it, fail with the
/// `EPERM` macOS gives an app the user has not allowed into Documents / Desktop… — a test cannot make the real prompt say no.
final class AccessFeature: Feature {
    static let openPrivacySettings = "access.open-privacy-settings"

    override class func register(in app: AppRegistry) {
        let environment = AtHomeEnvironment.current
        if !environment.fakePermissionDenied.isEmpty {
            AppServices.shared.directories.listFault = { url in
                environment.failsWithPermissionDenied(url) ? AtHomeEnvironment.permissionDeniedError(for: url) : nil
            }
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
                ] as [String: Any]
            })
    }

    /// The Privacy pane the pane's folder error points to, when it has one.
    private static func privacyPane(of ctx: CommandContext) -> PrivacyPane? {
        guard case .failed(let raw, _) = ctx.model.paneEntries(ctx.paneID).loadState else { return nil }
        return FolderErrorViewController.describe(path: ctx.pane.path, rawMessage: raw).privacy
    }
}
