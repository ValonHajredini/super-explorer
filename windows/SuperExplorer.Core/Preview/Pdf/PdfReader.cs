using System.IO.Compression;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>Where a PDF's bytes come from: memory (a file up to <see cref="PdfPreview.InMemoryLimit"/>) or the file itself, read on demand.</summary>
public abstract class PdfSource : IDisposable
{
    public abstract long Length { get; }
    /// <summary>Up to <paramref name="count"/> bytes from <paramref name="offset"/> (fewer at the end of the file).</summary>
    public abstract byte[] Read(long offset, int count);
    public virtual void Dispose() { }
}

public sealed class PdfMemorySource(byte[] bytes) : PdfSource
{
    public override long Length => bytes.Length;

    public override byte[] Read(long offset, int count)
    {
        if (offset < 0 || offset >= bytes.Length) return [];
        var n = (int)Math.Min(count, bytes.Length - offset);
        return bytes.AsSpan((int)offset, n).ToArray();
    }
}

/// <summary>A file read where it is asked, never whole: a 2 GB PDF costs the pages that are looked at.</summary>
public sealed class PdfFileSource : PdfSource
{
    private readonly FileStream stream;
    private readonly object gate = new();

    public PdfFileSource(string path) => stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 4096, FileOptions.RandomAccess);

    public override long Length => stream.Length;

    public override byte[] Read(long offset, int count)
    {
        lock (gate)
        {
            if (offset < 0 || offset >= stream.Length) return [];
            stream.Position = offset;
            var buffer = new byte[(int)Math.Min(count, stream.Length - offset)];
            var read = 0;
            while (read < buffer.Length)
            {
                var n = stream.Read(buffer, read, buffer.Length - read);
                if (n <= 0) break;
                read += n;
            }
            return read == buffer.Length ? buffer : buffer[..read];
        }
    }

    public override void Dispose() => stream.Dispose();
}

/// <summary>Where a page is and how it is turned: the box the viewer shows (CropBox, else MediaBox) in PDF points, y up.</summary>
public sealed record PdfPageInfo(double Left, double Bottom, double Right, double Top, int Rotate)
{
    public double Width => Right - Left;
    public double Height => Top - Bottom;
    public double DisplayWidth => Rotate % 180 == 90 ? Height : Width;
    public double DisplayHeight => Rotate % 180 == 90 ? Width : Height;
}

/// <summary>A link annotation: its rectangle in the page's own space (PDF points, y up) and what it asks for.</summary>
public sealed record PdfLink(double Left, double Bottom, double Right, double Top, PdfLinkAction Action);

public enum PdfLockState
{
    /// <summary>Not encrypted, or opened with the empty password.</summary>
    Open,
    /// <summary>The password is needed (none given, or a wrong one).</summary>
    Locked,
    /// <summary>Encrypted in a way this reader does not read (AES-256): the pages draw, Find and links are not available.</summary>
    Unreadable,
}

/// <summary>
/// Reads the structure of one PDF: the page boxes, the links and the text of a page. Nothing in the file is ever run or followed. Safe
/// against a hostile file: every loop is bounded, nothing recurses without a limit, a stream that inflates past
/// <see cref="MaxStreamBytes"/> is cut. Not thread-safe: use one reader from one thread at a time.
/// </summary>
public sealed class PdfReader : IDisposable
{
    public const int MaxStreamBytes = 64 * 1024 * 1024;
    private const int MaxXrefSections = 256;
    private const int MaxPages = 1_000_000;
    private const int MaxLinksPerPage = 5000;

    private readonly PdfSource source;
    private readonly bool ownsSource;
    private readonly Dictionary<int, XrefEntry> xref = [];
    private readonly Dictionary<int, object?> cache = [];
    private readonly Dictionary<int, List<(int Number, object? Value)>> objectStreams = [];
    private PdfDict trailer = new();
    private PdfSecurity? security;
    private List<PageNode>? pages;

