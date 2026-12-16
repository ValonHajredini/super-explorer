using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// The pure rules of the PDF preview (the Mac's <c>PDFPreview</c> and <c>PDFFindState</c>): which files are PDFs, the words of the page
/// label and the find counter, which page is "current", the zoom steps and — the one that matters — which links may open.
/// </summary>
public static class PdfPreview
{
    public static bool IsPdf(string extension) => extension.TrimStart('.').Equals("pdf", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// A file up to this size is read into memory once (off the UI thread) and shown from those bytes, so a PDF that is rewritten in
    /// place never changes under the viewer. A bigger one is opened by path and read page by page: it is never read whole.
    /// </summary>
    public const long InMemoryLimit = 48L * 1024 * 1024;

    public static string PageLabel(int page, int count) => $"Page {ClampPage(page, count)} of {Math.Max(count, 1)}";

    /// <summary>A page number (1-based) inside 1 … count (1 for an empty document).</summary>
    public static int ClampPage(int page, int count) => Math.Min(Math.Max(1, page), Math.Max(1, count));

    /// <summary>Where a page lies in the viewport, top to bottom (one vertical axis: the rule only compares lengths).</summary>
    public readonly record struct PageExtent(int Page, double Top, double Bottom);

    /// <summary>
    /// The page "Page N of M" names after a scroll or a jump: the page we are on while it is fully in view, otherwise the one that
    /// fills most of the view (the first of two equals), so at the very end of a document the last page wins over the sliver of the one above.
    /// </summary>
    public static int CurrentPage(int current, IEnumerable<PageExtent> extents, double viewTop, double viewBottom, int count)
    {
        int? best = null;
        var bestShown = 0.0;
        foreach (var extent in extents)
        {
            var shown = Math.Min(extent.Bottom, viewBottom) - Math.Max(extent.Top, viewTop);
            if (shown <= 0) continue;
            if (extent.Page == current && extent.Top >= viewTop - 1 && extent.Bottom <= viewBottom + 1) return current;
            if (shown > bestShown)
            {
                best = extent.Page;
                bestShown = shown;
            }
        }
        return ClampPage(best ?? current, count);
    }

    // MARK: links

    /// <summary>A web address longer than this is not opened (a megabyte of "address" is not a link).</summary>
    public const int MaxLinkLength = 8192;

    /// <summary>
    /// The one kind of link a click in the preview may open: a web address. Null = the link does nothing. A PDF is shown, never
    /// followed, so everything a document can hang on a link is refused: <c>file:</c> (opens what is on this PC), <c>javascript:</c>,
    /// <c>mailto:</c>, <c>tel:</c>, an app's own scheme (<c>ms-settings:</c>), a relative address (it would resolve against the file), UNC and
    /// every other scheme — and so is a web address that is not what it reads as: one with a name or password before the host
    /// (<c>https://apple.com@evil.example/</c> goes to evil.example), a backslash (browsers read it as a slash), spaces or control
    /// characters, no host, or one longer than <see cref="MaxLinkLength"/>. What is left goes to the default browser, the place built for
    /// untrusted addresses.
    /// </summary>
    public static Uri? WebLink(string? address)
    {
        if (string.IsNullOrEmpty(address) || Encoding.UTF8.GetByteCount(address) > MaxLinkLength) return null;
        foreach (var c in address)
            if (c <= ' ' || c == '\u007f' || c == '\\' || (c >= '\u0080' && c <= '\u009f') || c is '\u2028' or '\u2029') return null;

        var scheme = address.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ? 8
            : address.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ? 7 : 0;
        if (scheme == 0) return null;
        var end = address.IndexOfAny(['/', '?', '#'], scheme);
        var authority = end < 0 ? address[scheme..] : address[scheme..end];
        if (authority.Length == 0 || authority.Contains('@') || authority.StartsWith(':')) return null;

        if (!Uri.TryCreate(address, UriKind.Absolute, out var uri)) return null;
        if (uri.Scheme is not ("http" or "https") || string.IsNullOrEmpty(uri.Host) || !string.IsNullOrEmpty(uri.UserInfo)) return null;
        return uri;
    }

    /// <summary>A press and a release this close together (pixels) are a click; further apart the pointer was dragged, and a drag opens nothing.</summary>
    public const double ClickSlop = 4;

    public static bool IsClick(double downX, double downY, double upX, double upY) =>
        Math.Abs(upX - downX) <= ClickSlop && Math.Abs(upY - downY) <= ClickSlop;

    // MARK: zoom (1 = a page point is a device-independent pixel)

    public const double MinScale = 0.05;
    public const double MaxScale = 8;

    /// <summary>The next scale in the direction of <paramref name="direction"/>: the same steps as the image preview (multiples of 25 %, 25 … 800 %).</summary>
    public static double ZoomStep(double scale, int direction) => ImageZoom.StepZoom(scale * 100, direction) / 100;

    public static bool CanZoomIn(double scale) => scale * 100 < ImageZoom.MaxPercent - 0.5;
    public static bool CanZoomOut(double scale) => scale * 100 > ImageZoom.MinPercent + 0.5;

    /// <summary>"Fit" while the page follows the pane's width, else "125%".</summary>
    public static string ZoomLabel(double scale, bool isFit) => ImageZoom.Label(isFit ? null : scale * 100);
}

/// <summary>What a link of a page does, as the file says it.</summary>
public enum PdfActionKind { Uri, GoTo, GoToRemote, Launch, JavaScript, Named, Other }

/// <summary>A link annotation's action. <see cref="Address"/> is the text of a <c>URI</c> action.</summary>
public sealed record PdfLinkAction(PdfActionKind Kind, string? Address = null);

/// <summary>What a click on a link does: opens <see cref="Url"/> in the browser, or nothing (and says why).</summary>
public sealed record PdfLinkDecision(Uri? Url, string Reason)
{
    public bool Opens => Url != null;
}

public static class PdfLinkPolicy
{
    /// <summary>The ONE place that decides. Only a URI action whose address passes <see cref="PdfPreview.WebLink"/> opens.</summary>
    public static PdfLinkDecision Decide(PdfLinkAction action)
    {
        switch (action.Kind)
        {
            case PdfActionKind.Uri:
                return PdfPreview.WebLink(action.Address) is { } url
                    ? new PdfLinkDecision(url, "web link")
                    : new PdfLinkDecision(null, "not a plain web address");
            case PdfActionKind.Launch: return new PdfLinkDecision(null, "a launch action is never run");
            case PdfActionKind.JavaScript: return new PdfLinkDecision(null, "scripts are never run");
            case PdfActionKind.GoToRemote: return new PdfLinkDecision(null, "another file is never opened");
            case PdfActionKind.Named: return new PdfLinkDecision(null, "a named action is never run");
            case PdfActionKind.GoTo: return new PdfLinkDecision(null, "a jump inside the file is not followed");
            default: return new PdfLinkDecision(null, "an unknown action is never run");
        }
    }
}

/// <summary>
/// The state of "Find in PDF": the query, how many matches there are, which is current and whether the search still runs. The
/// counter grows while the search runs ("1 of 3+", then "1 of 12"); at <see cref="MaxMatches"/> it stops ("1 of 2000+").
/// </summary>
public sealed class PdfFindState
{
    public const int MaxMatches = 2000;

