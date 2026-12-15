namespace SuperExplorer.Core;

/// <summary>
/// Which wording the status bar shows, decided from what the regions REALLY take, never from the window's width. The app measures
/// the natural width of every wording (left: full / short; right: full / short / hidden) and the bar's width, and asks
/// <see cref="Choose"/>; the answer depends on those numbers only, never on the wording now shown, so measuring cannot feed back
/// into itself.
/// <para>The regions are [left] [centre: the selection's path] [right]. The centre takes what the sides leave and shortens its
/// crumbs from the left, so what runs out first is the sides' wording: everything long while the path keeps
/// <see cref="CenterMinimum"/>; then the right side short; then the left side short; then the path squeezed to
/// <see cref="CenterFloor"/>; then the drive text is dropped (whatever else the right side holds, the icon-size slider, stays).</para>
/// </summary>
public static class StatusFit
{
    /// <summary>The room the path keeps before a side gives up its long wording: about "… › folder › name".</summary>
    public const double CenterMinimum = 200;
    /// <summary>The least a path is worth showing: below it the drive text goes before the path shrinks further.</summary>
    public const double CenterFloor = 120;
    /// <summary>Sub-pixel rounding slack, so a wording that "just" fits never gives way.</summary>
    public const double Slack = 0.5;

    public enum Left { Full, Short }

    /// <summary><see cref="Hidden"/>: the drive wording is dropped; anything else the region holds stays.</summary>
    public enum Right { Full, Short, Hidden }

    public readonly record struct Wording(Left Left, Right Right)
    {
        public static Wording Full => new(Left.Full, Right.Full);
    }

    /// <summary>The natural width (nothing cut) of each side with each wording.</summary>
    public readonly record struct Widths(double LeftFull, double LeftShort, double RightFull, double RightShort, double RightHidden)
    {
        public double Of(Left wording) => wording == StatusFit.Left.Full ? LeftFull : LeftShort;

        public double Of(Right wording) => wording switch
        {
            StatusFit.Right.Full => RightFull,
            StatusFit.Right.Short => RightShort,
            _ => RightHidden,
        };
    }

    /// <summary>
    /// The wording that fits. <paramref name="bar"/> is the bar's content width, <paramref name="gap"/> the space between two regions
    /// (there are two), <paramref name="centerUsed"/> whether the centre shows a path and so wants <see cref="CenterMinimum"/>.
    /// </summary>
    public static Wording Choose(double bar, double gap, Widths widths, bool centerUsed)
    {
        var centre = centerUsed ? CenterMinimum : 0;
        var floor = centerUsed ? CenterFloor : 0;
        bool Fits(Wording w, double room) => widths.Of(w.Left) + 2 * gap + room + widths.Of(w.Right) <= bar + Slack;
        ReadOnlySpan<(Wording Wording, double Room)> ladder =
        [
            (new(Left.Full, Right.Full), centre),
            (new(Left.Full, Right.Short), centre),
            (new(Left.Short, Right.Short), centre),
            (new(Left.Short, Right.Short), floor),
        ];
        foreach (var (wording, room) in ladder)
            if (Fits(wording, room)) return wording;
        return new Wording(Left.Short, Right.Hidden);
    }
}
