import Foundation
import SuperExplorerCore

/// Everything behind typing a path, for the two places it happens: the path bar's own field (⌘L, a click on the bar's empty
/// space) and Go to Folder's sheet (⇧⌘G). The view owns a text field and shows `list` / `highlight`; this decides what typing,
/// ↓ ↑, Tab, → and Enter mean — and keeps **Enter going exactly where you typed** (Hap's Q2.12).
///
/// Answers to a suggestion question come back later than the keystroke that asked and in any order (a busy machine, a slow disk).
/// So the model never trusts "the list on screen": every question and every Enter carries a ticket and the text it was for, a
/// suggestion counts only when the user moved onto it (↓ / ↑), accepted it (Tab / →) or clicked it — on a list computed for
/// that very text — an answer for an older text or an older question is dropped, and the newest Enter wins.
final class PathEntryModel {
    typealias Rules = PathFieldRules

    // MARK: what the view provides

    /// What is in the field right now (the last callback can be a keystroke behind).
    var liveText: () -> String = { "" }
    /// Put this text into the field with the caret at its end (a completion).
    var setText: (String) -> Void = { _ in }
    /// The folder relative paths start in.
    var currentFolder: () -> URL
    let home: URL
    /// `SE_SUGGEST_DELAY_MS` (e2e only): hold every suggestion answer back this long.
    let suggestDelayMilliseconds: Int

    // MARK: what the view shows

    private(set) var list: Rules.Suggestions?
    private(set) var highlight = -1
    /// Something changed in `list` / `highlight`.
    var onListChange: () -> Void = {}
    /// An error to show in plain words (nil = none).
    var onError: (String?) -> Void = { _ in }
    /// Enter (or a click) resolved to somewhere to go.
    var onResolved: (PathInput.Resolution) -> Void = { _ in }

    // MARK: tickets

    private var askTicket = 0
    /// The text a suggestion question is out for (waiting out its debounce, or in flight); nil = none.
    private var asking: String?
    /// ↓ / ↑ pressed while the list for the current text was still on its way, replayed when it lands.
    private var moves: [Int] = []
    /// Enter pressed after such a ↓ / ↑: it goes where they land, once the list has arrived.
    private var enterWaits = false
    /// Ticket of the newest Enter / click: only its answer navigates; typing on or closing voids it.
    private var goTicket = 0
    private var suggestTask: Task<Void, Never>?

    init(home: URL, suggestDelayMilliseconds: Int, currentFolder: @escaping () -> URL) {
        self.home = home
        self.suggestDelayMilliseconds = suggestDelayMilliseconds
        self.currentFolder = currentFolder
    }

    // MARK: lifecycle

    /// Start from nothing (the field opens, or opens again).
    func reset() {
        suggestTask?.cancel()
        askTicket += 1
        goTicket += 1
        asking = nil
        moves = []
        enterWaits = false
        setList(nil)
        onError(nil)
    }

    /// The field closed: an answer that comes back now finds nobody to act for.
    func cancel() {
        suggestTask?.cancel()
        askTicket += 1
        goTicket += 1
        asking = nil
        moves = []
        enterWaits = false
    }

    // MARK: typing

    /// The user changed the text.
    func textChanged() {
        onError(nil)
        if highlight != -1 {
            highlight = -1  // the highlighted row belonged to the previous text: Enter no longer goes there, so it must not look as if it did
            onListChange()
        }
        moves = []
        enterWaits = false
        goTicket += 1  // an Enter for the older text must not navigate under a newer one
        suggest(liveText())
    }

    /// ↓ (`1`) / ↑ (`-1`). Returns whether the key was taken.
    func arrow(_ direction: Int, text: String) -> Bool {
        if Rules.answers(list, text), let list, !list.items.isEmpty {
            highlight = Rules.moveHighlight(highlight, count: list.items.count, direction: direction)
            onListChange()
            return true
        }
        if asking == text {
            Rules.queueMove(&moves, direction)  // the list for this text is on its way: replay on arrival
            return true
        }
        return false
    }

    /// Tab. Returns whether it was taken (a fast `/Us<Tab>` must not tab out of the field and lose the path).
    func tab(text: String) -> Bool { complete(text: text) }

    /// → with the caret at the end completes like Tab.
    func rightArrow(text: String, caretAtEnd: Bool) -> Bool { caretAtEnd && complete(text: text) }

    private func complete(text: String) -> Bool {
        let target = Rules.completionTarget(list, highlight: highlight, text: text)
        if let target {
            complete(target)
            return true
        }
        if asking == text {
            completeTyped(text)
            return true
        }
        return false
    }

