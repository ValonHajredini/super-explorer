using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>
/// Fuzzy subsequence matching for the command palette. A query matches a text when its letters appear in it in order (not necessarily
/// next to each other), ignoring case, accents and Unicode form ("ubers" finds "Übersicht"). Of all the ways to place the letters the
/// best-scoring one wins, so the letters highlighted are the ones that earned the score: a letter at the very start, right after a
/// separator or at a camelCase / number hump earns a bonus (a prefix ranks first, then word starts); letters that follow each other
/// earn a bonus, skipped letters cost a little, a match that starts late costs a little. A query of several words ("new fol") must
/// match every word; each word is placed on its own. Offsets are in text elements (what a person sees as one letter).
/// </summary>
public static class FuzzyMatch
{
    /// <param name="Score">Higher is better; only meaningful between matches of the same query.</param>
    /// <param name="Indices">Offsets (in text elements of the original) of the matched letters, ascending, without repeats.</param>
    public sealed record Result(int Score, IReadOnlyList<int> Indices);

    private const int MatchScore = 16, PrefixBonus = 10, BoundaryBonus = 8, CamelBonus = 6, ConsecutiveBonus = 4;
    private const int GapStart = -3, GapExtend = -1, Leading = -1, LeadingCap = 6;
    private const int None = int.MinValue / 2;

    private static readonly HashSet<string> Separators =
        [" ", "/", "\\", "-", "_", ".", ",", ":", ";", "(", ")", "[", "]", "·", "▸", ">", "›", "“", "”"];

    /// <summary>The text as the elements a person reads (a letter with its accent is one, composed or not).</summary>
    public static string[] Elements(string text)
    {
        var list = new List<string>(text.Length);
        var e = StringInfo.GetTextElementEnumerator(text);
        while (e.MoveNext()) list.Add((string)e.Current);
        return [.. list];
    }

    /// <summary>Is the element at <paramref name="offset"/> the start of the text or of a word in it (it follows a separator)?</summary>
    public static bool IsWordStart(IReadOnlyList<string> text, int offset) =>
        offset == 0 || (offset > 0 && offset <= text.Count && Separators.Contains(text[offset - 1]));

