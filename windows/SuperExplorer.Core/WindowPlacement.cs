namespace SuperExplorer.Core;

/// <summary>A window or screen rectangle in Windows screen coordinates: origin top-left of the primary display, y down, pixels.</summary>
public sealed record WindowFrame(double X, double Y, double Width, double Height)
{
    public double Right => X + Width;
    public double Bottom => Y + Height;

    /// <summary>Real numbers and a size (a damaged file must never make a window of NaN × NaN).</summary>
    public bool IsUsable =>
        double.IsFinite(X) && double.IsFinite(Y) && double.IsFinite(Width) && double.IsFinite(Height) && Width > 0 && Height > 0
        && Math.Abs(X) < 1e7 && Math.Abs(Y) < 1e7 && Width < 1e7 && Height < 1e7;
}

/// <summary>
/// Where a restored or new window goes (the Mac's WindowPlacement, turned upside down). <c>screens</c> are the work areas of the
/// connected displays, the primary one first.
/// </summary>
public static class WindowPlacement
{
    /// <summary>The strip at the top that must stay reachable: the tabs' row, which moves the window.</summary>
    public const double GrabHeight = 40;
    public const double GrabWidth = 160;
    public const double CascadeStep = 32;
    public const double MinWidth = 640, MinHeight = 400;
    private const double NewWindowMargin = 20;

    /// <summary>
    /// A frame whose top strip is on a connected screen stays where it is, only shrunk to fit that screen. One that is nowhere (its
    /// display is gone) is centred on the primary screen, shrunk to fit, and cascaded when several had to move.
    /// </summary>
    public static WindowFrame Place(WindowFrame saved, IReadOnlyList<WindowFrame> screens, int cascadeIndex = 0)
    {
        if (screens.Count == 0) return saved;
        if (!saved.IsUsable) return Centred(1100, 700, screens[0], cascadeIndex);
        return ReachableScreen(saved, screens) is { } screen ? Fit(saved, screen) : Centred(saved.Width, saved.Height, screens[0], cascadeIndex);
    }

    /// <summary>The screen holding most of the window's top strip, if it holds enough to take hold of.</summary>
    public static WindowFrame? ReachableScreen(WindowFrame frame, IReadOnlyList<WindowFrame> screens)
    {
        var strip = frame with { Height = Math.Min(GrabHeight, frame.Height) };
        WindowFrame? best = null;
        var area = 0.0;
        foreach (var screen in screens)
        {
            var w = Math.Min(strip.Right, screen.Right) - Math.Max(strip.X, screen.X);
            var h = Math.Min(strip.Bottom, screen.Bottom) - Math.Max(strip.Y, screen.Y);
            if (w < Math.Min(GrabWidth, frame.Width) || h < Math.Min(24, strip.Height)) continue;
            if (best == null || w * h > area) (best, area) = (screen, w * h);
        }
        return best;
    }

    private static double Clamped(double size, double room, double min) => Math.Max(Math.Min(size, room), Math.Min(min, room));

    private static WindowFrame Fit(WindowFrame frame, WindowFrame screen)
    {
        var f = frame with { Width = Clamped(frame.Width, screen.Width, MinWidth), Height = Clamped(frame.Height, screen.Height, MinHeight) };
        // the tabs must not hide above the screen's top
        return f.Y < screen.Y ? f with { Y = screen.Y } : f;
    }

    private static WindowFrame Centred(double width, double height, WindowFrame screen, int cascadeIndex)
    {
        var w = Clamped(width, screen.Width, MinWidth);
        var h = Clamped(height, screen.Height, MinHeight);
        var f = new WindowFrame(screen.X + (screen.Width - w) / 2, screen.Y + (screen.Height - h) / 2, w, h);
        return cascadeIndex > 0 ? Cascaded(f, screen, cascadeIndex) : f;
    }

    /// <summary>A brand-new window's size: the preferred one, shrunk to what the screen leaves.</summary>
    public static (double Width, double Height) NewWindowSize(double width, double height, WindowFrame screen) =>
        // never under the minimum, unless the display itself is smaller
        (Math.Max(Math.Min(width, screen.Width - 2 * NewWindowMargin), Math.Min(MinWidth, screen.Width)),
         Math.Max(Math.Min(height, screen.Height - 2 * NewWindowMargin), Math.Min(MinHeight, screen.Height)));

    /// <summary>
    /// A new window opened from the one at <paramref name="source"/>: cascaded from it while there is room. A window that fills the
    /// screen leaves none, so the new one gets its own size, centred over it.
    /// </summary>
    public static WindowFrame NewWindow(WindowFrame source, WindowFrame screen, double preferredWidth, double preferredHeight)
    {
        if (source.Width + CascadeStep <= screen.Width && source.Height + CascadeStep <= screen.Height) return Cascaded(source, screen);
        var (w, h) = NewWindowSize(preferredWidth, preferredHeight, screen);
        var x = source.X + (source.Width - w) / 2;
        var y = source.Y + (source.Height - h) / 2;
        return new WindowFrame(Math.Max(screen.X, Math.Min(x, screen.Right - w)), Math.Max(screen.Y, Math.Min(y, screen.Bottom - h)), w, h);
    }

    /// <summary>Moved down and right, wrapping back to the screen's top-left corner when it would leave the screen.</summary>
    public static WindowFrame Cascaded(WindowFrame frame, WindowFrame screen, int steps = 1)
    {
        var f = frame;
        for (var i = 0; i < steps; i++)
        {
            var next = f with { X = f.X + CascadeStep, Y = f.Y + CascadeStep };
            if (next.Right <= screen.Right && next.Bottom <= screen.Bottom) f = next;
            else
            {
                f = f with { X = screen.X + CascadeStep, Y = screen.Y + CascadeStep };
                if (f.Bottom > screen.Bottom) f = f with { Y = screen.Y };
            }
        }
        return f;
    }
}
