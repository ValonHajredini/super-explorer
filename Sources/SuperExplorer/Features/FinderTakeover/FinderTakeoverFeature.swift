import AppKit
import SuperExplorerCore

/// **Desktop and Finder folders → Super Explorer (X8).** Settings ▸ General has "Open folders from the Desktop and Finder in Super
/// Explorer" (off by default, `AppPreferences.takesOverFinderFolders`) and "Open Super Explorer at login". See `FinderTakeover`.
///
/// Test seams (only with `SE_E2E=1`, where the bridge to Finder is a `FakeFinderBridge` and the login item a `FakeLoginItem` — the
/// real Finder and the real login items are never touched): the command `finder-takeover.e2e` reads
/// `<SE_USER_DATA>/e2e-finder.json`, an array of steps: `{"op":"open","id":101,"path":"/folder"}` (a Finder window appears; no path =
/// Recents), `{"op":"front","value":true}` (Finder comes to / leaves the front), `{"op":"option","value":true}` (⌥ down / up),
/// `{"op":"access","value":"allowed|denied|undetermined|notRunning"}`, `{"op":"existing","id":7,"path":"/folder"}` (a window that is
/// already there), `{"op":"hidden","id":900,"path":"/folder"}` (Finder lists it, the window server does not: minimised — `show` brings it into
/// view), `{"op":"window-server","value":"fails"}` / `{"op":"list","value":"fails"}` (the window server's list / Finder's list fails; anything else = works), `{"op":"relaunch","ago":0}` (Finder was launched this many seconds ago), `{"op":"launch-date","value":"unknown"}` / `{"op":"process-start","ago":3600}` (what `NSRunningApplication.launchDate` and the kernel say of Finder's start), `{"op":"clear"}`, `{"op":"delay","ms":300}` (Finder's speed), `{"op":"login","value":"on|off|needsApproval|unavailable"}`
/// (what the system says the login item is — changed in System Settings), `{"op":"login-fails"}`, X20: `{"op":"accessibility","value":"allowed|denied"}`,
/// `{"op":"desktop-click","path":"/folder","option":false}` (a double-click on an item of the Desktop).
final class FinderTakeoverFeature: Feature {
    static let openAutomationSettings = "finder-takeover.open-automation-settings"
    /// Fixed: never built from anything the user or a file says.
    static let automationPaneURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

    /// What was asked to open under e2e (System Settings would take the developer's focus).
    private(set) static var automationOpened = 0
    private static var loop: ObservationLoop?