    private readonly record struct XrefEntry(int Type, long Offset, int Generation); // 1 = in the file at Offset, 2 = in object stream Offset, at index Generation
    private sealed record PageNode(PdfDict Dict, PdfDict? Resources, double[]? MediaBox, double[]? CropBox, int Rotate);

    public PdfLockState Lock { get; private set; } = PdfLockState.Open;

    private PdfReader(PdfSource source, bool ownsSource)
    {
        this.source = source;
        this.ownsSource = ownsSource;
    }

    /// <summary>Opens the file's structure. Throws <see cref="PdfException"/> when it cannot be read; a locked file opens with <see cref="Lock"/> set.</summary>
    public static PdfReader Open(PdfSource source, string? password = null, bool ownsSource = false)
    {
        var reader = new PdfReader(source, ownsSource);
        try
        {
            reader.Load(password);
            return reader;
        }
        catch
        {
            reader.Dispose();
            throw;
        }
    }

    public void Dispose()
    {
        if (ownsSource) source.Dispose();
    }

    // MARK: structure

    private void Load(string? password)
    {
        var tail = source.Read(Math.Max(0, source.Length - 2048), 2048);
        var marker = Encoding.Latin1.GetString(tail).LastIndexOf("startxref", StringComparison.Ordinal);
        if (marker < 0) throw new PdfException("No cross-reference table.");
        var lexer = new PdfLexer(tail, marker + 9, final: true);
        if (lexer.Read() is not long start) throw new PdfException("No cross-reference table.");

        var seen = new HashSet<long>();
        var next = new Queue<long>();
        next.Enqueue(start);
        var sections = 0;
        PdfDict? first = null;
        while (next.Count > 0)
        {
            var offset = next.Dequeue();
            if (!seen.Add(offset)) continue;
            if (++sections > MaxXrefSections) throw new PdfException("Too many cross-reference sections.");
            var section = ReadXrefSection(offset);
            first ??= section;
            foreach (var (key, value) in section) trailer.TryAdd(key, value);
            if (section.GetValueOrDefault("XRefStm") is long hybrid) next.Enqueue(hybrid);
            if (section.GetValueOrDefault("Prev") is long previous) next.Enqueue(previous);
            else if (section.GetValueOrDefault("Prev") is double previousReal) next.Enqueue((long)previousReal);
        }
        if (first == null || trailer.GetValueOrDefault("Root") is not PdfRef) throw new PdfException("No document catalogue.");

        if (trailer.GetValueOrDefault("Encrypt") is { } encryptEntry)
        {
            var id = Resolve(trailer.GetValueOrDefault("ID")) is List<object?> { Count: > 0 } ids && Resolve(ids[0]) is PdfString s ? s.Bytes : [];
            var encryptRef = (encryptEntry as PdfRef)?.Number ?? -1;
            if (Resolve(encryptEntry) is not PdfDict encrypt) throw new PdfException("Damaged encryption.");
            cache.Remove(encryptRef);
            security = PdfSecurity.Open(encrypt, id, Resolve, password);
            if (!security.Supported) Lock = PdfLockState.Unreadable;
            else if (!security.Authenticated) Lock = PdfLockState.Locked;
            // objects read before the key was known (the encryption dictionary itself is never decrypted: it is read raw)
            var keep = encryptRef >= 0 && cache.TryGetValue(encryptRef, out var kept) ? kept : null;
            cache.Clear();
            if (encryptRef >= 0) { cache[encryptRef] = keep ?? encrypt; }
            encryptNumber = encryptRef;
        }
    }

    private int encryptNumber = -1;

    /// <summary>Fonts already read (a font is shared by many pages; its ToUnicode map is read once).</summary>
    internal Dictionary<PdfDict, PdfFont> FontCache { get; } = new(ReferenceEqualityComparer.Instance as IEqualityComparer<PdfDict>);

