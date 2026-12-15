using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// Type to select, in every view (Mac X14). The moment a folder is on screen, typing "home" selects the first name that starts
/// with it; when no name does, the NEAREST name is selected instead of nothing. This file is the pure part every view shares:
/// what a typed character is, the word being typed, and which item a word selects.
/// </summary>
public static class TypeSelect
{
    /// <summary>A pause this long ends the word: the next key starts a new one (Windows' own type-ahead pause is about one second).</summary>
    public const double Pause = 1.0;

    /// <summary>Only this many letters of what was typed count when no name starts with it.</summary>
    public const int NearestLetterLimit = 32;

    /// <summary>
    /// Is this what a key typed: a name's letters, digits and punctuation, and a space once a name is under way? Control
    /// characters are never part of a name. A leading space is peek's, not the start of a word.
    /// </summary>
    public static bool Accepts(string? characters, bool typing)
    {
        if (string.IsNullOrEmpty(characters)) return false;
        foreach (var c in characters)
        {
            if (c < 0x20 || c == 0x7F || (c >= 0x80 && c <= 0x9F)) return false;
            if (c == ' ' && !typing) return false;
        }
        return true;
    }
}

/// <summary>
/// The text typed so far. A key more than <see cref="TypeSelect.Pause"/> after the one before starts a new word. Time is a plain
/// number of seconds on any steady clock, so a test needs no clock.
/// </summary>
public sealed class TypeSelectBuffer
{
    private double? lastKey;

    public string Text { get; private set; } = "";

    /// <summary>Is a word under way at <paramref name="time"/>? While it is, a Space is part of the name.</summary>
    public bool IsTyping(double time) => Text.Length > 0 && lastKey is { } last && time - last <= TypeSelect.Pause;

    /// <summary>Adds what a key typed; returns the whole word to select by.</summary>
    public string Type(string characters, double time)
    {
        if (!IsTyping(time)) Text = "";
        Text += characters;
        lastKey = time;
        return Text;
    }

    public void Reset()
    {
        Text = "";
        lastKey = null;
    }
}

/// <summary>
/// One view's type-to-select: the buffer plus the narrowing (a word that grows by a letter is searched from where the shorter one
/// first matched, so 100,000 names are scanned once per word, not once per key).
/// </summary>
public sealed class TypeSelectSession
{
    private readonly TypeSelectBuffer buffer = new();
    private string narrowedWord = "";
    private int? narrowedFrom;
    private int narrowedVersion = -1;

    public string Word => buffer.Text;
    public bool IsTyping(double time) => buffer.IsTyping(time);

    /// <summary>The characters a key typed: the index of the name to select, or null (not a name's character, or nothing to select).</summary>
    /// <param name="version">Changes whenever the names change (a new list, a rename): the narrowing is then dropped.</param>
    public int? Type(string characters, double time, int count, Func<int, string> name, int version)
    {
        if (!TypeSelect.Accepts(characters, buffer.IsTyping(time))) return null;
        var word = buffer.Type(characters, time);
        var start = 0;
        if (narrowedFrom is { } from && narrowedVersion == version && word.StartsWith(narrowedWord, StringComparison.Ordinal)
            && word.Length > narrowedWord.Length)
            start = from;
        var result = NameFolding.NearestMatch(count, word, start, name);
        narrowedWord = word;
        narrowedFrom = result.FirstStart;
        narrowedVersion = version;
        return result.Index;
    }

    public void Reset()
    {
        buffer.Reset();
        narrowedFrom = null;
        narrowedWord = "";
    }
}

public static partial class NameFolding
{
    /// <summary>What was typed, folded once per search (not once per name).</summary>
    public sealed class Needle
    {
        internal readonly string Folded;
        /// <summary>The text as typed, composed and lower-cased: a name that starts with it spelt exactly so is the best match.</summary>
        internal readonly string Exact;

        public Needle(string typed)
        {
            Folded = Fold(typed);
            Exact = Composed(typed);
        }

        public bool IsEmpty => Folded.Length == 0;
    }

