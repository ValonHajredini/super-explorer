using System.Text;
using System.Text.Unicode;

namespace SuperExplorer.Core;

/// <summary>What a search matches: the names only, or the names and the text inside files.</summary>
public enum SearchMatch { Name, NameAndContents }

/// <summary>The limits of reading files for their text.</summary>
/// <param name="MaxFileBytes">A file bigger than this is not read (a log of 400 MB is not what "search inside files" is for).</param>
/// <param name="BudgetBytes">One search reads at most this much in all; after that only names are matched, and the results say so.</param>
public sealed record ContentSearchOptions(long MaxFileBytes = 8_000_000, long BudgetBytes = 500_000_000);

/// <summary>Where the text was found in one file.</summary>
/// <param name="Count">How many times the query occurs in the file.</param>
/// <param name="Line">The line (1-based) of the first occurrence.</param>
/// <param name="Snippet">One line of text around the first occurrence: whitespace collapsed, cut with "…" where it was shortened.</param>
public sealed record ContentMatch(int Count, int Line, string Snippet);

/// <summary>Is a file text, and which text? Pure, so every rule is tested on bytes.</summary>
public static class TextSniffer
{
    /// <summary>
    /// Extensions never opened: pictures, sound, video, archives, documents that are zip containers, fonts, programs, databases.
    /// Anything else is sniffed when it is read. Text formats that merely look like data (svg, json, xml, csv) are not in it.
    /// </summary>
    private static readonly HashSet<string> BinaryExtensions = new(StringComparer.Ordinal)
    {
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "tiff", "tif", "bmp", "ico", "icns", "psd", "raw", "cr2", "nef", "arw", "dng",
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "3gp",
        "mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "aif", "aiff", "aifc", "caf", "wma", "mid", "midi",
        "zip", "tar", "gz", "tgz", "bz2", "xz", "zst", "rar", "7z", "dmg", "iso", "pkg", "jar", "war", "cab", "msi", "msix", "appx", "vhd", "vhdx",
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt", "ods", "odp", "epub",
        "ttf", "otf", "woff", "woff2", "eot", "exe", "dll", "sys", "so", "dylib", "a", "o", "obj", "lib", "pdb", "class", "pyc", "wasm", "bin", "dat",
        "sqlite", "sqlite3", "db", "mdb", "accdb", "realm", "ds_store", "car", "nib", "map", "lnk", "pst", "ost", "etl", "dmp",
    };

    public static bool IsBinaryExtension(string extension) => BinaryExtensions.Contains(extension);

    /// <summary>How much of a file's start decides "binary".</summary>
    public const int SniffBytes = 8 * 1024;

    /// <summary>Leading bytes of formats that are not text (some hold no NUL near the start).</summary>
    private static readonly byte[][] Magics =
    [
        "%PDF-"u8.ToArray(), [0x50, 0x4B, 0x03, 0x04], [0x1F, 0x8B], [0x37, 0x7A, 0xBC, 0xAF], "Rar!"u8.ToArray(),
        [0x7F, 0x45, 0x4C, 0x46], [0xD0, 0xCF, 0x11, 0xE0], "SQLite format 3"u8.ToArray(), [0x89, 0x50, 0x4E, 0x47],
        "GIF87a"u8.ToArray(), "GIF89a"u8.ToArray(), [0xFF, 0xD8, 0xFF], "MSCF"u8.ToArray(),
        .. Enumerable.Range(0x31, 9).Select(d => new byte[] { 0x42, 0x5A, 0x68, (byte)d }), // bzip2: "BZh" and the block size digit
        .. new byte[] { 2, 3, 4 }.Select(v => new byte[] { 0x49, 0x44, 0x33, v }),           // an MP3's ID3 tag
    ];

    /// <summary>
    /// Does the start of a file say "not text"? A NUL anywhere in the first 8 KB, one of the known binary headers, or control
    /// characters that text does not carry (more than one byte in twenty).
    /// </summary>
    public static bool LooksBinary(ReadOnlySpan<byte> head)
    {
        var n = Math.Min(head.Length, SniffBytes);
        if (n == 0) return false;
        foreach (var magic in Magics)
            if (n >= magic.Length && head[..magic.Length].SequenceEqual(magic)) return true;
        var controls = 0;
        for (var i = 0; i < n; i++)
        {
            var b = head[i];
            if (b == 0) return true;
            // tab, line feed, form feed, carriage return and escape (colour codes in logs) are text
            if (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0C && b != 0x0D && b != 0x1B) controls++;
        }
        return controls * 20 > n;
    }

