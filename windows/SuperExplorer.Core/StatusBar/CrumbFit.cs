namespace SuperExplorer.Core;

public static class CrumbFit
{
    public const double Slack = 0.5;

    /// <summary>
    /// How many leading items of the path to put behind a "…" so the rest fits in <paramref name="available"/>:
    /// "C: › Users › me › Projects › notes.md" becomes "… › Projects › notes.md". Items go from the LEFT (the drive first) and the
    /// last two — the folder the selection is in and the selection itself — always stay (the view cuts them with an ellipsis if even
    /// they are too wide).
    /// </summary>
    /// <param name="widths">Each item's natural width with its separator, the selection's name last.</param>
    /// <param name="gap">The space between two items.</param>
    /// <param name="ellipsis">The width of the "…" item with its separator.</param>
    /// <returns>0 when everything fits (no "…" at all), at most <c>widths.Count - 2</c>.</returns>
    public static int HiddenCount(IReadOnlyList<double> widths, double available, double gap, double ellipsis)
    {
        var n = widths.Count;
        if (n <= 2) return 0;
        double Tail(int from)
        {
            var sum = gap * (n - from - 1);
            for (var i = from; i < n; i++) sum += widths[i];
            return sum;
        }
        if (Tail(0) <= available + Slack) return 0;
        for (var from = 1; from <= n - 2; from++)
            if (ellipsis + gap + Tail(from) <= available + Slack) return from;
        return n - 2;
    }
}