    /// <summary>Composed and lower-cased; a name with a lone surrogate (Windows allows one) cannot be normalised and stays as it is.</summary>
    private static string Composed(string text)
    {
        try { return text.Normalize(NormalizationForm.FormC).ToLowerInvariant(); }
        catch (ArgumentException) { return text.ToLowerInvariant(); }
    }

    /// <summary>
    /// Does <paramref name="name"/> start with what was typed, ignoring case, accents and Unicode form? The same answer as
    /// <c>Fold(name).StartsWith(Fold(typed))</c>, without folding all of the name.
    /// </summary>
    public static bool HasFoldedPrefix(string name, Needle needle)
    {
        var key = needle.Folded;
        if (key.Length == 0) return false;
        var matched = 0;
        for (var i = 0; i < name.Length;)
        {
            if (matched == key.Length) return true;
            var c = name[i];
            if (c < 0x80)
            {
                if ((c >= 'A' && c <= 'Z' ? (char)(c + 32) : c) != key[matched]) return false;
                matched++;
                i++;
                continue;
            }
            Rune.DecodeFromUtf16(name.AsSpan(i), out var rune, out var used);
            i += used;
            foreach (var piece in FoldRune(rune))
            {
                if (matched == key.Length) return true;
                if (piece != key[matched]) return false;
                matched++;
            }
        }
        return matched == key.Length;
    }

    /// <summary>
    /// The first name that starts with <paramref name="typed"/>, ignoring case, accents and Unicode form: "res" finds Résumé.pdf
    /// however it is stored. A name that starts with the prefix as typed, accents and all, wins over one that only matches without
    /// them. The scan starts at the top each time.
    /// </summary>
    public static int? FirstMatch(int count, string typed, Func<int, string> name) => ScanForPrefix(count, typed, 0, name).Hit;

    internal static (int? Hit, int? FirstStart) ScanForPrefix(int count, string typed, int start, Func<int, string> name)
    {
        var needle = new Needle(typed);
        if (needle.IsEmpty) return (null, null);
        int? loose = null;
        for (var i = Math.Max(0, start); i < count; i++)
        {
            var candidate = name(i);
            if (!HasFoldedPrefix(candidate, needle)) continue;
            if (Composed(candidate).StartsWith(needle.Exact, StringComparison.Ordinal))
                return (i, loose ?? i);
            loose ??= i;
        }
        return (loose, loose);
    }

    /// <summary>
    /// The item a typed word selects: <see cref="FirstMatch"/> when a name starts with it, else the NEAREST name, by these rules in
    /// order: (1) the name sharing the longest start with the typed text; (2) among those, the closest in spelling (Damerau /
    /// optimal string alignment distance between the typed text and the best-matching START of the name); (3) the alphabetical
    /// neighbour (the first that sorts at or after the text, else the last before it); (4) the one higher in the list.
    /// </summary>
    public static int? NearestMatch(int count, string typed, Func<int, string> name) => NearestMatch(count, typed, 0, name).Index;

    /// <summary>
    /// For a word typed one letter at a time: <paramref name="start"/> is the <c>FirstStart</c> of the shorter word's answer, so the
    /// rows above it are not looked at. <c>FirstStart</c> is where the next, longer word may start (null when no name starts with this one).
    /// </summary>
    public static (int? Index, int? FirstStart) NearestMatch(int count, string typed, int start, Func<int, string> name)
    {
        if (count <= 0) return (null, null);
        var scan = ScanForPrefix(count, typed, start, name);
        if (scan.Hit is { } hit) return (hit, scan.FirstStart);
        return (NearestByTheRules(count, typed, name), null);
    }

    private static int? NearestByTheRules(int count, string typed, Func<int, string> name)
    {
        var word = FoldedUnits(typed, TypeSelect.NearestLetterLimit);
        if (word.Length == 0) return null;
        var finder = new NearestFinder(word);
        for (var i = 0; i < count; i++) finder.Consider(i, name(i));
        return finder.BestIndex;
    }

