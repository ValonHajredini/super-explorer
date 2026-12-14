import Foundation

/// **Type to select, in every view** (X14). Finder's: the moment a folder is on screen, typing "home" selects the first name that
/// starts with it — and when no name does, the NEAREST name is selected instead of nothing.
///
/// What is here is the pure part, shared by the list, the columns, the icon grid and the gallery strip:
/// - `TypeSelect.pause` — how long a pause ends the word being typed (one constant for all of them);
/// - `TypeSelect.accepts` — which typed characters are part of a name;
/// - `TypeSelectBuffer` — the typed text of a view that keeps its own (the icon grid and the gallery strip; the list and the
///   columns use AppKit's, which has the same pause);
/// - `NameFolding.nearestMatch` — which item a typed word selects (`firstMatch` when a name starts with it, else the nearest).
public enum TypeSelect {
    /// A pause this long ends the word: the next key starts a new one (the system's own type-select pause, measured on macOS 27
    /// at about one second).
    public static let pause: TimeInterval = 1.0

    /// Is this what a key typed — a name's letters, digits and punctuation, and a space once a name is under way? Control
    /// characters (Return, Tab, Esc, Delete, ⌫), the function and arrow keys (U+F700…U+F8FF) are never part of a name.
    /// A leading space is Quick Look's (`QuickLookRules`), not the start of a word.
    public static func accepts(_ characters: String?, typing: Bool) -> Bool {
        guard let characters, !characters.isEmpty else { return false }
        for scalar in characters.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value) || (0xF700...0xF8FF).contains(value) { return false }
            if scalar == " ", !typing { return false }
        }
        return true
    }
}

/// The text typed so far in a view that keeps its own type-to-select. A key more than `TypeSelect.pause` after the one before
/// starts a new word. Time is a plain number (seconds on any steady clock — `NSEvent.timestamp`), so a test needs no clock.
public struct TypeSelectBuffer: Sendable, Equatable {
    public private(set) var text = ""
    private var lastKey: TimeInterval?

    public init() {}

    /// Is a word under way at `time` (something typed, and not yet ended by a pause)? While it is, a Space is part of the name.
    public func isTyping(at time: TimeInterval) -> Bool {
        guard !text.isEmpty, let lastKey else { return false }
        return time - lastKey <= TypeSelect.pause
    }

    /// Add what a key typed; returns the whole word to select by.
    @discardableResult
    public mutating func type(_ characters: String, at time: TimeInterval) -> String {
        if !isTyping(at: time) { text = "" }
        text += characters
        lastKey = time
        return text
    }

    public mutating func reset() {
        text = ""
        lastKey = nil
    }
}

extension NameFolding {
    /// Only this many letters of what was typed count when no name starts with it (a long word costs the distance table time).
    static let nearestLetterLimit = 32

    /// The item a typed word selects. `firstMatch` when a name starts with it (case, accents and Unicode form ignored, a name that
    /// matches as typed wins, top of the list first). Otherwise the NEAREST name, by these rules in this order:
    ///
    /// 1. the name that shares the **longest start** with the typed text ("hoem" shares "ho" with Home and Hotel, nothing with
    ///    Images) — the first letter typed keeps its promise;
    /// 2. among those, the **closest in spelling**: the Damerau (optimal string alignment: substitution, insertion, deletion,
    ///    adjacent swap) distance between the typed text and the best-matching START of the name — the smallest over every length
    ///    `k` of `distance(typed, name.prefix(k))` ("hoem" → Home, one swap, beats Hotel; "homx" → Home);
    /// 3. still tied: the **alphabetical neighbour** — of the tied names the first one that sorts at or after the typed text, else
    ///    the last one before it;
    /// 4. still tied: the one higher in the list.
    ///
    /// When no name shares even the first letter, rules 2–4 run over all of them ("xome" → Home; a lone "x" with no X-names → the
    /// name right after "x", else the last one). `nil` only for an empty list or an empty word.
    public static func nearestMatch(count: Int, typed: String, name: (Int) -> String) -> Int? {
        nearestMatch(count: count, typed: typed, from: 0, name: name).index
    }

    /// `nearestMatch` for a word typed one letter at a time: `start` is the `firstStart` of the shorter word's answer (the
    /// first row that started with it — nothing above it can start with the longer word), the rows above it are not looked at.
    /// Pass 0 for a new word. `firstStart` is where the next, longer word may start (nil when no name starts with this one).
    public static func nearestMatch(count: Int, typed: String, from start: Int, name: (Int) -> String) -> (index: Int?, firstStart: Int?) {
        guard count > 0 else { return (nil, nil) }
        let scan = scanForPrefix(count: count, typed: typed, from: start, name: name)
        if let hit = scan.hit { return (hit, scan.firstStart) }
        return (nearestByTheRules(count: count, typed: typed, name: name), nil)
    }

    private static func nearestByTheRules(count: Int, typed: String, name: (Int) -> String) -> Int? {
        let word = Array(fold(typed).unicodeScalars.prefix(nearestLetterLimit).map(\.value))
        if word.isEmpty { return nil }

        var finder = NearestFinder(word: word)
        for i in 0..<count { finder.consider(index: i, name: name(i)) }
        return finder.best?.index
    }

    /// `nearestMatch` over a list's entries, by name — in the optimised Core module: a 100,000-row list is scanned on every key.
    public static func nearestMatch(in entries: [FileEntry], typed: String) -> Int? {
        nearestMatch(count: entries.count, typed: typed) { entries[$0].name }
    }

