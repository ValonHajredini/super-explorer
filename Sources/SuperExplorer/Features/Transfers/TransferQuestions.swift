import SwiftUI

/// A question that waits for the person at the top of the transfers popover (Super Drop's "“Maya’s MacBook Pro” wants to send you a
/// file"). The popover and the toolbar ring know only this: a card to draw and a line for the ring's tooltip — what the question is
/// about, and how it is answered, belongs to whoever asks. `TransferCenter.questions` lists them, oldest first.
@MainActor
protocol TransferQuestionCard: AnyObject {
    var questionID: String { get }
    /// The ring's tooltip and VoiceOver label while this question is the first one.
    var questionTitle: String { get }
    /// The card, drawn as it sits in the popover.
    func makeCard() -> AnyView
}