    /// <summary>The name folded (as <see cref="Fold"/> does), at most <paramref name="limit"/> UTF-16 units of it.</summary>
    private static int[] FoldedUnits(string name, int limit)
    {
        var buffer = new int[limit];
        var length = FoldedUnits(name, limit, buffer);
        return buffer.AsSpan(0, length).ToArray();
    }

    private static int FoldedUnits(string name, int limit, int[] into)
    {
        var length = 0;
        for (var i = 0; i < name.Length;)
        {
            var c = name[i];
            if (c < 0x80)
            {
                into[length++] = c >= 'A' && c <= 'Z' ? c + 32 : c;
                i++;
                if (length >= limit) return length;
                continue;
            }
            Rune.DecodeFromUtf16(name.AsSpan(i), out var rune, out var used);
            i += used;
            foreach (var piece in FoldRune(rune))
            {
                into[length++] = piece;
                if (length >= limit) return length;
            }
        }
        return length;
    }

    private sealed class NearestFinder(int[] word)
    {
        private readonly int[] key = new int[word.Length + 3];
        private int keyLength;
        private int[] twoBack = [], previous = [], current = [];
        private int bestShared = -1, bestDistance;
        private int[] bestKey = [];
        private string bestName = "";

        public int? BestIndex { get; private set; }

        public void Consider(int index, string name)
        {
            keyLength = FoldedUnits(name, word.Length + 3, key);
            var shared = 0;
            while (shared < word.Length && shared < keyLength && key[shared] == word[shared]) shared++;
            if (BestIndex != null && shared < bestShared) return;
            var distance = NearestStartDistance();
            if (BestIndex != null && shared == bestShared)
            {
                if (distance > bestDistance) return;
                if (distance == bestDistance && !Beats(name)) return;
            }
            BestIndex = index;
            bestShared = shared;
            bestDistance = distance;
            bestKey = key.AsSpan(0, keyLength).ToArray();
            bestName = name;
        }

        /// <summary>The smallest Damerau distance (optimal string alignment) between the word and a start of the key of any length.</summary>
        private int NearestStartDistance()
        {
            var n = word.Length;
            var m = keyLength;
            if (previous.Length != m + 1)
            {
                twoBack = new int[m + 1];
                previous = new int[m + 1];
                current = new int[m + 1];
            }
            for (var j = 0; j <= m; j++) previous[j] = j;
            for (var i = 1; i <= n; i++)
            {
                current[0] = i;
                for (var col = 1; col <= m; col++)
                {
                    var cost = word[i - 1] == key[col - 1] ? 0 : 1;
                    var value = Math.Min(Math.Min(previous[col] + 1, current[col - 1] + 1), previous[col - 1] + cost);
                    if (i > 1 && col > 1 && word[i - 1] == key[col - 2] && word[i - 2] == key[col - 1])
                        value = Math.Min(value, twoBack[col - 2] + 1);
                    current[col] = value;
                }
                (twoBack, previous, current) = (previous, current, twoBack);
            }
            var best = int.MaxValue;
            for (var j = 0; j <= m; j++) best = Math.Min(best, previous[j]);
            return best;
        }

        private static int Compare(ReadOnlySpan<int> a, ReadOnlySpan<int> b) => a.SequenceCompareTo(b);

        /// <summary>
        /// Rules 3 and 4 for a name that ties the incumbent on how much it shares and how close it is in spelling: a name that sorts
        /// at or after the word beats any that sorts before it; among those after, the smallest; among those before, the largest;
        /// equal names: the one higher in the list (the incumbent, met first).
        /// </summary>
        private bool Beats(string name)
        {
            var mine = key.AsSpan(0, keyLength);
            var after = Compare(mine, word) >= 0;
            var incumbentAfter = Compare(bestKey, word) >= 0;
            if (after != incumbentAfter) return after;
            if (mine.SequenceEqual(bestKey))
            {
                // cut short at the same length: compare the whole names
                var whole = Fold(bestName);
                var own = Fold(name);
                if (own == whole) return false;
                return after ? string.CompareOrdinal(own, whole) < 0 : string.CompareOrdinal(whole, own) < 0;
            }
            return after ? Compare(mine, bestKey) < 0 : Compare(bestKey, mine) < 0;
        }
    }
}
