import Foundation
import Observation
import SuperExplorerCore

/// The one copy of what onboarding remembers (`WelcomeRecord`, settings namespace `welcome`): that Welcome was shown the first time, and the
/// Getting Started checklist (phase, what is ticked). Every window and the capsule read this one copy, so they always agree.
@MainActor
@Observable
final class WelcomeStore {
    static let shared = WelcomeStore()

    private(set) var record: WelcomeRecord?

    private init() {
        record = AppServices.shared.settings.get(WelcomeRecord.namespace)
    }

    /// The checklist as it is now (nothing ticked, not started, without a record).
    var checklist: GettingStartedState { record?.gettingStarted ?? GettingStartedState() }

    /// Decided at launch (`FirstRun.decide`): whether Welcome shows, and — for somebody who already uses the app — the record that says
    /// "decided, nothing to show". Called once, before the session recorder writes its first file.
    func decideAtLaunch() -> FirstRunDecision {
        let env = AppServices.shared.environment
        let folder = AppServices.shared.settings.directory
        let files = FileManager.default
        let decision = FirstRun.decide(
            record: record,
            hasSession: files.fileExists(atPath: folder.appendingPathComponent("\(SessionRecorder.namespace).json").path),
            hasPreferences: files.fileExists(atPath: folder.appendingPathComponent("\(AppPreferences.namespace).json").path),
            rulesApply: !env.isE2E || env.firstRun)
        if decision == .recordExistingUser { write(WelcomeRecord(origin: .existingUser)) }
        return decision
    }

    /// The first-run window is on screen: the record is written now, not when it is finished — a quit or a crash half-way never shows it again.
    func recordFirstRunShown() {
        guard record == nil else { return }
        write(WelcomeRecord(origin: .firstRun))
    }

    /// Change the checklist (a record is made for a Mac that has none: Help ▸ Getting Started under a test run, say).
    func updateChecklist(_ change: (inout GettingStartedState) -> Void) {
        var next = record ?? WelcomeRecord(origin: .existingUser)
        change(&next.gettingStarted)
        guard next != record else { return }
        write(next)
    }

    private func write(_ next: WelcomeRecord) {
        record = next
        try? AppServices.shared.settings.set(WelcomeRecord.namespace, next)
    }
}
