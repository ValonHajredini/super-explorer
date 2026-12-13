import Foundation

/// Fuzzy subsequence matching for the command palette (Hap's E17.1). A query matches a text when its letters appear in it in
/// order (not necessarily next to each other), ignoring case, accents and Unicode form ("ubers" finds "Übersicht"). Of all the
/// ways to place the letters the best-scoring one wins, so the letters highlighted are the ones that earned the score:
///
/// - a letter at the very start of the text, right after a separator or at a camelCase / number hump earns a bonus (a prefix
///   ranks first, then word starts);
/// - letters that follow each other earn a bonus, skipped letters cost a little;
/// - a match that starts late costs a little.
///
/// A query of several words ("new fol") must match every word; each word is placed on its own.
public enum FuzzyMatch {
    public struct Result: Equatable, Sendable {
        /// Higher is better; only meaningful between matches of the same query.
        public var score: Int
        /// Offsets (in `Character`s of the original text) of the matched letters, ascending, without repeats.
        public var indices: [Int]

        public init(score: Int, indices: [Int]) {
            self.score = score
            self.indices = indices
        }
    }

    private static let matchScore = 16
    private static let prefixBonus = 10
    private static let boundaryBonus = 8
    private static let camelBonus = 6
    private static let consecutiveBonus = 4
    private static let gapStart = -3
    private static let gapExtend = -1
    /// Cost per skipped letter in front of the first match, up to `leadingCap` letters.
    private static let leading = -1
    private static let leadingCap = 6
    private static let none = Int.min / 2

    private static let separators: Set<Character> = [" ", "/", "-", "_", ".", ",", ":", ";", "(", ")", "[", "]", "·", "▸", "“", "”"]

    /// Is the character at `offset` the start of the text or of a word in it (it follows a separator)?
    public static func isWordStart(_ text: [Character], at offset: Int) -> Bool {
        offset == 0 || (offset > 0 && offset <= text.count && separators.contains(text[offset - 1]))
    }

    /// The words of a query (split on white space).
    public static func words(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Every word of `query` against `text`, or nil when one of them is not there. An empty query matches with no highlight.
    public static func match(_ query: String, in text: String) -> Result? {
        var total = Result(score: 0, indices: [])
        var marked = Set<Int>()
        for word in words(query) {
            guard let hit = Self.word(word, in: text) else { return nil }
            total.score += hit.score
            marked.formUnion(hit.indices)
        }
        total.indices = marked.sorted()
        return total
    }

    /// One word (no spaces) against `text`, or nil.
    public static func word(_ word: String, in text: String) -> Result? {
        Candidate(text).match(Array(NameFolding.fold(word)))
    }

    /// A text prepared for matching: folded letter by letter, each folded letter remembering the character it came from (ß folds
    /// to two). Prepared once, matched against every word of every query.
    public struct Candidate: Sendable {
        private let original: [Character]
        private let folded: [Character]
        private let origin: [Int]

        public init(_ text: String) {
            let original = Array(text)
            var folded: [Character] = []
            var origin: [Int] = []
            folded.reserveCapacity(original.count)
            origin.reserveCapacity(original.count)
            for (offset, character) in original.enumerated() {
                if character.isASCII {
                    folded.append(Character(character.lowercased()))
                    origin.append(offset)
                } else {
                    for piece in NameFolding.foldCharacter(character) {
                        folded.append(piece)
                        origin.append(offset)
                    }
                }
            }
            self.original = original
            self.folded = folded
            self.origin = origin
        }

        /// `query` must be folded already (`NameFolding.fold`).
        public func match(_ query: [Character]) -> Result? {
            let m = query.count, n = folded.count
            if m == 0 { return Result(score: 0, indices: []) }
            if m > n { return nil }

            // cheap rejection: most candidates fail here without any scoring
            var at = 0
            for letter in query {
                while at < n, folded[at] != letter { at += 1 }
                if at >= n { return nil }
                at += 1
            }

            // best[i * n + j]: the best score with query[i] matched at folded[j]; from: where query[i - 1] was matched for it
            var best = [Int](repeating: FuzzyMatch.none, count: m * n)
            var from = [Int](repeating: -1, count: m * n)
            let bonus = (0..<n).map { bonus(at: $0) }
            for i in 0..<m {
                var run = FuzzyMatch.none  // the best (score + gap cost) over matches of query[i - 1] at least two letters back
                var runAt = -1
                for j in 0..<n {
                    if i > 0 {
                        if run > FuzzyMatch.none { run += FuzzyMatch.gapExtend }
                        if j >= 2, best[(i - 1) * n + j - 2] > FuzzyMatch.none {
                            let candidate = best[(i - 1) * n + j - 2] + FuzzyMatch.gapStart
                            if candidate > run {
                                run = candidate
                                runAt = j - 2
                            }
                        }
                    }
                    if folded[j] != query[i] { continue }
                    let base = FuzzyMatch.matchScore + bonus[j]
                    if i == 0 {
                        best[j] = base + FuzzyMatch.leading * min(j, FuzzyMatch.leadingCap)
                        continue
                    }
                    var top = FuzzyMatch.none
                    var back = -1
                    if j > 0, best[(i - 1) * n + j - 1] > FuzzyMatch.none {
                        top = best[(i - 1) * n + j - 1] + FuzzyMatch.consecutiveBonus
                        back = j - 1
                    }
                    if run > top {
                        top = run
                        back = runAt
                    }
                    if top > FuzzyMatch.none {
                        best[i * n + j] = base + top
                        from[i * n + j] = back
                    }
                }
            }

            var end = -1
            var score = FuzzyMatch.none
            for j in 0..<n where best[(m - 1) * n + j] > score {
                score = best[(m - 1) * n + j]
                end = j
            }
            guard end >= 0 else { return nil }
            var indices: [Int] = []
            var j = end
            for i in stride(from: m - 1, through: 0, by: -1) {
                let offset = origin[j]
                if indices.last != offset { indices.append(offset) }
                j = from[i * n + j]
            }
            return Result(score: score, indices: indices.reversed())
        }

        private func bonus(at j: Int) -> Int {
            let offset = origin[j]
            // the second half of a letter that folds to two (ß) is in the middle of nothing
            if j > 0, origin[j - 1] == offset { return 0 }
            if offset == 0 { return FuzzyMatch.prefixBonus }
            let previous = original[offset - 1], current = original[offset]
            if FuzzyMatch.separators.contains(previous) { return FuzzyMatch.boundaryBonus }
            if previous.isLowercase, current.isUppercase { return FuzzyMatch.camelBonus }
            if !previous.isNumber, current.isNumber { return FuzzyMatch.camelBonus }
            return 0
        }
    }
}
