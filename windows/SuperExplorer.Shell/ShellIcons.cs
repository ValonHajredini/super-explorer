using System.Collections.Concurrent;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.Storage.FileSystem;
using Windows.Win32.UI.Shell;
using Windows.Win32.UI.WindowsAndMessaging;

namespace SuperExplorer.Shell;

/// <summary>An icon as pixels: BGRA, 8 bits each, alpha premultiplied, top row first — what a WinUI bitmap takes as it is.</summary>
public sealed record IconPixels(int Width, int Height, byte[] Bgra);

/// <summary>
/// The shell's own small icons — the ones Explorer's details list shows. Most files share their type's icon, asked by extension
/// alone (nothing is opened); a program, a shortcut, an icon file and a drive have an icon of their own and are asked by path.
/// <see cref="KeyFor"/> says which, and is the key to cache under. All shell calls run on one background thread of this class
/// (a single-threaded apartment, which the shell wants), never on the UI thread.
/// </summary>
public static class ShellIcons
{
    /// <summary>Extensions whose icon belongs to the file itself.</summary>
    private static readonly HashSet<string> OwnIcon = new(StringComparer.OrdinalIgnoreCase) { "exe", "lnk", "ico", "cur", "ani", "url", "scr", "msi", "appref-ms" };

    private static readonly ConcurrentDictionary<string, Task<IconPixels?>> Cache = new(StringComparer.OrdinalIgnoreCase);
    private static readonly BlockingCollection<Action> Work = [];
    private static readonly Lazy<Thread> Worker = new(StartWorker);

    /// <summary>
    /// What an icon is cached under: <c>folder</c> for every folder, <c>ext:pdf</c> per type, <c>path:…</c> for the files that carry
    /// their own and for drive roots. (A folder with a custom icon — desktop.ini — shows the plain folder for now.)
    /// </summary>
    public static string KeyFor(string path, bool isDirectory, bool isLink = false)
    {
        var link = isLink ? "link:" : ""; // the same picture with the shortcut arrow over it
        if (PathUtil.IsRoot(path)) return link + "path:" + PathUtil.Normalize(path);
        if (isDirectory) return link + "folder";
        var extension = Kinds.ExtensionOf(PathUtil.Name(path));
        // the shell cannot be asked about a path past the classic limit: such a file gets its type's icon
        return link + (OwnIcon.Contains(extension) && path.Length < PathUtil.MaxPath ? "path:" + path : "ext:" + extension);
    }

    /// <summary>The small icon for an entry; null when the shell has none. Answers from the cache after the first request for a key.</summary>
    public static Task<IconPixels?> SmallIconAsync(string path, bool isDirectory, bool isLink = false) =>
        LoadAsync(KeyFor(path, isDirectory, isLink), path, isDirectory);

    /// <summary>The icon of this very folder, asked by its path: what a known folder or a drive shows in the sidebar.</summary>
    public static Task<IconPixels?> OwnIconAsync(string path) => LoadAsync("path:" + path, path, isDirectory: true);

    private static Task<IconPixels?> LoadAsync(string key, string path, bool isDirectory)
    {
        return Cache.GetOrAdd(key, cacheKey =>
        {
            var done = new TaskCompletionSource<IconPixels?>(TaskCreationOptions.RunContinuationsAsynchronously);
            GC.KeepAlive(Worker.Value);
            Work.Add(() =>
            {
                try { done.SetResult(Load(key, path, isDirectory)); }
                catch (Exception error) { done.SetException(error); }
            });
            return done.Task;
        });
    }

