using System.Runtime.InteropServices.WindowsRuntime;
using SuperExplorer.Core;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace SuperExplorer.Shell.Tests;

/// <summary>The Windows Imaging Component, asked for pictures at the size they are drawn at.</summary>
public class ImageFileTests
{
    /// <summary>A w x h picture: the left half red, the right half blue, as a BMP (24 bits, bottom-up).</summary>
    internal static byte[] Bmp(int width, int height)
    {
        var rowSize = (width * 3 + 3) / 4 * 4;
        var bytes = new byte[54 + rowSize * height];
        bytes[0] = (byte)'B'; bytes[1] = (byte)'M';
        BitConverter.GetBytes(bytes.Length).CopyTo(bytes, 2);
        BitConverter.GetBytes(54).CopyTo(bytes, 10);
        BitConverter.GetBytes(40).CopyTo(bytes, 14);
        BitConverter.GetBytes(width).CopyTo(bytes, 18);
        BitConverter.GetBytes(height).CopyTo(bytes, 22);
        BitConverter.GetBytes((short)1).CopyTo(bytes, 26);
        BitConverter.GetBytes((short)24).CopyTo(bytes, 28);
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
            {
                var at = 54 + y * rowSize + x * 3;
                if (x < width / 2) bytes[at + 2] = 255; else bytes[at] = 255; // BGR
            }
        return bytes;
    }

    /// <summary>A JPEG of the same picture with an EXIF orientation, made by the encoder itself.</summary>
    private static async Task<byte[]> JpegAsync(int width, int height, ushort orientation)
    {
        var pixels = new byte[width * height * 4];
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
            {
                var at = (y * width + x) * 4;
                if (x < width / 2) pixels[at + 2] = 255; else pixels[at] = 255;
                pixels[at + 3] = 255;
            }
        using var memory = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.JpegEncoderId, memory);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)width, (uint)height, 96, 96, pixels);
        await encoder.BitmapProperties.SetPropertiesAsync(new Dictionary<string, BitmapTypedValue>
        {
            ["System.Photo.Orientation"] = new(orientation, global::Windows.Foundation.PropertyType.UInt16),
        });
        await encoder.FlushAsync();
        var result = new byte[memory.Size];
        memory.Seek(0);
        await memory.ReadAsync(result.AsBuffer(), (uint)memory.Size, InputStreamOptions.None);
        return result;
    }

    [Fact]
    public void ABigPictureIsDecodedSmall()
    {
        using var folder = new TempFolder();
        var path = Path.Combine(folder.Path, "wide.bmp");
        File.WriteAllBytes(path, Bmp(400, 200));
        using var image = ImageFile.Open(path);
        Assert.Equal((400, 200), (image.Width, image.Height));
        Assert.Equal(1, image.Orientation);
        var small = image.Decode(100);
        Assert.Equal((100, 50), (small.Width, small.Height));
        Assert.Equal(100 * 50 * 4, small.Bgra.Length);
        // red on the left, blue on the right (BGRA)
        Assert.Equal(255, small.Bgra[(25 * 100 + 5) * 4 + 2]);
        Assert.Equal(255, small.Bgra[(25 * 100 + 95) * 4]);
        var whole = image.Decode(4096); // never enlarged
        Assert.Equal((400, 200), (whole.Width, whole.Height));
    }

    [Fact]
    public async Task APictureIsUprightWhateverTheCameraWasDoing()
    {
        using var folder = new TempFolder();
        var path = Path.Combine(folder.Path, "portrait.jpg");
        File.WriteAllBytes(path, await JpegAsync(64, 32, orientation: 6));
        using var image = ImageFile.Open(path);
        Assert.Equal(6, image.Orientation);
        var upright = image.Decode(4096);
        Assert.Equal((32, 64), (upright.Width, upright.Height)); // turned a quarter
        // stored red-left becomes red on top after turning clockwise
        Assert.True(upright.Bgra[(5 * 32 + 16) * 4 + 2] > 200);
        Assert.True(upright.Bgra[(58 * 32 + 16) * 4] > 200);
    }

    [Fact]
    public void ADamagedPictureThrowsAndLocksNothing()
    {
        using var folder = new TempFolder();
        var path = Path.Combine(folder.Path, "broken.png");
        File.WriteAllBytes(path, [1, 2, 3, 4, 5, 6, 7, 8]);
        Assert.ThrowsAny<Exception>(() => ImageFile.Open(path));
        File.Delete(path); // the file was let go of
        Assert.False(File.Exists(path));
    }

    [Fact]
    public void ACancelledDecodeStops()
    {
        using var folder = new TempFolder();
        var path = Path.Combine(folder.Path, "a.bmp");
        File.WriteAllBytes(path, Bmp(64, 64));
        using var image = ImageFile.Open(path);
        using var cancelled = new CancellationTokenSource();
        cancelled.Cancel();
        Assert.Throws<OperationCanceledException>(() => image.Decode(32, cancelled.Token));
    }
}
