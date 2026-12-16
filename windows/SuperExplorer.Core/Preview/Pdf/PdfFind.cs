using System.Globalization;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>One match of "Find in PDF": the page (0-based) and its number among the matches of that page.</summary>
public readonly record struct PdfMatch(int Page, int Index);

/// <summary>Finding a word in the text of the pages: case, accents and width ignored, a line break counts as a space.</summary>
public static class PdfFind
{
    /// <summary>Runs of white space (a line break too) become one space, so a phrase that wraps still matches.</summary>
    public static string NormalizeSpace(string text)
    {
        var builder = new StringBuilder(text.Length);
        var space = false;
        foreach (var c in text)
        {
            if (char.IsWhiteSpace(c)) { space = true; continue; }
            if (space && builder.Length > 0) builder.Append(' ');
            space = false;
            builder.Append(c);
        }
        return builder.ToString();
    }

    private const CompareOptions Loose = CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace | CompareOptions.IgnoreWidth | CompareOptions.IgnoreKanaType;

    /// <summary>How many times <paramref name="query"/> occurs in <paramref name="pageText"/> (never more than <paramref name="limit"/>).</summary>
    public static int Count(string pageText, string query, int limit = int.MaxValue)
    {
        var needle = NormalizeSpace(query.Trim());
        if (needle.Length == 0) return 0;
        var hay = NormalizeSpace(pageText);
        var count = 0;
        var at = 0;
        var compare = CultureInfo.InvariantCulture.CompareInfo;
        while (at < hay.Length && count < limit)
        {
            var found = compare.IndexOf(hay.AsSpan(at), needle.AsSpan(), Loose, out var length);
            if (found < 0) break;
            count++;
            at += found + Math.Max(1, length);
        }
        return count;
    }

    /// <summary>
    /// Looks at the pages in order and reports every match through <paramref name="found"/>, which answers false to stop (the cap).
    /// Blocking: run it off the UI thread; a cancelled token ends it between pages. Returns false when it was stopped by the callback.
    /// </summary>
    public static bool Run(int pageCount, Func<int, string> textOf, string query, Func<PdfMatch, bool> found, CancellationToken cancellation)
    {
        for (var page = 0; page < pageCount; page++)
        {
            cancellation.ThrowIfCancellationRequested();
            var n = Count(textOf(page), query, PdfFindState.MaxMatches + 1);
            for (var i = 0; i < n; i++)
                if (!found(new PdfMatch(page, i))) return false;
        }
        return true;
    }
}

/// <summary>Where a link of a page lies on the drawn page.</summary>
public static class PdfGeometry
{
    /// <summary>
    /// A rectangle in the page's own space (points, y up) as fractions of the drawn page (0…1, y down, left / top / right / bottom),
    /// with the page's /Rotate (clockwise) and box applied. Clamped to the page.
    /// </summary>
    public static (double Left, double Top, double Right, double Bottom) ToDisplay(PdfPageInfo page, double left, double bottom, double right, double top)
    {
        if (page.Width <= 0 || page.Height <= 0) return (0, 0, 0, 0);
        (double X, double Y) Corner(double x, double y)
        {
            var u = (x - page.Left) / page.Width;
            var v = (y - page.Bottom) / page.Height;
            return page.Rotate switch
            {
                90 => (v, u),
                180 => (1 - u, v),
                270 => (1 - v, 1 - u),
                _ => (u, 1 - v),
            };
        }
        var a = Corner(left, bottom);
        var b = Corner(right, top);
        static double C(double x) => Math.Clamp(x, 0, 1);
        return (C(Math.Min(a.X, b.X)), C(Math.Min(a.Y, b.Y)), C(Math.Max(a.X, b.X)), C(Math.Max(a.Y, b.Y)));
    }
}