    /// <summary>UTF-16 text carries NULs; its BOM says so.</summary>
    public static bool HasUtf16Bom(ReadOnlySpan<byte> head) =>
        head.Length >= 2 && ((head[0] == 0xFF && head[1] == 0xFE) || (head[0] == 0xFE && head[1] == 0xFF));

    /// <summary>
    /// The text of a file's bytes: UTF-8 (with or without a BOM), UTF-16 with a BOM, else Windows-1252 (the legacy code page of
    /// Western Windows) for bytes that are not valid UTF-8. Null = not text (binary, or empty).
    /// </summary>
    public static string? Decode(ReadOnlySpan<byte> bytes)
    {
        var n = bytes.Length;
        if (n == 0) return null;
        if (n >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) return Utf8Or1252(bytes[3..]);
        if (n >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE)
        {
            if (n >= 4 && bytes[2] == 0 && bytes[3] == 0) return null; // UTF-32: not read
            return Utf16(bytes, littleEndian: true);
        }
        if (n >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) return Utf16(bytes, littleEndian: false);
        if (LooksBinary(bytes)) return null;
        return Utf8Or1252(bytes);
    }

    private static string Utf16(ReadOnlySpan<byte> bytes, bool littleEndian)
    {
        var body = bytes[2..];
        var units = new char[body.Length / 2];
        for (var i = 0; i < units.Length; i++)
        {
            var a = body[2 * i];
            var b = body[2 * i + 1];
            units[i] = (char)(littleEndian ? a | (b << 8) : (a << 8) | b);
        }
        return new string(units);
    }

    private static string Utf8Or1252(ReadOnlySpan<byte> bytes)
    {
        if (Utf8.IsValid(bytes)) return Encoding.UTF8.GetString(bytes);
        var text = new StringBuilder(bytes.Length);
        foreach (var b in bytes) text.Append(b is >= 0x80 and <= 0x9F ? Windows1252High[b - 0x80] : (char)b);
        return text.ToString();
    }

    /// <summary>Windows-1252's 0x80–0x9F; the five bytes it leaves undefined keep their control character, as Windows does.</summary>
    private const string Windows1252High =
        "€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008DŽ\u008F" +
        "\u0090‘’“”•–—˜™š›œ\u009DžŸ";
}

/// <summary>
/// Looks for one query in text, ignoring case, accents and Unicode form (<see cref="NameFolding"/>, so a content search and a name
/// search agree), and says where and how often. An ASCII line is searched as it is; only a line with other letters is folded.
/// </summary>
public sealed class ContentScanner
{
    /// <summary>Longest stretch of one line looked at in one piece (a minified bundle is one line of megabytes).</summary>
    private const int MaxSegment = 16 * 1024;
    /// <summary>Characters of context kept before and after the first match in a snippet.</summary>
    public const int Before = 28, After = 90;

    private readonly string query;
    private readonly string needle;
    private readonly bool isAscii;

    private ContentScanner(string query, string needle)
    {
        this.query = query;
        this.needle = needle;
        isAscii = needle.All(c => c < 0x80);
    }

    /// <summary>Null when the query is blank or nothing but accents (it would match everything).</summary>
    public static ContentScanner? Create(string query)
    {
        var trimmed = query.Trim();
        var folded = NameFolding.Fold(trimmed);
        return folded.Length == 0 ? null : new ContentScanner(trimmed, folded);
    }

    /// <summary>A file's bytes → what the query does in them. Null: not text, or the query is not in it.</summary>
    public ContentMatch? Scan(ReadOnlySpan<byte> bytes) => TextSniffer.Decode(bytes) is { } text ? Scan(text) : null;

    public ContentMatch? Scan(string text)
    {
        var count = 0;
        (int Line, string Snippet)? first = null;
        var lineNumber = 0;
        var start = 0;
        var cache = new Dictionary<int, string>();
        while (start <= text.Length)
        {
            var end = text.IndexOf('\n', start);
            if (end < 0) end = text.Length;
            lineNumber++;
            var stop = end > start && text[end - 1] == '\r' ? end - 1 : end;
            for (var piece = start; piece < stop;)
            {
                var pieceEnd = Math.Min(stop, piece + MaxSegment);
                if (pieceEnd < stop && char.IsLowSurrogate(text[pieceEnd])) pieceEnd--; // never inside a character
                var (hits, snippet) = Look(text.AsSpan(piece, pieceEnd - piece), first == null, cache);
                if (hits > 0)
                {
                    count += hits;
                    if (first == null && snippet != null) first = (lineNumber, snippet);
                }
                piece = pieceEnd;
            }
            if (end >= text.Length) break;
            start = end + 1;
        }
        return count > 0 && first is { } found ? new ContentMatch(count, found.Line, found.Snippet) : null;
    }

