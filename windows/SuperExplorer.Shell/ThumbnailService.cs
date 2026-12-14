using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>What the service has done (a test and the benchmark read it).</summary>
public sealed record ThumbnailStats(
    int Requests, int CacheHits, int Generated, int NoThumbnail, int Cancelled, int PeakInFlight, int Waiting, long CacheBytes);

/// <summary>
/// Thumbnails and large icons for every view that draws a file (the Mac's <c>ThumbnailService</c>). Off the caller's thread; at
/// most <see cref="MaxConcurrent"/> thumbnails are made at once and the newest request goes first, so the tiles on screen are
/// served before the ones that scrolled past. Cancel the token (the tile was reused) and a request that still waits leaves the
/// queue. Cached in memory up to a byte limit, keyed by path, modification time, size and pixel size — Windows' own thumbnail
/// cache is the one on disk.
/// </summary>
public sealed class ThumbnailService : IDisposable
{
    public const int MaxConcurrent = 8;
    public const long CacheByteLimit = 192 * 1024 * 1024;
    private const long IconByteLimit = 32 * 1024 * 1024;

    private readonly LifoQueue thumbnails = new(MaxConcurrent, "SuperExplorer thumbnails", Apartment);
    private readonly LifoQueue icons = new(2, "SuperExplorer tile icons", Apartment);
    private readonly ByteLimitedCache<ThumbnailKey, IconPixels?> cache = new(CacheByteLimit);
    private readonly ByteLimitedCache<(string Key, int Pixels), IconPixels?> iconCache = new(IconByteLimit);
    private readonly SemaphoreSlim pdfs = new(2);
    private readonly TimeSpan delay;
    private int requests, cacheHits, generated, noThumbnail, cancelled;

    /// <param name="delay">For tests only: every thumbnail waits this long on its thread, so requests pile up in the queue.</param>
    public ThumbnailService(TimeSpan delay = default) => this.delay = delay;

    public ThumbnailStats Stats => new(
        requests, cacheHits, generated, noThumbnail, cancelled, thumbnails.PeakRunning, thumbnails.WaitingCount, cache.Bytes);

    private static void Apartment(Thread thread) => thread.SetApartmentState(ApartmentState.STA);

    /// <summary>True when the answer is known: <paramref name="pixels"/> is then the picture, or null for "there is none".</summary>
    public bool TryCached(FileEntry entry, int size, out IconPixels? pixels) => cache.TryGet(ThumbnailKey.For(entry, size), out pixels);

    /// <summary>The thumbnail within size × size pixels; null when the file has none. Throws when cancelled.</summary>
    public async Task<IconPixels?> ThumbnailAsync(FileEntry entry, int size, CancellationToken cancellation = default)
    {
        if (!ThumbnailPolicy.WantsThumbnail(entry)) return null;
        Interlocked.Increment(ref requests);
        var key = ThumbnailKey.For(entry, size);
        if (cache.TryGet(key, out var known))
        {
            Interlocked.Increment(ref cacheHits);
            return known;
        }
        try
        {
            var made = await thumbnails.Run(() =>
            {
                if (delay > TimeSpan.Zero) Thread.Sleep(delay);
                cancellation.ThrowIfCancellationRequested();
                return ShellImages.Thumbnail(entry.Path, size);
            }, cancellation).ConfigureAwait(false);
            if (made == null && entry.Extension == "pdf")
            {
                await pdfs.WaitAsync(cancellation).ConfigureAwait(false);
                try { made = await Task.Run(() => ShellImages.PdfFirstPageAsync(entry.Path, size, cancellation), cancellation).ConfigureAwait(false); }
                finally { pdfs.Release(); }
            }
            // made is kept even for a tile that has gone: it is paid for
            cache.Set(key, made, made?.Bgra.Length ?? 128);
            Interlocked.Increment(ref made == null ? ref noThumbnail : ref generated);
            return made;
        }
        catch (OperationCanceledException)
        {
            Interlocked.Increment(ref cancelled);
            throw;
        }
    }

    /// <summary>The icon at this size. Files of a type share one (<see cref="ShellIcons.KeyFor"/>).</summary>
    public async Task<IconPixels?> IconAsync(FileEntry entry, int size, CancellationToken cancellation = default)
    {
        var key = (ShellIcons.KeyFor(entry.Path, entry.IsDirectory, entry.IsLink), size);
        if (iconCache.TryGet(key, out var known)) return known;
        var made = await icons.Run(() => ShellImages.Icon(entry.Path, size), cancellation).ConfigureAwait(false);
        // a path the shell cannot be asked about (past 260 characters) gets its type's small icon
        made ??= await ShellIcons.SmallIconAsync(entry.Path, entry.IsDirectory, entry.IsLink).ConfigureAwait(false);
        iconCache.Set(key, made, made?.Bgra.Length ?? 128);
        return made;
    }

    public bool TryCachedIcon(FileEntry entry, int size, out IconPixels? pixels) =>
        iconCache.TryGet((ShellIcons.KeyFor(entry.Path, entry.IsDirectory, entry.IsLink), size), out pixels);

    public void Dispose()
    {
        thumbnails.Dispose();
        icons.Dispose();
    }
}
