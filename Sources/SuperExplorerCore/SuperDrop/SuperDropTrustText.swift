import Foundation

/// NB7: the words of trust, in one place for the app, the login helper and the tests (rule book §14). Names come in already cleaned
/// (`SuperDropNotificationText.oneLine` for a notification).
public enum SuperDropTrustText {
    /// The question card's line under the title: "Code 482 913 — check that OFFICE-PC shows the same".
    public static func codeLine(code: String, computer: String) -> String {
        String(localized: "Code \(code) — check that \(computer) shows the same")
    }

    /// The sender's status line: "Ask them to check code 482 913".
    public static func askThemLine(code: String) -> String { String(localized: "Ask them to check code \(code)") }

    /// A computer with a trusted one's name that is not that computer (§14.9).
    public static func lookalikeWarning(trustedName: String) -> String { String(localized: "Not the \(trustedName) you trust") }

    /// Pressed on one side only, or the codes were different (§14.5).
    public static func mismatch(computer: String) -> String {
        String(localized: "The codes don’t match. Someone may be between you and \(computer). Nothing was trusted.")
    }

    public static func pairingTimedOut(computer: String) -> String { String(localized: "Trusting \(computer) timed out. Nothing was trusted.") }
    public static func pairingFailed(computer: String) -> String { String(localized: "Trusting \(computer) didn’t work. Nothing was trusted.") }
    public static func waitingForThem(computer: String) -> String { String(localized: "Waiting for \(computer) to confirm…") }
    public static func trustedLine(computer: String) -> String { String(localized: "\(computer) is now a computer you trust.") }

    /// "OFFICE-PC isn’t taking more questions from you right now. Try again in 9 minutes."
    public static func limited(computer: String, waitSeconds: Int) -> String {
        let minutes = max(1, Int((Double(waitSeconds) / 60).rounded(.up)))
        let when = minutes == 1 ? String(localized: "1 minute") : String(localized: "\(minutes) minutes")
        return String(localized: "\(computer) isn’t taking more questions from you right now. Try again in \(when).")
    }

    /// "ANNA-MBP wants to trust this Mac" — the card of a pairing with no file (§14.6).
    public static func requestTitle(computer: String) -> String { String(localized: "\(computer) wants to trust this Mac") }

    /// The extra lines of a question's notification: the check, the warning, the code. Never a preview of the file.
    public static func notificationLines(_ question: SuperDropQuestionInfo) -> [String] {
        var lines: [String] = []
        if question.trusted { lines.append(String(localized: "A computer you trust")) }
        if !question.lookalike.isEmpty { lines.append(lookalikeWarning(trustedName: question.lookalike)) }
        if !question.code.isEmpty, !question.trusted { lines.append(codeLine(code: question.code, computer: question.sender)) }
        return lines
    }
}