    public string Query { get; private set; } = "";
    public int Count { get; private set; }
    /// <summary>The current match, 0-based; null while there is none.</summary>
    public int? Current { get; private set; }
    public bool IsSearching { get; private set; }
    public bool IsCapped { get; private set; }

    public bool IsActive => Normalized(Query).Length > 0;

    public static string Normalized(string query) => query.Trim();

    /// <summary>A new query: everything of the old one is dropped.</summary>
    public void Start(string query)
    {
        Clear();
        Query = query;
        IsSearching = IsActive;
    }

    /// <summary>One more match. False = past the cap: do not keep it (the search is over).</summary>
    public bool Found()
    {
        if (!IsSearching) return false;
        if (Count >= MaxMatches)
        {
            IsCapped = true;
            IsSearching = false;
            return false;
        }
        Count++;
        Current ??= 0;
        return true;
    }

    public void Finish() => IsSearching = false;

    public void Clear()
    {
        Query = "";
        Count = 0;
        Current = null;
        IsSearching = false;
        IsCapped = false;
    }

    public int? Next()
    {
        if (Count == 0) return null;
        Current = ((Current ?? -1) + 1) % Count;
        return Current;
    }

    public int? Previous()
    {
        if (Count == 0) return null;
        Current = ((Current ?? 0) - 1 + Count) % Count;
        return Current;
    }

    /// <summary>Nothing while idle, "Searching…" before the first hit, "3 of 12", "No matches"; a "+" while the count can still grow or stopped at the cap.</summary>
    public string Label
    {
        get
        {
            if (!IsActive) return "";
            if (Count == 0 || Current is not { } current) return IsSearching ? "Searching…" : "No matches";
            var total = IsSearching || IsCapped ? $"{Count}+" : $"{Count}";
            return $"{current + 1} of {total}";
        }
    }
}
