using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.IconView;

/// <summary>What every icon view shares: the icon size, the thumbnail service, the icons and the folder counts. UI thread only.</summary>
internal static class IconViewState
{
    private static double? size;
    private static DispatcherQueueTimer? save;
    private static ThumbnailService? thumbnails;
    private static readonly ByteLimitedCache<(string Key, int Pixels), ImageSource> icons = new(32 * 1024 * 1024);
    private static readonly LifoQueue counting = new(4, "SuperExplorer item counts");

    public static event Action? IconSizeChanged;

    /// <summary>One size for the whole app, remembered in <c>settings\icon-view.json</c>.</summary>
    public static double IconSize(WindowContext window) => size ??= IconViewSettings.FromJson(
        SettingsFile.Read(SettingsFile.PathFor(window.Services.Environment.UserData, "icon-view"))).IconSize;

    public static void SetIconSize(WindowContext window, double wanted)
    {
        var next = IconGridMetrics.Clamp(wanted);
        if (next == IconSize(window)) return;
        size = next;
        IconSizeChanged?.Invoke();
        if (save == null)
        {
            var path = SettingsFile.PathFor(window.Services.Environment.UserData, "icon-view");
            save = DispatcherQueue.GetForCurrentThread().CreateTimer();
            save.Interval = TimeSpan.FromMilliseconds(250);
            save.IsRepeating = false;
            // a few bytes: not worth another thread, and it is on disk when this returns
            save.Tick += (_, _) => SettingsFile.Write(path, new IconViewSettings(size!.Value).ToJson());
        }
        save.Stop();
        save.Start();
    }

    public static ThumbnailService Thumbnails(WindowContext window)
    {
        if (thumbnails != null) return thumbnails;
        var delay = 0;
        if (window.Services.Environment.IsE2E) // a test wants requests to pile up, to see them cancelled
            _ = int.TryParse(Environment.GetEnvironmentVariable("SE_THUMBNAIL_DELAY_MS"), out delay);
        return thumbnails = new ThumbnailService(TimeSpan.FromMilliseconds(delay));
    }

    public static ImageSource Bitmap(IconPixels pixels)
    {
        var bitmap = new WriteableBitmap(pixels.Width, pixels.Height);
        using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(pixels.Bgra);
        bitmap.Invalidate();
        return bitmap;
    }

    /// <summary>The file's icon at this size, one image for all files that share it.</summary>
    public static async Task<ImageSource?> IconAsync(WindowContext window, FileEntry entry, int pixels, CancellationToken cancellation)
    {
        var key = (ShellIcons.KeyFor(entry.Path, entry.IsDirectory, entry.IsLink), pixels);
        if (icons.TryGet(key, out var known)) return known;
        var made = await Thumbnails(window).IconAsync(entry, pixels, cancellation);
        if (made == null) return null;
        if (icons.TryGet(key, out known)) return known;
        var image = Bitmap(made);
        icons.Set(key, image, made.Bgra.Length);
        return image;
    }

    public static Task<int?> CountAsync(string folder, CancellationToken cancellation) =>
        counting.Run(() => FolderItemCounter.Count(folder), cancellation);
}
