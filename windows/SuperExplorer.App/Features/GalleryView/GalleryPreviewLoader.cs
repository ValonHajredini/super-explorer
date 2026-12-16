using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.GalleryView;

/// <summary>A big picture ready to draw: its pixels and the size it has in its own right (upright, in device-independent pixels).</summary>
/// <param name="Independent">The shell drew it for the room it was given (a document page): it may fill the box, a photo may not.</param>
internal sealed record GalleryPicture(IconPixels Pixels, double NaturalWidth, double NaturalHeight, bool Independent);

/// <summary>
/// The gallery's big preview pictures, off the UI thread. A picture is decoded at the size it is drawn at (<see cref="GalleryLayout.DecodePixels"/>:
/// WIC scales while it decodes), anything else the shell can draw (a document, a video, a picture the decoder lacks or one too big
/// for this process) comes from the thumbnail service, a folder or a file nothing can draw gets <c>null</c> and the view draws its big
/// icon. Two at a time, the NEWEST request first, a cancelled request that still waits leaves the queue unread; cached by file (path,
/// modification time, size) and the box in 256 px steps, 96 MB.
/// </summary>
internal static class GalleryPreviewLoader
{
    private const long CacheLimit = 96L * 1024 * 1024;
    // a file whose content is not on this disk (OneDrive "online only"): reading it would download it
    private const FileAttributes RecallOnDataAccess = (FileAttributes)0x400000;

    private readonly record struct Key(string Path, long Modified, long Size, int BoxWidth, int BoxHeight, int Scale);

    private static readonly LifoQueue Gate = new(2, "SuperExplorer gallery pictures");
    private static readonly ByteLimitedCache<Key, GalleryPicture?> Cache = new(CacheLimit);
    private static int requests, cacheHits, decoded, shell, noPicture, cancelled, failed, inFlight, peakInFlight, delayMilliseconds;

    /// <summary>For tests only (<c>SE_GALLERY_DELAY_MS</c> under <c>SE_E2E=1</c>): every load waits this long, cancellably, once it has its turn.</summary>
    public static void SetTestDelay(int milliseconds) => delayMilliseconds = Math.Max(0, milliseconds);

    public static object Stats => new
    {
        requests = Volatile.Read(ref requests), cacheHits = Volatile.Read(ref cacheHits), decoded = Volatile.Read(ref decoded),
        shell = Volatile.Read(ref shell), noPicture = Volatile.Read(ref noPicture), cancelled = Volatile.Read(ref cancelled),
        failed = Volatile.Read(ref failed), inFlight = Volatile.Read(ref inFlight), peakInFlight = Volatile.Read(ref peakInFlight),
        waiting = Gate.WaitingCount, cacheMB = Cache.Bytes / 1024 / 1024,
    };

    /// <summary>The box in steps, so that a window dragged a little wider asks for nothing new.</summary>
    public static (int Width, int Height) Step((double Width, double Height) box) =>
        ((int)Math.Ceiling(Math.Max(1, box.Width) / GalleryLayout.PixelStep), (int)Math.Ceiling(Math.Max(1, box.Height) / GalleryLayout.PixelStep));

    /// <summary>The picture for <paramref name="entry"/> drawn in <paramref name="box"/>; null = draw its big icon. Throws when cancelled.</summary>
    public static async Task<GalleryPicture?> LoadAsync(
        WindowContext window, FileEntry entry, (double Width, double Height) box, double scale, CancellationToken cancellation)
    {
        Interlocked.Increment(ref requests);
        if (entry.IsDirectory || entry.IsLink || entry.Size == 0)
        {
            Interlocked.Increment(ref noPicture);
            return null;
        }
        var (stepWidth, stepHeight) = Step(box);
        var key = new Key(entry.Path, entry.Modified?.Ticks ?? 0, entry.Size ?? -1, stepWidth, stepHeight, (int)Math.Round(scale * 100));
        if (Cache.TryGet(key, out var known))
        {
            Interlocked.Increment(ref cacheHits);
            if (known == null) Interlocked.Increment(ref noPicture);
            return known;
        }
        try
        {
            GalleryPicture? made = null;
            if (PreviewKinds.IsImage(entry.Extension))
            {
                try
                {
                    made = await Gate.Run(() => Counted(() => Decode(entry, box, scale, cancellation)), cancellation).ConfigureAwait(true);
                    Interlocked.Increment(ref decoded);
                }
                catch (Exception error) when (error is not OperationCanceledException && !cancellation.IsCancellationRequested)
                {
                    made = null; // a format Windows' decoder lacks, or a picture too big for here: the shell may still draw it
                }
            }
            if (made == null)
            {
                await Delay(cancellation).ConfigureAwait(true);
                var pixels = (int)Math.Round(GalleryLayout.ThumbnailPoints(box) * scale);
                var thumbnail = await IconViewState.Thumbnails(window).ThumbnailAsync(entry, pixels, cancellation).ConfigureAwait(true);
                if (thumbnail != null)
                {
                    made = new GalleryPicture(thumbnail, thumbnail.Width, thumbnail.Height, Independent: true);
                    Interlocked.Increment(ref shell);
                }
            }
            if (made == null) Interlocked.Increment(ref noPicture);
            Cache.Set(key, made, made?.Pixels.Bgra.Length ?? 128);
            return made;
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

    private static GalleryPicture Decode(FileEntry entry, (double Width, double Height) box, double scale, CancellationToken cancellation)
    {
        Wait(cancellation);
        try
        {
            if ((File.GetAttributes(PathUtil.ForApi(entry.Path)) & (RecallOnDataAccess | FileAttributes.Offline)) != 0)
                throw new IOException("This picture is not on this PC yet.");
        }
        catch (UnauthorizedAccessException) { throw new IOException("Not allowed."); }
        using var image = ImageFile.Open(entry.Path, cancellation);
        var natural = ImageZoom.DisplaySize(image.Width, image.Height, image.Orientation);
        if (!GalleryLayout.DecodesInProcess(natural)) throw new NotSupportedException("Too big to decode here: the shell draws it.");
        var side = GalleryLayout.DecodePixels(natural, box, scale);
        return new GalleryPicture(image.Decode(side, cancellation), natural.Width, natural.Height, Independent: false);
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

    private static Task Delay(CancellationToken cancellation) =>
        delayMilliseconds > 0 ? Task.Delay(delayMilliseconds, cancellation) : Task.CompletedTask;
}
