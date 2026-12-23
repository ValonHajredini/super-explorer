import Foundation

// NB3: one question, one answer — and the words and rules around a notification. Pure: the app (and, later, NB3b's login helper)
// only asks these and shows what they say.

/// What the person says to a question.
public enum SuperDropAnswer: String, Sendable, Equatable {
    case accept, decline
}

/// Where an answer came from (the test state lists it; the rule below does not care).
public enum SuperDropAnswerRoute: String, Sendable, Equatable {
    case notification, card, popover, test
    /// NB3b: the line in the login helper's menu bar menu.
    case menu
    /// NB9: "Accept without asking" is on for that computer (rule book §16.7): nobody was asked.
    case automatic
}

/// The life of one question (rule book §9: "a file is offered, the person answers"): `open`, then exactly one of answered, expired
/// (nobody answered in time) or withdrawn (the sender cancelled, the line broke, another question from the same computer took its place).
///
/// **The first thing that leaves `open` wins; everything after it is ignored.** That is what makes a double press, an answer in the
/// notification after the card was pressed, and an answer that arrives with the timeout all harmless: `answer`, `expire` and `withdraw`
/// return `true` only for the one that counted, and the caller does the work (accept or decline the line) only then.
public struct SuperDropQuestionState: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case open
        case answered(SuperDropAnswer, via: SuperDropAnswerRoute)
        case expired
        case withdrawn
    }

    public private(set) var phase = Phase.open
    /// False: the file does not fit, so there is nothing to accept or decline — the card only informs.
    public let hasRoom: Bool

    public init(hasRoom: Bool = true) { self.hasRoom = hasRoom }

    public var isOpen: Bool { phase == .open }

    /// The answer of the person. `true` = this one counts. A question that has no room cannot be answered.
    @discardableResult
    public mutating func answer(_ answer: SuperDropAnswer, via route: SuperDropAnswerRoute) -> Bool {
        guard phase == .open, hasRoom else { return false }
        phase = .answered(answer, via: route)
        return true
    }

    /// Nobody answered in time.
    @discardableResult
    public mutating func expire() -> Bool { leave(.expired) }

    /// The sender cancelled or the line broke.
    @discardableResult
    public mutating func withdraw() -> Bool { leave(.withdrawn) }

    private mutating func leave(_ new: Phase) -> Bool {
        guard phase == .open else { return false }
        phase = new
        return true
    }

    /// The answer, once there is one.
    public var answered: SuperDropAnswer? {
        if case .answered(let answer, _) = phase { return answer }
        return nil
    }
}

/// What macOS says about this app's notifications, reduced to what the app does with it.
public enum SuperDropNotificationAuthorization: String, Sendable, Equatable {
    /// Not asked yet.
    case notDetermined
    /// The person said no (or switched them off in System Settings).
    case denied
    /// Allowed (provisional and ephemeral count: the notification is delivered).
    case allowed
}

public enum SuperDropNotificationRules {
    /// The line under the map about notifications (never a surprise: the system's question is asked only by the button).
    public enum Line: String, Sendable, Equatable {
        /// "Answer from anywhere: get a notification when someone sends you files." + Allow Notifications.
        case allow
        /// "Notifications are off for Super Explorer, so questions wait here." + Open Notification Settings.
        case denied
        case none
    }

    public static func line(authorization: SuperDropNotificationAuthorization, dismissed: Bool) -> Line {
        guard !dismissed else { return .none }
        switch authorization {
        case .notDetermined: return .allow
        case .denied: return .denied
        case .allowed: return .none
        }
    }

    /// `willPresent`: macOS asks while the app is in front whether to show a banner. Not when the question is already in front of the
    /// person (the map or the transfers popover shows its card); yes when the app is in front but the card is somewhere they are not
    /// looking. (An app that is not in front never asks: the system shows the banner.)
    public static func showBanner(cardIsVisible: Bool) -> Bool { !cardIsVisible }

    /// "It arrived" / "it could not be saved": a second notification only for a person who has not seen it happen — the app is in the
    /// background, or has no window to show the transfer's row in.
    public static func notifyOutcome(appIsActive: Bool, hasWindow: Bool) -> Bool { !appIsActive || !hasWindow }

    /// The Dock icon's badge: the number of questions that wait for an answer (none: no badge; 100 or more: "99+").
    public static func badge(openQuestions count: Int) -> String {
        if count <= 0 { return "" }
        return count > 99 ? "99+" : String(count)
    }
}

public enum SuperDropNotificationText {
    /// The most characters of a computer's name in a notification.
    public static let maxNameCharacters = 60

    /// A name the sender chose, made safe for the one line of a notification: line breaks and tabs become one space, control characters and
    /// the bidirectional overrides and isolates go (`SuperDropName.clean`), runs of white space become one space, and at most 60 characters
    /// are kept, the cut marked with "…". Empty stays empty (the caller uses its fallback name).
    public static func oneLine(_ raw: String, limit: Int = maxNameCharacters) -> String {
        var spaced = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars { spaced.append(scalar.properties.isWhitespace ? " " : scalar) }
        let cleaned = SuperDropName.clean(String(spaced))
        var out = ""
        var lastWasSpace = false
        for character in cleaned {
            let isSpace = character.unicodeScalars.allSatisfy { $0.properties.isWhitespace }
            if isSpace {
                if !lastWasSpace { out.append(" ") }
            } else {
                out.append(character)
            }
            lastWasSpace = isSpace
        }
        guard limit > 1, out.count > limit else { return out }
        var cut = String(out.prefix(limit - 1))
        while cut.last == " " { cut.removeLast() }
        return cut + "…"
    }
}
