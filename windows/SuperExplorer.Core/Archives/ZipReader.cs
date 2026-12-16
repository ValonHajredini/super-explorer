using System.Buffers.Binary;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>Why an archive can't be read or extracted. Never shown raw: <see cref="ArchiveText"/> puts it in words.</summary>
public enum ZipErrorKind
{
    /// <summary>No end-of-central-directory record: not a ZIP, or cut off.</summary>
    NotAZip,
    /// <summary>A record is out of place or contradicts another.</summary>
    Damaged,
    /// <summary>An entry that is password-protected.</summary>
    Encrypted,
    /// <summary>An entry packed with a method this reader does not know (anything but stored and deflate).</summary>
    UnsupportedMethod,
    /// <summary>An entry that would land outside the folder it is extracted into, or reach through a link (zip-slip). Nothing is written.</summary>
    Unsafe,
    /// <summary>A name Windows can't give a file.</summary>
    BadName,
    MultiPart,
    TooManyEntries,
    NotEnoughSpace,
    Unreadable,
    CannotWrite,
}

/// <summary>What is wrong with an entry that the extraction refuses.</summary>
public enum ZipUnsafeReason { AbsolutePath, ParentTraversal, NulByte, LinkPointsOut, WritesThroughLink }

/// <summary>An archive that can't be read or extracted; <see cref="Entry"/> / <see cref="Detail"/> say which entry and why.</summary>
public sealed class ZipException(ZipErrorKind kind, string entry = "", string detail = "", ZipUnsafeReason? reason = null,
    long needed = 0, long available = 0) : Exception($"{kind}: {entry} {detail}")
{
    public ZipErrorKind Kind { get; } = kind;
    public string Entry { get; } = entry;
    public string Detail { get; } = detail;
    public ZipUnsafeReason? Reason { get; } = reason;
    public long Needed { get; } = needed;
    public long Available { get; } = available;
    /// <summary>Writing failed because the disk is full.</summary>
    public bool DiskFull { get; init; }
}

/// <summary>One entry of the central directory.</summary>
public sealed record ZipEntry
{
    public required string Name { get; init; }
    public ushort Method { get; init; }
    public ushort Flags { get; init; }
    public uint Crc { get; init; }
    public ulong CompressedSize { get; init; }
    public ulong Size { get; init; }
    public ulong HeaderOffset { get; init; }
    public uint ExternalAttributes { get; init; }
    public byte MadeByHost { get; init; }
    public DateTime? Modified { get; init; }

    public bool IsEncrypted => (Flags & 1) != 0 || (Flags & 0x40) != 0;

    /// <summary>A folder entry: its name ends in a slash (or a backslash, as some Windows tools write it).</summary>
    public bool IsDirectory => Name.EndsWith('/') || Name.EndsWith('\\') || (MadeByHost is 0 or 10 && (ExternalAttributes & 0x10) != 0 && Size == 0);

    /// <summary>The Unix mode a Unix-made archive keeps in the high half of the external attributes.</summary>
    public uint? UnixMode => MadeByHost == 3 ? ExternalAttributes >> 16 : null;

    /// <summary>A symbolic link: Unix mode type 0xA000. Its data is the target.</summary>
    public bool IsSymlink => UnixMode is { } mode && (mode & 0xF000) == 0xA000;

    /// <summary>What macOS adds to an archive of a file: <c>__MACOSX/</c> and <c>._name</c> companions. Neither shown nor extracted.</summary>
    public bool IsMacMetadata
    {
        get
        {
            var path = Name.Replace('\\', '/');
            if (path.StartsWith("__MACOSX/", StringComparison.Ordinal) || path == "__MACOSX") return true;
            var leaf = path.TrimEnd('/');
            leaf = leaf[(leaf.LastIndexOf('/') + 1)..];
            return !IsDirectory && leaf.StartsWith("._", StringComparison.Ordinal);
        }
    }
}

/// <summary>
/// Reads a ZIP's table of contents: only the central directory at the END of the file (a stub in front, as a self-extracting
/// archive has, is allowed; ZIP64 and UTF-8 / cp437 names are understood). Nothing of an entry's data is read. The entries it
/// returns are the one source of truth for both the safety check and the extraction, so no second parser can disagree.
/// </summary>
public static class ZipReader
{
    public const int EntryLimit = 200_000;
    private const uint EndSig = 0x06054b50, Zip64EndSig = 0x06064b50, Zip64LocatorSig = 0x07064b50, CentralSig = 0x02014b50;

