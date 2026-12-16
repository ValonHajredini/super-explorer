using System.Text;

namespace SuperExplorer.Core;

public enum HtmlResolutionKind { Document, Resource, NotFound, Forbidden, TooLarge }

/// <summary>What a request for the page's address turned into: the file to read and what to say it is, or why not.</summary>
public sealed record HtmlResolution(HtmlResolutionKind Kind, string? Path = null, string? ContentType = null, long Length = 0, string Reason = "")
{
    public bool IsOk => Kind is HtmlResolutionKind.Document or HtmlResolutionKind.Resource;
    public int Status => Kind switch { HtmlResolutionKind.NotFound => 404, HtmlResolutionKind.Forbidden => 403, HtmlResolutionKind.TooLarge => 413, _ => 200 };
}

/// <summary>
/// Decides what a request to <c>https://se-preview.invalid/…</c> may read (Hap's / the Mac's <c>HTMLResourceResolver</c>, on Windows
/// names): the document, and pictures, style sheets, scripts and fonts UNDER THE DOCUMENT'S OWN FOLDER — nothing else. The address
/// is the path of the page with the page's own folder as its base, so a page can only name what lies below it; a part that climbs
/// (<c>..</c>, an encoded <c>%5C</c>), names a drive or a stream (<c>:</c>), a device (<c>CON</c>), ends in a dot or a space (Windows
/// drops them) or goes through a junction / symbolic link is refused (403) — a link that leads out of the folder is the classic way a
/// page reads <c>C:\Users\…</c>. A type that is not in <see cref="HtmlPreview.ResourceTypes"/> and a file over the cap are refused.
/// </summary>
public static class HtmlResourceResolver
{
    private static readonly HashSet<string> Devices = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "COM0", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT0", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    /// <param name="documentPath">The page being previewed (absolute).</param>
    /// <param name="requestUrl">What the web view asked for.</param>
    /// <param name="folderWall">False = the folder rule is switched off (a test only).</param>
    public static HtmlResolution Resolve(string documentPath, string requestUrl, bool folderWall = true)
    {
        if (!Uri.TryCreate(requestUrl, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps
            || !string.Equals(uri.Host, HtmlPreview.Host, StringComparison.OrdinalIgnoreCase) || uri.Port != 443)
            return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: "not the page's address");

        var raw = uri.AbsolutePath; // still percent-encoded
        var documentUrlPath = HtmlPreview.UrlPath(documentPath);
        if (string.Equals(raw, documentUrlPath, StringComparison.OrdinalIgnoreCase))
            return Document(documentPath);

        var folder = PathUtil.Parent(documentPath);
        var baseUrlPath = HtmlPreview.UrlPath(folder);
        var prefix = baseUrlPath.TrimEnd('/') + "/";
        if (!raw.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        {
            if (folderWall) return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: "outside the page's folder");
            return Switched(raw);
        }

        var parts = new List<string>();
        foreach (var piece in raw[prefix.Length..].Split('/'))
        {
            string part;
            try { part = Uri.UnescapeDataString(piece); }
            catch (UriFormatException) { return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: "bad name"); }
            if (part.Length == 0) return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: "empty part");
            if (Refused(part) is { } why) return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: why);
            parts.Add(part);
        }
        if (parts.Count == 0 || parts.Count > 64) return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: "no file");

        var extension = Path.GetExtension(parts[^1]).TrimStart('.');
        if (!HtmlPreview.ResourceTypes.TryGetValue(extension, out var type))
            return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: "a kind of file a page may not load");

        var current = PathUtil.ForApi(folder);
        for (var i = 0; i < parts.Count; i++)
        {
            current = Path.Combine(current, parts[i]);
            FileAttributes attributes;
            try { attributes = File.GetAttributes(current); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                return new HtmlResolution(HtmlResolutionKind.NotFound, Reason: "not there");
            }
            // a junction or symbolic link below the folder may lead anywhere: refused, wherever it points
            if ((attributes & FileAttributes.ReparsePoint) != 0)
                return new HtmlResolution(HtmlResolutionKind.Forbidden, Reason: "a link");
            var last = i == parts.Count - 1;
            if (last == ((attributes & FileAttributes.Directory) != 0)) return new HtmlResolution(HtmlResolutionKind.NotFound, Reason: "not a file");
        }
        return Measured(current, HtmlResolutionKind.Resource, type, HtmlPreview.MaxResourceBytes);

        // the folder wall is down (a test): the address is read as a path wherever it points
        HtmlResolution Switched(string path)
        {
            var decoded = Uri.UnescapeDataString(path).TrimStart('/');
            if (decoded.StartsWith("unc/", StringComparison.OrdinalIgnoreCase)) decoded = @"\\" + decoded[4..];
            decoded = decoded.Replace('/', '\\');
            var ext = Path.GetExtension(decoded).TrimStart('.');
            if (!File.Exists(decoded)) return new HtmlResolution(HtmlResolutionKind.NotFound, Reason: "not there");
            return Measured(decoded, HtmlResolutionKind.Resource, HtmlPreview.ResourceTypes.TryGetValue(ext, out var t) ? t : "application/octet-stream", HtmlPreview.MaxResourceBytes);
        }
    }

    private static HtmlResolution Document(string documentPath)
    {
        try
        {
            if ((File.GetAttributes(PathUtil.ForApi(documentPath)) & FileAttributes.Directory) != 0) return new HtmlResolution(HtmlResolutionKind.NotFound);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return new HtmlResolution(HtmlResolutionKind.NotFound, Reason: "not there"); }
        return Measured(PathUtil.ForApi(documentPath), HtmlResolutionKind.Document, "text/html", HtmlPreview.MaxDocumentBytes);
    }

    private static HtmlResolution Measured(string path, HtmlResolutionKind kind, string type, long limit)
    {
        long length;
        try { length = new FileInfo(path).Length; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return new HtmlResolution(HtmlResolutionKind.NotFound, Reason: "not there"); }
        if (length > limit) return new HtmlResolution(HtmlResolutionKind.TooLarge, Reason: "too big");
        return new HtmlResolution(kind, path, type, length);
    }

    /// <summary>Why one part of an address is not a plain name below the folder, or null.</summary>
    internal static string? Refused(string part)
    {
        if (part is "." or "..") return "climbs";
        if (part.Length > 255) return "too long";
        foreach (var c in part)
        {
            if (c < ' ' || c == '\0') return "control character";
            if (c is '\\' or '/' or ':' or '*' or '?' or '"' or '<' or '>' or '|') return "a character Windows names cannot hold";
        }
        if (part.TrimEnd('.', ' ').Length != part.Length) return "ends in a dot or a space";
        var stem = part.Contains('.') ? part[..part.IndexOf('.')] : part;
        if (Devices.Contains(stem.TrimEnd(' '))) return "a device name";
        return null;
    }
}

/// <summary>What one showing may read: 2,000 files and 256 MiB (a script can ask for ever).</summary>
public sealed class HtmlShowingBudget
{
    private int files;
    private long bytes;

    public int Files => files;
    public long Bytes => bytes;

    public bool TryTake(long length)
    {
        lock (this)
        {
            if (files + 1 > HtmlPreview.MaxFilesPerShowing || bytes + length > HtmlPreview.MaxBytesPerShowing) return false;
            files++;
            bytes += length;
            return true;
        }
    }
}