    override class func register(in app: AppRegistry) {
        let isE2E = AppServices.shared.environment.isE2E
        if isE2E {
            FinderTakeover.shared.bridge = FakeFinderBridge()
            FinderTakeover.shared.desktopClicks = FakeDesktopClicks()
            LoginItems.shared.use(FakeLoginItem())
        }

        // the checkbox: the takeover runs exactly while it is ticked
        loop = ObservationLoop {
            FinderTakeover.shared.setEnabled(PreferencesStore.shared.preferences.takesOverFinderFolders)
        }

        // back from System Settings with the switch turned on: look again (never asks)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if FinderTakeover.shared.isEnabled { FinderTakeover.shared.recheckAccess() }
                FinderTakeover.shared.syncDesktopClicks()
            }
        }
        // the Accessibility list changed (X20): posted a moment before the new answer can be read. Switched off = the tap goes at once
        if !isE2E {
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    FinderTakeover.shared.syncDesktopClicks()
                    _ = Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        FinderTakeover.shared.syncDesktopClicks()
                    }
                }
            }
        }

        app.commands.add(
            Command(
                id: openAutomationSettings, order: 905, title: String(localized: "Open Automation Settings"),
                runWithoutWindow: { openAutomation() }, run: { _ in openAutomation() }))

        app.testState.add(TestStateContribution(id: "finderTakeover") { snapshot() })
        if isE2E { addE2ECommand(to: app) }
    }

    private static func openAutomation() {
        if AppServices.shared.environment.isE2E {
            automationOpened += 1
        } else {
            NSWorkspace.shared.open(automationPaneURL)
        }
    }

    private static func snapshot() -> [String: Any] {
        let takeover = FinderTakeover.shared
        let login = LoginItems.shared
        var state: [String: Any] = [
            "enabled": takeover.isEnabled, "watching": takeover.isWatching, "access": takeover.access.rawValue,
            "taken": takeover.taken.map { ["id": $0.id, "path": $0.path] as [String: Any] },
            "left": takeover.left.map { ["id": $0.id, "reason": $0.reason] as [String: Any] },
            "ticks": takeover.ticks, "floor": takeover.planner.floor, "watermark": takeover.planner.watermark ?? NSNull(), "watches": takeover.watches, "activations": takeover.activations, "leftInFinder": takeover.leftInFinder,
            "expected": takeover.planner.expected.paths, "automationOpened": automationOpened,
            "seesDesktopClicks": takeover.seesDesktopClicks, "catchesDesktopClicks": takeover.catchesDesktopClicks, "desktopOpened": takeover.desktopOpened,
            "loginItem": login.status.rawValue, "loginFailure": login.failure ?? "",
        ]
        if let fake = takeover.bridge as? FakeFinderBridge {
            state["fake"] = [
                "windows": fake.windows.map { ["id": $0.id, "path": $0.path ?? ""] as [String: Any] }, "closed": fake.closed,
                "hidden": fake.hidden.sorted(),
                "listCalls": fake.listCalls, "targetCalls": fake.targetCalls, "accessAsks": fake.accessAsks,
            ] as [String: Any]
        }
        if let fake = takeover.desktopClicks as? FakeDesktopClicks {
            state["desktopClicks"] = ["asks": fake.asks, "running": fake.isRunning, "passed": fake.passed] as [String: Any]
        }
        if let fake = login.service as? FakeLoginItem { state["loginSettingsOpened"] = fake.settingsOpened }
        return state
    }

    private static func addE2ECommand(to app: AppRegistry) {
        let run: @MainActor () -> Void = {
            let file = AppServices.shared.environment.userData.appendingPathComponent("e2e-finder.json")
            guard let data = try? Data(contentsOf: file), let steps = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
            try? FileManager.default.removeItem(at: file)
            guard let fake = FinderTakeover.shared.bridge as? FakeFinderBridge else { return }
            let login = LoginItems.shared.service as? FakeLoginItem
            for step in steps {
                switch step["op"] as? String {
                case "open", "existing":   // "frame": {"x","y","width","height"} in AppKit coordinates — where the window is (X10)
                    let frame = (step["frame"] as? [String: Double]).map {
                        SessionFrame(x: $0["x"] ?? 0, y: $0["y"] ?? 0, width: $0["width"] ?? 0, height: $0["height"] ?? 0)
                    }
                    fake.add(id: step["id"] as? Int ?? 0, path: step["path"] as? String, frame: frame)
                case "hidden": fake.add(id: step["id"] as? Int ?? 0, path: step["path"] as? String, hidden: true)
                case "window-server": fake.windowServerFails = step["value"] as? String == "fails"
                case "list": fake.listFails = step["value"] as? String == "fails"
                case "relaunch":
                    let start = Date().addingTimeInterval(-(step["ago"] as? Double ?? 0))
                    fake.reportedLaunchDate = start
                    fake.processStart = start
                case "launch-date":   // what NSRunningApplication reports: {"value":"unknown"} like the real Finder, or "ago" seconds
                    fake.reportedLaunchDate = step["value"] as? String == "unknown" ? nil : Date().addingTimeInterval(-(step["ago"] as? Double ?? 0))
                case "process-start":   // what the kernel says; {"value":"unknown"} or "ago" seconds
                    fake.processStart = step["value"] as? String == "unknown" ? nil : Date().addingTimeInterval(-(step["ago"] as? Double ?? 0))
                case "show": fake.show(id: step["id"] as? Int ?? 0)
                case "front":
                    fake.isFinderFrontmost = step["value"] as? Bool ?? false
                    if fake.isFinderFrontmost { FinderTakeover.shared.finderBecameFront() }
                case "option": fake.isOptionDown = step["value"] as? Bool ?? false
                case "access": fake.accessAnswer = FinderAccess(rawValue: step["value"] as? String ?? "") ?? .allowed
                case "clear": fake.removeAll()
                case "delay": fake.delay = .milliseconds(step["ms"] as? Int ?? 60)
                case "login": login?.changeBehindOurBack(LoginItemStatus(rawValue: step["value"] as? String ?? "") ?? .off)
                case "login-next": login?.nextOnResult = LoginItemStatus(rawValue: step["value"] as? String ?? "") ?? .on
                case "login-fails": login?.failNext = true
                case "accessibility":   // X20: allowed / not allowed in System Settings, and the app hears of it
                    (FinderTakeover.shared.desktopClicks as? FakeDesktopClicks)?.isAllowed = step["value"] as? String == "allowed"
                    FinderTakeover.shared.syncDesktopClicks()
                case "desktop-click":   // X20: a double-click on a Desktop item; "option": true = with ⌥ held
                    (FinderTakeover.shared.desktopClicks as? FakeDesktopClicks)?
                        .doubleClick(step["path"] as? String ?? "", plain: step["option"] as? Bool != true)
                case "recheck": FinderTakeover.shared.recheckAccess()
                default: break
                }
            }
        }
        app.commands.add(Command(id: "finder-takeover.e2e", order: 906, title: "E2E Finder Takeover", runWithoutWindow: run, run: { _ in run() }))
    }
}