    private (int Count, string? Snippet) Look(ReadOnlySpan<char> segment, bool wantSnippet, Dictionary<int, string> cache)
    {
        var ascii = true;
        foreach (var c in segment)
            if (c >= 0x80) { ascii = false; break; }
        if (ascii)
        {
            if (!isAscii || needle.Length > segment.Length) return (0, null);
            var (count, firstAt) = Occurrences(segment, needle);
            return count == 0 ? (0, null) : (count, wantSnippet ? Snippet(segment, firstAt, needle.Length) : null);
        }
        var folded = Fold(segment, cache);
        var found = Occurrences(folded, needle).Count;
        if (found == 0) return (0, null);
        return (found, wantSnippet ? SnippetOf(segment.ToString()) : null);
    }

    /// <summary><see cref="NameFolding.Fold"/> for the lines of one file, a rune at a time, remembering the letters it met.</summary>
    private static string Fold(ReadOnlySpan<char> segment, Dictionary<int, string> cache)
    {
        var folded = new StringBuilder(segment.Length);
        foreach (var rune in segment.EnumerateRunes())
        {
            if (rune.IsAscii) { folded.Append(char.ToLowerInvariant((char)rune.Value)); continue; }
            if (!cache.TryGetValue(rune.Value, out var one))
            {
                one = NameFolding.Fold(rune.ToString());
                if (cache.Count < 8192) cache[rune.Value] = one;
            }
            folded.Append(one);
        }
        return folded.ToString();
    }

    /// <summary>Non-overlapping occurrences of <paramref name="needle"/> (lower case) in <paramref name="hay"/>, ignoring case, and where the first starts.</summary>
    private static (int Count, int FirstAt) Occurrences(ReadOnlySpan<char> hay, string needle)
    {
        var count = 0;
        var firstAt = -1;
        for (var at = 0; at + needle.Length <= hay.Length;)
        {
            var found = hay[at..].IndexOf(needle, StringComparison.OrdinalIgnoreCase);
            if (found < 0) break;
            if (firstAt < 0) firstAt = at + found;
            count++;
            at += found + needle.Length;
        }
        return (count, firstAt);
    }

    private static string Snippet(ReadOnlySpan<char> segment, int at, int length)
    {
        var from = Math.Max(0, at - Before);
        var to = Math.Min(segment.Length, at + length + After);
        return Tidy(segment[from..to].ToString(), leading: HasText(segment[..from]), trailing: HasText(segment[to..]));
    }

    /// <summary>A snippet of a segment with accents or other non-ASCII letters: the match is found on the ORIGINAL text.</summary>
    private string SnippetOf(string text)
    {
        if (NameFolding.MatchRanges(query, text) is not [var range, ..])
            return Tidy(text[..Math.Min(text.Length, Before + After)], leading: false, trailing: text.Length > Before + After);
        var from = Math.Max(0, range.Start - Before);
        var to = Math.Min(text.Length, range.End + After);
        if (from > 0 && char.IsLowSurrogate(text[from])) from--;
        if (to < text.Length && char.IsLowSurrogate(text[to])) to++;
        return Tidy(text[from..to], leading: HasText(text.AsSpan(0, from)), trailing: HasText(text.AsSpan(to)));
    }

    private static bool HasText(ReadOnlySpan<char> text)
    {
        foreach (var c in text)
            if (!char.IsWhiteSpace(c)) return true;
        return false;
    }

    /// <summary>Whitespace runs (tabs, indentation) become one space, the ends are trimmed; "…" marks where the line went on.</summary>
    public static string Tidy(string window, bool leading, bool trailing)
    {
        var text = new StringBuilder();
        var pendingSpace = false;
        foreach (var c in window)
        {
            if (char.IsWhiteSpace(c) || c < 0x20) pendingSpace = text.Length > 0;
            else
            {
                if (pendingSpace) text.Append(' ');
                pendingSpace = false;
                text.Append(c);
            }
        }
        return (leading ? "…" : "") + text + (trailing ? "…" : "");
    }

    /// <summary>The stretches of a snippet that are the match (to draw them in bold).</summary>
    public IReadOnlyList<TextRange> Marks(string snippet) => NameFolding.MatchRanges(query, snippet);
}