    private PdfDict ReadXrefSection(long offset)
    {
        var head = source.Read(offset, 16);
        var text = Encoding.Latin1.GetString(head).TrimStart(' ', '\r', '\n', '\t', '\0');
        if (text.StartsWith("xref", StringComparison.Ordinal)) return ReadXrefTable(offset);
        // a cross-reference stream: "N G obj << /Type /XRef … >> stream"
        var parsed = ParseObjectAt(offset, out _, out _);
        if (parsed is not PdfStream stream || stream.Dict.GetValueOrDefault("Type") is not PdfName { Value: "XRef" })
            throw new PdfException("Damaged cross-reference stream.");
        var data = Decode(stream, decrypt: false) ?? throw new PdfException("Damaged cross-reference stream.");
        var w = (stream.Dict.GetValueOrDefault("W") as List<object?>)?.Select(x => (int)(x is long l ? l : 0)).ToArray();
        if (w is not { Length: 3 } || w.Any(x => x < 0 || x > 8)) throw new PdfException("Damaged cross-reference stream.");
        var size = stream.Dict.GetValueOrDefault("Size") is long sz ? sz : 0;
        var index = (stream.Dict.GetValueOrDefault("Index") as List<object?>)?.Select(x => x is long l ? l : 0).ToList() ?? [0, size];
        var row = w[0] + w[1] + w[2];
        if (row == 0) throw new PdfException("Damaged cross-reference stream.");
        var at = 0;
        for (var i = 0; i + 1 < index.Count; i += 2)
        {
            var first = index[i];
            var count = index[i + 1];
            for (long n = 0; n < count; n++)
            {
                if (at + row > data.Length) break;
                var type = w[0] == 0 ? 1 : Field(data, at, w[0]);
                var f2 = Field(data, at + w[0], w[1]);
                var f3 = Field(data, at + w[0] + w[1], w[2]);
                at += row;
                var number = first + n;
                if (number is < 0 or > int.MaxValue) continue;
                if (xref.Count > 8_000_000) throw new PdfException("Too many objects.");
                if (type == 1) xref.TryAdd((int)number, new XrefEntry(1, f2, (int)f3));
                else if (type == 2) xref.TryAdd((int)number, new XrefEntry(2, f2, (int)f3));
                else if (type == 0) xref.TryAdd((int)number, new XrefEntry(0, 0, 0));
            }
        }
        return stream.Dict;
    }

    private static long Field(byte[] data, int at, int width)
    {
        long value = 0;
        for (var i = 0; i < width; i++) value = (value << 8) | data[at + i];
        return value;
    }

    private PdfDict ReadXrefTable(long offset)
    {
        var chunk = 64 * 1024;
        while (true)
        {
            var buffer = source.Read(offset, chunk);
            try
            {
                var lexer = new PdfLexer(buffer, 0, final: buffer.Length < chunk);
                lexer.Read(); // xref
                var entries = new List<(int Number, XrefEntry Entry)>();
                while (true)
                {
                    var token = lexer.Read();
                    if (token is PdfOperator { Name: "trailer" }) break;
                    if (token is not long first || lexer.Read() is not long count || count < 0 || count > 8_000_000) throw new PdfException("Damaged cross-reference table.");
                    for (long i = 0; i < count; i++)
                    {
                        if (lexer.Read() is not long position || lexer.Read() is not long generation || lexer.Read() is not PdfOperator kind)
                            throw new PdfException("Damaged cross-reference table.");
                        var number = first + i;
                        if (number > int.MaxValue) continue;
                        entries.Add(((int)number, kind.Name == "n" ? new XrefEntry(1, position, (int)generation) : new XrefEntry(0, 0, 0)));
                    }
                    if (entries.Count > 8_000_000) throw new PdfException("Too many objects.");
                }
                if (lexer.ReadValue() is not PdfDict dict) throw new PdfException("Damaged trailer.");
                foreach (var (number, entry) in entries) xref.TryAdd(number, entry);
                return dict;
            }
            catch (PdfNeedMore) when (buffer.Length == chunk && offset + chunk < source.Length)
            {
                chunk *= 4;
                if (chunk > 256 * 1024 * 1024) throw new PdfException("A cross-reference table too large.");
            }
            catch (PdfNeedMore) { throw new PdfException("Damaged cross-reference table."); }
        }
    }

