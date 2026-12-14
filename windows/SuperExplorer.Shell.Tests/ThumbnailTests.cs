using SuperExplorer.Core;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace SuperExplorer.Shell.Tests;

public sealed class ThumbnailServiceTests : IDisposable
{
    private readonly string root = Path.Combine(Path.GetTempPath(), "se-thumbs-" + Guid.NewGuid().ToString("N")[..8]);

    public ThumbnailServiceTests() => Directory.CreateDirectory(root);
    public void Dispose() => Directory.Delete(root, true);

    private async Task<FileEntry> Png(string name, uint width, uint height)
    {
        var pixels = new byte[width * height * 4];
        for (var i = 0; i < pixels.Length; i += 4) (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]) = ((byte)200, (byte)40, (byte)30, (byte)255);
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, width, height, 96, 96, pixels);
        await encoder.FlushAsync();
        stream.Seek(0);
        var bytes = new byte[stream.Size];
        await stream.AsStreamForRead().ReadExactlyAsync(bytes);
        return Write(name, bytes);
    }

    private FileEntry Write(string name, byte[] bytes)
    {
        var path = Path.Combine(root, name);
        File.WriteAllBytes(path, bytes);
        return new FileEntry { Path = path, Name = name, Size = bytes.Length, Modified = File.GetLastWriteTimeUtc(path) };
    }

    private static byte[] OnePagePdf()
    {
        var text = new System.Text.StringBuilder("%PDF-1.4\n");
        var offsets = new List<int>();
        string[] objects =
        [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 400] >>",
        ];
        for (var i = 0; i < objects.Length; i++)
        {
            offsets.Add(text.Length);
            text.Append($"{i + 1} 0 obj\n{objects[i]}\nendobj\n");
        }
        var table = text.Length;
        text.Append($"xref\n0 {objects.Length + 1}\n0000000000 65535 f \n");
        foreach (var offset in offsets) text.Append($"{offset:D10} 00000 n \n");
        text.Append($"trailer\n<< /Size {objects.Length + 1} /Root 1 0 R >>\nstartxref\n{table}\n%%EOF\n");
        return System.Text.Encoding.ASCII.GetBytes(text.ToString());
    }

    [Fact]
    public async Task APictureGetsAThumbnailOfItsOwnShape()
    {
        using var service = new ThumbnailService();
        var entry = await Png("wide.png", 400, 200);
        var picture = await service.ThumbnailAsync(entry, 96);
        Assert.NotNull(picture);
        Assert.Equal(96, picture.Width);
        Assert.Equal(48, picture.Height);
        Assert.Equal(picture.Width * picture.Height * 4, picture.Bgra.Length);
        var middle = (picture.Height / 2 * picture.Width + picture.Width / 2) * 4;
        Assert.InRange(picture.Bgra[middle], 190, 210); // blue first: the order the screen wants
        Assert.Equal(255, picture.Bgra[middle + 3]);
        await service.ThumbnailAsync(entry, 96);
        Assert.Equal((2, 1, 1), (service.Stats.Requests, service.Stats.CacheHits, service.Stats.Generated));
    }

    [Fact]
    public async Task APdfShowsItsFirstPage()
    {
        using var service = new ThumbnailService();
        var picture = await service.ThumbnailAsync(Write("page.pdf", OnePagePdf()), 128);
        Assert.NotNull(picture);
        Assert.True(picture.Height > picture.Width, $"{picture.Width} x {picture.Height}");
    }

    [Fact]
    public async Task AFileWithNothingToDrawHasNoneAndIsNotAskedTwice()
    {
        using var service = new ThumbnailService();
        var entry = Write("data.se-unknown", [1, 2, 3, 4]);
        Assert.Null(await service.ThumbnailAsync(entry, 64));
        Assert.Null(await service.ThumbnailAsync(entry, 64));
        Assert.Equal(1, service.Stats.NoThumbnail);
        Assert.Equal(1, service.Stats.CacheHits);
        Assert.Null(await service.ThumbnailAsync(Write("broken.pdf", [1, 2, 3, 4]), 64));
        Assert.NotNull(await service.IconAsync(entry, 64));
    }

    [Fact]
    public async Task ATileThatLetsGoLeavesTheQueueAndNoMoreThanEightRunAtOnce()
    {
        using var service = new ThumbnailService(delay: TimeSpan.FromMilliseconds(300));
        var entries = new List<FileEntry>();
        for (var i = 0; i < 20; i++) entries.Add(await Png($"p{i}.png", 20, 20));
        using var letGo = new CancellationTokenSource();
        var all = entries.Select((e, i) => service.ThumbnailAsync(e, 64, i < 12 ? letGo.Token : default)).ToList();
        letGo.Cancel();
        foreach (var task in all.Take(12)) await Assert.ThrowsAnyAsync<OperationCanceledException>(() => task);
        foreach (var task in all.Skip(12)) Assert.NotNull(await task);
        Assert.InRange(service.Stats.PeakInFlight, 1, ThumbnailService.MaxConcurrent);
        Assert.Equal(12, service.Stats.Cancelled);
        Assert.True(service.Stats.Generated <= 8 + 4, $"generated {service.Stats.Generated}");
    }
}
