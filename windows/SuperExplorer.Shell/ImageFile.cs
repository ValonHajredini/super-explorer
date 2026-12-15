using SuperExplorer.Core;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace SuperExplorer.Shell;

/// <summary>
/// A picture opened with the Windows Imaging Component (<c>BitmapDecoder</c>), decoded at the size it will be drawn at: a 12-megapixel
/// photo for a 300-pixel pane is scaled while it is decoded (a JPEG by its DCT, not as 48 MB of pixels shrunk afterwards). Everything
/// blocks: call it on a worker thread, never the UI thread. The file is opened for reading with every kind of sharing, so a picture
/// that another program writes is still read and never locked.
/// </summary>
public sealed class ImageFile : IDisposable
{
    private readonly FileStream file;
    private readonly IRandomAccessStream stream;
    private readonly BitmapDecoder decoder;

    private ImageFile(FileStream file, IRandomAccessStream stream, BitmapDecoder decoder, int orientation)
    {
        this.file = file;
        this.stream = stream;
        this.decoder = decoder;
        Width = (int)decoder.PixelWidth;
        Height = (int)decoder.PixelHeight;
        Orientation = orientation;
    }

    /// <summary>The pixels as stored; the picture is shown turned by <see cref="Orientation"/>.</summary>
    public int Width { get; }
    public int Height { get; }
    /// <summary>EXIF orientation 1 to 8 (1 = as stored, also for a format that has none).</summary>
    public int Orientation { get; }

    /// <summary>Opens the picture and reads its header; throws when it is not a picture Windows can decode (or is damaged).</summary>
    public static ImageFile Open(string path, CancellationToken cancellation = default)
    {
        var file = new FileStream(PathUtil.ForApi(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 4096, FileOptions.SequentialScan);
        try
        {
            var stream = file.AsRandomAccessStream();
            var decoder = Wait(BitmapDecoder.CreateAsync(stream), cancellation);
            return new ImageFile(file, stream, decoder, ReadOrientation(decoder, cancellation));
        }
        catch
        {
            file.Dispose();
            throw;
        }
    }

    private static int ReadOrientation(BitmapDecoder decoder, CancellationToken cancellation)
    {
        try
        {
            var found = Wait(decoder.BitmapProperties.GetPropertiesAsync(["System.Photo.Orientation"]), cancellation);
            return found.TryGetValue("System.Photo.Orientation", out var value) && value.Value is ushort o and >= 1 and <= 8 ? o : 1;
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { return 1; } // a format with no properties (a BMP): as stored
    }

    /// <summary>
    /// The picture upright, its long side at most <paramref name="longSide"/> (never enlarged), as premultiplied BGRA — what a
    /// <c>WriteableBitmap</c> takes. The result's size is the display size.
    /// </summary>
    public IconPixels Decode(int longSide, CancellationToken cancellation = default)
    {
        cancellation.ThrowIfCancellationRequested();
        var transform = new BitmapTransform();
        var scale = Math.Min(1.0, (double)Math.Max(1, longSide) / Math.Max(Width, Height));
        if (scale < 1)
        {
            transform.ScaledWidth = (uint)Math.Max(1, Math.Round(Width * scale));
            transform.ScaledHeight = (uint)Math.Max(1, Math.Round(Height * scale));
            transform.InterpolationMode = BitmapInterpolationMode.Fant;
        }
        var data = Wait(decoder.GetPixelDataAsync(
            BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, transform,
            ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.DoNotColorManage), cancellation);
        cancellation.ThrowIfCancellationRequested();
        var width = scale < 1 ? (int)transform.ScaledWidth : Width;
        var height = scale < 1 ? (int)transform.ScaledHeight : Height;
        var (bgra, w, h) = PixelOrientation.Apply(data.DetachPixelData(), width, height, Orientation);
        return new IconPixels(w, h, bgra);
    }

    private static T Wait<T>(Windows.Foundation.IAsyncOperation<T> operation, CancellationToken cancellation)
    {
        using var registration = cancellation.Register(operation.Cancel);
        try { return operation.AsTask().GetAwaiter().GetResult(); }
        catch (TaskCanceledException) { throw new OperationCanceledException(cancellation); }
    }

    public void Dispose()
    {
        stream.Dispose();
        file.Dispose();
    }
}
