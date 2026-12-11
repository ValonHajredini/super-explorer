import AppKit

/// The application object. Two small jobs:
/// - the key router (shortcuts that are not menu key equivalents) sees every key before AppKit dispatches it;
/// - under `SE_E2E=1` the app reports itself as active: an e2e app is never activated (it must not steal focus), but
///   AppKit only lets a table select on click while its app is active, so the in-process test driver needs this.
///   (Faking a key window as well was tried and breaks clicks in the SwiftUI sidebar; the driver routes menu actions
///   that have no target through the focused window's responder chain itself instead.)
final class SuperExplorerApplication: NSApplication {
    override var isActive: Bool {
        AppServices.shared.environment.isE2E ? true : super.isActive
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, KeyRouter.handle(event, window: keyWindow ?? mainWindow ?? event.window) { return }
        super.sendEvent(event)
    }
}