    // MARK: objects

    /// <summary>The object an indirect reference names (null for a missing one); anything else comes back as it is.</summary>
    public object? Resolve(object? value)
    {
        for (var i = 0; i < 16 && value is PdfRef reference; i++) value = GetObject(reference.Number);
        return value is PdfRef ? null : value;
    }

    private object? GetObject(int number)
    {
        if (cache.TryGetValue(number, out var cached)) return cached;
        object? result = null;
        if (xref.TryGetValue(number, out var entry))
        {
            try
            {
                if (entry.Type == 1)
                {
                    var parsed = ParseObjectAt(entry.Offset, out var objNumber, out var objGeneration);
                    if (objNumber == number) result = DecryptObject(parsed, number, objGeneration);
                }
                else if (entry.Type == 2) result = FromObjectStream((int)entry.Offset, number);
            }
            catch (PdfException) { result = null; }
            catch (IOException) { result = null; }
        }
        if (cache.Count > 200_000) cache.Clear();
        cache[number] = result;
        return result;
    }

    private object? FromObjectStream(int streamNumber, int number)
    {
        if (!objectStreams.TryGetValue(streamNumber, out var list))
        {
            list = [];
            if (GetObject(streamNumber) is PdfStream stream && Decode(stream, decrypt: true) is { } data)
            {
                var n = stream.Dict.GetValueOrDefault("N") is long nn ? (int)Math.Min(nn, 1_000_000) : 0;
                var first = stream.Dict.GetValueOrDefault("First") is long f ? (int)Math.Min(f, int.MaxValue) : 0;
                var header = new PdfLexer(data, 0);
                var pairs = new List<(int Number, int Offset)>();
                for (var i = 0; i < n; i++)
                    if (header.Read() is long num && header.Read() is long off) pairs.Add(((int)num, (int)off));
                    else break;
                foreach (var (num, off) in pairs)
                {
                    try
                    {
                        var lexer = new PdfLexer(data, first + off);
                        list.Add((num, lexer.ReadValue()));
                    }
                    catch (PdfException) { list.Add((num, null)); }
                    catch (PdfNeedMore) { list.Add((num, null)); }
                }
            }
            if (objectStreams.Count > 64) objectStreams.Clear();
            objectStreams[streamNumber] = list;
        }
        foreach (var (num, value) in list)
            if (num == number) return value;
        return null;
    }

    /// <summary>Parses "N G obj … endobj" at an offset of the file (a stream's data is not read here, only located).</summary>
    private object? ParseObjectAt(long offset, out int number, out int generation)
    {
        var size = 8192;
        while (true)
        {
            var buffer = source.Read(offset, size);
            try
            {
                var lexer = new PdfLexer(buffer, 0, final: buffer.Length < size);
                if (lexer.Read() is not long n || lexer.Read() is not long g || lexer.Read() is not PdfOperator { Name: "obj" })
                    throw new PdfException("No object at the offset.");
                number = (int)n;
                generation = (int)g;
                var value = lexer.ReadValue();
                if (value is PdfDict dict)
                {
                    lexer.SkipWhite();
                    var at = lexer.Position;
                    if (at + 6 <= buffer.Length && Encoding.Latin1.GetString(buffer, at, 6) == "stream")
                    {
                        at += 6;
                        if (at < buffer.Length && buffer[at] == 13) at++;
                        if (at < buffer.Length && buffer[at] == 10) at++;
                        return new PdfStream(dict, offset + at, number, generation);
                    }
                    if (at + 6 > buffer.Length && buffer.Length == size && offset + size < source.Length) throw new PdfNeedMore();
                }
                return value;
            }
            catch (PdfNeedMore) when (buffer.Length == size && offset + size < source.Length)
            {
                size *= 4;
                if (size > 256 * 1024 * 1024) throw new PdfException("An object too large.");
            }
            catch (PdfNeedMore) { throw new PdfException("Damaged object."); }
        }
    }

