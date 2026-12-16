using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core;

public enum TextEncodingKind { Utf8, Utf16LE, Utf16BE, Utf32LE, Utf32BE, Latin1 }

/// <summary>
/// Reading a text file for the preview: which bytes are text, which encoding, how many lines, and what the preview shows of a file
/// that is too big. Pure: the app reads the first bytes off the UI thread and hands them to <see cref="Build"/>.
/// </summary>
public static class TextDecoding
{
    /// <summary>How much of a file the preview reads (so "Showing the first 1 MB" is literally true).</summary>
    public const int MaxBytes = 1_000_000;
    /// <summary>The most lines it shows (a megabyte of newlines is a million lines, which no list should be handed).</summary>
    public const int MaxLines = 20_000;
    /// <summary>A line longer than this is cut and ends in "…": one 900 KB line (a minified bundle) would otherwise take a view seconds to wrap.</summary>
    public const int MaxLineLength = 4_000;
    /// <summary>How much of the start the binary check looks at.</summary>
    public const int SniffBytes = 8_192;
    /// <summary>Rendered Markdown covers the first this-many characters of the text read; Source shows all of it.</summary>
    public const int MaxRenderedMarkdown = 300_000;

    public static string Name(TextEncodingKind kind) => kind switch
    {
        TextEncodingKind.Utf8 => "UTF-8", TextEncodingKind.Utf16LE => "UTF-16 LE", TextEncodingKind.Utf16BE => "UTF-16 BE",
        TextEncodingKind.Utf32LE => "UTF-32 LE", TextEncodingKind.Utf32BE => "UTF-32 BE", _ => "Latin-1",
    };

    // MARK: binary or text

    internal static (TextEncodingKind Encoding, int Length)? ByteOrderMark(ReadOnlySpan<byte> b)
    {
        if (b.Length >= 4 && b[0] == 0xFF && b[1] == 0xFE && b[2] == 0 && b[3] == 0) return (TextEncodingKind.Utf32LE, 4);
        if (b.Length >= 4 && b[0] == 0 && b[1] == 0 && b[2] == 0xFE && b[3] == 0xFF) return (TextEncodingKind.Utf32BE, 4);
        if (b.Length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) return (TextEncodingKind.Utf8, 3);
        if (b.Length >= 2 && b[0] == 0xFF && b[1] == 0xFE) return (TextEncodingKind.Utf16LE, 2);
        if (b.Length >= 2 && b[0] == 0xFE && b[1] == 0xFF) return (TextEncodingKind.Utf16BE, 2);
        return null;
    }

    /// <summary>
    /// Is this the start of a file that is not text? A NUL byte in the first 8 KB, or a good many other control bytes, says so; a
    /// UTF-16 / UTF-32 file with its byte-order mark is full of NULs and is text.
    /// </summary>
    public static bool LooksBinary(ReadOnlySpan<byte> bytes)
    {
        if (ByteOrderMark(bytes) != null) return false;
        var sample = bytes[..Math.Min(bytes.Length, SniffBytes)];
        if (sample.IsEmpty) return false;
        var control = 0;
        foreach (var b in sample)
        {
            if (b == 0) return true;
            // tab, line feed, form feed, carriage return, escape (terminal logs) are text
            if (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0C && b != 0x0D && b != 0x1B) control++;
            if (b == 0x7F) control++;
        }
        return control * 10 > sample.Length; // more than 10 % control bytes
    }

    // MARK: decoding

    public sealed record Decoded(string Text, TextEncodingKind Encoding);

    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    /// <summary>The Windows-1252 characters of bytes 0x80–0x9F (0 = undefined there).</summary>
    private static readonly char[] Cp1252 =
    [
        '€', '\0', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\0', 'Ž', '\0',
        '\0', '‘', '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\0', 'ž', 'Ÿ',
    ];

