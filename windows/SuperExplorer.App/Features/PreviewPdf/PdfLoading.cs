using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices.WindowsRuntime;
using SuperExplorer.Core;
using Windows.Data.Pdf;
using Windows.Storage;
using Windows.Storage.Streams;

namespace SuperExplorer.App.Features.PreviewPdf;

internal enum PdfOpenState { Loaded, Locked, WrongPassword, Failed }

/// <summary>An open document: the pages Windows draws and, when this app can read the file's structure, the readers for text and links.</summary>
internal sealed class PdfOpened : IDisposable
{
    public PdfOpenState State { get; init; }
    public PdfDocument? Document { get; init; }
    public int PageCount { get; init; }
    /// <summary>The size of page 1 (device-independent pixels), the estimate for every page not drawn yet.</summary>
    public (double Width, double Height) FirstPage { get; init; } = (612, 792);
    public int OpenMilliseconds { get; init; }
    /// <summary>True when the file was read into memory (up to 48 MB); false when it is read from disk page by page.</summary>
    public bool InMemory { get; init; }
    /// <summary>Links and page boxes. Null when the structure could not be read (the pages still draw). Use under <see cref="LinkGate"/>.</summary>
    public PdfReader? LinkReader { get; init; }
    public readonly object LinkGate = new();
    /// <summary>Text for Find: its own reader, so a long search never holds up the links of the page on screen. Use under <see cref="FindGate"/>.</summary>
    public PdfReader? FindReader { get; init; }
    public readonly object FindGate = new();
    public string? Failure { get; init; }
    private IDisposable? keepAlive;
    public void KeepAlive(IDisposable resource) => keepAlive = resource;

    public bool CanSearch => FindReader is { Lock: PdfLockState.Open };

    public void Dispose()
    {
        lock (LinkGate) LinkReader?.Dispose();
        lock (FindGate) FindReader?.Dispose();
        keepAlive?.Dispose();
    }
}

/// <summary>
/// Opens and draws PDFs off the UI thread, two at a time and the NEWEST request first (holding ↓ through a folder of PDFs opens the one
/// you stop on). Windows.Data.Pdf draws the pages — it renders bitmaps and nothing else: no script, no action, no network — and this
/// app's own reader (Core) supplies the links and the text. A file up to 48 MB is read into memory once; a bigger one is opened by path.
/// </summary>
internal static class PdfLoading
{
    private static readonly LifoQueue Gate = new(2, "SuperExplorer preview pdf");
    private static readonly ConcurrentDictionary<string, (long Modified, long Size, int Pages)> Facts = new(StringComparer.OrdinalIgnoreCase);
    private static int requests, opened, failed, cancelled, rendered, inFlight, peakInFlight, live, delayMilliseconds;
    private const System.IO.FileAttributes RecallOnDataAccess = (System.IO.FileAttributes)0x400000;
    // ERROR_WRONG_PASSWORD
    private const int WrongPassword = unchecked((int)0x8007052B);

    public static void SetTestDelay(int milliseconds) => delayMilliseconds = Math.Max(0, milliseconds);
    public static void RendererMade() => Interlocked.Increment(ref live);
    public static void RendererLet() => Interlocked.Decrement(ref live);

    public static object Stats => new
    {
        requests = Volatile.Read(ref requests), opened = Volatile.Read(ref opened), failed = Volatile.Read(ref failed),
        cancelled = Volatile.Read(ref cancelled), rendered = Volatile.Read(ref rendered), inFlight = Volatile.Read(ref inFlight),
        peakInFlight = Volatile.Read(ref peakInFlight), waiting = Gate.WaitingCount, liveRenderers = Volatile.Read(ref live),
    };

    /// <summary>The page count the "Pages" row shows (null until the file has been opened, or when it changed since).</summary>
    public static int? Pages(FileEntry entry) =>
        Facts.TryGetValue(entry.Path, out var f) && f.Modified == (entry.Modified?.Ticks ?? 0) && f.Size == (entry.Size ?? -1) ? f.Pages : null;

    public static async Task<PdfOpened> OpenAsync(FileEntry entry, string? password, CancellationToken cancellation)
    {
        Interlocked.Increment(ref requests);
        try
        {
            var result = await Gate.Run(() => Counted(() => Open(entry, password, cancellation)), cancellation).ConfigureAwait(true);
            if (result.State == PdfOpenState.Loaded) Interlocked.Increment(ref opened);
            else if (result.State == PdfOpenState.Failed) Interlocked.Increment(ref failed);
            return result;
        }
        catch (OperationCanceledException)
        {
            Interlocked.Increment(ref cancelled);
            throw;
        }
    }

    /// <summary>One page drawn at <paramref name="pixelWidth"/> pixels wide: the PNG stream and the page's size in device-independent pixels.</summary>
    public static async Task<(IRandomAccessStream Picture, double Width, double Height)> RenderAsync(PdfOpened document, int index, int pixelWidth, CancellationToken cancellation)
    {
        try
        {
            var result = await Gate.Run(() => Counted(() => Render(document, index, pixelWidth, cancellation)), cancellation).ConfigureAwait(true);
            Interlocked.Increment(ref rendered);
            return result;
        }
        catch (OperationCanceledException)
        {
            Interlocked.Increment(ref cancelled);
            throw;
        }
    }

    private static T Counted<T>(Func<T> work)
    {
        var now = Interlocked.Increment(ref inFlight);
        int seen;
        while (now > (seen = Volatile.Read(ref peakInFlight)) && Interlocked.CompareExchange(ref peakInFlight, now, seen) != seen) { }
        try { return work(); }
        finally { Interlocked.Decrement(ref inFlight); }
    }

