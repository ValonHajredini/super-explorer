import AppKit
import SuperExplorerCore

/// Dock drops, `open -a`, Finder ▸ Open With (R1): see `OpenFromOutside`. The one hook the app delegate needs is
/// `application(_:open:)`, plus `sessionRestored()` once the saved windows are back.
///
/// Test seams (only with `SE_E2E=1`; the real Dock and Launch Services are a hand check):
/// - the command `open-from-outside.e2e-deliver` reads `<SE_USER_DATA>/e2e-open-urls.json` (an array of paths) and hands them to
///   `application(_:open:)` exactly as AppKit would — it also runs with no window open;
/// - `SE_E2E_OPEN_ON_LAUNCH=<JSON array of paths>` does the same while the app is still launching, before the session is back.
final class OpenFromOutsideFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.testState.add(TestStateContribution(id: "openFromOutside") { OpenFromOutside.shared.testState })

        guard AppServices.shared.environment.isE2E else { return }
        let deliver: @MainActor () -> Void = {
            let file = AppServices.shared.environment.userData.appendingPathComponent("e2e-open-urls.json")
            guard let data = try? Data(contentsOf: file), let paths = try? JSONDecoder().decode([String].self, from: data) else { return }
            let urls = paths.map { URL(fileURLWithPath: $0) }
            if let delegate = NSApp.delegate { delegate.application?(NSApp, open: urls) } else { OpenFromOutside.shared.receive(urls) }
        }
        app.commands.add(
            Command(
                id: "open-from-outside.e2e-deliver", order: 904, title: "E2E Open From Outside", runWithoutWindow: deliver,
                run: { _ in deliver() }))

        // while the app is still launching: before the first window, like an `open-file` that started the app
        let early = AtHomeEnvironment.current.openOnLaunch
        if !early.isEmpty {
            if let delegate = NSApp.delegate { delegate.application?(NSApp, open: early) } else { OpenFromOutside.shared.receive(early) }
        }
    }
}
