using System.Collections.Concurrent;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewSheet;

/// <summary>
/// Opens spreadsheets and reads their sheets off the UI thread, two at a time and the NEWEST request first: arrowing through a
/// folder of workbooks opens the one the user stops on (a renderer let go of cancels its request). Core's readers check the cancel
/// token every few thousand rows / elements, so a workbook the selection has passed stops parsing.
/// </summary>
internal static class SheetLoading
{
    private static readonly LifoQueue Gate = new(2, "SuperExplorer preview sheets");
    private static readonly ConcurrentDictionary<string, Facts> Known = new(StringComparer.OrdinalIgnoreCase);
    private static int requests, opened, tables, cancelled, failed, inFlight, peakInFlight, live, delayMilliseconds;

    private sealed record Facts(long Modified, long Size, string? Sheets, string? Delimiter, string? Encoding);

    public static void SetTestDelay(int milliseconds) => delayMilliseconds = Math.Max(0, milliseconds);
    public static void RendererMade() => Interlocked.Increment(ref live);
    public static void RendererLet() => Interlocked.Decrement(ref live);

    public static object Stats => new
    {
        requests = Volatile.Read(ref requests), opened = Volatile.Read(ref opened), tables = Volatile.Read(ref tables), cancelled = Volatile.Read(ref cancelled),
        failed = Volatile.Read(ref failed), inFlight = Volatile.Read(ref inFlight), peakInFlight = Volatile.Read(ref peakInFlight),
        waiting = Gate.WaitingCount, liveRenderers = Volatile.Read(ref live),
    };

    public static string? SheetsLabel(FileEntry entry) => Fact(entry)?.Sheets;
    public static string? DelimiterLabel(FileEntry entry) => Fact(entry)?.Delimiter;
    public static string? EncodingLabel(FileEntry entry) => Fact(entry)?.Encoding;

    private static Facts? Fact(FileEntry entry) =>
        Known.TryGetValue(entry.Path, out var f) && f.Modified == (entry.Modified?.Ticks ?? 0) && f.Size == (entry.Size ?? -1) ? f : null;

    /// <summary>What a finished read teaches the info rows (a workbook's sheet count, a text file's delimiter and encoding).</summary>
    public static void Learn(FileEntry entry, SheetWorkbook book)
    {
        var plain = book.Format.IsPlainText();
        Known[entry.Path] = new Facts(entry.Modified?.Ticks ?? 0, entry.Size ?? -1,
            plain ? null : book.SheetNames.Count.ToString(),
            plain && book.Delimiter is { } d ? SheetText.DelimiterName(d) : null,
            plain && book.Encoding is { } e && e != SheetTextEncoding.Utf8 ? SheetTextDecoding.Name(e) : null);
        Preview.PreviewHub.InvalidateRows();
    }

    public static async Task<SheetWorkbook> OpenAsync(FileEntry entry, SheetFormat format, CancellationToken token)
    {
        Interlocked.Increment(ref requests);
        try
        {
            var book = await Gate.Run(() => Counted(() =>
            {
                token.ThrowIfCancellationRequested();
                if (delayMilliseconds > 0 && token.WaitHandle.WaitOne(delayMilliseconds)) throw new OperationCanceledException(token);
                return SheetWorkbook.Open(entry.Path, format, cancel: token);
            }), token).ConfigureAwait(true);
            Interlocked.Increment(ref opened);
            return book;
        }
        catch (OperationCanceledException) { Interlocked.Increment(ref cancelled); throw; }
        catch (Exception) { Interlocked.Increment(ref failed); throw; }
    }

    public static async Task<SheetTable> TableAsync(SheetWorkbook book, int index, CancellationToken token)
    {
        try
        {
            var table = await Gate.Run(() => Counted(() => book.Table(index, token)), token).ConfigureAwait(true);
            Interlocked.Increment(ref tables);
            return table;
        }
        catch (OperationCanceledException) { Interlocked.Increment(ref cancelled); throw; }
        catch (Exception) { Interlocked.Increment(ref failed); throw; }
    }

    private static T Counted<T>(Func<T> work)
    {
        var now = Interlocked.Increment(ref inFlight);
        int peak;
        while (now > (peak = Volatile.Read(ref peakInFlight)) && Interlocked.CompareExchange(ref peakInFlight, now, peak) != peak) { }
        try { return work(); }
        finally { Interlocked.Decrement(ref inFlight); }
    }
}
