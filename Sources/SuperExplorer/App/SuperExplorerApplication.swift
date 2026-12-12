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

    /// Under `SE_E2E=1`, an Objective-C exception that AppKit catches and swallows is written to the app's log (`app.log` in the
    /// run's folder) with its call stack. Swallowed silently it can leave Swift's executor bookkeeping dangling, and the app
    /// crashes later somewhere unrelated (see "Never let an Objective-C exception unwind through Swift" in CLAUDE.md); the log
    /// line says where it really began. Behaviour is unchanged: AppKit still reports and goes on as before.
    ///
    /// `nonisolated` for the same reason as `isActive`, and more: AppKit calls this exactly when an exception has just unwound
    /// through Swift, so the executor check of a main-actor method reads that dangling bookkeeping and crashes before the first
    /// line runs — the report was lost and the crash looked like it came from here.
    override nonisolated func reportException(_ exception: NSException) {
        if Self.reportsActiveForE2E {
            let stack = exception.callStackSymbols.prefix(40).joined(separator: "\n  ")
            FileHandle.standardError.write(Data("SE-E2E swallowed exception \(exception.name.rawValue): \(exception.reason ?? "")\n  \(stack)\n".utf8))
        }
        nonisolated(unsafe) let reported = exception  // AppKit's own call, on the thread it came in on
        super.reportException(reported)
    }

    override func sendEvent(_ event: NSEvent) {
        // the KEY window decides: with an alert, Settings or a panel in front, the browser window's shortcuts stay out of it
        // (a modal session has no browser key window either)
        if event.type == .keyDown, modalWindow == nil, KeyRouter.handle(event, window: keyWindow ?? event.window) { return }
        if event.type == .leftMouseDown, CommandDoubleClick.handle(event) { return }  // ⌘-double-click a folder: new tab (N2)
        super.sendEvent(event)
    }
}
