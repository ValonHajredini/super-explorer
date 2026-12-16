using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;

namespace SuperExplorer.Core.Tests;

/// <summary>A throwaway folder; removed when disposed.</summary>
public sealed class Scratch : IDisposable
{
    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath().TrimEnd('\\'), "se-coretest-" + Guid.NewGuid().ToString("N")[..8]);
    public Scratch() => Directory.CreateDirectory(Path);
    public string At(string relative) => System.IO.Path.Combine(Path, relative.Replace('/', '\\'));

    public string File(string relative, string text = "x")
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(At(relative))!);
        System.IO.File.WriteAllText(At(relative), text);
        return At(relative);
    }

    public void Dispose()
    {
        try
        {
            foreach (var entry in new DirectoryInfo(Path).EnumerateFileSystemInfos("*", SearchOption.AllDirectories)) entry.Attributes = FileAttributes.Normal;
            Directory.Delete(Path, true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}

/// <summary>
/// Writes ZIP archives byte by byte, so the hostile ones a real tool refuses to make (names that climb out, links that leave, a lying
/// size, an encrypted entry) can be made. Stored or deflated; the central directory is written the way the reader reads it.
/// </summary>
public sealed class ZipFixture
{
    public sealed record Item(string Name, byte[] Data, bool Deflate = false, uint? Mode = null, bool Encrypted = false, uint? Crc = null,
        ulong? DeclaredSize = null, bool Utf8 = true, ushort? Method = null);

    private readonly List<Item> items = [];

    public ZipFixture File(string name, string text = "x", bool deflate = false) => Add(new Item(name, Encoding.UTF8.GetBytes(text), deflate));
    public ZipFixture Bytes(string name, byte[] data, bool deflate = false) => Add(new Item(name, data, deflate));
    public ZipFixture Folder(string name) => Add(new Item(name.TrimEnd('/') + "/", []));
    public ZipFixture Link(string name, string target) => Add(new Item(name, Encoding.UTF8.GetBytes(target), Mode: 0xA1FF));
    public ZipFixture Add(Item item) { items.Add(item); return this; }

    public byte[] Build(bool zip64 = false, int stub = 0)
    {
        using var output = new MemoryStream();
        output.Write(new byte[stub]);
        var central = new List<byte[]>();
        foreach (var item in items)
        {
            var name = item.Utf8 ? Encoding.UTF8.GetBytes(item.Name) : Encoding.GetEncoding(437).GetBytes(item.Name);
            byte[] packed = item.Data;
            ushort method = 0;
            if (item.Deflate && item.Data.Length > 0)
            {
                using var buffer = new MemoryStream();
                using (var deflate = new DeflateStream(buffer, CompressionLevel.Optimal, leaveOpen: true)) deflate.Write(item.Data);
                packed = buffer.ToArray();
                method = 8;
            }
            if (item.Method is { } forced) method = forced;
            var crc = item.Crc ?? Crc32.Update(0, item.Data);
            var size = item.DeclaredSize ?? (ulong)item.Data.Length;
            ushort flags = (ushort)((item.Utf8 ? 0x800 : 0) | (item.Encrypted ? 1 : 0));
            var offset = output.Position - stub;

            var local = new byte[30];
            BinaryPrimitives.WriteUInt32LittleEndian(local, 0x04034b50);
            BinaryPrimitives.WriteUInt16LittleEndian(local.AsSpan(4), 20);
            BinaryPrimitives.WriteUInt16LittleEndian(local.AsSpan(6), flags);
            BinaryPrimitives.WriteUInt16LittleEndian(local.AsSpan(8), method);
            BinaryPrimitives.WriteUInt16LittleEndian(local.AsSpan(12), (1 << 5) | 1); // 1980-01-01
            BinaryPrimitives.WriteUInt32LittleEndian(local.AsSpan(14), crc);
            BinaryPrimitives.WriteUInt32LittleEndian(local.AsSpan(18), (uint)packed.Length);
            BinaryPrimitives.WriteUInt32LittleEndian(local.AsSpan(22), (uint)size);
            BinaryPrimitives.WriteUInt16LittleEndian(local.AsSpan(26), (ushort)name.Length);
            output.Write(local);
            output.Write(name);
            output.Write(packed);

            var record = new byte[46];
            BinaryPrimitives.WriteUInt32LittleEndian(record, 0x02014b50);
            BinaryPrimitives.WriteUInt16LittleEndian(record.AsSpan(4), (ushort)(((item.Mode != null ? 3 : 0) << 8) | 20));
            BinaryPrimitives.WriteUInt16LittleEndian(record.AsSpan(6), 20);
            BinaryPrimitives.WriteUInt16LittleEndian(record.AsSpan(8), flags);
            BinaryPrimitives.WriteUInt16LittleEndian(record.AsSpan(10), method);
            BinaryPrimitives.WriteUInt16LittleEndian(record.AsSpan(14), (1 << 5) | 1);
            BinaryPrimitives.WriteUInt32LittleEndian(record.AsSpan(16), crc);
            BinaryPrimitives.WriteUInt32LittleEndian(record.AsSpan(20), (uint)packed.Length);
            BinaryPrimitives.WriteUInt32LittleEndian(record.AsSpan(24), (uint)size);
            BinaryPrimitives.WriteUInt16LittleEndian(record.AsSpan(28), (ushort)name.Length);
            BinaryPrimitives.WriteUInt32LittleEndian(record.AsSpan(38), (item.Mode ?? 0) << 16);
            BinaryPrimitives.WriteUInt32LittleEndian(record.AsSpan(42), (uint)offset);
            central.Add([.. record, .. name]);
        }
        var directoryAt = output.Position - stub;
        foreach (var record in central) output.Write(record);
        var directorySize = output.Position - stub - directoryAt;

        if (zip64)
        {
            var end64 = output.Position - stub;
            var z = new byte[56];
            BinaryPrimitives.WriteUInt32LittleEndian(z, 0x06064b50);
            BinaryPrimitives.WriteUInt64LittleEndian(z.AsSpan(4), 44);
            BinaryPrimitives.WriteUInt64LittleEndian(z.AsSpan(24), (ulong)central.Count);
            BinaryPrimitives.WriteUInt64LittleEndian(z.AsSpan(32), (ulong)central.Count);
            BinaryPrimitives.WriteUInt64LittleEndian(z.AsSpan(40), (ulong)directorySize);
            BinaryPrimitives.WriteUInt64LittleEndian(z.AsSpan(48), (ulong)directoryAt);
            output.Write(z);
            var locator = new byte[20];
            BinaryPrimitives.WriteUInt32LittleEndian(locator, 0x07064b50);
            BinaryPrimitives.WriteUInt64LittleEndian(locator.AsSpan(8), (ulong)end64);
            BinaryPrimitives.WriteUInt32LittleEndian(locator.AsSpan(16), 1);
            output.Write(locator);
        }
        var end = new byte[22];
        BinaryPrimitives.WriteUInt32LittleEndian(end, 0x06054b50);
        BinaryPrimitives.WriteUInt16LittleEndian(end.AsSpan(8), zip64 ? (ushort)0xFFFF : (ushort)central.Count);
        BinaryPrimitives.WriteUInt16LittleEndian(end.AsSpan(10), zip64 ? (ushort)0xFFFF : (ushort)central.Count);
        BinaryPrimitives.WriteUInt32LittleEndian(end.AsSpan(12), zip64 ? 0xFFFFFFFF : (uint)directorySize);
        BinaryPrimitives.WriteUInt32LittleEndian(end.AsSpan(16), zip64 ? 0xFFFFFFFF : (uint)directoryAt);
        output.Write(end);
        return output.ToArray();
    }

    public string Save(string path, bool zip64 = false, int stub = 0)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        System.IO.File.WriteAllBytes(path, Build(zip64, stub));
        return path;
    }
}
