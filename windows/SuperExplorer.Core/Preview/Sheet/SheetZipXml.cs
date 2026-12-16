using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using System.Xml;

namespace SuperExplorer.Core;

/// <summary>
/// A small ZIP reader internal to the spreadsheet lane: the table of contents comes from w_30's <see cref="ZipReader"/>, one part at a
/// time is inflated, and every part is read under a cap whatever its header claims (a ZIP bomb stops at the cap, a small part whose
/// declared size is already too big is refused before one byte is inflated).
/// </summary>
internal sealed class SheetZip : IDisposable
{
    private readonly Stream stream;
    private readonly long stub;
    private readonly Dictionary<string, ZipEntry> parts = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Every entry's name, as the file spells it.</summary>
    public IEnumerable<string> Names => parts.Values.Select(e => e.Name);

    private SheetZip(Stream stream, long stub, IReadOnlyList<ZipEntry> entries)
    {
        this.stream = stream;
        this.stub = stub;
        foreach (var entry in entries) parts[Normal(entry.Name)] = entry;
    }

    private static string Normal(string name) => name.Replace('\\', '/').TrimStart('/');

    public static SheetZip Open(Stream stream)
    {
        // an Office file saved with a password is an OLE container with an .xlsx name, not a ZIP
        if (stream.Length >= 8)
        {
            var magic = new byte[8];
            stream.Seek(0, SeekOrigin.Begin);
            stream.ReadExactly(magic);
            if (magic.AsSpan().SequenceEqual(new byte[] { 0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1 })) throw new SheetException(SheetErrorKind.PasswordProtected);
        }
        try
        {
            var entries = ZipReader.ReadAll(stream, out var stub);
            if (entries.Any(e => e.IsEncrypted)) throw new SheetException(SheetErrorKind.PasswordProtected);
            return new SheetZip(stream, stub, entries);
        }
        catch (ZipException error) { throw new SheetException(error.Kind == ZipErrorKind.Encrypted ? SheetErrorKind.PasswordProtected : SheetErrorKind.Damaged, error.Message); }
    }

    public bool Has(string name) => parts.ContainsKey(Normal(name));

    public ulong DeclaredSize(string name) => parts.TryGetValue(Normal(name), out var e) ? e.Size : 0;

    /// <summary>The part's bytes up to <paramref name="limit"/>; <paramref name="cut"/> says it was longer. Null when the file has no such part.</summary>
    public Stream? OpenPart(string name, long limit, out Func<bool> cut)
    {
        cut = () => false;
        if (!parts.TryGetValue(Normal(name), out var entry)) return null;
        if (entry.Method is not (0 or 8)) throw new SheetException(SheetErrorKind.Damaged, "unsupported method");
        try
        {
            var header = new byte[30];
            ZipReader.ReadAt(stream, checked((long)entry.HeaderOffset + stub), header);
            if (BinaryPrimitives.ReadUInt32LittleEndian(header) != 0x04034b50) throw new SheetException(SheetErrorKind.Damaged, "header out of place");
            var dataAt = (long)entry.HeaderOffset + stub + 30 + BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(26)) + BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(28));
            if (dataAt + (long)entry.CompressedSize > stream.Length) throw new SheetException(SheetErrorKind.Damaged, "data cut off");
            // an independent stream per part, so two readers never fight over one position
            var raw = new Segment(stream, dataAt, (long)entry.CompressedSize);
            Stream source = entry.Method == 0 ? raw : new DeflateStream(raw, CompressionMode.Decompress);
            var cap = new Capped(source, (long)Math.Min((ulong)limit, entry.Size));
            var isCut = entry.Size > (ulong)limit;
            cut = () => isCut;
            return cap;
        }
        catch (ZipException error) { throw new SheetException(SheetErrorKind.Damaged, error.Message); }
        catch (OverflowException) { throw new SheetException(SheetErrorKind.Damaged); }
    }

    /// <summary>A small part (workbook, relationships, styles) read whole: bigger than <paramref name="limit"/> is refused, not read.</summary>
    public byte[]? ReadSmall(string name, long limit)
    {
        if (!parts.TryGetValue(Normal(name), out var entry)) return null;
        if (entry.Size > (ulong)limit) throw new SheetException(SheetErrorKind.TooLarge, name);
        using var part = OpenPart(name, limit, out _)!;
        using var memory = new MemoryStream();
        part.CopyTo(memory);
        return memory.ToArray();
    }

    public void Dispose() => stream.Dispose();

    private sealed class Segment(Stream inner, long start, long length) : Stream
    {
        private long position;
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => length;
        public override long Position { get => position; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));
        public override int Read(Span<byte> buffer)
        {
            var left = length - position;
            if (left <= 0) return 0;
            inner.Seek(start + position, SeekOrigin.Begin);
            var n = inner.Read(buffer[..(int)Math.Min(buffer.Length, left)]);
            position += n;
            return n;
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    /// <summary>Ends the part at its cap, whatever the compressed data would go on to inflate to.</summary>
    private sealed class Capped(Stream inner, long cap) : Stream
    {
        private long done;
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => cap;
        public override long Position { get => done; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));
        public override int Read(Span<byte> buffer)
        {
            if (done >= cap) return 0;
            try
            {
                var n = inner.Read(buffer[..(int)Math.Min(buffer.Length, cap - done)]);
                done += n;
                return n;
            }
            catch (InvalidDataException) { throw new SheetException(SheetErrorKind.Damaged, "the data can’t be unpacked"); }
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        protected override void Dispose(bool disposing) { if (disposing) inner.Dispose(); base.Dispose(disposing); }
    }
}

