import Foundation

/// The rules of the Go to Folder field that keep "Enter goes exactly where you typed" true (Hap's Q2.12).
///
/// Answers to a suggestion question come back later than the keystroke that asked and in any order (a busy machine, a slow
/// disk). So the field never trusts "the list on screen": it asks whether that list answers the text in the field right
/// now. Enter resolves the text that is in the field at that moment; a suggestion counts only when the user moved onto it
/// (↓ / ↑), accepted it (Tab / →) or clicked it, and only on a list computed for that very text; an answer for an older
/// text or an older question is dropped; the newest Enter wins. Pure, so the rules are unit-tested without a window.
public enum PathFieldRules {
    /// A suggestion list together with the exact text it was computed for.
    public struct Suggestions: Equatable, Sendable {
        public var text: String
        public var items: [URL]

        public init(text: String, items: [URL]) {
            self.text = text
            self.items = items
        }
    }

    /// True when `list` was computed for `text`: the only kind of list Tab / → / Enter may act on.
    public static func answers(_ list: Suggestions?, _ text: String) -> Bool {
        list.map { $0.text == text } ?? false
    }

    /// The folder Enter goes to instead of the typed text: only a row the user moved onto (↓ / ↑; a click does not come
    /// through here) on a list that answers the text in the field. A pointer resting on a row, or a list computed for an
    /// earlier text, never picks anything.
    public static func pickedSuggestion(_ list: Suggestions?, highlight: Int, text: String) -> URL? {
        guard let list, answers(list, text), highlight >= 0, highlight < list.items.count else { return nil }
        return list.items[highlight]
    }

    /// What Tab / → complete: the highlighted row, else the first, of a list that answers `text`.
    public static func completionTarget(_ list: Suggestions?, highlight: Int, text: String) -> URL? {
        guard let list, answers(list, text) else { return nil }
        let row = highlight >= 0 ? highlight : 0
        return row < list.items.count ? list.items[row] : nil
    }

    /// Next highlighted row for ↑ / ↓ (wraps; -1 = nothing highlighted yet).
    public static func moveHighlight(_ current: Int, count: Int, direction: Int) -> Int {
        guard count > 0 else { return -1 }
        if direction > 0 { return current < 0 || current >= count - 1 ? 0 : current + 1 }
        return current <= 0 ? count - 1 : current - 1
    }

    /// The row ↓ / ↑ presses land on in a list of `count` rows, replayed from nothing highlighted; -1 for no presses.
    public static func replayMoves(count: Int, _ moves: [Int]) -> Int {
        var row = -1
        for direction in moves { row = moveHighlight(row, count: count, direction: direction) }
        return row
    }

    /// A held ↓ / ↑ while an answer is very late queues no more than this; further presses are ignored.
    public static let maxQueuedMoves = 64

    /// Remember a ↓ / ↑ pressed before its list arrived (bounded); `replayMoves` plays them back.
    public static func queueMove(_ moves: inout [Int], _ direction: Int) {
        if moves.count < maxQueuedMoves { moves.append(direction > 0 ? 1 : -1) }
    }

    /// What a question was asked for: the text in the field then, and the ticket it was given.
    public struct Ask: Equatable, Sendable {
        public var text: String
        public var ticket: Int

        public init(text: String, ticket: Int) {
            self.text = text
            self.ticket = ticket
        }
    }

    /// An answer may be used only when no newer question was asked (`ticket`) and the field still holds the text it was
    /// asked about. The latest text wins, whatever order the answers come back in.
    public static func takesAnswer(asked: Ask, now: Ask) -> Bool {
        asked.ticket == now.ticket && asked.text == now.text
    }
}
