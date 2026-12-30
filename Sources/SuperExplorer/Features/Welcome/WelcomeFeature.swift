import AppKit
import SuperExplorerCore

/// **Welcome (ON1) and Getting Started (ON2).** The first time Super Explorer runs on a Mac, a Welcome window shows five steps (what the app
/// is, where the main things are, and the choices that make it the user's own); after it a small checklist in the title bar ticks itself as
/// the user does the six things it names. Help ▸ Welcome to Super Explorer and Help ▸ Getting Started bring them back at any time.
///
/// **First run** is a pure rule (`FirstRun.decide`: no welcome record, no saved session, no preferences) decided in `register`, before the
/// first window and before the session recorder writes its first file. Somebody who already uses the app gets a record and sees nothing.
/// Under `SE_E2E=1` Welcome never shows by itself unless `SE_FIRST_RUN=1`, and "Allow Access…" never reads a real folder (a fake that the
/// file `<SE_USER_DATA>/e2e-welcome-access.json` steers: `{"Documents": "refused"}`).
final class WelcomeFeature: Feature {
    static let showCommand = "welcome.show"
    /// What the launch decided (the test driver).
    private(set) static var decision: FirstRunDecision = .nothing

    override class func register(in app: AppRegistry) {
        let services = AppServices.shared
        if services.environment.isE2E { WelcomeFlow.shared.probe = FakeFolderAccess(userData: services.environment.userData) }

        decision = WelcomeStore.shared.decideAtLaunch()
        // macOS's questions about folders come when the user expects them: while the first-run window is open nothing walks the home folder
        if decision == .show { WelcomeWindowController.shared.holdWalks() }

        app.commands.add(
            Command(
                id: showCommand, order: 980, title: String(localized: "Welcome to Super Explorer"), menu: .help(10, order: 1),
                runWithoutWindow: { WelcomeWindowController.shared.show(firstRun: false) },
                run: { _ in WelcomeWindowController.shared.show(firstRun: false) }))

        // ON2: Help ▸ Getting Started, the capsule at the right of the tab row (left of the Update capsule, order 100), the state the driver reads
        app.commands.add(
            Command(
                id: GettingStartedController.command, order: 981, title: String(localized: "Getting Started"), menu: .help(10, order: 2),
                runWithoutWindow: { GettingStartedController.shared.bringBackIfNeeded() },
                run: { ctx in GettingStartedController.shared.toggleList(in: ctx.window.controller) }))
        app.titleBarItems.add(TitleBarItemContribution(id: "welcome.getting-started", order: 90) { _ in GettingStartedCapsuleView() })
        app.testState.add(TestStateContribution(id: "gettingStarted") { GettingStartedController.shared.snapshot() })

        app.testState.add(TestStateContribution(id: "welcome") { snapshot() })

        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { GettingStartedController.shared.activate() }
        }

        // the Finder import that followed Welcome is over: the folder walks that were held for both may go
        NotificationCenter.default.addObserver(forName: FinderImport.didClose, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !WelcomeWindowController.shared.isOpen { WelcomeWindowController.shared.releaseWalks() } }
        }

        // the window comes once the first browser window is there (the delegate makes it in `applicationDidFinishLaunching`)
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard decision == .show else { return }
                DispatchQueue.main.async { WelcomeWindowController.shared.show(firstRun: true) }
            }
        }
    }

    private static func snapshot() -> [String: Any] {
        let flow = WelcomeFlow.shared
        let controller = WelcomeWindowController.shared
        let record = WelcomeStore.shared.record
        var state: [String: Any] = [
            "isOpen": controller.isOpen, "windowNumber": controller.isOpen ? controller.window?.windowNumber ?? 0 : 0,
            "step": flow.step.number, "firstRunPresentation": flow.isFirstRunPresentation, "decision": decisionName,
            "record": record?.origin.rawValue ?? NSNull(), "holdingWalks": controller.isHoldingWalks,
            "holds": FolderSizeWalkGate.shared.holds,
            "access": Dictionary(uniqueKeysWithValues: flow.access.map { ($0.key, $0.value.rawValue) }),
            "isKey": controller.window?.isKeyWindow ?? false, "keyReclaims": controller.keyReclaims, "keyGuardActive": controller.isGuardingKey, "asking": flow.asking ?? NSNull(), "asksDone": flow.asksDone,
        ]
        if let fake = flow.probe as? FakeFolderAccess { state["accessReads"] = fake.reads }
        if let frame = controller.window?.frame, controller.isOpen {
            state["frame"] = ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
        }
        return state
    }

    private static var decisionName: String {
        switch decision {
        case .show: "show"
        case .recordExistingUser: "record-existing-user"
        case .nothing: "nothing"
        }
    }
}