    private object? DecryptObject(object? value, int number, int generation)
    {
        if (security is not { Authenticated: true } || number == encryptNumber) return value;
        return Walk(value, 0);

        object? Walk(object? item, int depth)
        {
            if (depth > PdfLexer.MaxDepth) return item;
            switch (item)
            {
                case PdfString s: return new PdfString(security.DecryptString(s.Bytes, number, generation));
                case List<object?> list:
                    for (var i = 0; i < list.Count; i++) list[i] = Walk(list[i], depth + 1);
                    return list;
                case PdfDict dict:
                    foreach (var key in dict.Keys.ToList()) dict[key] = Walk(dict[key], depth + 1);
                    return dict;
                case PdfStream stream:
                    Walk(stream.Dict, depth + 1);
                    return stream;
                default: return item;
            }
        }
    }

    // MARK: streams

    /// <summary>The decoded bytes of a stream (null when a filter is not one this reader knows).</summary>
    internal byte[]? Decode(PdfStream stream, bool decrypt = true)
    {
        byte[] raw;
        if (stream.Data != null) raw = stream.Data;
        else
        {
            var length = Resolve(stream.Dict.GetValueOrDefault("Length")) is long l && l >= 0 && l <= int.MaxValue ? (int)l : -1;
            raw = length >= 0 ? source.Read(stream.DataOffset, length) : [];
            if (length < 0 || !EndsWithEndstream(stream.DataOffset + raw.Length, raw.Length == length))
                raw = ReadUntilEndstream(stream.DataOffset);
            if (decrypt && security is { Authenticated: true } && stream.Dict.GetValueOrDefault("Type") is not PdfName { Value: "XRef" })
                raw = security.DecryptStream(raw, stream.Number, stream.Generation);
        }

        var filters = Resolve(stream.Dict.GetValueOrDefault("Filter")) switch
        {
            PdfName name => [name.Value],
            List<object?> list => list.Select(x => Resolve(x) is PdfName n ? n.Value : "?").ToList(),
            _ => [],
        };
        var parameters = Resolve(stream.Dict.GetValueOrDefault("DecodeParms")) switch
        {
            PdfDict dict => [dict],
            List<object?> list => list.Select(x => Resolve(x) as PdfDict).ToList(),
            _ => new List<PdfDict?>(),
        };
        var data = raw;
        for (var i = 0; i < filters.Count; i++)
        {
            var parm = i < parameters.Count ? parameters[i] : null;
            switch (filters[i])
            {
                case "FlateDecode" or "Fl":
                    data = Predict(Inflate(data), parm);
                    break;
                case "ASCIIHexDecode" or "AHx": data = AsciiHex(data); break;
                case "ASCII85Decode" or "A85": data = Ascii85(data); break;
                default: return null; // LZW, RunLength, DCT, CCITT… : not text this reader can read
            }
        }
        return data;
    }

    private bool EndsWithEndstream(long at, bool lengthMatched)
    {
        if (!lengthMatched) return false;
        var tail = source.Read(at, 16);
        var text = Encoding.Latin1.GetString(tail).TrimStart('\r', '\n', ' ');
        return text.StartsWith("endstream", StringComparison.Ordinal);
    }

    /// <summary>A stream whose /Length lies: scan for "endstream" (bounded).</summary>
    private byte[] ReadUntilEndstream(long offset)
    {
        var result = new List<byte>();
        long at = offset;
        var marker = "endstream"u8;
        while (result.Count < MaxStreamBytes)
        {
            var chunk = source.Read(at, 1 << 20);
            if (chunk.Length == 0) break;
            var i = chunk.AsSpan().IndexOf(marker);
            if (i >= 0)
            {
                result.AddRange(chunk.AsSpan(0, i).ToArray());
                break;
            }
            var keep = Math.Max(0, chunk.Length - marker.Length);
            result.AddRange(chunk.AsSpan(0, keep).ToArray());
            at += keep;
            if (chunk.Length < (1 << 20)) { result.AddRange(chunk.AsSpan(keep).ToArray()); break; }
        }
        // the end-of-line before "endstream" is not data
        var n = result.Count;
        if (n > 0 && result[n - 1] == 10) n--;
        if (n > 0 && result[n - 1] == 13) n--;
        return [.. result.Take(n)];
    }

