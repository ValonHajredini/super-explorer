using System.Collections.Concurrent;
using SuperExplorer.Core;
using Windows.Media.Editing;
using Windows.Media.MediaProperties;
using Windows.Storage;
using Windows.Storage.FileProperties;
using Windows.Foundation;

namespace SuperExplorer.App.Features.PreviewMedia;

/// <summary>What one probe of a file found: the facts and the two pictures (as encoded bytes, so nothing of the UI thread is held).</summary>
internal sealed record MediaProbed(MediaFacts Facts, byte[]? Poster, byte[]? Cover);

/// <summary>
/// Probes media files off the UI thread, two at a time and the NEWEST request first (holding ↓ through a folder of movies reads the one
/// you stop on). Nothing reads a whole file: the shell's property handlers, the media foundation profile and ONE frame (video) or the
/// embedded cover (audio) are all that is asked. Results are kept (last 64, keyed on path + date + size) for the info rows.
/// </summary>
internal static class MediaLoading
{
    private static readonly LifoQueue Gate = new(2, "SuperExplorer preview media");
    private static readonly ConcurrentDictionary<string, (long Modified, long Size, MediaFacts Facts)> Known = new(StringComparer.OrdinalIgnoreCase);
    private static int requests, probed, failed, cancelled, inFlight, peakInFlight, live, delayMilliseconds;
    private const System.IO.FileAttributes RecallOnDataAccess = (System.IO.FileAttributes)0x400000;

    public static void SetTestDelay(int milliseconds) => delayMilliseconds = Math.Max(0, milliseconds);
    public static void RendererMade() => Interlocked.Increment(ref live);
    public static void RendererLet() => Interlocked.Decrement(ref live);
    public static int Live => Volatile.Read(ref live);

    public static object Stats => new
    {
        requests = Volatile.Read(ref requests), probed = Volatile.Read(ref probed), failed = Volatile.Read(ref failed),
        cancelled = Volatile.Read(ref cancelled), inFlight = Volatile.Read(ref inFlight), peakInFlight = Volatile.Read(ref peakInFlight),
        waiting = Gate.WaitingCount,
    };

    /// <summary>The facts of a file already probed and unchanged since (null until then): the info rows read this.</summary>
    public static MediaFacts? FactsOf(FileEntry entry) =>
        Known.TryGetValue(entry.Path, out var k) && k.Modified == (entry.Modified?.Ticks ?? 0) && k.Size == (entry.Size ?? -1) ? k.Facts : null;

    public static async Task<MediaProbed> ProbeAsync(FileEntry entry, CancellationToken cancellation)
    {
        Interlocked.Increment(ref requests);
        try
        {
            var result = await Gate.Run(() => Counted(() => Probe(entry, cancellation)), cancellation).ConfigureAwait(true);
            if (result.Facts.Outcome == MediaOutcome.Unplayable) Interlocked.Increment(ref failed);
            else Interlocked.Increment(ref probed);
            Remember(entry, result.Facts);
            return result;
        }
        catch (OperationCanceledException)
        {
            Interlocked.Increment(ref cancelled);
            throw;
        }
    }

    private static void Remember(FileEntry entry, MediaFacts facts)
    {
        if (Known.Count >= 64) foreach (var key in Known.Keys.Take(16)) Known.TryRemove(key, out _);
        Known[entry.Path] = (entry.Modified?.Ticks ?? 0, entry.Size ?? -1, facts);
    }

    private static T Counted<T>(Func<T> work)
    {
        var now = Interlocked.Increment(ref inFlight);
        int seen;
        while (now > (seen = Volatile.Read(ref peakInFlight)) && Interlocked.CompareExchange(ref peakInFlight, now, seen) != seen) { }
        try { return work(); }
        finally { Interlocked.Decrement(ref inFlight); }
    }

    private static T Wait<T>(IAsyncOperation<T> operation, CancellationToken cancellation) =>
        System.WindowsRuntimeSystemExtensions.AsTask(operation, cancellation).GetAwaiter().GetResult();

