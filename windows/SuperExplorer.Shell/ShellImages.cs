using SuperExplorer.Core;
using Windows.Data.Pdf;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.UI.Shell;

namespace SuperExplorer.Shell;

/// <summary>
/// Pictures of files as Windows draws them: the thumbnail of what is in a file, or its large icon
/// (<c>IShellItemImageFactory</c>, which has Windows' own thumbnail cache behind it). Both calls block: not for the UI thread,
/// and they want a single-threaded apartment.
/// </summary>
public static class ShellImages
{
    // a file whose content is not on this disk (OneDrive "online only"): reading it would download it
    private const FileAttributes RecallOnDataAccess = (FileAttributes)0x400000;

    /// <summary>The thumbnail within <paramref name="pixels"/> × <paramref name="pixels"/>, in the picture's own shape; null when there is none.</summary>
    public static IconPixels? Thumbnail(string path, int pixels)
    {
        var flags = SIIGBF.SIIGBF_THUMBNAILONLY;
        try
        {
            if ((File.GetAttributes(PathUtil.ForApi(path)) & (RecallOnDataAccess | FileAttributes.Offline)) != 0)
                flags |= SIIGBF.SIIGBF_INCACHEONLY;
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
        return Image(path, pixels, flags);
    }

    /// <summary>The icon at this size; null when the shell cannot be asked about the path (too long, gone).</summary>
    public static IconPixels? Icon(string path, int pixels) => Image(path, pixels, SIIGBF.SIIGBF_ICONONLY);

    private static unsafe IconPixels? Image(string path, int pixels, SIIGBF flags)
    {
        var id = typeof(IShellItemImageFactory).GUID;
        IShellItemImageFactory* factory = null;
        fixed (char* p = path)
            if (PInvoke.SHCreateItemFromParsingName(p, null, &id, (void**)&factory).Failed || factory == null) return null;
        try
        {
            HBITMAP bitmap;
            if (factory->GetImage(new SIZE(pixels, pixels), flags, &bitmap).Failed || bitmap.IsNull) return null;
            try { return Pixels(bitmap); }
            finally { PInvoke.DeleteObject(bitmap); }
        }
        finally { factory->Release(); }
    }

    private static unsafe IconPixels? Pixels(HBITMAP bitmap)
    {
        BITMAP shape;
        if (PInvoke.GetObject(bitmap, sizeof(BITMAP), &shape) == 0) return null;
        int width = shape.bmWidth, height = Math.Abs(shape.bmHeight);
        if (width <= 0 || height <= 0 || width > 1024 || height > 1024) return null;
        var screen = PInvoke.GetDC(HWND.Null);
        byte[]? bytes;
        try { bytes = ShellIcons.Bits(screen, bitmap, width, height); }
        finally { _ = PInvoke.ReleaseDC(HWND.Null, screen); }
        if (bytes == null) return null;
        // a bitmap without an alpha channel comes back with zero everywhere: it is opaque
        var hasAlpha = false;
        for (var i = 3; i < bytes.Length && !hasAlpha; i += 4) hasAlpha = bytes[i] != 0;
        if (!hasAlpha)
            for (var i = 3; i < bytes.Length; i += 4) bytes[i] = 255;
        return new IconPixels(width, height, bytes);
    }

    /// <summary>
    /// The first page of a PDF, drawn by Windows' own PDF renderer: Windows 10 has no thumbnail handler for PDFs unless a reader
    /// installed one. Null when it cannot be read (damaged, a password).
    /// </summary>
    public static async Task<IconPixels?> PdfFirstPageAsync(string path, int pixels, CancellationToken cancellation = default)
    {
        try
        {
            await using var file = new FileStream(
                PathUtil.ForApi(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var document = await PdfDocument.LoadFromStreamAsync(file.AsRandomAccessStream()).AsTask(cancellation).ConfigureAwait(false);
            if (document.PageCount == 0) return null;
            using var page = document.GetPage(0);
            var scale = pixels / Math.Max(page.Size.Width, page.Size.Height);
            var options = new PdfPageRenderOptions
            {
                DestinationWidth = (uint)Math.Max(1, Math.Round(page.Size.Width * scale)),
                DestinationHeight = (uint)Math.Max(1, Math.Round(page.Size.Height * scale)),
            };
            using var drawn = new InMemoryRandomAccessStream();
            await page.RenderToStreamAsync(drawn, options).AsTask(cancellation).ConfigureAwait(false);
            var decoder = await BitmapDecoder.CreateAsync(drawn).AsTask(cancellation).ConfigureAwait(false);
            var data = await decoder.GetPixelDataAsync(
                    BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, new BitmapTransform(),
                    ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.DoNotColorManage)
                .AsTask(cancellation).ConfigureAwait(false);
            return new IconPixels((int)decoder.PixelWidth, (int)decoder.PixelHeight, data.DetachPixelData());
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return null; } // the renderer throws all kinds; a broken file costs its picture, never the app
    }
}