    /// The letter-by-letter form over a list's entries, here in the optimised Core module: the names of a 100,000-row list are
    /// read inside it, not through a closure built by the (unoptimised in a debug build) app module.
    public static func nearestMatch(in entries: [FileEntry], typed: String, from start: Int) -> (index: Int?, firstStart: Int?) {
        nearestMatch(count: entries.count, typed: typed, from: start) { entries[$0].name }
    }

    /// The scan of `nearestMatch`: every name is folded only as far as the word needs (its length + 3 letters), measured, and kept
    /// when it beats the best so far by the four rules.
    struct NearestFinder {
        struct Candidate {
            var index: Int
            var shared: Int
            var distance: Int
            var key: [UInt32]
            var name: String
        }

        let word: [UInt32]
        private(set) var best: Candidate?
        private var key: [UInt32] = []
        private var twoBack: [Int32] = []
        private var previous: [Int32] = []
        private var current: [Int32] = []

        init(word: [UInt32]) { self.word = word }

        mutating func consider(index: Int, name: String) {
            NameFolding.foldedScalars(name, limit: word.count + 3, into: &key)
            var shared = 0
            while shared < word.count, shared < key.count, key[shared] == word[shared] { shared += 1 }
            if let best, shared < best.shared { return }
            let distance = nearestStartDistance()
            if let incumbent = best, shared == incumbent.shared {
                if distance > incumbent.distance { return }
                // tied on the start and the spelling: the alphabetical neighbour of the word, else the one higher in the list
                if distance == incumbent.distance, !NearestFinder.beats(key: key, name: name, incumbent: incumbent, word: word) { return }
            }
            best = Candidate(index: index, shared: shared, distance: distance, key: key, name: name)
        }

        /// The smallest Damerau distance (optimal string alignment) between `word` and a start of `key` of any length.
        private mutating func nearestStartDistance() -> Int {
            let n = word.count
            let m = key.count
            if previous.count != m + 1 {
                twoBack = [Int32](repeating: 0, count: m + 1)
                previous = twoBack
                current = twoBack
            }
            for j in 0...m { previous[j] = Int32(j) }  // typed prefix of 0 letters vs a start of j letters: j insertions
            for i in 1...n {
                current[0] = Int32(i)
                if m > 0 {
                    for col in 1...m {
                        let cost: Int32 = word[i - 1] == key[col - 1] ? 0 : 1
                        var value = min(previous[col] + 1, current[col - 1] + 1, previous[col - 1] + cost)
                        if i > 1, col > 1, word[i - 1] == key[col - 2], word[i - 2] == key[col - 1] {
                            value = min(value, twoBack[col - 2] + 1)
                        }
                        current[col] = value
                    }
                }
                // the row two back ← one back, one back ← the new row (the old two-back array is written over next time)
                swap(&twoBack, &previous)
                swap(&previous, &current)
            }
            return Int(previous.min() ?? Int32(n))
        }

        /// Rules 3 and 4 for a name that ties the incumbent on how much it shares and how close it is in spelling: does it win? A
        /// name that sorts at or after the word beats any that sorts before it; among those that sort after, the smallest; among
        /// those before, the largest; equal names: the one higher in the list (the incumbent, which was met first).
        static func beats(key: [UInt32], name: String, incumbent: Candidate, word: [UInt32]) -> Bool {
            let after = !key.lexicographicallyPrecedes(word)
            let incumbentAfter = !incumbent.key.lexicographicallyPrecedes(word)
            if after != incumbentAfter { return after }
            if key == incumbent.key {
                // cut short at the same length: compare the whole names
                let whole = NameFolding.fold(incumbent.name).unicodeScalars.map(\.value)
                let mine = NameFolding.fold(name).unicodeScalars.map(\.value)
                if mine == whole { return false }
                return after ? mine.lexicographicallyPrecedes(whole) : whole.lexicographicallyPrecedes(mine)
            }
            return after ? key.lexicographicallyPrecedes(incumbent.key) : incumbent.key.lexicographicallyPrecedes(key)
        }
    }

    /// `name` folded (as `fold` does), at most `limit` scalars of it, into `out`. Latin names go letter by letter without Foundation
    /// (the table `latinPrefixMatch` uses, built from `fold` itself); a name with a letter the table does not know is folded the
    /// slow way, as far as the limit needs.
    static func foldedScalars(_ name: String, limit: Int, into out: inout [UInt32]) {
        out.removeAll(keepingCapacity: true)
        var known = true
        scan: for scalar in name.unicodeScalars {
            let value = scalar.value
            if value < 0x80 {
                out.append((value >= 0x41 && value <= 0x5A) ? value + 0x20 : value)
                if out.count >= limit { return }
            } else if value >= 0x300 && value <= 0x36F {
                continue  // an accent stored as its own character (NFD): fold drops it
            } else if value >= 0xC0 && value <= 0x24F, let folded = latinFold[Int(value - 0xC0)] {
                for byte in folded {
                    out.append(UInt32(byte))
                    if out.count >= limit { return }
                }
            } else {
                known = false
                break scan
            }
        }
        if known { return }
        out.removeAll(keepingCapacity: true)
        for letter in name {
            for scalar in foldCharacter(letter).unicodeScalars {
                out.append(scalar.value)
                if out.count >= limit { return }
            }
        }
    }
}