    /// <summary>
    /// The bytes as text: UTF-8 (a byte-order mark is dropped), UTF-16 / UTF-32 when the file starts with their mark, and Latin-1 (Windows'
    /// code page 1252) when the bytes are not valid UTF-8. <paramref name="cutShort"/> = the bytes are only the start of a longer file, so
    /// a multi-byte character the cut went through is left out instead of making the whole file look like it is not UTF-8.
    /// </summary>
    public static Decoded Decode(byte[] bytes, bool cutShort = false)
    {
        if (ByteOrderMark(bytes) is { } mark)
        {
            var body = bytes.AsSpan(mark.Length);
            switch (mark.Encoding)
            {
                case TextEncodingKind.Utf16LE:
                case TextEncodingKind.Utf16BE:
                    body = body[..(body.Length / 2 * 2)]; // a cut through a code unit
                    var utf16 = mark.Encoding == TextEncodingKind.Utf16LE ? Encoding.Unicode : Encoding.BigEndianUnicode;
                    return new Decoded(utf16.GetString(body), mark.Encoding);
                case TextEncodingKind.Utf32LE:
                case TextEncodingKind.Utf32BE:
                    body = body[..(body.Length / 4 * 4)];
                    var utf32 = mark.Encoding == TextEncodingKind.Utf32LE ? new UTF32Encoding(false, false) : new UTF32Encoding(true, false);
                    return new Decoded(utf32.GetString(body), mark.Encoding);
                default:
                    return new Decoded(Encoding.UTF8.GetString(TrimmedToWholeCharacters(body, cutShort)), TextEncodingKind.Utf8);
            }
        }
        var whole = TrimmedToWholeCharacters(bytes, cutShort);
        try { return new Decoded(StrictUtf8.GetString(whole), TextEncodingKind.Utf8); }
        catch (DecoderFallbackException) { }
        // not UTF-8: what a Windows editor wrote. CP1252 leaves five bytes undefined; Latin-1 has all of them.
        var undefined = false;
        foreach (var b in whole) if (b is >= 0x80 and <= 0x9F && Cp1252[b - 0x80] == '\0') { undefined = true; break; }
        var builder = new StringBuilder(whole.Length);
        foreach (var b in whole) builder.Append(b is >= 0x80 and <= 0x9F && !undefined ? Cp1252[b - 0x80] : (char)b);
        return new Decoded(builder.ToString(), TextEncodingKind.Latin1);
    }

    /// <summary><paramref name="bytes"/> without a UTF-8 sequence that the end cut in half (at most three bytes).</summary>
    internal static ReadOnlySpan<byte> TrimmedToWholeCharacters(ReadOnlySpan<byte> bytes, bool cutShort)
    {
        if (!cutShort || bytes.IsEmpty) return bytes;
        var index = bytes.Length - 1;
        var continuation = 0;
        while (index >= 0 && (bytes[index] & 0xC0) == 0x80 && continuation < 3) { index--; continuation++; }
        if (index < 0) return bytes;
        var lead = bytes[index];
        var needed = lead switch { >= 0xC0 and <= 0xDF => 1, >= 0xE0 and <= 0xEF => 2, >= 0xF0 and <= 0xF7 => 3, _ => 0 };
        if (needed == 0) return bytes; // ASCII or a stray byte: nothing was cut
        return continuation < needed ? bytes[..index] : bytes;
    }

    private static byte[] TrimmedToWholeCharacters(byte[] bytes, bool cutShort) => TrimmedToWholeCharacters(bytes.AsSpan(), cutShort).ToArray();

    // MARK: the model

    public enum Content { Empty, Binary, Text }

    /// <summary>What the preview shows of a file.</summary>
    public sealed record Model(
        Content Content, TextEncodingKind Encoding,
        /// <summary>The lines to show, at most <see cref="MaxLines"/>, each at most <see cref="MaxLineLength"/> long (+ the "…").</summary>
        IReadOnlyList<string> Lines,
        /// <summary>Lines in what was read (a lower bound when <see cref="ByteLimited"/>).</summary>
        int LineCount,
        /// <summary>The file is bigger than what was read.</summary>
        bool ByteLimited,
        /// <summary>More lines were read than are shown.</summary>
        bool LineLimited,
        /// <summary>Lines that were longer than <see cref="MaxLineLength"/>.</summary>
        int LinesCut)
    {
        public int ShownLines => Lines.Count;
        public bool IsTruncated => ByteLimited || LineLimited;
        /// <summary>The shown lines joined with "\n" (no trailing newline).</summary>
        public string Text => string.Join('\n', Lines);
    }

    private static Model Of(Content content) => new(content, TextEncodingKind.Utf8, [], 0, false, false, 0);

    /// <summary>
    /// The model for the first bytes of a file. <paramref name="fileSize"/> is the whole file's size: when it is more than what was read,
    /// the last line may be cut in half and is dropped.
    /// </summary>
    public static Model Build(byte[] bytes, long fileSize)
    {
        if (bytes.Length == 0 && fileSize <= 0) return Of(Content.Empty);
        if (LooksBinary(bytes)) return Of(Content.Binary);
        var byteLimited = fileSize > bytes.Length;
        var decoded = Decode(bytes, byteLimited);
        var lines = SplitLines(decoded.Text);
        if (byteLimited && lines.Count > 1) lines.RemoveAt(lines.Count - 1); // the last line is probably cut in half
        var lineLimited = lines.Count > MaxLines;
        var shown = lineLimited ? lines.GetRange(0, MaxLines) : lines;
        var cut = 0;
        for (var i = 0; i < shown.Count; i++)
        {
            if (shown[i].Length <= MaxLineLength) continue;
            var keep = MaxLineLength;
            if (char.IsLowSurrogate(shown[i][keep]) && keep > 0) keep--; // never cut a surrogate pair in half
            shown[i] = shown[i][..keep] + "…";
            cut++;
        }
        return new Model(shown.Count == 0 ? Content.Empty : Content.Text, decoded.Encoding, shown, lines.Count, byteLimited, lineLimited, cut);
    }

