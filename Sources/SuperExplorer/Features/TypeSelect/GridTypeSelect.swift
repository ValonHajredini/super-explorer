import AppKit
import SuperExplorerCore

/// **One type-to-select for every view** (X14). The icon grid, the gallery strip, the list and the columns all ask the same thing
/// of a key: is it a letter of a name, and if so which item does the word typed so far select — the first name that starts with
/// it, else the nearest (`NameFolding.nearestMatch`). AppKit's own type-select (`NSTableView`, `NSBrowser`) cannot be the answer:
/// an `NSCollectionView` has none, and the other two search the range they are given — a name that is the row the word began on
/// is out of it, so "xome" with Home selected would be a no-match and AppKit would start a new word from "e". So each view hands
/// its keys here (`handle(_:count:name:)`) and selects what comes back through its own selection path.
///
/// - A key with ⌘, ⌃ or ⌥ is a shortcut, never a letter (⇧ makes a capital). Return, Tab, Esc, Delete and the arrows are not
///   characters of a name (`TypeSelect.accepts`), and any such key ends the word — ← then "m" starts a new one.
/// - A repeat of a held key is swallowed (ignored, not typed).
/// - A pause (`TypeSelect.pause`) starts a new word; Space is part of the name only once one is under way — a Space with nothing
///   typed is Quick Look's (`QuickLookTypeSelect`, which asks `typeSelectInProgress` of the first responder).
/// - While a name is edited (inline rename) or a sheet is up the keys never come here: the field editor / the sheet has the keyboard.
@MainActor
final class GridTypeSelect {
    enum Outcome: Equatable {
        /// Not a letter of a name: the view handles the key as it always did.
        case ignored
        /// A letter of a name: the item it selects (nil: nothing to select in an empty list). The key is used up.
        case typed(Int?)
    }

    private var buffer = TypeSelectBuffer()
    /// Where the word so far first matched a name, for the list it matched in: the next letter's search starts there (a name
    /// above it does not start with the shorter word, so cannot start with the longer one). 100,000 names scanned per key add up.
    ///
    /// Only trusted while the list is the one it was found in: the same count, and the row still holds the same name (a refresh, a
    /// re-sort or a rename between two keys moves rows, and a name that now sits above `start` could start with the word).
    private var narrowing: (word: String, count: Int, start: Int, name: String)?

    /// Is a name being typed right now? (Then a Space belongs to it.)
    var isTyping: Bool { buffer.isTyping(at: ProcessInfo.processInfo.systemUptime) }

    /// What this key does to the word, and which of the `count` items (named by `name`) the word selects.
    func handle(_ event: NSEvent, count: Int, name: (Int) -> String) -> Outcome {
        handle(event, count: count, name: name) { NameFolding.nearestMatch(count: count, typed: $0, from: $1, name: name) }
    }

    /// The same for a list of entries, searched inside Core (the list view: folders of 100,000 names).
    func handle(_ event: NSEvent, entries: [FileEntry]) -> Outcome {
        handle(event, count: entries.count, name: { entries[$0].name }) {
            NameFolding.nearestMatch(in: entries, typed: $0, from: $1)
        }
    }

    private func handle(
        _ event: NSEvent, count: Int, name: (Int) -> String, search: (String, Int) -> (index: Int?, firstStart: Int?)
    ) -> Outcome {
        guard event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
            let characters = event.characters, TypeSelect.accepts(characters, typing: buffer.isTyping(at: event.timestamp))
        else {
            reset()
            return .ignored
        }
        // a key held down repeats ("aaaaaa…"): a repeat is not another letter of the name — it is used up and does nothing, so
        // holding a key never scans a big folder thirty times a second
        if event.isARepeat { return .typed(nil) }
        let word = buffer.type(characters, at: event.timestamp)
        var start = 0
        if let narrowing, narrowing.count == count, narrowing.start < count, word.count > narrowing.word.count,
            word.hasPrefix(narrowing.word), name(narrowing.start) == narrowing.name
        {
            start = narrowing.start
        }
        let found = search(word, start)
        narrowing = found.firstStart.map { (word, count, $0, name($0)) }
        return .typed(found.index)
    }

    func reset() {
        buffer.reset()
        narrowing = nil
    }
}