    private static Thread StartWorker()
    {
        var thread = new Thread(() =>
        {
            foreach (var job in Work.GetConsumingEnumerable()) job();
        }) { IsBackground = true, Name = "SuperExplorer shell icons" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return thread;
    }

    private static unsafe IconPixels? Load(string key, string path, bool isDirectory)
    {
        var flags = SHGFI_FLAGS.SHGFI_ICON | SHGFI_FLAGS.SHGFI_SMALLICON;
        string asked;
        var attributes = FILE_FLAGS_AND_ATTRIBUTES.FILE_ATTRIBUTE_NORMAL;
        if (key.StartsWith("link:", StringComparison.Ordinal))
        {
            flags |= SHGFI_FLAGS.SHGFI_LINKOVERLAY;
            key = key["link:".Length..];
        }
        if (key.StartsWith("path:", StringComparison.Ordinal)) asked = path;
        else
        {
            // by type only: the shell looks at the name and the attributes we hand it, never at the disk
            flags |= SHGFI_FLAGS.SHGFI_USEFILEATTRIBUTES;
            asked = isDirectory ? "folder" : "x." + Kinds.ExtensionOf(PathUtil.Name(path));
            if (isDirectory) attributes = FILE_FLAGS_AND_ATTRIBUTES.FILE_ATTRIBUTE_DIRECTORY;
        }
        var info = new SHFILEINFOW();
        nuint ok;
        fixed (char* p = asked) ok = PInvoke.SHGetFileInfo(p, attributes, &info, (uint)sizeof(SHFILEINFOW), flags);
        if (ok == 0 || info.hIcon.IsNull) return null;
        try { return Pixels(info.hIcon); }
        finally { PInvoke.DestroyIcon(info.hIcon); }
    }

    /// <summary>The name Explorer shows for a path ("Local Disk (C:)"); null when the shell does not know it.</summary>
    public static unsafe string? DisplayName(string path)
    {
        var info = new SHFILEINFOW();
        nuint ok;
        fixed (char* p = path) ok = PInvoke.SHGetFileInfo(p, 0, &info, (uint)sizeof(SHFILEINFOW), SHGFI_FLAGS.SHGFI_DISPLAYNAME);
        if (ok == 0) return null;
        var name = info.szDisplayName.ToString();
        return name.Length == 0 ? null : name;
    }

    private static unsafe IconPixels? Pixels(HICON icon)
    {
        ICONINFO parts;
        if (!PInvoke.GetIconInfo(icon, &parts)) return null;
        var screen = PInvoke.GetDC(HWND.Null);
        try
        {
            if (parts.hbmColor.IsNull) return null; // a black-and-white cursor-style icon: not worth drawing
            BITMAP shape;
            if (PInvoke.GetObject(parts.hbmColor, sizeof(BITMAP), &shape) == 0) return null;
            int width = shape.bmWidth, height = shape.bmHeight;
            if (width <= 0 || height <= 0 || width > 512 || height > 512) return null;

            var color = Bits(screen, parts.hbmColor, width, height);
            if (color == null) return null;
            var hasAlpha = false;
            for (var i = 3; i < color.Length; i += 4)
                if (color[i] != 0) { hasAlpha = true; break; }
            if (!hasAlpha)
            {
                // an old-style icon: its shape is the mask (white = see-through)
                var mask = parts.hbmMask.IsNull ? null : Bits(screen, parts.hbmMask, width, height);
                for (var i = 0; i < color.Length; i += 4)
                    color[i + 3] = mask != null && mask[i] != 0 ? (byte)0 : (byte)255;
            }
            for (var i = 0; i < color.Length; i += 4)
            {
                var alpha = color[i + 3];
                if (alpha == 255) continue;
                color[i] = (byte)(color[i] * alpha / 255);
                color[i + 1] = (byte)(color[i + 1] * alpha / 255);
                color[i + 2] = (byte)(color[i + 2] * alpha / 255);
            }
            return new IconPixels(width, height, color);
        }
        finally
        {
            _ = PInvoke.ReleaseDC(HWND.Null, screen);
            if (!parts.hbmColor.IsNull) PInvoke.DeleteObject(parts.hbmColor);
            if (!parts.hbmMask.IsNull) PInvoke.DeleteObject(parts.hbmMask);
        }
    }

    internal static unsafe byte[]? Bits(HDC screen, HBITMAP bitmap, int width, int height)
    {
        var info = new BITMAPINFO();
        info.bmiHeader.biSize = (uint)sizeof(BITMAPINFOHEADER);
        info.bmiHeader.biWidth = width;
        info.bmiHeader.biHeight = -height; // top row first
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        var pixels = new byte[width * height * 4];
        int lines;
        fixed (byte* p = pixels) lines = PInvoke.GetDIBits(screen, bitmap, 0, (uint)height, p, &info, DIB_USAGE.DIB_RGB_COLORS);
        return lines == 0 ? null : pixels;
    }
}
