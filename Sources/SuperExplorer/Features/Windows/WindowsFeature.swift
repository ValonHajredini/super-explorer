import AppKit
import SuperExplorerCore

/// Windows (N2): File ▸ New Window (⌘N), Close Window (⇧⌘W), and the session — what is open when the app quits comes back.
/// The session itself is `SessionRecorder` (writes) and `WindowManager.restore` (reads); `AppDelegate` starts both.
final class WindowsFeature: Feature {
    override class func register(in app: AppRegistry) {
        // ⌘N: a window on the folder you are in, cascaded from this one. Works with no window open (then: the start folder).
        app.commands.add(
            Command(
                id: "window.new", order: 1, title: String(localized: "New Window"), keys: KeyChord("cmd+n"), menu: .file(1, order: 1),
                symbol: "macwindow.badge.plus",
                runWithoutWindow: { WindowManager.openWindow(at: WindowManager.newWindowFolder(from: nil), from: nil) },
                run: { ctx in ctx.window.openInNewWindow(WindowManager.newWindowFolder(from: ctx.window)) }))

        // ⇧⌘W: the whole window, every tab in it. (⌘W — `tab.close` — closes the one tab you are looking at; with one tab ⌘W
        // already says "Close Window", so this line only shows while there are several.)
        app.commands.add(
            Command(
                id: "window.close", order: 2, title: String(localized: "Close Window"), keys: KeyChord("cmd+shift+w"),
                extraKeys: [KeyChord("cmd+shift+w")].compactMap { $0 }, menu: .file(90, order: 2),
                menuHidden: { Tabs.count(in: $0.window) <= 1 },
                run: { ctx in WindowManager.closeWindow(of: ctx.window) }))

        app.testState.add(
            TestStateContribution(id: "session") {
                let recorder = SessionRecorder.shared
                return [
                    "file": AppServices.shared.settings.directory.appendingPathComponent("\(SessionRecorder.namespace).json").path,
                    "writes": recorder.writeCount,
                    "restoring": recorder.isRestoring,
                ] as [String: Any]
            })
    }
}
