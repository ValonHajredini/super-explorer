using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Services;

/// <summary>The shell's icons as XAML images, one per icon key. UI thread only; the shell itself is asked on its own thread.</summary>
public sealed class IconImages
{
    private readonly Dictionary<string, ImageSource?> images = new(StringComparer.OrdinalIgnoreCase);

    /// <summary><paramref name="isLink"/>: with the shortcut arrow over it.</summary>
    public bool TryCached(string path, bool isDirectory, out ImageSource? image, bool isLink = false) =>
        images.TryGetValue(ShellIcons.KeyFor(path, isDirectory, isLink), out image);

    public Task<ImageSource?> LoadAsync(string path, bool isDirectory, bool isLink = false) =>
        MakeAsync(ShellIcons.KeyFor(path, isDirectory, isLink), () => ShellIcons.SmallIconAsync(path, isDirectory, isLink));

    /// <summary>The icon of this very folder (a known folder, a drive), not the plain folder's.</summary>
    public Task<ImageSource?> LoadOwnAsync(string path) => MakeAsync("path:" + path, () => ShellIcons.OwnIconAsync(path));

    private async Task<ImageSource?> MakeAsync(string key, Func<Task<IconPixels?>> load)
    {
        if (images.TryGetValue(key, out var found)) return found;
        try
        {
            var pixels = await load();
            if (images.TryGetValue(key, out found)) return found;
            if (pixels == null) return images[key] = null;
            var bitmap = new WriteableBitmap(pixels.Width, pixels.Height);
            using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(pixels.Bgra);
            bitmap.Invalidate();
            return images[key] = bitmap;
        }
        catch (Exception) { return images[key] = null; } // a shell extension that fails costs an icon, never the app
    }
}