/// <summary>
/// The ONE way this lane parses XML: no DTD at all (a document type declaration is how every entity trick starts, and an Office or
/// OpenDocument part never has one), no resolver (nothing is fetched), a part that declares an encoding other than UTF-8 / UTF-16 is
/// refused, and every failure is a <see cref="SheetException"/>.
/// </summary>
internal static class SheetXml
{
    public static XmlReader Reader(Stream stream)
    {
        // look at the declaration before the parser does
        var head = new byte[256];
        var got = 0;
        while (got < head.Length) { var n = stream.Read(head, got, head.Length - got); if (n == 0) break; got += n; }
        Array.Resize(ref head, got);
        RefuseOddEncoding(head);
        return Create(new Prefixed(head, stream));
    }

    private static XmlReader Create(Stream stream)
    {
        var buffered = new BufferedStream(stream, 16 * 1024);
        return XmlReader.Create(buffered, new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersFromEntities = 0, MaxCharactersInDocument = 0,
            IgnoreComments = true, IgnoreProcessingInstructions = true, CloseInput = true,
        });
    }

    public static XmlReader Reader(byte[] bytes)
    {
        RefuseOddEncoding(bytes);
        return Create(new MemoryStream(bytes, false));
    }

    /// <summary>A part that declares <c>encoding="UTF-7"</c> (or any other) is turned away: the reader would honour it, and a DOCTYPE could not be seen in the bytes.</summary>
    private static void RefuseOddEncoding(byte[] bytes)
    {
        if (bytes.Length >= 2 && (bytes[0] == 0xFF && bytes[1] == 0xFE || bytes[0] == 0xFE && bytes[1] == 0xFF)) return;
        var head = Encoding.ASCII.GetString(bytes, 0, Math.Min(bytes.Length, 200));
        var at = head.IndexOf("encoding=", StringComparison.OrdinalIgnoreCase);
        if (at < 0 || !head.StartsWith("<?xml", StringComparison.Ordinal) && !head.TrimStart('﻿', ' ').StartsWith("<?xml", StringComparison.Ordinal)) return;
        var rest = head[(at + 9)..].TrimStart('"', '\'');
        var end = rest.IndexOfAny(['"', '\'']);
        var name = (end < 0 ? rest : rest[..end]).Trim().ToLowerInvariant();
        if (name is not ("utf-8" or "utf8" or "utf-16" or "utf-16le" or "utf-16be")) throw new SheetException(SheetErrorKind.Damaged, "unsupported XML encoding");
    }

    /// <summary>Runs a reader body, turning every XML failure into "damaged". <paramref name="cut"/>: the part was cut at its limit, so a premature end is the end.</summary>
    public static void Run(Action body, Func<bool>? cut = null)
    {
        try { body(); }
        catch (XmlException) when (cut?.Invoke() == true) { }
        catch (XmlException error) { throw new SheetException(SheetErrorKind.Damaged, error.Message); }
        catch (InvalidDataException error) { throw new SheetException(SheetErrorKind.Damaged, error.Message); }
    }

    /// <summary>The attribute by local name (ignores the namespace prefix: <c>r:id</c> is <c>id</c>).</summary>
    public static string? Attr(XmlReader reader, string localName)
    {
        if (!reader.HasAttributes) return null;
        for (var i = 0; i < reader.AttributeCount; i++)
        {
            reader.MoveToAttribute(i);
            var match = reader.LocalName == localName;
            var value = reader.Value;
            reader.MoveToElement();
            if (match) return value;
        }
        return null;
    }

    public static string? Attr(XmlReader reader, string localName, string prefix)
    {
        if (!reader.HasAttributes) return null;
        for (var i = 0; i < reader.AttributeCount; i++)
        {
            reader.MoveToAttribute(i);
            var match = reader.LocalName == localName && reader.Prefix == prefix;
            var value = reader.Value;
            reader.MoveToElement();
            if (match) return value;
        }
        return null;
    }

    /// <summary>The bytes already read, then the rest of the stream.</summary>
    private sealed class Prefixed(byte[] head, Stream rest) : Stream
    {
        private int at;
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));
        public override int Read(Span<byte> buffer)
        {
            if (at < head.Length)
            {
                var n = Math.Min(buffer.Length, head.Length - at);
                head.AsSpan(at, n).CopyTo(buffer);
                at += n;
                return n;
            }
            return rest.Read(buffer);
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        protected override void Dispose(bool disposing) { if (disposing) rest.Dispose(); base.Dispose(disposing); }
    }
}
