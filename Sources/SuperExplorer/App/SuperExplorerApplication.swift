import AppKit

/// The application object. Two small jobs:
/// - the key router (shortcuts that are not menu key equivalents) sees every key before AppKit dispatches it;
/// - under `SE_E2E=1` the app reports itself as active: an e2e app is never activated (it must not steal focus), but
///   AppKit only lets a table select on click while its app is active, so the in-process test driver needs this.
///   (Faking a key window as well was tried and breaks clicks in the SwiftUI sidebar; the driver routes menu actions
///   that have no target through the focused window's responder chain itself instead.)
final class SuperExplorerApplication: NSApplication {
    // `nonisolated`: AppKit reads `isActive` from places Swift cannot prove are the main actor (text input context
    // updates in a run-loop observer); a main-actor getter there failed Swift's executor check and crashed the app
    // (SIGSEGV in `swift_task_isMainExecutorImpl`). The flag is read once from the environment, no actor state needed;
    // `super.isActive` from here is a plain Objective-C super call (the compiler warns, nothing is checked at run time).
    private nonisolated static let reportsActiveForE2E = ProcessInfo.processInfo.environment["SE_E2E"] == "1"

    override nonisolated var isActive: Bool {
        Self.reportsActiveForE2E ? true : super.isActive
    }

    override func sendEvent(_ event: NSEvent) {
        // the KEY window decides: with an alert, Settings or a panel in front, the browser window's shortcuts stay out of it
        // (a modal session has no browser key window either)
        if event.type == .keyDown, modalWindow == nil, KeyRouter.handle(event, window: keyWindow ?? event.window) { return }
        if event.type == .leftMouseDown, CommandDoubleClick.handle(event) { return }  // ⌘-double-click a folder: new tab (N2)
        super.sendEvent(event)
    }
}