    private static bool IsLineBreak(char c) => c is '\n' or '\r' or '\u0085' or '\u2028' or '\u2029' or '\v' or '\f';

    /// <summary>Lines of a text (LF, CRLF, CR…); a trailing newline does not add an empty last line.</summary>
    public static List<string> SplitLines(string text)
    {
        var lines = new List<string>();
        if (text.Length == 0) return lines;
        var start = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (!IsLineBreak(text[i])) continue;
            lines.Add(text[start..i]);
            if (text[i] == '\r' && i + 1 < text.Length && text[i + 1] == '\n') i++;
            start = i + 1;
        }
        lines.Add(text[start..]);
        if (lines[^1].Length == 0) lines.RemoveAt(lines.Count - 1);
        return lines;
    }

    // MARK: the words

    /// <summary>"Showing the first 1 MB" / "Showing the first 20,000 lines" — null when everything is shown.</summary>
    public static string? TruncationNote(Model model) =>
        model.ByteLimited ? "Showing the first 1 MB"
        : model.LineLimited ? $"Showing the first {MaxLines:N0} lines" : null;

    /// <summary>
    /// The value of the "Lines" row: "186", and "20,431+" when the file is longer than what was read (a file read whole that shows only
    /// its first 20,000 lines still knows how long it is: "30,000").
    /// </summary>
    public static string LinesLabel(Model model) => model.LineCount.ToString("N0") + (model.ByteLimited ? "+" : "");

    /// <summary>
    /// <paramref name="text"/> cut at a line break at or before <paramref name="limit"/> characters; null when it is not longer than
    /// <paramref name="limit"/>.
    /// </summary>
    public static string? MarkdownPrefix(string text, int limit = MaxRenderedMarkdown)
    {
        if (text.Length <= limit) return null;
        var cut = limit;
        // back up to the start of a line so a table or a list is not cut in the middle of a row
        while (cut > 0 && text[cut - 1] != '\n') cut--;
        if (cut == 0) cut = limit;
        if (char.IsHighSurrogate(text[cut - 1])) cut--;
        return text[..cut];
    }
}

/// <summary>Reads the first bytes of a regular file: never more than <see cref="TextDecoding.MaxBytes"/>, never a device, never a cloud file that is not on this PC.</summary>
public static class TextFileReader
{
    public sealed record Read(byte[] Bytes, long FileSize);

    public enum Failure { NotARegularFile, OnlineOnly, Unreadable }

    public sealed class ReadException(Failure failure) : Exception(failure.ToString())
    {
        public Failure Failure { get; } = failure;
    }

    // a file whose content is not on this disk (OneDrive "online only"): reading it would download it
    private const FileAttributes RecallOnDataAccess = (FileAttributes)0x400000;

    public static Read ReadFirst(string path, int maxBytes = TextDecoding.MaxBytes, CancellationToken cancellation = default)
    {
        try
        {
            var api = PathUtil.ForApi(path);
            var attributes = File.GetAttributes(api);
            if ((attributes & (FileAttributes.Directory | FileAttributes.Device)) != 0) throw new ReadException(Failure.NotARegularFile);
            if ((attributes & (RecallOnDataAccess | FileAttributes.Offline)) != 0) throw new ReadException(Failure.OnlineOnly);
            using var stream = new FileStream(api, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 4096, FileOptions.SequentialScan);
            var size = stream.Length;
            var buffer = new byte[(int)Math.Min(maxBytes, Math.Max(0, size))];
            var total = 0;
            while (total < buffer.Length)
            {
                cancellation.ThrowIfCancellationRequested();
                var got = stream.Read(buffer, total, buffer.Length - total);
                if (got == 0) break;
                total += got;
            }
            if (total < buffer.Length) Array.Resize(ref buffer, total);
            return new Read(buffer, Math.Max(size, total));
        }
        catch (ReadException) { throw; }
        catch (OperationCanceledException) { throw; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException)
        {
            throw new ReadException(Failure.Unreadable);
        }
    }
}

/// <summary>What the text preview remembers between launches (<c>settings\previewtext.json</c>): the Rendered / Source choice for Markdown.</summary>
public sealed record PreviewTextSettings(bool MarkdownSource = false)
{
    public static PreviewTextSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new PreviewTextSettings();
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind != JsonValueKind.Object) return new PreviewTextSettings();
            // an unknown or missing value (a file written by another build) is the default, never a reset of the whole file
            return new PreviewTextSettings(document.RootElement.TryGetProperty("markdownMode", out var mode)
                && mode.ValueKind == JsonValueKind.String && mode.GetString() == "source");
        }
        catch (JsonException) { return new PreviewTextSettings(); }
    }

    public string ToJson() => JsonSerializer.Serialize(new { markdownMode = MarkdownSource ? "source" : "rendered" });
}
