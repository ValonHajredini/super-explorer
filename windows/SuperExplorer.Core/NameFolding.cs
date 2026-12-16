using System.Globalization;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>A stretch of a name, in UTF-16 units of the ORIGINAL text.</summary>
public readonly record struct TextRange(int Start, int Length)
{
    public int End => Start + Length;
}

/// <summary>
/// The one way the app compares names for searching: case- and accent-insensitive ("resume" finds "Résumé", composed or
/// decomposed), ß = ss, æ = ae, ø = o, ł = l. <see cref="Fold"/> makes the key; <see cref="MatchRanges"/> says where in the
/// original text a needle matched, so a view can highlight it. Pure and allocation-light for plain ASCII names.
/// </summary>
public static partial class NameFolding
{
    /// <summary>What a rune turns into: nothing for a combining mark, "ss" for ß, its lower-case letter without accents otherwise.</summary>
    internal static string FoldRune(Rune rune)
    {
        if (rune.IsAscii) return char.ToLowerInvariant((char)rune.Value).ToString();
        switch (rune.Value)
        {
            case 0x00DF or 0x1E9E: return "ss";
            case 0x00E6 or 0x00C6: return "ae";
            case 0x0153 or 0x0152: return "oe";
            case 0x00F8 or 0x00D8: return "o";
            case 0x0142 or 0x0141: return "l";
            case 0x0111 or 0x0110 or 0x00F0 or 0x00D0: return "d";
            case 0x0131: return "i";
        }
        var text = rune.ToString();
        var decomposed = text.Normalize(NormalizationForm.FormKD);
        var result = new StringBuilder(decomposed.Length);
        foreach (var c in decomposed)
        {
            var category = CharUnicodeInfo.GetUnicodeCategory(c);
            if (category is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark) continue;
            result.Append(char.ToLowerInvariant(c));
        }
        return result.ToString();
    }

    private static bool IsPlainAscii(string text)
    {
        foreach (var c in text)
            if (c >= 0x80) return false;
        return true;
    }

    /// <summary>The comparison key of a text: folded as described on the class.</summary>
    public static string Fold(string text)
    {
        if (IsPlainAscii(text)) return text.ToLowerInvariant();
        var result = new StringBuilder(text.Length);
        foreach (var rune in text.EnumerateRunes()) result.Append(FoldRune(rune));
        return result.ToString();
    }

    /// <summary>Does <paramref name="text"/> contain <paramref name="needle"/>, ignoring case and accents?</summary>
    public static bool Contains(string text, string needle) => new NameMatcher(needle).Matches(text);

    /// <summary>
    /// Where <paramref name="needle"/> occurs in <paramref name="text"/>, as ranges of the original text (not overlapping, left to
    /// right). A combining mark after a matched letter belongs to the match.
    /// </summary>
    public static IReadOnlyList<TextRange> MatchRanges(string needle, string text)
    {
        var key = Fold(needle);
        if (key.Length == 0 || text.Length == 0) return [];
        // one folded unit → the stretch of the original it came from
        var folded = new StringBuilder(text.Length);
        var starts = new List<int>(text.Length);
        var ends = new List<int>(text.Length);
        var at = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            var piece = FoldRune(rune);
            var next = at + rune.Utf16SequenceLength;
            if (piece.Length == 0)
            {
                if (ends.Count > 0) ends[^1] = next; // a mark rides along with the letter before it
            }
            else
            {
                foreach (var c in piece)
                {
                    folded.Append(c);
                    starts.Add(at);
                    ends.Add(next);
                }
            }
            at = next;
        }
        var found = new List<TextRange>();
        var text2 = folded.ToString();
        for (var from = 0; from <= text2.Length - key.Length;)
        {
            var index = text2.IndexOf(key, from, StringComparison.Ordinal);
            if (index < 0) break;
            var start = starts[index];
            var end = ends[index + key.Length - 1];
            // a match that begins or ends inside one original letter (ß for "s") covers that whole letter
            if (found.Count > 0 && start < found[^1].End) start = found[^1].End;
            if (end > start) found.Add(new TextRange(start, end - start));
            from = index + key.Length;
        }
        return found;
    }
}

/// <summary>A needle prepared once, asked of many names: plain ASCII names are compared without making a folded copy.</summary>
public sealed class NameMatcher
{
    private readonly string key;
    private readonly bool asciiKey;

    public NameMatcher(string needle)
    {
        key = NameFolding.Fold(needle);
        asciiKey = key.All(c => c < 0x80);
    }

    /// <summary>An empty needle matches nothing (an empty search shows no results).</summary>
    public bool IsEmpty => key.Length == 0;

    public bool Matches(string name)
    {
        if (key.Length == 0) return false;
        if (asciiKey)
        {
            var plain = true;
            foreach (var c in name)
                if (c >= 0x80) { plain = false; break; }
            if (plain) return name.Contains(key, StringComparison.OrdinalIgnoreCase);
        }
        return NameFolding.Fold(name).Contains(key, StringComparison.Ordinal);
    }
}