/// <summary>
/// Opens files for their text for one walk: applies the limits (size, one search's budget), keeps count of what it left unread, and
/// reads in pieces so a cancelled search lets go of a big file at once. Thread-safe: the walk's workers share one. A file is opened
/// read-only with every kind of sharing (another program that has it open is never locked out), and a link is never followed.
/// </summary>
public sealed class ContentReader
{
    private readonly ContentScanner scanner;
    private readonly ContentSearchOptions options;
    private long bytesRead;
    private int tooLarge;
    private int limited;

    private ContentReader(ContentScanner scanner, ContentSearchOptions options)
    {
        this.scanner = scanner;
        this.options = options;
    }

    /// <summary>Null when the query cannot match anything (blank, or nothing but accents).</summary>
    public static ContentReader? Create(string query, ContentSearchOptions? options = null) =>
        ContentScanner.Create(query) is { } scanner ? new ContentReader(scanner, options ?? new ContentSearchOptions()) : null;

    public ContentScanner Scanner => scanner;

    /// <summary>Files left unread because they were bigger than the limit, and whether the search ran out of its reading budget.</summary>
    public (int TooLarge, bool Limited) Skipped => (Volatile.Read(ref tooLarge), Volatile.Read(ref limited) != 0);

    /// <summary>Bytes read so far (the budget's meter).</summary>
    public long BytesRead => Interlocked.Read(ref bytesRead);

    private const FileAttributes Placeholder = (FileAttributes)(0x1000 | 0x40000 | 0x400000); // offline, recall on open / on data access

    /// <summary>
    /// Is the text of the file a match? The cheap tests come first and none opens the file: a binary extension, an extension the Kind
    /// filter refuses, a link or cloud placeholder (reading it would download it), what the Size and Date filters refuse, the size limit.
    /// </summary>
    public ContentMatch? Probe(string path, string name, long size, DateTime modifiedUtc, FileAttributes attributes, SearchFilterSet filters, CancellationToken cancel)
    {
        if (cancel.IsCancellationRequested) return null;
        var extension = Kinds.ExtensionOf(name);
        if (TextSniffer.IsBinaryExtension(extension) || filters.RejectsExtension(extension)) return null;
        if (attributes.HasFlag(FileAttributes.Directory) || attributes.HasFlag(FileAttributes.ReparsePoint) || (attributes & Placeholder) != 0) return null;
        if (size <= 0 || filters.Rejects(size, modifiedUtc)) return null;
        return Read(path, size, cancel);
    }

    /// <summary>Reads a regular file of <paramref name="size"/> bytes and looks for the query in it.</summary>
    public ContentMatch? Read(string path, long size, CancellationToken cancel)
    {
        if (size <= 0) return null;
        if (size > options.MaxFileBytes)
        {
            Interlocked.Increment(ref tooLarge);
            return null;
        }
        if (Interlocked.Read(ref bytesRead) >= options.BudgetBytes)
        {
            Interlocked.Exchange(ref limited, 1);
            return null;
        }
        var got = 0;
        try
        {
            using var file = new FileStream(path, new FileStreamOptions
            {
                Mode = FileMode.Open, Access = FileAccess.Read, Share = FileShare.ReadWrite | FileShare.Delete,
                BufferSize = 1, Options = FileOptions.SequentialScan,
            });
            var buffer = new byte[(int)size];
            var sniffed = false;
            while (got < buffer.Length)
            {
                if (cancel.IsCancellationRequested) return null;
                var n = file.Read(buffer, got, Math.Min(256 * 1024, buffer.Length - got));
                if (n == 0) break;
                got += n;
                if (sniffed) continue;
                sniffed = true; // a big binary is let go of after its first piece
                var head = buffer.AsSpan(0, Math.Min(got, TextSniffer.SniffBytes));
                if (!TextSniffer.HasUtf16Bom(head) && TextSniffer.LooksBinary(head)) return null;
            }
            return got == 0 ? null : scanner.Scan(buffer.AsSpan(0, got));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
        finally { Interlocked.Add(ref bytesRead, got); }
    }
}

/// <summary>
/// Where the text was found in each result of a pane's search: the list's Found text column reads it by path. The app's search store
/// writes it just before it hands the hits to the pane, so a row that is built always finds its note.
/// </summary>
public static class SearchNotes
{
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<PaneId, IReadOnlyDictionary<string, ContentMatch>> Notes = new();

    public static void Set(PaneId pane, IReadOnlyDictionary<string, ContentMatch>? notes)
    {
        // the dictionary is the search's own and fills while it runs: it is kept even while it is empty
        if (notes == null) Notes.TryRemove(pane, out _);
        else Notes[pane] = notes;
    }

    public static ContentMatch? For(PaneId pane, string path) =>
        Notes.TryGetValue(pane, out var notes) && notes.TryGetValue(path, out var note) ? note : null;
}
