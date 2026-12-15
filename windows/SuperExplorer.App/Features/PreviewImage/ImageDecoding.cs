using System.Collections.Concurrent;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.PreviewImage;

/// <summary>One decoded picture: the pixels (upright, premultiplied BGRA) and what is known of the file.</summary>
internal sealed record ImageLoad(
    IconPixels Pixels, int NaturalWidth, int NaturalHeight, int LongSide, IReadOnlyList<int> Plan, bool ByShell);

/// <summary>
/// Decodes the pictures the pane shows, off the UI thread, two at a time and the NEWEST request first: arrowing through a folder of
/// photos decodes the one the user stops on, and the ones passed over leave the queue unread (a request whose renderer was let go is
/// cancelled). A big picture is decoded in two passes (<see cref="ImageDecodePlan"/>); one of more than 64 megapixels is never opened
/// here — the shell draws it.
/// </summary>
internal static class ImageDecoding
{
    private static readonly LifoQueue Gate = new(2, "SuperExplorer preview images");
    private static readonly ConcurrentDictionary<string, (long Modified, long Size, int Width, int Height)> Facts = new(StringComparer.OrdinalIgnoreCase);
    private static int requests, decoded, cancelled, failed, inFlight, peakInFlight, live, delayMilliseconds;
    // a file whose content is not on this disk (OneDrive "online only"): reading it would download it
    private const FileAttributes RecallOnDataAccess = (FileAttributes)0x400000;

    /// <summary>For tests only (<c>SE_PREVIEW_DELAY_MS</c> under <c>SE_E2E=1</c>): every decode waits this long, cancellably, once it has its turn.</summary>
    public static void SetTestDelay(int milliseconds) => delayMilliseconds = Math.Max(0, milliseconds);

    public static void RendererMade() => Interlocked.Increment(ref live);
    public static void RendererLet() => Interlocked.Decrement(ref live);

    public static object Stats => new
    {
        requests = Volatile.Read(ref requests), decoded = Volatile.Read(ref decoded), cancelled = Volatile.Read(ref cancelled),
        failed = Volatile.Read(ref failed), inFlight = Volatile.Read(ref inFlight), peakInFlight = Volatile.Read(ref peakInFlight),
        waiting = Gate.WaitingCount, liveRenderers = Volatile.Read(ref live),
    };

    /// <summary>What the header said, for the "Dimensions" row (null until the picture has been read, or when the file changed since).</summary>
    public static (int Width, int Height)? Dimensions(FileEntry entry) =>
        Facts.TryGetValue(entry.Path, out var f) && f.Modified == (entry.Modified?.Ticks ?? 0) && f.Size == (entry.Size ?? -1)
            ? (f.Width, f.Height) : null;

    /// <summary>The first pass: the header and the picture at the quick size (or the only size). Throws when it cannot be shown.</summary>
    public static async Task<ImageLoad> QuickAsync(WindowContext window, FileEntry entry, CancellationToken cancellation)
    {
        Interlocked.Increment(ref requests);
        try
        {
            ImageLoad result;
            try { result = await Gate.Run(() => Counted(() => Quick(entry, cancellation)), cancellation).ConfigureAwait(true); }
            catch (Exception error) when (error is not OperationCanceledException && !cancellation.IsCancellationRequested)
            {
                // a format Windows' decoder lacks (an SVG, a codec nobody installed): the shell may still have a picture of it
                var shell = await IconViewState.Thumbnails(window).ThumbnailAsync(entry, 1024, cancellation);
                if (shell == null) throw;
                var (width, height) = Dimensions(entry) ?? (shell.Width, shell.Height);
                result = new ImageLoad(shell, width, height, Math.Max(shell.Width, shell.Height), [], ByShell: true);
            }
            Interlocked.Increment(ref decoded);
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

    /// <summary>The detailed pass (zooming): the picture at <paramref name="side"/>.</summary>
    public static async Task<ImageLoad> DetailAsync(FileEntry entry, int side, CancellationToken cancellation)
    {
        Interlocked.Increment(ref requests);
        try
        {
            var result = await Gate.Run(() => Counted(() => Detail(entry, side, cancellation)), cancellation).ConfigureAwait(true);
            Interlocked.Increment(ref decoded);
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

    private static ImageFile OpenImage(FileEntry entry, CancellationToken cancellation)
    {
        try
        {
            if ((File.GetAttributes(PathUtil.ForApi(entry.Path)) & (RecallOnDataAccess | FileAttributes.Offline)) != 0)
                throw new IOException("This picture is not on this PC yet.");
        }
        catch (UnauthorizedAccessException) { throw new IOException("Not allowed."); }
        return ImageFile.Open(entry.Path, cancellation);
    }

    private static ImageLoad Quick(FileEntry entry, CancellationToken cancellation)
    {
        Wait(cancellation);
        using var image = OpenImage(entry, cancellation);
        var (width, height) = ImageZoom.DisplaySize(image.Width, image.Height, image.Orientation);
        Facts[entry.Path] = (entry.Modified?.Ticks ?? 0, entry.Size ?? -1, (int)width, (int)height);
        Preview.PreviewHub.InvalidateRows();
        var plan = ImageDecodePlan.Sides(image.Width, image.Height);
        if (plan.Count == 0)
            throw new NotSupportedException("A picture too big to decode here: the shell draws it."); // QuickAsync falls back to the shell
        var pixels = image.Decode(plan[0], cancellation);
        return new ImageLoad(pixels, (int)width, (int)height, plan[0], plan, ByShell: false);
    }

    private static ImageLoad Detail(FileEntry entry, int side, CancellationToken cancellation)
    {
        Wait(cancellation);
        using var image = OpenImage(entry, cancellation);
        var (width, height) = ImageZoom.DisplaySize(image.Width, image.Height, image.Orientation);
        return new ImageLoad(image.Decode(side, cancellation), (int)width, (int)height, side, [side], ByShell: false);
    }
}
