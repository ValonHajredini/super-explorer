using System.Collections.Concurrent;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.TextPreview;

/// <summary>What the reader made of a file, ready to draw: the lines, their colours line by line, and (Markdown) the blocks.</summary>
internal sealed class LoadedText
{
    public required TextDecoding.Content Content { get; init; }
    public required TextDecoding.Model Model { get; init; }
    public required TextKind Kind { get; init; }
    /// <summary>Colour spans of each line (offsets inside the line); null where a line has none. Empty for plain text and rendered Markdown.</summary>
    public required IReadOnlyList<HighlightSpan>?[] LineSpans { get; init; }
    /// <summary>Markdown only: the document, parsed from the first 300,000 characters.</summary>
    public IReadOnlyList<MarkdownBlock>? Blocks { get; init; }
    public bool MarkdownCut { get; init; }
    public TextFileReader.Failure? Failure { get; init; }
}

/// <summary>
/// Reads the files the text preview shows, off the UI thread, two at a time and the NEWEST request first: arrowing through a folder
/// of logs reads the one the user stops on, and the ones passed over leave the queue unread (a renderer let go cancels its request).
/// What it learns about a file (its line count and encoding) is kept for the info rows.
/// </summary>
internal static class TextLoading
{
    private static readonly LifoQueue Gate = new(2, "SuperExplorer preview text");
    private static readonly ConcurrentDictionary<string, Facts> Known = new(StringComparer.OrdinalIgnoreCase);
    private static int requests, loaded, cancelled, failed, inFlight, peakInFlight, live, delayMilliseconds;

    private sealed record Facts(long Modified, long Size, string Lines, string? Encoding);

    /// <summary>For tests only (<c>SE_PREVIEW_DELAY_MS</c> under <c>SE_E2E=1</c>): every read waits this long, cancellably, once it has its turn.</summary>
    public static void SetTestDelay(int milliseconds) => delayMilliseconds = Math.Max(0, milliseconds);

    public static void RendererMade() => Interlocked.Increment(ref live);
    public static void RendererLet() => Interlocked.Decrement(ref live);

    public static object Stats => new
    {
        requests = Volatile.Read(ref requests), loaded = Volatile.Read(ref loaded), cancelled = Volatile.Read(ref cancelled),
        failed = Volatile.Read(ref failed), inFlight = Volatile.Read(ref inFlight), peakInFlight = Volatile.Read(ref peakInFlight),
        waiting = Gate.WaitingCount, liveRenderers = Volatile.Read(ref live),
    };

    /// <summary>The value of the "Lines" row, once the file has been read (null before, or when the file changed since).</summary>
    public static string? LinesLabel(FileEntry entry) => Fact(entry)?.Lines;

    /// <summary>The value of the "Encoding" row: only when it is not UTF-8.</summary>
    public static string? EncodingLabel(FileEntry entry) => Fact(entry)?.Encoding;

    private static Facts? Fact(FileEntry entry) =>
        Known.TryGetValue(entry.Path, out var f) && f.Modified == (entry.Modified?.Ticks ?? 0) && f.Size == (entry.Size ?? -1) ? f : null;

    public static async Task<LoadedText> LoadAsync(FileEntry entry, CancellationToken cancellation)
    {
        Interlocked.Increment(ref requests);
        try
        {
            var result = await Gate.Run(() => Counted(() => Read(entry, cancellation)), cancellation).ConfigureAwait(true);
            Interlocked.Increment(ref loaded);
            return result;
        }
        catch (OperationCanceledException)
        {
            Interlocked.Increment(ref cancelled);
            throw;
        }
        catch (Exception)
        {
            Interlocked.Increment(ref failed);
            throw;
        }
    }

