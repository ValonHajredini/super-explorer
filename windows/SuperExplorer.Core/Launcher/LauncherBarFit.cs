namespace SuperExplorer.Core;

/// <summary>
/// How the "Open here" bar fits the width it has (a pane of a split window can be narrow). It gives way the way a toolbar does, one
/// step at a time, and never clips or overlaps: names → the origin text is cut and then leaves → icons only → the buttons that still do
/// not fit go into a » menu ("Add app" first, then the apps from the end) → with no room even for the title and », the title leaves.
/// Pure: the view measures its pieces and lays out what this says.
/// </summary>
public static class LauncherBarFit
{
    public enum Style { Full, Icons }

    /// <summary>What the view measured, in device-independent pixels.</summary>
    public sealed record Pieces(
        double Title, IReadOnlyList<double> ChipsFull, IReadOnlyList<double> ChipsIcon, double AddFull, double AddIcon, double Overflow,
        double Origin, double OriginMinimum = 96, double Spacing = 6, double Gap = 8);

    public sealed record Plan(Style Style, bool ShowsTitle, int VisibleChips, bool ShowsAdd, bool ShowsOverflow, double OriginWidth);

    private static double Run(IEnumerable<double> widths, double spacing)
    {
        var list = widths.ToList();
        return list.Sum() + spacing * Math.Max(0, list.Count - 1);
    }

    public static Plan MakePlan(double available, Pieces p)
    {
        var count = Math.Min(p.ChipsFull.Count, p.ChipsIcon.Count);
        var lead = p.Title + p.Gap;
        // 1–2: names, and as much of the origin as there is room for
        var full = lead + Run(p.ChipsFull.Take(count).Append(p.AddFull), p.Spacing);
        if (full <= available)
        {
            var rest = available - full - p.Gap;
            var origin = p.Origin <= 0 ? 0 : rest >= p.Origin ? p.Origin : rest >= Math.Min(p.Origin, p.OriginMinimum) ? rest : 0;
            return new Plan(Style.Full, true, count, true, false, origin);
        }
        // 3: icons only
        var icons = p.ChipsIcon.Take(count).ToList();
        if (lead + Run(icons.Append(p.AddIcon), p.Spacing) <= available) return new Plan(Style.Icons, true, count, true, false, 0);
        // 4–5: as many icons as fit beside the » button; the title goes when not even » fits beside it
        int? Fitting(double start)
        {
            if (start + p.Overflow > available) return null;
            var shown = 0;
            while (shown < count && start + Run(icons.Take(shown + 1).Append(p.Overflow), p.Spacing) <= available) shown++;
            return shown;
        }
        if (Fitting(lead) is { } n) return new Plan(Style.Icons, true, n, false, true, 0);
        return new Plan(Style.Icons, false, Fitting(0) ?? 0, false, true, 0);
    }
}