    private static byte[] Inflate(byte[] data)
    {
        var output = new MemoryStream();
        foreach (var skipHeader in new[] { false, true })
        {
            output.SetLength(0);
            try
            {
                using var input = new MemoryStream(data, skipHeader ? Math.Min(2, data.Length) : 0, data.Length - (skipHeader ? Math.Min(2, data.Length) : 0));
                using Stream inflater = skipHeader ? new DeflateStream(input, CompressionMode.Decompress) : new ZLibStream(input, CompressionMode.Decompress);
                var buffer = new byte[64 * 1024];
                int read;
                while ((read = inflater.Read(buffer, 0, buffer.Length)) > 0)
                {
                    output.Write(buffer, 0, read);
                    if (output.Length > MaxStreamBytes) return output.ToArray(); // a bomb is cut, not followed
                }
                return output.ToArray();
            }
            catch (InvalidDataException)
            {
                if (output.Length > 0) return output.ToArray(); // a damaged tail: what came out before it
            }
        }
        return [];
    }

    private static byte[] Predict(byte[] data, PdfDict? parameters)
    {
        var predictor = parameters?.GetValueOrDefault("Predictor") is long p ? (int)p : 1;
        if (predictor < 10) return predictor == 2 ? data : data;
        var columns = parameters?.GetValueOrDefault("Columns") is long c && c > 0 && c < 1_000_000 ? (int)c : 1;
        var colors = parameters?.GetValueOrDefault("Colors") is long k && k is > 0 and <= 32 ? (int)k : 1;
        var bits = parameters?.GetValueOrDefault("BitsPerComponent") is long b && b is 1 or 2 or 4 or 8 or 16 ? (int)b : 8;
        var bytesPerPixel = Math.Max(1, colors * bits / 8);
        var rowBytes = (columns * colors * bits + 7) / 8;
        var rows = data.Length / (rowBytes + 1);
        var output = new byte[rows * rowBytes];
        var previous = new byte[rowBytes];
        for (var r = 0; r < rows; r++)
        {
            var filter = data[r * (rowBytes + 1)];
            var line = new byte[rowBytes];
            Array.Copy(data, r * (rowBytes + 1) + 1, line, 0, rowBytes);
            for (var i = 0; i < rowBytes; i++)
            {
                var left = i >= bytesPerPixel ? line[i - bytesPerPixel] : 0;
                var up = previous[i];
                var upLeft = i >= bytesPerPixel ? previous[i - bytesPerPixel] : 0;
                line[i] = filter switch
                {
                    1 => (byte)(line[i] + left),
                    2 => (byte)(line[i] + up),
                    3 => (byte)(line[i] + (left + up) / 2),
                    4 => (byte)(line[i] + Paeth(left, up, upLeft)),
                    _ => line[i],
                };
            }
            Array.Copy(line, 0, output, r * rowBytes, rowBytes);
            previous = line;
        }
        return output;
    }

    private static int Paeth(int a, int b, int c)
    {
        var p = a + b - c;
        var pa = Math.Abs(p - a);
        var pb = Math.Abs(p - b);
        var pc = Math.Abs(p - c);
        return pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
    }

    private static byte[] AsciiHex(byte[] data)
    {
        var output = new List<byte>();
        var high = -1;
        foreach (var c in data)
        {
            if (c == '>') break;
            if (!Uri.IsHexDigit((char)c)) continue;
            var d = Convert.ToInt32(((char)c).ToString(), 16);
            if (high < 0) high = d;
            else { output.Add((byte)(high * 16 + d)); high = -1; }
        }
        if (high >= 0) output.Add((byte)(high * 16));
        return [.. output];
    }

