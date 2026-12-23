import AppKit
import Observation
import SuperExplorerCore

/// NB3b — "Receive when closed": the app's half of the login helper (`Sources/SuperDropHelper`).
///
/// * **The switch** (`receiveWhenClosed`, settings namespace `superdrop-background`, a file of its own because the helper reads it and only
///   ever writes `false`). Turning it on registers the helper (`SMAppService.loginItem`, or `SuperDropFileLoginItem` under e2e) and starts it;
///   turning it off unregisters it and tells it to go. **Nothing runs in the background before the person says yes.**
/// * **The hand-over** (Core `SuperDropHandOver`): this process holds `app.lock` for as long as it lives, so the helper (looking twice a
///   second) knows the app is running and goes quiet; before the app announces it waits up to 3 s for the helper's `announcing.lock`, and
///   holds it while it announces. A crash of either process drops its locks (the kernel does), so nobody is ever left locked out.
/// * **Reconciling**: at launch the registration is made to match the switch (the helper may have turned it off from its menu), and the
///   helper of THIS bundle is started if the switch is on and none runs.
@MainActor
@Observable
final class SuperDropBackground {
    static let shared = SuperDropBackground()

    /// The pane in Settings.
    static let paneID = "superdrop"

    private(set) var isOn = false
    private(set) var status = SuperDropLoginStatus.off
    /// The system's words when it refused to register the helper.
    private(set) var failure: String?
    private(set) var registrations = 0
    private(set) var settingsPaneShown = 0
    /// What the app was asked to start (recorded, never launched, under e2e).
    private(set) var launches: [String] = []
    private(set) var waitedForHelper = 0.0
    private(set) var lineDismissed = false
    /// NB15: the offer "Keep the map ready…" was answered or dismissed (never shown again).
    private(set) var readyOfferDismissed = false

    @ObservationIgnored let environment = AppServices.shared.environment
    @ObservationIgnored private let locks: SuperDropLocks
    @ObservationIgnored private let appLock: SuperDropLockFile
    @ObservationIgnored private let announcing: SuperDropLockFile
    @ObservationIgnored private let helperLock: SuperDropLockFile
    @ObservationIgnored let loginItem: any SuperDropLoginItem
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var started = false

    private init() {
        locks = SuperDropLocks(userData: AppServices.shared.environment.userData)
        appLock = locks.app()
        announcing = locks.announcing()
        helperLock = locks.helper()
        loginItem =
            AppServices.shared.environment.isE2E
            ? SuperDropFileLoginItem(userData: AppServices.shared.environment.userData)
            : SuperDropSystemLoginItem(identifier: SuperDropHelperBundle.identifier)
    }

    // MARK: where the helper is

