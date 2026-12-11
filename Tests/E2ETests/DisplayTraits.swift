import E2EKit
import Testing

extension Trait where Self == ConditionTrait {
    /// The test needs an awake, unlocked display (the Quick Look panel, a compositor capture): skipped — and reported as
    /// skipped — while the screen is locked or asleep. Re-run it on an unlocked Mac.
    static var needsAwakeDisplay: Self {
        .enabled("needs an awake, unlocked display (screen locked or asleep)") { !Display.isUnavailable }
    }
}