    /// Enter goes where the text in the field says right now. A suggestion counts only when the user moved onto it (↓ / ↑) on a list
    /// computed for exactly this text; otherwise a list that is late, or for older text, changes nothing.
    func enter(text: String) {
        if let picked = Rules.pickedSuggestion(list, highlight: highlight, text: text) {
            go(picked.path)
        } else if asking == text, !moves.isEmpty {
            enterWaits = true  // ↓ landed on a list that is still coming: Enter follows it, and never an older list
            suggest(text, immediate: true)
        } else {
            go(text)
        }
    }

    /// A click on a suggestion is a pick (hovering never is).
    func pick(_ folder: URL) { go(folder.path) }

    // MARK: going

    private func go(_ input: String) {
        // drop the pending / in-flight suggestion: its answer must not land behind an error or after we left
        suggestTask?.cancel()
        askTicket += 1
        asking = nil
        moves = []
        enterWaits = false
        goTicket += 1
        let mine = goTicket
        let (from, home) = (currentFolder(), home)
        Task { [weak self] in
            let result = await Self.resolve(input, cwd: from, home: home)
            guard let self, mine == goTicket else { return }  // typed on, a newer Enter, or the field closed meanwhile
            switch result {
            case .folder, .file:
                onResolved(result)
            case .failure(let message):
                askTicket += 1
                setList(nil)
                onError(message)
            }
        }
    }

    @concurrent
    private static func resolve(_ input: String, cwd: URL, home: URL) async -> PathInput.Resolution {
        PathInput.resolve(input, cwd: cwd, home: home)
    }

    // MARK: suggesting

    /// Ask for the folders matching `input` (debounced unless `immediate`); the answer is kept only if still wanted.
    private func suggest(_ input: String, immediate: Bool = false) {
        suggestTask?.cancel()
        askTicket += 1
        let mine = askTicket
        if input.trimmingCharacters(in: .whitespaces).isEmpty {
            asking = nil
            moves = []
            setList(nil)
            return
        }
        asking = input
        let (from, home, hold) = (currentFolder(), home, suggestDelayMilliseconds)
        suggestTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(100)) }
            if Task.isCancelled { return }
            let items = await Self.suggestions(input, cwd: from, home: home)
            if hold > 0 { try? await Task.sleep(for: .milliseconds(hold)) }  // e2e only: a busy machine, a slow disk
            guard let self, !Task.isCancelled else { return }
            // a newer keystroke or question superseded this answer: the latest text wins
            guard Rules.takesAnswer(asked: .init(text: input, ticket: mine), now: .init(text: liveText(), ticket: askTicket)) else { return }
            asking = nil
            let row = Rules.replayMoves(count: items.count, moves)
            moves = []
            setList(Rules.Suggestions(text: input, items: items), highlight: row)
            if enterWaits {
                enterWaits = false
                go(row >= 0 ? items[row].path : input)
            }
        }
    }

    @concurrent
    private static func suggestions(_ input: String, cwd: URL, home: URL) async -> [URL] {
        PathInput.suggestions(for: input, cwd: cwd, home: home)
    }

    /// Tab / → pressed before the suggestions for the current text arrived: ask now, complete the row they point at.
    private func completeTyped(_ input: String) {
        suggestTask?.cancel()
        askTicket += 1
        let mine = askTicket
        asking = input
        let (from, home) = (currentFolder(), home)
        suggestTask = Task { [weak self] in
            let items = await Self.suggestions(input, cwd: from, home: home)
            guard let self, !Task.isCancelled else { return }
            guard Rules.takesAnswer(asked: .init(text: input, ticket: mine), now: .init(text: liveText(), ticket: askTicket)) else { return }
            asking = nil
            let row = Rules.replayMoves(count: items.count, moves)
            moves = []
            if items.isEmpty {
                setList(Rules.Suggestions(text: input, items: items))
            } else {
                complete(items[row >= 0 ? row : 0])
            }
        }
    }

    /// Put the folder (and a slash) into the field and keep drilling: show its subfolders at once.
    private func complete(_ folder: URL) {
        let next = PathInput.completion(for: folder)
        setText(next)
        onError(nil)
        setList(nil)
        moves = []
        goTicket += 1
        suggest(next, immediate: true)
    }

    private func setList(_ new: Rules.Suggestions?, highlight row: Int = -1) {
        list = new
        highlight = row
        onListChange()
    }
}