    private static MediaProbed Probe(FileEntry entry, CancellationToken cancellation)
    {
        var wait = delayMilliseconds;
        if (wait > 0 && cancellation.WaitHandle.WaitOne(wait)) cancellation.ThrowIfCancellationRequested();
        cancellation.ThrowIfCancellationRequested();

        var kind = PreviewMediaKinds.Kind(entry.Extension, entry.Size) ?? PreviewMediaKind.Video;
        try
        {
            if ((System.IO.File.GetAttributes(entry.Path) & (RecallOnDataAccess | System.IO.FileAttributes.Offline)) != 0)
                return new MediaProbed(MediaFacts.Unplayable, null, null); // an online-only file is never fetched just to look
            var file = Wait(StorageFile.GetFileFromPathAsync(entry.Path), cancellation);

            var isProtected = false;
            try
            {
                var bag = Wait(file.Properties.RetrievePropertiesAsync(["System.DRM.IsProtected"]), cancellation);
                isProtected = bag.TryGetValue("System.DRM.IsProtected", out var value) && value is true;
            }
            catch (Exception) when (!cancellation.IsCancellationRequested) { }
            if (isProtected) return new MediaProbed(new MediaFacts(MediaOutcome.Protected), null, null);

            MediaEncodingProfile? profile = null;
            try { profile = Wait(MediaEncodingProfile.CreateFromFileAsync(file), cancellation); }
            catch (Exception) when (!cancellation.IsCancellationRequested) { }
            var hasVideo = profile?.Video is { Width: > 0, Height: > 0 };
            var hasAudio = profile?.Audio is { SampleRate: > 0 };
            var outcome = PreviewMediaRules.Outcome(profile != null, false, hasVideo || hasAudio);
            if (outcome != MediaOutcome.Playable) return new MediaProbed(new MediaFacts(outcome), null, null);
            cancellation.ThrowIfCancellationRequested();

            double? duration = null;
            string? title = null, artist = null, album = null;
            var rotation = 0;
            try
            {
                var music = Wait(file.Properties.GetMusicPropertiesAsync(), cancellation);
                if (music.Duration > TimeSpan.Zero) duration = music.Duration.TotalSeconds;
                title = PreviewMediaRules.Clean(music.Title);
                artist = PreviewMediaRules.Clean(music.Artist);
                album = PreviewMediaRules.Clean(music.Album);
            }
            catch (Exception) when (!cancellation.IsCancellationRequested) { }
            if (hasVideo)
            {
                try
                {
                    var video = Wait(file.Properties.GetVideoPropertiesAsync(), cancellation);
                    if (video.Duration > TimeSpan.Zero) duration = video.Duration.TotalSeconds;
                    title ??= PreviewMediaRules.Clean(video.Title);
                    rotation = video.Orientation switch
                    {
                        VideoOrientation.Rotate90 => 90,
                        VideoOrientation.Rotate180 => 180,
                        VideoOrientation.Rotate270 => 270,
                        _ => 0,
                    };
                }
                catch (Exception) when (!cancellation.IsCancellationRequested) { }
            }

            int? width = null, height = null;
            double? rate = null;
            var codecs = new List<string>();
            if (hasVideo)
            {
                var size = PreviewMediaFormat.DisplaySize((int)profile!.Video.Width, (int)profile.Video.Height, rotation);
                (width, height) = (size.Width, size.Height);
                var fr = profile.Video.FrameRate;
                if (fr.Denominator > 0 && fr.Numerator > 0) rate = (double)fr.Numerator / fr.Denominator;
                codecs.Add(PreviewMediaFormat.CodecName(profile.Video.Subtype));
            }
            if (hasAudio) codecs.Add(PreviewMediaFormat.CodecName(profile!.Audio.Subtype));

            var facts = new MediaFacts(MediaOutcome.Playable)
            {
                HasVideo = hasVideo, Duration = duration, Width = width, Height = height, FrameRate = rate, Codecs = codecs,
                Title = title, Artist = artist, Album = album,
            };
            byte[]? poster = null, cover = null;
            if (hasVideo) poster = Poster(file, facts, cancellation);
            else cover = Cover(file, cancellation);
            return new MediaProbed(facts, poster, cover);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) when (cancellation.IsCancellationRequested) { throw new OperationCanceledException(cancellation); }
        catch (Exception) { return new MediaProbed(MediaFacts.Unplayable, null, null); }
    }

    /// <summary>One frame, a tenth of the way in (at most one second): decoded by the media foundation, ≤ 640 pixels wide. A failure is no poster, never a failed file.</summary>
    private static byte[]? Poster(StorageFile file, MediaFacts facts, CancellationToken cancellation)
    {
        try
        {
            var clip = Wait(MediaClip.CreateFromFileAsync(file), cancellation);
            var composition = new MediaComposition();
            composition.Clips.Add(clip);
            var w = Math.Min(facts.Width ?? PreviewMediaRules.PosterMaxPixels, PreviewMediaRules.PosterMaxPixels);
            var h = Math.Max(1, (int)Math.Round(w * (double)(facts.Height ?? 9) / Math.Max(1, facts.Width ?? 16)));
            var at = TimeSpan.FromSeconds(Math.Min(PreviewMediaRules.PosterTime(facts.Duration), Math.Max(0, clip.OriginalDuration.TotalSeconds - 0.05)));
            using var stream = Wait(composition.GetThumbnailAsync(at, w, h, VideoFramePrecision.NearestFrame), cancellation);
            return ReadAll(stream);
        }
        catch (Exception) when (!cancellation.IsCancellationRequested)
        {
            return Thumbnail(file, ThumbnailMode.VideosView, PreviewMediaRules.PosterMaxPixels, requireImage: false, cancellation);
        }
    }

    /// <summary>The cover art in the tags (null when the file has none: the shell then only has the generic icon).</summary>
    private static byte[]? Cover(StorageFile file, CancellationToken cancellation) =>
        Thumbnail(file, ThumbnailMode.MusicView, PreviewMediaRules.ArtworkMaxPixels, requireImage: true, cancellation);

    private static byte[]? Thumbnail(StorageFile file, ThumbnailMode mode, int size, bool requireImage, CancellationToken cancellation)
    {
        try
        {
            using var thumb = Wait(file.GetThumbnailAsync(mode, (uint)size), cancellation);
            if (thumb == null || thumb.Size == 0) return null;
            return !requireImage || thumb.Type == ThumbnailType.Image ? ReadAll(thumb) : null;
        }
        catch (Exception) when (!cancellation.IsCancellationRequested) { return null; }
    }

    private static byte[] ReadAll(Windows.Storage.Streams.IRandomAccessStream stream)
    {
        var length = (int)Math.Min(stream.Size, 16 * 1024 * 1024);
        var bytes = new byte[length];
        using var input = stream.GetInputStreamAt(0);
        using var reader = new Windows.Storage.Streams.DataReader(input);
        Wait(reader.LoadAsync((uint)length), CancellationToken.None);
        reader.ReadBytes(bytes);
        return bytes;
    }
}
