using System.IO.Compression;
using System.Text;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// Media files for w_36, made in the test: a WAV and a tagged MP3 (silent MPEG frames + an ID3v2.4 tag with a PNG cover) are written byte
/// by byte; there is no encoder for video on a bare Windows, so the one MP4 is a 2 s, 160 × 96, 10 fps H.264 + AAC clip (6.5 KB, made once
/// with ffmpeg's test pattern and kept here as bytes).
/// </summary>
internal static class MediaFixtures
{
    private const string ClipBase64 = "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";

    /// <summary>2 s of 10 fps H.264 (baseline) and silent AAC, 160 × 96.</summary>
    public static byte[] Clip() => Convert.FromBase64String(ClipBase64);

    /// <summary>A mono 16-bit PCM WAV: a quiet sine.</summary>
    public static byte[] Wav(double seconds = 2, int rate = 8000)
    {
        var samples = (int)(seconds * rate);
        using var stream = new MemoryStream();
        using var w = new BinaryWriter(stream);
        w.Write("RIFF"u8); w.Write(36 + samples * 2); w.Write("WAVEfmt "u8);
        w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(rate); w.Write(rate * 2); w.Write((short)2); w.Write((short)16);
        w.Write("data"u8); w.Write(samples * 2);
        for (var i = 0; i < samples; i++) w.Write((short)(Math.Sin(i * 2 * Math.PI * 440 / rate) * 3000));
        return stream.ToArray();
    }

    /// <summary>~2 s of silent MPEG-1 Layer III (128 kbit/s, 44.1 kHz) behind an ID3v2.4 tag with title, artist, album and a PNG cover.</summary>
    public static byte[] Mp3(string title, string artist, string album, bool cover = true)
    {
        using var stream = new MemoryStream();
        var frames = new List<byte[]>
        {
            Frame("TIT2", [3, .. Encoding.UTF8.GetBytes(title)]),
            Frame("TPE1", [3, .. Encoding.UTF8.GetBytes(artist)]),
            Frame("TALB", [3, .. Encoding.UTF8.GetBytes(album)]),
        };
        if (cover) frames.Add(Frame("APIC", [0, .. "image/png"u8.ToArray(), 0, 3, 0, .. Png(64, 64)]));
        var body = frames.SelectMany(f => f).ToArray();
        stream.Write("ID3"u8);
        stream.Write([4, 0, 0]);
        stream.Write(SyncSafe(body.Length));
        stream.Write(body);
        for (var i = 0; i < 80; i++)
        {
            var frame = new byte[417];
            frame[0] = 0xFF; frame[1] = 0xFB; frame[2] = 0x90; frame[3] = 0x00;
            stream.Write(frame);
        }
        return stream.ToArray();
    }

    private static byte[] SyncSafe(int n) => [(byte)(n >> 21 & 0x7F), (byte)(n >> 14 & 0x7F), (byte)(n >> 7 & 0x7F), (byte)(n & 0x7F)];

    private static byte[] Frame(string id, byte[] data) => [.. Encoding.ASCII.GetBytes(id), .. SyncSafe(data.Length), 0, 0, .. data];

    /// <summary>A small truecolour PNG: a diagonal gradient, so a drawn cover is plainly not a placeholder.</summary>
    public static byte[] Png(int width, int height)
    {
        var raw = new byte[(width * 3 + 1) * height];
        for (var y = 0; y < height; y++)
        {
            var row = y * (width * 3 + 1);
            for (var x = 0; x < width; x++)
            {
                raw[row + 1 + x * 3] = (byte)(40 + x * 3);
                raw[row + 2 + x * 3] = (byte)(90 + y * 2);
                raw[row + 3 + x * 3] = 200;
            }
        }
        using var packed = new MemoryStream();
        using (var z = new ZLibStream(packed, CompressionLevel.Optimal, leaveOpen: true)) z.Write(raw);
        using var png = new MemoryStream();
        png.Write([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
        Chunk(png, "IHDR", [.. Be(width), .. Be(height), 8, 2, 0, 0, 0]);
        Chunk(png, "IDAT", packed.ToArray());
        Chunk(png, "IEND", []);
        return png.ToArray();
    }

    private static byte[] Be(int n) => [(byte)(n >> 24), (byte)(n >> 16), (byte)(n >> 8), (byte)n];

    private static void Chunk(Stream png, string type, byte[] data)
    {
        var typed = Encoding.ASCII.GetBytes(type).Concat(data).ToArray();
        png.Write(Be(data.Length));
        png.Write(typed);
        png.Write(Be((int)Crc32(typed)));
    }

    private static uint Crc32(byte[] bytes)
    {
        var crc = 0xFFFFFFFFu;
        foreach (var b in bytes)
        {
            crc ^= b;
            for (var k = 0; k < 8; k++) crc = (crc & 1) != 0 ? 0xEDB88320u ^ crc >> 1 : crc >> 1;
        }
        return ~crc;
    }
}