    private static void Wait(CancellationToken cancellation)
    {
        var wait = delayMilliseconds;
        if (wait > 0 && cancellation.WaitHandle.WaitOne(wait)) cancellation.ThrowIfCancellationRequested();
        cancellation.ThrowIfCancellationRequested();
    }

    private static PdfOpened Open(FileEntry entry, string? password, CancellationToken cancellation)
    {
        Wait(cancellation);
        var clock = Stopwatch.StartNew();
        var path = PathUtil.ForApi(entry.Path);
        try
        {
            if ((File.GetAttributes(path) & (RecallOnDataAccess | System.IO.FileAttributes.Offline)) != 0)
                return new PdfOpened { State = PdfOpenState.Failed, Failure = "online-only" };
        }
        catch (Exception) { return new PdfOpened { State = PdfOpenState.Failed, Failure = "unreadable" }; }

        PdfSource? link = null, find = null;
        InMemoryRandomAccessStream? memory = null;
        try
        {
            var size = new FileInfo(path).Length;
            byte[]? bytes = null;
            if (size <= PdfPreview.InMemoryLimit)
            {
                bytes = File.ReadAllBytes(path);
                link = new PdfMemorySource(bytes);
                find = new PdfMemorySource(bytes);
            }
            else
            {
                link = new PdfFileSource(path);
                find = new PdfFileSource(path);
            }
            cancellation.ThrowIfCancellationRequested();

            // the structure first (cheap): it tells a locked file from a damaged one, whatever Windows' own message
            PdfReader? linkReader = null, findReader = null;
            try
            {
                linkReader = PdfReader.Open(link, password, ownsSource: true);
                findReader = PdfReader.Open(find, password, ownsSource: true);
            }
            catch (PdfException)
            {
                linkReader?.Dispose();
                if (linkReader == null) link.Dispose();
                find.Dispose();
                linkReader = findReader = null;
            }
            link = find = null; // the readers own them now (or they are gone)

            if (linkReader is { Lock: PdfLockState.Locked })
            {
                linkReader.Dispose();
                findReader?.Dispose();
                return new PdfOpened { State = password == null ? PdfOpenState.Locked : PdfOpenState.WrongPassword };
            }

            PdfDocument document;
            try
            {
                if (bytes != null)
                {
                    memory = new InMemoryRandomAccessStream();
                    memory.WriteAsync(bytes.AsBuffer()).AsTask().GetAwaiter().GetResult();
                    memory.Seek(0);
                    document = (password == null
                        ? PdfDocument.LoadFromStreamAsync(memory)
                        : PdfDocument.LoadFromStreamAsync(memory, password)).AsTask().GetAwaiter().GetResult();
                }
                else
                {
                    var file = StorageFile.GetFileFromPathAsync(entry.Path).AsTask().GetAwaiter().GetResult();
                    document = (password == null
                        ? PdfDocument.LoadFromFileAsync(file)
                        : PdfDocument.LoadFromFileAsync(file, password)).AsTask().GetAwaiter().GetResult();
                }
            }
            catch (Exception error) when (error is not OperationCanceledException)
            {
                linkReader?.Dispose();
                findReader?.Dispose();
                memory?.Dispose();
                if (error.HResult == WrongPassword) return new PdfOpened { State = password == null ? PdfOpenState.Locked : PdfOpenState.WrongPassword };
                return new PdfOpened { State = PdfOpenState.Failed, Failure = error.Message };
            }
            if (document.IsPasswordProtected && password == null && document.PageCount == 0)
            {
                linkReader?.Dispose();
                findReader?.Dispose();
                memory?.Dispose();
                return new PdfOpened { State = PdfOpenState.Locked };
            }

            var pages = (int)document.PageCount;
            if (pages <= 0)
            {
                linkReader?.Dispose();
                findReader?.Dispose();
                memory?.Dispose();
                return new PdfOpened { State = PdfOpenState.Failed, Failure = "no pages" };
            }
            var first = (612.0, 792.0);
            using (var page = document.GetPage(0)) first = (page.Size.Width, page.Size.Height);
            Facts[entry.Path] = (entry.Modified?.Ticks ?? 0, entry.Size ?? -1, pages);
            Preview.PreviewHub.InvalidateRows();
            var result = new PdfOpened
            {
                State = PdfOpenState.Loaded, Document = document, PageCount = pages, FirstPage = first,
                OpenMilliseconds = (int)clock.ElapsedMilliseconds, InMemory = bytes != null, LinkReader = linkReader, FindReader = findReader,
            };
            if (memory != null) result.KeepAlive(memory);
            return result;
        }
        catch (OperationCanceledException)
        {
            link?.Dispose();
            find?.Dispose();
            memory?.Dispose();
            throw;
        }
        catch (Exception error)
        {
            link?.Dispose();
            find?.Dispose();
            memory?.Dispose();
            return new PdfOpened { State = PdfOpenState.Failed, Failure = error.Message };
        }
    }

    private static (IRandomAccessStream, double, double) Render(PdfOpened opened, int index, int pixelWidth, CancellationToken cancellation)
    {
        Wait(cancellation);
        using var page = opened.Document!.GetPage((uint)index);
        var size = page.Size;
        var options = new PdfPageRenderOptions { DestinationWidth = (uint)Math.Max(16, pixelWidth) };
        var stream = new InMemoryRandomAccessStream();
        page.RenderToStreamAsync(stream, options).AsTask(cancellation).GetAwaiter().GetResult();
        stream.Seek(0);
        return (stream, size.Width, size.Height);
    }
}
