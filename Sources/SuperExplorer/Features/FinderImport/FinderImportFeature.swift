import AppKit
import SuperExplorerCore

/// FI1: the question after an update or a first run, and File ▸ Import Favorites from Finder….
final class FinderImportFeature: Feature {
    static let command = "favorites.import-finder"

    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: command, order: 102, title: String(localized: "Import Favorites from Finder…"), menu: .file(40, order: 1),
                symbol: "square.and.arrow.down",
                runWithoutWindow: { FinderImport.shared.askNow(over: nil) },
                run: { ctx in FinderImport.shared.askNow(over: ctx.window.window) }))

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                // every feature has registered by now, so Welcome has decided
                FinderImport.shared.start(welcomeComesFirst: WelcomeFeature.decision == .show)
                // the saved windows come back during the launch and take their order in the turns after it
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    FinderImport.shared.windowsCameUp()
                }
            }
        }
        center.addObserver(forName: WelcomeWindowController.didClose, object: nil, queue: .main) { _ in
            // next turn: Welcome's window is gone then
            DispatchQueue.main.async { FinderImport.shared.welcomeClosed() }
        }

        app.testState.add(
            TestStateContribution(id: "finderImport") {
                let model = FinderImport.shared
                let window = FinderImportWindowController.shared
                return [
                    "isOpen": window.isOpen, "windowNumber": window.isOpen ? window.window?.windowNumber ?? 0 : 0,
                    "record": model.record?.answer.rawValue ?? NSNull(),
                    "rows": model.rows.map { ["path": $0.folder.path, "title": $0.folder.title, "ticked": $0.isTicked] as [String: Any] },
                ] as [String: Any]
            })
    }
}
