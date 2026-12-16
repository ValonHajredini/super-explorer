using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>
/// The name under an icon: at most two lines and, when it is still too long, cut in the MIDDLE ("a-long-na…me.txt"), so the start
/// and the extension stay readable. Pure: the view says how many lines a text takes at its width.
/// </summary>
public static class NameFitting
{
    public const string Ellipsis = "…";

    /// <param name="lines">How many lines a text needs; more text never needs fewer.</param>
    public static string Fit(string name, int maxLines, Func<string, int> lines)
    {
        if (lines(name) <= maxLines) return name;
        // whole characters as a reader sees them: a surrogate pair or an emoji sequence is never split
        var starts = StringInfo.ParseCombiningCharacters(name);
        var count = starts.Length;
        string Candidate(int kept)
        {
            var tail = kept / 2;
            var head = kept - tail;
            var headEnd = head >= count ? name.Length : starts[head];
            var tailStart = tail == 0 ? name.Length : starts[count - tail];
            return name[..headEnd] + Ellipsis + name[tailStart..];
        }
        int low = 0, high = Math.Max(0, count - 1);
        while (low < high)
        {
            var middle = (low + high + 1) / 2;
            if (lines(Candidate(middle)) <= maxLines) low = middle;
            else high = middle - 1;
        }
        return Candidate(low);
    }
}