    private static byte[] Ascii85(byte[] data)
    {
        var output = new List<byte>();
        var group = new int[5];
        var n = 0;
        foreach (var c in data)
        {
            if (c == '~') break;
            if (PdfLexer.IsWhite(c)) continue;
            if (c == 'z' && n == 0) { output.AddRange(new byte[4]); continue; }
            if (c < '!' || c > 'u') continue;
            group[n++] = c - '!';
            if (n == 5)
            {
                var value = group.Aggregate(0L, (acc, g) => acc * 85 + g);
                output.AddRange([(byte)(value >> 24), (byte)(value >> 16), (byte)(value >> 8), (byte)value]);
                n = 0;
            }
        }
        if (n > 1)
        {
            for (var i = n; i < 5; i++) group[i] = 84;
            var value = group.Aggregate(0L, (acc, g) => acc * 85 + g);
            var bytes = new[] { (byte)(value >> 24), (byte)(value >> 16), (byte)(value >> 8), (byte)value };
            output.AddRange(bytes.Take(n - 1));
        }
        return [.. output];
    }

    // MARK: pages

    /// <summary>The number of pages (the page tree's own count; walking the tree is only done for a page that is asked for).</summary>
    public int PageCount
    {
        get
        {
            if (Lock != PdfLockState.Open) return 0;
            if (pages != null) return pages.Count;
            var count = Resolve(Pages()?.GetValueOrDefault("Count"));
            return count is long n && n is >= 0 and <= MaxPages ? (int)n : Flatten().Count;
        }
    }

    private PdfDict? Pages() => Resolve(Resolve(trailer.GetValueOrDefault("Root")) is PdfDict root ? root.GetValueOrDefault("Pages") : null) as PdfDict;

    private List<PageNode> Flatten()
    {
        if (pages != null) return pages;
        var list = new List<PageNode>();
        pages = list;
        if (Lock != PdfLockState.Open || Pages() is not { } root) return list;
        var seen = new HashSet<PdfDict>(ReferenceEqualityComparer.Instance as IEqualityComparer<PdfDict>);
        var stack = new Stack<(PdfDict Node, PdfDict? Resources, double[]? Media, double[]? Crop, int Rotate, int Depth)>();
        stack.Push((root, null, null, null, 0, 0));
        while (stack.Count > 0 && list.Count < MaxPages)
        {
            var (node, resources, media, crop, rotate, depth) = stack.Pop();
            if (depth > 64 || !seen.Add(node)) continue;
            resources = Resolve(node.GetValueOrDefault("Resources")) as PdfDict ?? resources;
            media = Box(node.GetValueOrDefault("MediaBox")) ?? media;
            crop = Box(node.GetValueOrDefault("CropBox")) ?? crop;
            rotate = Resolve(node.GetValueOrDefault("Rotate")) is long r ? (int)(((r % 360) + 360) % 360) : rotate;
            var kids = Resolve(node.GetValueOrDefault("Kids")) as List<object?>;
            if (kids != null && !(Resolve(node.GetValueOrDefault("Type")) is PdfName { Value: "Page" }))
            {
                for (var i = kids.Count - 1; i >= 0; i--)
                    if (Resolve(kids[i]) is PdfDict kid) stack.Push((kid, resources, media, crop, rotate, depth + 1));
            }
            else list.Add(new PageNode(node, resources, media, crop, rotate));
        }
        return list;
    }

    private double[]? Box(object? value)
    {
        if (Resolve(value) is not List<object?> { Count: 4 } list) return null;
        var numbers = list.Select(x => Resolve(x) switch { long l => (double)l, double d => d, _ => double.NaN }).ToArray();
        if (numbers.Any(n => !double.IsFinite(n) || Math.Abs(n) > 1e7)) return null;
        return [Math.Min(numbers[0], numbers[2]), Math.Min(numbers[1], numbers[3]), Math.Max(numbers[0], numbers[2]), Math.Max(numbers[1], numbers[3])];
    }