    /// The helper inside THIS bundle. `nil` = this program is not an app bundle with a helper (a bare `swift run` binary): the feature is off.
    var helperURL: URL? {
        let url = SuperDropHelperBundle.helperURL(inApp: Bundle.main.bundleURL)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var isAvailable: Bool { helperURL != nil }
    var helperIsRunning: Bool { helperLock.isHeldByAnother() }
    var helperIsAnnouncing: Bool { announcing.isHeldByAnother() }
    var holdsAppLock: Bool { appLock.isHeld }
    var holdsAnnouncing: Bool { announcing.isHeld }

    // MARK: launch

    /// First thing at launch (before the first window and before Super Drop announces): take the app's lock, so the helper goes quiet, and
    /// tell it so at once.
    func start() {
        guard !started else { return }
        started = true
        // The helper looks at this file twice a second by taking the lock for an instant, and a lock that is taken cannot be taken: wait a
        // moment (never more than 0.1 s: a second copy of the app, which really holds it, must not slow a start) so a look never wins the file.
        appLock.lock(waitingUpTo: 0.1)
        post(SuperDropHandOverSignal.appChanged)
        let settings = AppServices.shared.settings
        let stored = settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings())
        lineDismissed = stored.backgroundLineDismissed
        readyOfferDismissed = stored.readyOfferDismissed
        refresh()
        reconcile()
        SuperDropReadyInBackground.shared.sync("launch")  // NB15: the helper's window is fresh at every start (and gone while a switch is off)
        // another process changed the switch (the helper's "Turn Off"), or asked for Settings
        let center = DistributedNotificationCenter.default()
        observers.append(
            center.addObserver(forName: SuperDropHandOverSignal.settingChanged, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SuperDropBackground.shared.settingChangedElsewhere() }
            })
        observers.append(
            center.addObserver(forName: SuperDropHandOverSignal.openSettings, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SuperDropBackground.shared.showSettingsIfAsked() }
            })
        observers.append(
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SuperDropBackground.shared.refresh() }
            })
        observers.append(
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SuperDropBackground.shared.willTerminate() }
            })
        // "Super Drop Settings…" in the helper's menu started the app: the marker file it left says so
        DispatchQueue.main.async { SuperDropBackground.shared.showSettingsIfAsked() }
    }

    /// Re-read the switch and the registration (the helper may have changed either, or the person in System Settings ▸ Login Items).
    func refresh() {
        let on = SuperDropBackgroundSettings.read(AppServices.shared.settings).receiveWhenClosed
        if on != isOn { isOn = on }
        let now = loginItem.status
        if now != status { status = now }
    }

    private func settingChangedElsewhere() {
        refresh()
        reconcile()
        SuperDropReadyInBackground.shared.sync("switch-elsewhere")
    }

    /// Make the registration match the switch.
    ///
    /// * Switch off: unregister (the helper turned it off, or somebody edited the file).
    /// * Switch on: registered but not running → it is started (a helper from before an update leaves by itself; the new one starts here); never
    ///   registered (a fresh copy of the app, another place) → registered again. **A helper the person switched off in System Settings ▸
    ///   Login Items (`needsApproval`) is NOT registered again** — that was their no.
    func reconcile() {
        refresh()
        guard isAvailable else { return }
        if !isOn {
            if status == .on || status == .needsApproval { try? loginItem.unregister() }
            refresh()
            return
        }
        if status == .off {
            do { try loginItem.register() } catch { failure = error.localizedDescription }
            refresh()
        }
        ensureHelperRunning()
        // a helper of an older version notices that its bundle changed within 5 s and leaves: start the new one then
        DispatchQueue.main.asyncAfter(deadline: .now() + SuperDropHandOverRules.bundleCheckSeconds + 3) {
            MainActor.assumeIsolated { SuperDropBackground.shared.ensureHelperRunning() }
        }
    }

    // MARK: the switch

    /// "Turn On" / the Settings switch. `true` → the identity is made now (the helper never makes one), the Keychain item is told to trust
    /// the helper (a build with a Team ID), the helper is registered and started, and the two questions macOS asks of it come now.
    func set(_ on: Bool) {
        guard isAvailable || !on else { return }
        failure = nil
        if on {
            var settings = AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings())
            settings.used = true
            settings.backgroundLineDismissed = true  // asked once, answered: the line never comes back
            settings.readyOfferDismissed = true  // NB15: answered (saved with the rest: it must not come back after a relaunch)
            try? AppServices.shared.settings.set("superdrop", settings)
            lineDismissed = true
            readyOfferDismissed = true
            SuperDropService.shared.start()
            SuperDropService.shared.trustHelper(helperURL)
            try? AppServices.shared.settings.set(SuperDropBackgroundSettings.namespace, SuperDropBackgroundSettings(receiveWhenClosed: true))
            do { try loginItem.register() } catch { failure = error.localizedDescription }
            registrations += 1
            refresh()
            ensureHelperRunning()
        } else {
            try? AppServices.shared.settings.set(SuperDropBackgroundSettings.namespace, SuperDropBackgroundSettings(receiveWhenClosed: false))
            try? loginItem.unregister()
            refresh()
        }
        SuperDropReadyInBackground.shared.sync("background-switch")  // NB15: written when both switches are on, deleted when either is off
        post(SuperDropHandOverSignal.settingChanged)
    }

    /// "Open Login Items Settings…" (the system's, or recorded under e2e).
    func openLoginItemsSettings() { loginItem.openSystemSettings() }

    func dismissLine() {
        lineDismissed = true
        var settings = AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings())
        settings.backgroundLineDismissed = true
        try? AppServices.shared.settings.set("superdrop", settings)
    }

    /// The line under the map: not before the notification line is gone (one line at a time), not once answered or while the switch is on.
    func lineShown(notificationsLine: SuperDropNotificationRules.Line) -> Bool {
        // NB15: with Bluetooth on the person is asked ONE question (the ready offer), not this one and that one
        notificationsLine == .none && !lineDismissed && !isOn && isAvailable && !SuperDropBluetoothCenter.shared.isEnabled
    }

    /// NB15 (§22.1): Bluetooth is on, the background switch is off: ONE dismissible offer, never again once answered or dismissed. Turn On is NB3b's own path.
    func readyOfferShown(notificationsLine: SuperDropNotificationRules.Line) -> Bool {
        notificationsLine == .none && !readyOfferDismissed && !isOn && isAvailable && SuperDropBluetoothCenter.shared.isEnabled
    }

    func dismissReadyOffer() {
        readyOfferDismissed = true
        var settings = AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings())
        settings.readyOfferDismissed = true
        try? AppServices.shared.settings.set("superdrop", settings)
    }

    // MARK: starting the helper

    /// Start the helper of THIS bundle when none runs. Recorded, never launched, under e2e (a test starts the helper binary itself).
    func ensureHelperRunning() {
        guard isOn, let url = helperURL, !helperIsRunning else { return }
        launches.append(url.path)
        guard !environment.isE2E else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    // MARK: the hand-over around announcing

    /// Before Super Drop announces: the helper may be announcing this very ID. Waits (off the main thread's attention: a retry every 100 ms)
    /// up to 3 s for its `announcing.lock`, then goes ahead whatever it finds. `then` runs with the lock held, or without it after 3 s.
    func claimAnnouncing(then proceed: @escaping @MainActor () -> Void) {
        waitedForHelper = 0
        func attempt() {
            if announcing.tryLock() || !SuperDropHandOverRules.appMustWait(helperAnnouncing: true, waited: waitedForHelper) {
                proceed()
                return
            }
            waitedForHelper += 0.1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { attempt() } }
        }
        attempt()
    }

    /// Stopped announcing (quit, or the key store failed): let the helper have the network name.
    func releaseAnnouncing() {
        announcing.unlock()
    }

    private func willTerminate() {
        // the helper takes over at once: the network name first (the transport stops, THEN its lock goes), then the app's lock, then the word.
        // Observers run in the order they were added, and this one is first: stop Super Drop here instead of leaving it to its own observer.
        SuperDropReadyInBackground.shared.willTerminate()  // NB15: the window is made fresh and the radio stops BEFORE a lock goes
        SuperDropService.shared.stop()
        releaseAnnouncing()
        appLock.unlock()
        post(SuperDropHandOverSignal.appChanged)
        // a helper that is not running (it left after an update, the login never started it) is started now, so no gap
        if isOn, !environment.isE2E, let url = helperURL, !helperIsRunning {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func post(_ name: Notification.Name) {
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
    }

    // MARK: "Super Drop Settings…" from the helper's menu

    private func showSettingsIfAsked() {
        let marker = environment.userData.appendingPathComponent("superdrop/open-settings")
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        try? FileManager.default.removeItem(at: marker)
        showSettings()
    }

    func showSettings() {
        settingsPaneShown += 1
        refresh()
        SettingsWindowController.shared.show(paneID: Self.paneID)
        if !environment.isE2E { NSApp.activate() }
    }

    // MARK: test state

    var testState: [String: Any] {
        let record = (loginItem as? SuperDropFileLoginItem)?.record
        return [
            "switchOn": isOn, "available": isAvailable, "loginItem": status.rawValue, "loginItemKind": loginItem.kind,
            "failure": failure ?? NSNull(), "registrations": registrations,
            "registers": record?.registers ?? 0, "unregisters": record?.unregisters ?? 0, "loginSettingsOpened": record?.settingsOpened ?? 0,
            "helperRunning": helperIsRunning, "helperAnnouncing": helperIsAnnouncing,
            "holdsAppLock": holdsAppLock, "holdsAnnouncing": holdsAnnouncing, "waitedForHelper": waitedForHelper,
            "ready": SuperDropReadyInBackground.shared.testState, "launches": launches, "lineDismissed": lineDismissed, "readyOfferDismissed": readyOfferDismissed, "settingsPaneShown": settingsPaneShown,
        ]
    }
}