    static ZipReader() => Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);

    /// <summary>The bytes before the first record, when the archive has a stub in front. Zero for an ordinary archive.</summary>
    public static IReadOnlyList<ZipEntry> ReadAll(Stream stream, out long stubLength)
    {
        stubLength = 0;
        var length = stream.Length;
        if (length < 22) throw new ZipException(ZipErrorKind.NotAZip);
        // the end record is in the last 22 + 65,535 bytes
        var tail = (int)Math.Min(length, 22 + 65535);
        var buffer = new byte[tail];
        ReadAt(stream, length - tail, buffer);
        var end = -1;
        for (var i = tail - 22; i >= 0; i--)
        {
            if (buffer[i] != 0x50 || BinaryPrimitives.ReadUInt32LittleEndian(buffer.AsSpan(i)) != EndSig) continue;
            var comment = BinaryPrimitives.ReadUInt16LittleEndian(buffer.AsSpan(i + 20));
            if (i + 22 + comment <= tail) { end = i; break; }
        }
        if (end < 0) throw new ZipException(ZipErrorKind.NotAZip);
        var endAt = length - tail + end;
        var e = buffer.AsSpan(end);
        ulong diskNumber = BinaryPrimitives.ReadUInt16LittleEndian(e[4..]), diskWithDirectory = BinaryPrimitives.ReadUInt16LittleEndian(e[6..]);
        ulong total = BinaryPrimitives.ReadUInt16LittleEndian(e[10..]);
        ulong cdSize = BinaryPrimitives.ReadUInt32LittleEndian(e[12..]), cdOffset = BinaryPrimitives.ReadUInt32LittleEndian(e[16..]);

        if (total == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF || diskNumber == 0xFFFF)
        {
            // ZIP64: the locator sits right before the end record
            if (endAt < 20) throw new ZipException(ZipErrorKind.Damaged, detail: "the ZIP64 locator is missing");
            var locator = new byte[20];
            ReadAt(stream, endAt - 20, locator);
            if (BinaryPrimitives.ReadUInt32LittleEndian(locator) != Zip64LocatorSig)
                throw new ZipException(ZipErrorKind.Damaged, detail: "the ZIP64 locator is missing");
            var recordAt = BinaryPrimitives.ReadUInt64LittleEndian(locator.AsSpan(8));
            if (recordAt > (ulong)length - 56) throw new ZipException(ZipErrorKind.Damaged, detail: "the ZIP64 record is out of place");
            var record = new byte[56];
            ReadAt(stream, (long)recordAt, record);
            // a stub in front moves it: look where the locator says, then just before the locator
            if (BinaryPrimitives.ReadUInt32LittleEndian(record) != Zip64EndSig)
                throw new ZipException(ZipErrorKind.Damaged, detail: "the ZIP64 record is out of place");
            diskNumber = BinaryPrimitives.ReadUInt32LittleEndian(record.AsSpan(16));
            diskWithDirectory = BinaryPrimitives.ReadUInt32LittleEndian(record.AsSpan(20));
            total = BinaryPrimitives.ReadUInt64LittleEndian(record.AsSpan(32));
            cdSize = BinaryPrimitives.ReadUInt64LittleEndian(record.AsSpan(40));
            cdOffset = BinaryPrimitives.ReadUInt64LittleEndian(record.AsSpan(48));
        }
        if (diskNumber != 0 || diskWithDirectory != 0) throw new ZipException(ZipErrorKind.MultiPart);
        if (total > EntryLimit) throw new ZipException(ZipErrorKind.TooManyEntries);
        if (cdSize > 256UL * 1024 * 1024) throw new ZipException(ZipErrorKind.Damaged, detail: "the table of contents is too large");

        // the directory ends where the end record (or the ZIP64 record before it) begins: whatever is in front of its own offset is a stub
        var directoryEnd = (ulong)endAt;
        if (cdOffset + cdSize > directoryEnd) throw new ZipException(ZipErrorKind.Damaged, detail: "the table of contents runs past the end");
        var stub = (long)(directoryEnd - cdSize - cdOffset);
        // with a ZIP64 record the directory ends before it, not at the end record: accept either spelling
        if (!SignatureAt(stream, (long)cdOffset + stub, CentralSig) && total > 0)
        {
            var alt = (long)(directoryEnd - cdSize - 56 - 20 - cdOffset);
            if (alt >= 0 && SignatureAt(stream, (long)cdOffset + alt, CentralSig)) stub = alt;
            else throw new ZipException(ZipErrorKind.Damaged, detail: "the table of contents is not where the archive says");
        }
        stubLength = stub;

        var directory = new byte[cdSize];
        ReadAt(stream, (long)cdOffset + stub, directory);
        var entries = new List<ZipEntry>((int)Math.Min(total, 4096));
        var at = 0;
        while (at < directory.Length)
        {
            if (directory.Length - at < 46 || BinaryPrimitives.ReadUInt32LittleEndian(directory.AsSpan(at)) != CentralSig)
                throw new ZipException(ZipErrorKind.Damaged, detail: "a record of the table of contents is damaged");
            var r = directory.AsSpan(at);
            var madeBy = BinaryPrimitives.ReadUInt16LittleEndian(r[4..]);
            var flags = BinaryPrimitives.ReadUInt16LittleEndian(r[8..]);
            var method = BinaryPrimitives.ReadUInt16LittleEndian(r[10..]);
            var time = BinaryPrimitives.ReadUInt16LittleEndian(r[12..]);
            var date = BinaryPrimitives.ReadUInt16LittleEndian(r[14..]);
            var crc = BinaryPrimitives.ReadUInt32LittleEndian(r[16..]);
            ulong packed = BinaryPrimitives.ReadUInt32LittleEndian(r[20..]), size = BinaryPrimitives.ReadUInt32LittleEndian(r[24..]);
            int nameLength = BinaryPrimitives.ReadUInt16LittleEndian(r[28..]), extraLength = BinaryPrimitives.ReadUInt16LittleEndian(r[30..]),
                commentLength = BinaryPrimitives.ReadUInt16LittleEndian(r[32..]);
            var external = BinaryPrimitives.ReadUInt32LittleEndian(r[38..]);
            ulong offset = BinaryPrimitives.ReadUInt32LittleEndian(r[42..]);
            var recordLength = 46 + nameLength + extraLength + commentLength;
            if (at + recordLength > directory.Length) throw new ZipException(ZipErrorKind.Damaged, detail: "a record of the table of contents is cut off");

            var nameBytes = r.Slice(46, nameLength);
            var name = (flags & 0x800) != 0 ? Encoding.UTF8.GetString(nameBytes) : Encoding.GetEncoding(437).GetString(nameBytes);
            var extra = r.Slice(46 + nameLength, extraLength);
            // ZIP64 extra: only the fields whose 32-bit value is saturated, in this order
            for (var x = 0; x + 4 <= extra.Length;)
            {
                var id = BinaryPrimitives.ReadUInt16LittleEndian(extra[x..]);
                var fieldLength = BinaryPrimitives.ReadUInt16LittleEndian(extra[(x + 2)..]);
                if (x + 4 + fieldLength > extra.Length) break;
                if (id == 1)
                {
                    var f = extra.Slice(x + 4, fieldLength).ToArray();
                    var p = 0;
                    ulong Next()
                    {
                        if (p + 8 > f.Length) throw new ZipException(ZipErrorKind.Damaged, name, "its ZIP64 sizes are cut off");
                        var value = BinaryPrimitives.ReadUInt64LittleEndian(f.AsSpan(p));
                        p += 8;
                        return value;
                    }
                    if (size == 0xFFFFFFFF) size = Next();
                    if (packed == 0xFFFFFFFF) packed = Next();
                    if (offset == 0xFFFFFFFF) offset = Next();
                }
                x += 4 + fieldLength;
            }
            entries.Add(new ZipEntry
            {
                Name = name, Method = method, Flags = flags, Crc = crc, CompressedSize = packed, Size = size, HeaderOffset = offset,
                ExternalAttributes = external, MadeByHost = (byte)(madeBy >> 8), Modified = DosTime(date, time),
            });
            if (entries.Count > EntryLimit) throw new ZipException(ZipErrorKind.TooManyEntries);
            at += recordLength;
        }
        return entries;
    }

    public static IReadOnlyList<ZipEntry> ReadAll(Stream stream) => ReadAll(stream, out _);

    private static DateTime? DosTime(ushort date, ushort time)
    {
        try
        {
            if (date == 0) return null;
            return new DateTime(1980 + (date >> 9), Math.Max(1, (date >> 5) & 15), Math.Max(1, date & 31),
                (time >> 11) & 31, (time >> 5) & 63, (time & 31) * 2, DateTimeKind.Local);
        }
        catch (ArgumentOutOfRangeException) { return null; }
    }

    private static bool SignatureAt(Stream stream, long at, uint signature)
    {
        if (at < 0 || at + 4 > stream.Length) return false;
        var four = new byte[4];
        ReadAt(stream, at, four);
        return BinaryPrimitives.ReadUInt32LittleEndian(four) == signature;
    }

    internal static void ReadAt(Stream stream, long at, byte[] into)
    {
        try
        {
            stream.Seek(at, SeekOrigin.Begin);
            stream.ReadExactly(into);
        }
        catch (EndOfStreamException) { throw new ZipException(ZipErrorKind.Damaged, detail: "the file is cut off"); }
    }
}