    /// <summary>The words of a query (split on white space).</summary>
    public static IReadOnlyList<string> Words(string query) => query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);

    /// <summary>Every word of <paramref name="query"/> against <paramref name="text"/>, or null when one of them is not there. An empty query matches with no highlight.</summary>
    public static Result? Match(string query, string text)
    {
        var score = 0;
        var marked = new SortedSet<int>();
        var candidate = new Candidate(text);
        foreach (var word in Words(query))
        {
            if (candidate.Match(NameFolding.Fold(word)) is not { } hit) return null;
            score += hit.Score;
            marked.UnionWith(hit.Indices);
        }
        return new Result(score, [.. marked]);
    }

    /// <summary>One word (no spaces) against <paramref name="text"/>, or null.</summary>
    public static Result? Word(string word, string text) => new Candidate(text).Match(NameFolding.Fold(word));

    /// <summary>The marked elements as stretches of the original string (UTF-16 units), neighbours merged: what a view makes bold.</summary>
    public static IReadOnlyList<TextRange> Ranges(string text, IEnumerable<int> indices)
    {
        var elements = Elements(text);
        var starts = new int[elements.Length + 1];
        for (var i = 0; i < elements.Length; i++) starts[i + 1] = starts[i] + elements[i].Length;
        var ranges = new List<TextRange>();
        foreach (var index in indices.Order())
        {
            if (index < 0 || index >= elements.Length) continue;
            if (ranges.Count > 0 && ranges[^1].End == starts[index])
                ranges[^1] = new TextRange(ranges[^1].Start, ranges[^1].Length + elements[index].Length);
            else ranges.Add(new TextRange(starts[index], elements[index].Length));
        }
        return ranges;
    }

    /// <summary>A text prepared for matching: folded, each folded letter remembering the element it came from (ß folds to two).</summary>
    public sealed class Candidate
    {
        private readonly string[] original;
        private readonly char[] folded;
        private readonly int[] origin;

        public Candidate(string text)
        {
            original = Elements(text);
            var letters = new List<char>(text.Length);
            var from = new List<int>(text.Length);
            for (var offset = 0; offset < original.Length; offset++)
                foreach (var c in NameFolding.Fold(original[offset]))
                {
                    letters.Add(c);
                    from.Add(offset);
                }
            folded = [.. letters];
            origin = [.. from];
        }

        /// <summary><paramref name="query"/> must be folded already (<see cref="NameFolding.Fold"/>).</summary>
        public Result? Match(string query)
        {
            int m = query.Length, n = folded.Length;
            if (m == 0) return new Result(0, []);
            if (m > n) return null;

            // cheap rejection: most candidates fail here without any scoring
            var at = 0;
            foreach (var letter in query)
            {
                while (at < n && folded[at] != letter) at++;
                if (at >= n) return null;
                at++;
            }

            // best[i * n + j]: the best score with query[i] matched at folded[j]; from: where query[i - 1] was matched for it
            var best = new int[m * n];
            var back = new int[m * n];
            Array.Fill(best, None);
            Array.Fill(back, -1);
            var bonus = new int[n];
            for (var j = 0; j < n; j++) bonus[j] = BonusAt(j);
            for (var i = 0; i < m; i++)
            {
                var run = None; // the best (score + gap cost) over matches of query[i - 1] at least two letters back
                var runAt = -1;
                for (var j = 0; j < n; j++)
                {
                    if (i > 0)
                    {
                        if (run > None) run += GapExtend;
                        if (j >= 2 && best[(i - 1) * n + j - 2] > None)
                        {
                            var candidate = best[(i - 1) * n + j - 2] + GapStart;
                            if (candidate > run)
                            {
                                run = candidate;
                                runAt = j - 2;
                            }
                        }
                    }
                    if (folded[j] != query[i]) continue;
                    var baseScore = MatchScore + bonus[j];
                    if (i == 0)
                    {
                        best[j] = baseScore + Leading * Math.Min(j, LeadingCap);
                        continue;
                    }
                    var top = None;
                    var via = -1;
                    if (j > 0 && best[(i - 1) * n + j - 1] > None)
                    {
                        top = best[(i - 1) * n + j - 1] + ConsecutiveBonus;
                        via = j - 1;
                    }
                    if (run > top)
                    {
                        top = run;
                        via = runAt;
                    }
                    if (top > None)
                    {
                        best[i * n + j] = baseScore + top;
                        back[i * n + j] = via;
                    }
                }
            }

            var end = -1;
            var score = None;
            for (var j = 0; j < n; j++)
                if (best[(m - 1) * n + j] > score)
                {
                    score = best[(m - 1) * n + j];
                    end = j;
                }
            if (end < 0) return null;
            var indices = new List<int>();
            var cursor = end;
            for (var i = m - 1; i >= 0; i--)
            {
                var offset = this.origin[cursor];
                if (indices.Count == 0 || indices[^1] != offset) indices.Add(offset);
                cursor = back[i * n + cursor];
            }
            indices.Reverse();
            return new Result(score, indices);
        }

        private int BonusAt(int j)
        {
            var offset = origin[j];
            // the second half of a letter that folds to two (ß) is in the middle of nothing
            if (j > 0 && origin[j - 1] == offset) return 0;
            if (offset == 0) return PrefixBonus;
            var previous = original[offset - 1];
            var current = original[offset];
            if (Separators.Contains(previous)) return BoundaryBonus;
            if (char.IsLower(previous[0]) && char.IsUpper(current[0])) return CamelBonus;
            if (!char.IsDigit(previous[0]) && char.IsDigit(current[0])) return CamelBonus;
            return 0;
        }
    }
}