    private static T Counted<T>(Func<T> work)
    {
        var now = Interlocked.Increment(ref inFlight);
        int peak;
        while (now > (peak = Volatile.Read(ref peakInFlight)) && Interlocked.CompareExchange(ref peakInFlight, now, peak) != peak) { }
        try { return work(); }
        finally { Interlocked.Decrement(ref inFlight); }
    }

    private static LoadedText Read(FileEntry entry, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        if (delayMilliseconds > 0 && cancellation.WaitHandle.WaitOne(delayMilliseconds)) throw new OperationCanceledException(cancellation);
        var kind = TextKinds.Classify(entry.Name, entry.Extension, entry.IsDirectory) ?? new TextKind(TextKindType.Text, SyntaxLanguage.Plain, "Text", Guessed: true);

        TextFileReader.Read read;
        try { read = TextFileReader.ReadFirst(entry.Path, TextDecoding.MaxBytes, cancellation); }
        catch (TextFileReader.ReadException error) { return Failed(kind, error.Failure); }
        cancellation.ThrowIfCancellationRequested();

        var model = TextDecoding.Build(read.Bytes, read.FileSize);
        if (model.Content != TextDecoding.Content.Text)
            return new LoadedText { Content = model.Content, Model = model, Kind = kind, LineSpans = [] };

        cancellation.ThrowIfCancellationRequested();
        var spans = kind.Language != SyntaxLanguage.Plain && kind.Type != TextKindType.Text
            ? PerLine(model.Lines, kind.Language)
            : [];
        cancellation.ThrowIfCancellationRequested();

        IReadOnlyList<MarkdownBlock>? blocks = null;
        var cut = false;
        if (kind.Type == TextKindType.Markdown)
        {
            var text = model.Text;
            var prefix = TextDecoding.MarkdownPrefix(text);
            cut = prefix != null;
            blocks = MarkdownParser.Parse(prefix ?? text);
        }
        cancellation.ThrowIfCancellationRequested();

        Known[entry.Path] = new Facts(entry.Modified?.Ticks ?? 0, entry.Size ?? -1, TextDecoding.LinesLabel(model),
            model.Encoding == TextEncodingKind.Utf8 ? null : TextDecoding.Name(model.Encoding));
        PreviewHub.InvalidateRows();
        return new LoadedText { Content = TextDecoding.Content.Text, Model = model, Kind = kind, LineSpans = spans, Blocks = blocks, MarkdownCut = cut };
    }

    private static LoadedText Failed(TextKind kind, TextFileReader.Failure failure) => new()
    {
        Content = TextDecoding.Content.Text, Model = TextDecoding.Build([], 0), Kind = kind, LineSpans = [], Failure = failure,
    };

    /// <summary>Colours the whole text once, then cuts the spans at the line ends so each row draws its own.</summary>
    internal static IReadOnlyList<HighlightSpan>?[] PerLine(IReadOnlyList<string> lines, SyntaxLanguage language)
    {
        var result = new IReadOnlyList<HighlightSpan>?[lines.Count];
        var all = SyntaxHighlighter.Spans(string.Join('\n', lines), language);
        if (all.Count == 0) return result;
        var line = 0;
        var lineStart = 0;
        var buckets = new List<HighlightSpan>?[lines.Count];
        foreach (var span in all)
        {
            var at = span.Location;
            var end = span.End;
            while (at < end)
            {
                while (line < lines.Count - 1 && lineStart + lines[line].Length < at) { lineStart += lines[line].Length + 1; line++; }
                var lineEnd = lineStart + lines[line].Length;
                var pieceEnd = Math.Min(end, lineEnd);
                if (pieceEnd > at) (buckets[line] ??= []).Add(new HighlightSpan(span.Kind, at - lineStart, pieceEnd - at));
                at = Math.Max(pieceEnd, at) + (pieceEnd >= end ? 0 : 1); // step over the line break the span runs through
                if (pieceEnd >= end) break;
            }
        }
        for (var i = 0; i < buckets.Length; i++) result[i] = buckets[i];
        return result;
    }
}
