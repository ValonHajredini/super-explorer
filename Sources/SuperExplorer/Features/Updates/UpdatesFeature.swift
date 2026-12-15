import AppKit
import SuperExplorerCore
import SwiftUI

/// **Updates (X19).** The app knows when a new version is out (the GitHub releases of Super Explorer, asked 10 s after launch and then every
/// 6 hours, or by hand), shows it in a green capsule at the right end of the title bar, and installs it with one click: download, check,
/// quit, swap at quit, reopen. Settings ▸ Updates and App menu ▸ Check for Updates… are the same updater. Rules: Core `Updates*.swift`.
final class UpdatesFeature: Feature {
    static let paneID = "updates"

    override class func register(in app: AppRegistry) {
        app.titleBarItems.add(TitleBarItemContribution(id: "updates.capsule", order: 100) { _ in UpdateCapsuleView() })

        app.settingsPanes.add(
            SettingsPaneContribution(
                id: paneID, order: 90, title: String(localized: "Updates"), symbol: "arrow.down.circle",
                view: { AnyView(UpdatesSettingsView()) }))

        app.commands.add(
            Command(
                id: "updates.check", order: 970, title: String(localized: "Check for Updates…"),
                runWithoutWindow: { Updater.shared.checkByHand() }, run: { _ in Updater.shared.checkByHand() }))
        app.commands.add(
            Command(
                id: "updates.install", order: 971, title: String(localized: "Update Super Explorer"),
                when: { _ in Updater.shared.canInstall }, runWithoutWindow: { Updater.shared.install() }, run: { _ in Updater.shared.install() }))

        app.testState.add(TestStateContribution(id: "updates") { snapshot() })

        // the swap happens when the quit goes ahead — whoever asked for it
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Updater.shared.willTerminate() }
        }
        NotificationCenter.default.addObserver(forName: .quitWasCancelled, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Updater.shared.quitWasCancelled() }
        }
        // the schedule starts with the app; a staging copy a crashed run left next to it goes
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Updater.shared.removeLeftovers()
                Updater.shared.startSchedule()
            }
        }
    }

    private static func snapshot() -> [String: Any] {
        let updater = Updater.shared
        let words = UpdateWords.capsuleTitle(state: updater.state, known: updater.known)
        let capsules = AppServices.shared.windows.controllers.compactMap { $0.tabStrip?.trailingItems.first { $0 is UpdateCapsuleView } }
        return [
            "state": updater.stateName, "status": UpdateWords.status(updater.state), "currentVersion": updater.currentVersion,
            "availableVersion": updater.known?.versionText ?? NSNull(), "progress": updater.progress ?? NSNull(),
            "lastChecked": updater.settings.lastChecked.map { $0.timeIntervalSince1970 } ?? NSNull(),
            "lastCheckedText": UpdateWords.lastChecked(updater.settings.lastChecked), "automatic": updater.automatic,
            "feedURL": updater.feedURL?.absoluteString ?? NSNull(), "failure": updater.failure?.words ?? NSNull(),
            "buttonVisible": words != nil, "buttonTitle": words ?? NSNull(), "capsules": capsules.count,
            "capsulesShowing": capsules.filter { !$0.isHidden }.count, "stagedPath": updater.stagedURL?.path ?? NSNull(),
            "requests": updater.requests, "automaticChecks": updater.automaticChecks, "swapFailure": updater.swapFailure ?? NSNull(),
            "relaunchAfterQuit": updater.relaunchAfterQuit, "isDistribution": updater.isDistribution, "linksOpened": AppServices.shared.opener.links,
        ]
    }
}

extension AppDelegate {
    /// App menu ▸ Check for Updates… (under About): Settings on the Updates pane, and a check.
    @objc func checkForUpdates(_ sender: Any?) { Updater.shared.checkByHand() }
}

extension Updater {
    /// Show Settings ▸ Updates and look for an update by hand (its answer, good or bad, shows there).
    func checkByHand() {
        SettingsWindowController.shared.show(paneID: UpdatesFeature.paneID)
        check(manual: true)
    }

    /// Is there something for "Update" to do?
    var canInstall: Bool {
        switch state {
        case .readyToRestart: true
        case .available, .failed, .idle, .upToDate: known != nil
        case .checking, .downloading, .preparing: false
        }
    }
}