    /// <summary>The box and turn of page <paramref name="index"/> (0-based); null when the page cannot be found.</summary>
    public PdfPageInfo? PageInfo(int index)
    {
        var all = Flatten();
        if (index < 0 || index >= all.Count) return null;
        var node = all[index];
        var box = node.CropBox ?? node.MediaBox ?? [0, 0, 612, 792];
        if (box[2] - box[0] < 1 || box[3] - box[1] < 1) box = node.MediaBox ?? [0, 0, 612, 792];
        return new PdfPageInfo(box[0], box[1], box[2], box[3], node.Rotate % 90 == 0 ? node.Rotate : 0);
    }

    // MARK: links

    /// <summary>The link annotations of a page. Reads the annotations only: an action is described, never run.</summary>
    public IReadOnlyList<PdfLink> LinksOf(int index)
    {
        var all = Flatten();
        if (index < 0 || index >= all.Count || Lock != PdfLockState.Open) return [];
        var links = new List<PdfLink>();
        if (Resolve(all[index].Dict.GetValueOrDefault("Annots")) is not List<object?> annotations) return links;
        foreach (var item in annotations.Take(MaxLinksPerPage * 4))
        {
            if (links.Count >= MaxLinksPerPage) break;
            if (Resolve(item) is not PdfDict annotation) continue;
            if (Resolve(annotation.GetValueOrDefault("Subtype")) is not PdfName { Value: "Link" }) continue;
            if (Box(annotation.GetValueOrDefault("Rect")) is not { } rect) continue;
            links.Add(new PdfLink(rect[0], rect[1], rect[2], rect[3], ActionOf(annotation)));
        }
        return links;
    }

    private PdfLinkAction ActionOf(PdfDict annotation)
    {
        if (Resolve(annotation.GetValueOrDefault("A")) is not PdfDict action)
            return annotation.ContainsKey("Dest") ? new PdfLinkAction(PdfActionKind.GoTo) : new PdfLinkAction(PdfActionKind.Other);
        var kind = Resolve(action.GetValueOrDefault("S")) is PdfName name ? name.Value : "";
        switch (kind)
        {
            case "URI":
                var text = Resolve(action.GetValueOrDefault("URI")) is PdfString s ? s.Text : null;
                return new PdfLinkAction(PdfActionKind.Uri, text is { Length: > 100_000 } ? text[..100_000] : text);
            case "GoTo": return new PdfLinkAction(PdfActionKind.GoTo);
            case "GoToR" or "GoToE": return new PdfLinkAction(PdfActionKind.GoToRemote);
            case "Launch": return new PdfLinkAction(PdfActionKind.Launch);
            case "JavaScript": return new PdfLinkAction(PdfActionKind.JavaScript);
            case "Named": return new PdfLinkAction(PdfActionKind.Named);
            default: return new PdfLinkAction(PdfActionKind.Other);
        }
    }

    // MARK: text

    /// <summary>The text of a page (lines split by \n), empty when it has none this reader can read. Slow for a big page: call it off the UI thread.</summary>
    public string TextOf(int index, CancellationToken cancellation = default)
    {
        var all = Flatten();
        if (index < 0 || index >= all.Count || Lock != PdfLockState.Open) return "";
        try
        {
            return PdfText.Extract(this, all[index].Dict, all[index].Resources, cancellation);
        }
        catch (PdfException) { return ""; }
        catch (PdfNeedMore) { return ""; }
    }

    /// <summary>The decoded content of a page: its /Contents stream or the streams of an array, one after the other.</summary>
    internal byte[] ContentOf(PdfDict page)
    {
        var contents = Resolve(page.GetValueOrDefault("Contents"));
        var output = new MemoryStream();
        IEnumerable<object?> parts = contents is List<object?> list ? list.Take(10_000) : [contents];
        foreach (var part in parts)
        {
            if (Resolve(part) is PdfStream stream && Decode(stream) is { } data)
            {
                output.Write(data);
                output.WriteByte((byte)'\n');
                if (output.Length > MaxStreamBytes) break;
            }
        }
        return output.ToArray();
    }

    internal PdfDict? DictOf(object? value) => Resolve(value) as PdfDict;
}
