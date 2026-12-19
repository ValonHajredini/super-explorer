import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("NB3 · Super Drop: one question, one answer")
struct SuperDropQuestionTests {
    enum Step: CaseIterable, CustomStringConvertible {
        case acceptCard, acceptNotification, declineCard, declineNotification, timeout, senderCancels

        var description: String { String(describing: self) }

        func apply(to state: inout SuperDropQuestionState) -> Bool {
            switch self {
            case .acceptCard: state.answer(.accept, via: .card)
            case .acceptNotification: state.answer(.accept, via: .notification)
            case .declineCard: state.answer(.decline, via: .card)
            case .declineNotification: state.answer(.decline, via: .notification)
            case .timeout: state.expire()
            case .senderCancels: state.withdraw()
            }
        }

        var phase: SuperDropQuestionState.Phase {
            switch self {
            case .acceptCard: .answered(.accept, via: .card)
            case .acceptNotification: .answered(.accept, via: .notification)
            case .declineCard: .answered(.decline, via: .card)
            case .declineNotification: .answered(.decline, via: .notification)
            case .timeout: .expired
            case .senderCancels: .withdrawn
            }
        }
    }

    @Test("a new question is open and nobody has answered it")
    func startsOpen() {
        let state = SuperDropQuestionState()
        #expect(state.isOpen)
        #expect(state.answered == nil)
    }

    @Test("whatever happens first wins, in every order of every three things that can happen, and only that one counts")
    func firstOneWins() {
        let all = Step.allCases
        var orders = 0
        for a in all {
            for b in all {
                for c in all {
                    var state = SuperDropQuestionState()
                    let results = [a, b, c].map { $0.apply(to: &state) }
                    #expect(results == [true, false, false], "\(a), \(b), \(c)")
                    #expect(state.phase == a.phase, "\(a), \(b), \(c)")
                    #expect(!state.isOpen)
                    orders += 1
                }
            }
        }
        #expect(orders == 216)
    }

    @Test("a double press is one answer")
    func doublePress() {
        var state = SuperDropQuestionState()
        let r1 = state.answer(.accept, via: .notification)
        #expect(r1)
        let r2 = state.answer(.accept, via: .notification)
        #expect(!r2)
        let r3 = state.answer(.accept, via: .card)
        #expect(!r3)
        #expect(state.answered == .accept)
    }

    @Test("the answer in the notification after the card was pressed changes nothing")
    func notificationAfterCard() {
        var state = SuperDropQuestionState()
        let r4 = state.answer(.decline, via: .card)
        #expect(r4)
        let r5 = state.answer(.accept, via: .notification)
        #expect(!r5)
        #expect(state.phase == .answered(.decline, via: .card))
    }

    @Test("an answer after the timeout or after the sender cancelled is ignored")
    func lateAnswer() {
        var expired = SuperDropQuestionState()
        let r6 = expired.expire()
        #expect(r6)
        let r7 = expired.answer(.accept, via: .notification)
        #expect(!r7)
        #expect(expired.phase == .expired)
        var withdrawn = SuperDropQuestionState()
        let r8 = withdrawn.withdraw()
        #expect(r8)
        let r9 = withdrawn.answer(.accept, via: .card)
        #expect(!r9)
        #expect(withdrawn.phase == .withdrawn)
    }

    @Test("a question with no room for the file cannot be answered, only left")
    func noRoom() {
        var state = SuperDropQuestionState(hasRoom: false)
        let r10 = state.answer(.accept, via: .card)
        #expect(!r10)
        let r11 = state.answer(.decline, via: .notification)
        #expect(!r11)
        #expect(state.isOpen)
        let r12 = state.withdraw()
        #expect(r12)
    }

    // MARK: the words and the rules around a notification

    @Test("a name is one plain line of at most 60 characters")
    func oneLine() {
        #expect(SuperDropNotificationText.oneLine("Maya’s MacBook Pro") == "Maya’s MacBook Pro")
        #expect(SuperDropNotificationText.oneLine("  Maya\nMacBook\tPro  ") == "Maya MacBook Pro", "line breaks and tabs are spaces, not nothing")
        #expect(SuperDropNotificationText.oneLine("Maya\u{2028}Pro\u{2029}Air") == "Maya Pro Air")
        #expect(SuperDropNotificationText.oneLine("A\u{202E}B\u{2066}C\u{0000}D") == "ABCD", "bidirectional overrides and control characters go")
        #expect(SuperDropNotificationText.oneLine("a     b") == "a b")
        #expect(SuperDropNotificationText.oneLine("\n\t ") == "")
        let long = String(repeating: "x", count: 100)
        let cut = SuperDropNotificationText.oneLine(long)
        #expect(cut.count == 60 && cut.hasSuffix("…"))
        #expect(SuperDropNotificationText.oneLine(String(repeating: "y", count: 60)).count == 60, "exactly 60 is kept whole")
        #expect(!SuperDropNotificationText.oneLine(String(repeating: "word ", count: 30)).contains("  "))
        #expect(!SuperDropNotificationText.oneLine(String(repeating: "ab ", count: 40)).hasSuffix(" …"), "no space before the ellipsis")
        // a family emoji is one character: it is not cut in half
        let family = String(repeating: "👨‍👩‍👧", count: 70)
        #expect(SuperDropNotificationText.oneLine(family).count == 60)
    }

    @Test("the map's line about notifications")
    func line() {
        typealias Rules = SuperDropNotificationRules
        #expect(Rules.line(authorization: .notDetermined, dismissed: false) == .allow)
        #expect(Rules.line(authorization: .denied, dismissed: false) == .denied)
        #expect(Rules.line(authorization: .allowed, dismissed: false) == .none)
        for authorization in [SuperDropNotificationAuthorization.notDetermined, .denied, .allowed] {
            #expect(Rules.line(authorization: authorization, dismissed: true) == .none)
        }
    }

    @Test("the Dock badge is the number of open questions")
    func badge() {
        typealias Rules = SuperDropNotificationRules
        #expect(Rules.badge(openQuestions: 0) == "")
        #expect(Rules.badge(openQuestions: -1) == "")
        #expect(Rules.badge(openQuestions: 1) == "1")
        #expect(Rules.badge(openQuestions: 12) == "12")
        #expect(Rules.badge(openQuestions: 99) == "99")
        #expect(Rules.badge(openQuestions: 100) == "99+")
    }

    @Test("the banner shows unless the card is in front of the person; the outcome notification is for a person who did not see it")
    func presentRules() {
        typealias Rules = SuperDropNotificationRules
        #expect(Rules.showBanner(cardIsVisible: false))
        #expect(!Rules.showBanner(cardIsVisible: true))
        #expect(Rules.notifyOutcome(appIsActive: false, hasWindow: true))
        #expect(Rules.notifyOutcome(appIsActive: true, hasWindow: false))
        #expect(Rules.notifyOutcome(appIsActive: false, hasWindow: false))
        #expect(!Rules.notifyOutcome(appIsActive: true, hasWindow: true))
    }
}
