using System.Buffers.Binary;
using System.IO.Compression;

namespace SuperExplorer.Core;

/// <summary>CRC-32 as ZIP writes it.</summary>
internal static class Crc32
{
    private static readonly uint[] Table = Build();

    private static uint[] Build()
    {
        var table = new uint[256];
        for (uint n = 0; n < 256; n++)
        {
            var c = n;
            for (var k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
            table[n] = c;
        }
        return table;
    }

    public static uint Update(uint crc, ReadOnlySpan<byte> data)
    {
        var c = ~crc;
        foreach (var b in data) c = Table[(c ^ b) & 0xFF] ^ (c >> 8);
        return ~c;
    }
}

/// <summary>Reads an entry's data: stored or deflate, checked against the sizes and the CRC the table of contents gave.</summary>
public static class ZipEntryData
{
    private sealed class Limited(Stream inner, long length) : Stream
    {
        private long left = length;
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => length;
        public override long Position { get => length - left; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));
        public override int Read(Span<byte> buffer)
        {
            if (left <= 0) return 0;
            var n = inner.Read(buffer[..(int)Math.Min(buffer.Length, left)]);
            left -= n;
            return n;
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    /// <summary>
    /// Streams the entry's bytes to <paramref name="sink"/> in pieces. Stops with a <see cref="ZipException"/> when the data disagrees
    /// with the table of contents (a bomb that inflates past its declared size, a short entry, a wrong CRC). <paramref name="limit"/>
    /// reads at most that many bytes of a link's target. <paramref name="step"/> is told of every piece (progress and cancel).
    /// </summary>
    public static void Stream(ZipEntry entry, Stream archive, long stub, Action<ReadOnlyMemory<byte>> sink, Action<int>? step = null)
    {
        var header = new byte[30];
        ZipReader.ReadAt(archive, checked((long)entry.HeaderOffset + stub), header);
        if (BinaryPrimitives.ReadUInt32LittleEndian(header) != 0x04034b50)
            throw new ZipException(ZipErrorKind.Damaged, entry.Name, "its header is out of place");
        var dataAt = (long)entry.HeaderOffset + stub + 30 + BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(26))
            + BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(28));
        if (dataAt + (long)entry.CompressedSize > archive.Length)
            throw new ZipException(ZipErrorKind.Damaged, entry.Name, "its data is cut off");
        archive.Seek(dataAt, SeekOrigin.Begin);
        using var raw = new Limited(archive, (long)entry.CompressedSize);
        Stream source = entry.Method == 0 ? raw : new DeflateStream(raw, CompressionMode.Decompress, leaveOpen: true);
        try
        {
            var buffer = new byte[64 * 1024];
            ulong total = 0;
            uint crc = 0;
            while (true)
            {
                var n = source.Read(buffer);
                if (n == 0) break;
                total += (ulong)n;
                // never more than the table of contents said: an entry that inflates past its size is a bomb or a lie
                if (total > entry.Size) throw new ZipException(ZipErrorKind.Damaged, entry.Name, "it holds more than its size says");
                crc = Crc32.Update(crc, buffer.AsSpan(0, n));
                sink(buffer.AsMemory(0, n));
                step?.Invoke(n);
            }
            if (total != entry.Size) throw new ZipException(ZipErrorKind.Damaged, entry.Name, "it is shorter than its size says");
            if (crc != entry.Crc) throw new ZipException(ZipErrorKind.Damaged, entry.Name, "its check sum is wrong");
        }
        catch (InvalidDataException) { throw new ZipException(ZipErrorKind.Damaged, entry.Name, "its data can’t be unpacked"); }
        finally { if (!ReferenceEquals(source, raw)) source.Dispose(); }
    }

    /// <summary>A small entry's bytes (a link's target), refusing anything over <paramref name="limit"/>.</summary>
    public static byte[] Bytes(ZipEntry entry, Stream archive, long stub, int limit)
    {
        if (entry.Size > (ulong)limit) throw new ZipException(ZipErrorKind.Damaged, entry.Name, "it is too large for a link");
        using var memory = new MemoryStream();
        Stream(entry, archive, stub, piece => memory.Write(piece.Span));
        return memory.ToArray();
    }
}
