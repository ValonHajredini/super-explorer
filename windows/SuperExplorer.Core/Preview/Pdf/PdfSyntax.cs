using System.Globalization;
using System.Text;

namespace SuperExplorer.Core;

// A small reader of the PDF syntax (ISO 32000-1, chapter 7), enough to find a page's links and text. It never runs anything: a PDF
// is data here. Every limit that a hostile file could push is a constant below; a file that breaks one is "damaged", never a crash.

public sealed class PdfException(string message) : Exception(message);

/// <summary>The buffer ended inside a token: read more and parse again.</summary>
internal sealed class PdfNeedMore : Exception;

public readonly record struct PdfName(string Value)
{
    public override string ToString() => "/" + Value;
}

public sealed record PdfRef(int Number, int Generation);

/// <summary>A keyword of a content stream (<c>BT</c>, <c>Tj</c>, <c>re</c>…).</summary>
public sealed record PdfOperator(string Name);

public sealed class PdfString(byte[] bytes)
{
    public byte[] Bytes { get; } = bytes;

    /// <summary>PDFDocEncoding (≈ Latin-1), or UTF-16BE / UTF-8 when the string starts with a byte order mark.</summary>
    public string Text
    {
        get
        {
            if (Bytes.Length >= 2 && Bytes[0] == 0xFE && Bytes[1] == 0xFF) return Encoding.BigEndianUnicode.GetString(Bytes, 2, Bytes.Length - 2);
            if (Bytes.Length >= 3 && Bytes[0] == 0xEF && Bytes[1] == 0xBB && Bytes[2] == 0xBF) return Encoding.UTF8.GetString(Bytes, 3, Bytes.Length - 3);
            return Encoding.Latin1.GetString(Bytes);
        }
    }
}

public sealed class PdfDict : Dictionary<string, object?>
{
    public PdfDict() : base(StringComparer.Ordinal) { }
}

/// <summary>A stream object: its dictionary and where its data begins (the length is resolved when it is read).</summary>
public sealed class PdfStream(PdfDict dict, long dataOffset, int number, int generation)
{
    public PdfDict Dict { get; } = dict;
    public long DataOffset { get; } = dataOffset;
    public int Number { get; } = number;
    public int Generation { get; } = generation;
    /// <summary>Set for a stream inside an object stream or already decoded: nothing to read from the file.</summary>
    public byte[]? Data { get; init; }
}

/// <summary>Turns bytes into objects. Used for the file's objects and for content streams (<paramref name="content"/>).</summary>
internal sealed class PdfLexer(byte[] data, int position = 0, bool content = false, bool final = false)
{
    private readonly bool final = final;
    /// <summary>The buffer ends where the file does (or is a whole content stream): a token cut off by its end is the end, not a reason to read more.</summary>
    private Exception Short() => final ? new PdfException("The file ends in the middle of an object.") : new PdfNeedMore();

    public const int MaxDepth = 64;
    private readonly byte[] data = data;
    private readonly bool content = content;
    public int Position { get; set; } = position;
    public int Length => data.Length;

    public static bool IsWhite(int c) => c is 0 or 9 or 10 or 12 or 13 or 32;
    public static bool IsDelimiter(int c) => c is '(' or ')' or '<' or '>' or '[' or ']' or '{' or '}' or '/' or '%';
    private static bool IsRegular(int c) => !IsWhite(c) && !IsDelimiter(c);

    public void SkipWhite()
    {
        while (Position < data.Length)
        {
            var c = data[Position];
            if (IsWhite(c)) Position++;
            else if (c == '%')
            {
                while (Position < data.Length && data[Position] is not (10 or 13)) Position++;
            }
            else break;
        }
    }

    public bool AtEnd { get { SkipWhite(); return Position >= data.Length; } }

    private int Peek(int offset = 0) => Position + offset < data.Length ? data[Position + offset] : -1;

    /// <summary>The next object, or null at the end. A keyword is a <see cref="PdfOperator"/> (the file syntax has only true / false / null / obj / R).</summary>
    public object? Read(int depth = 0)
    {
        if (depth > MaxDepth) throw new PdfException("Nested too deeply.");
        SkipWhite();
        if (Position >= data.Length) throw Short();
        var c = data[Position];
        switch (c)
        {
            case (byte)'/': return ReadName();
            case (byte)'(': return ReadLiteral();
            case (byte)'[': return ReadArray(depth);
            case (byte)'<':
                if (Peek(1) == '<') return ReadDict(depth);
                return ReadHex();
            case (byte)']' or (byte)'>' or (byte)')' or (byte)'{' or (byte)'}':
                Position++;
                return new PdfOperator(((char)c).ToString());
        }
        if (c is >= (byte)'0' and <= (byte)'9' || c is (byte)'+' or (byte)'-' or (byte)'.') return ReadNumberOrRef();
        return ReadKeyword();
    }

    private PdfOperator ReadKeyword()
    {
        var start = Position;
        while (Position < data.Length && IsRegular(data[Position])) Position++;
        if (Position == start) { Position++; return new PdfOperator(((char)data[start]).ToString()); }
        if (Position >= data.Length && !content && !final) throw Short();
        return new PdfOperator(Encoding.Latin1.GetString(data, start, Position - start));
    }

    private object ReadNumberOrRef()
    {
        var start = Position;
        while (Position < data.Length && IsRegular(data[Position])) Position++;
        if (Position >= data.Length && !content && !final) throw Short();
        var text = Encoding.Latin1.GetString(data, start, Position - start);
        if (long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var whole))
        {
            if (!content && whole >= 0 && whole <= int.MaxValue && text[0] != '+' && text[0] != '-')
            {
                // "12 0 R": look ahead for a generation number and the R
                var save = Position;
                SkipWhite();
                var g = Position;
                while (Position < data.Length && data[Position] is >= (byte)'0' and <= (byte)'9') Position++;
                if (Position > g && Position - g <= 5 && Position < data.Length && IsWhite(data[Position]))
                {
                    var generation = int.Parse(Encoding.Latin1.GetString(data, g, Position - g), CultureInfo.InvariantCulture);
                    SkipWhite();
                    if (Position < data.Length && data[Position] == 'R' && (Position + 1 >= data.Length || !IsRegular(data[Position + 1])))
                    {
                        Position++;
                        return new PdfRef((int)whole, generation);
                    }
                    if (Position >= data.Length && !final) throw Short();
                }
                else if (Position >= data.Length && !final) throw Short();
                Position = save;
            }
            return whole;
        }
        if (double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var real) && double.IsFinite(real)) return real;
        // "--5", "1.2.3", "4-": readers are lenient. Take what is there, else 0.
        return Lenient(text);
    }

    private static double Lenient(string text)
    {
        var cleaned = new StringBuilder();
        var dot = false;
        foreach (var c in text)
        {
            if (char.IsAsciiDigit(c)) cleaned.Append(c);
            else if (c == '.' && !dot) { dot = true; cleaned.Append(c); }
            else if (c == '-' && cleaned.Length == 0) cleaned.Append(c);
        }
        return double.TryParse(cleaned.ToString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var value) && double.IsFinite(value) ? value : 0;
    }

    private PdfName ReadName()
    {
        Position++;
        var builder = new StringBuilder();
        while (Position < data.Length && IsRegular(data[Position]))
        {
            var c = data[Position++];
            if (c == '#' && Position + 1 < data.Length && Uri.IsHexDigit((char)data[Position]) && Uri.IsHexDigit((char)data[Position + 1]))
            {
                builder.Append((char)Convert.ToInt32(Encoding.Latin1.GetString(data, Position, 2), 16));
                Position += 2;
            }
            else builder.Append((char)c);
        }
        if (Position >= data.Length && !content && !final) throw Short();
        return new PdfName(builder.ToString());
    }

    private PdfString ReadLiteral()
    {
        Position++;
        var bytes = new List<byte>();
        var depth = 1;
        while (true)
        {
            if (Position >= data.Length) throw Short();
            var c = data[Position++];
            if (c == '\\')
            {
                if (Position >= data.Length) throw Short();
                var e = data[Position++];
                switch (e)
                {
                    case (byte)'n': bytes.Add(10); break;
                    case (byte)'r': bytes.Add(13); break;
                    case (byte)'t': bytes.Add(9); break;
                    case (byte)'b': bytes.Add(8); break;
                    case (byte)'f': bytes.Add(12); break;
                    case 13: if (Position < data.Length && data[Position] == 10) Position++; break;
                    case 10: break;
                    case >= (byte)'0' and <= (byte)'7':
                        var value = e - '0';
                        for (var i = 0; i < 2 && Position < data.Length && data[Position] is >= (byte)'0' and <= (byte)'7'; i++)
                            value = value * 8 + (data[Position++] - '0');
                        bytes.Add((byte)value);
                        break;
                    default: bytes.Add(e); break;
                }
            }
            else if (c == '(') { depth++; bytes.Add(c); }
            else if (c == ')')
            {
                if (--depth == 0) break;
                bytes.Add(c);
            }
            else bytes.Add(c);
        }
        return new PdfString([.. bytes]);
    }

    private PdfString ReadHex()
    {
        Position++;
        var bytes = new List<byte>();
        var high = -1;
        while (true)
        {
            if (Position >= data.Length) throw Short();
            var c = data[Position++];
            if (c == '>') break;
            if (IsWhite(c)) continue;
            if (!Uri.IsHexDigit((char)c)) continue;
            var digit = Convert.ToInt32(((char)c).ToString(), 16);
            if (high < 0) high = digit;
            else { bytes.Add((byte)(high * 16 + digit)); high = -1; }
        }
        if (high >= 0) bytes.Add((byte)(high * 16));
        return new PdfString([.. bytes]);
    }

    private List<object?> ReadArray(int depth)
    {
        Position++;
        var list = new List<object?>();
        while (true)
        {
            SkipWhite();
            if (Position >= data.Length) throw Short();
            if (data[Position] == ']') { Position++; return list; }
            var item = Read(depth + 1);
            if (item is PdfOperator { Name: ">" or ")" or "}" or "{" } ) continue;
            if (item is PdfOperator op && !content && op.Name is not ("true" or "false" or "null")) throw new PdfException("A keyword inside an array.");
            list.Add(Normalize(item));
            if (list.Count > 4_000_000) throw new PdfException("An array too long.");
        }
    }

    private PdfDict ReadDict(int depth)
    {
        Position += 2;
        var dict = new PdfDict();
        while (true)
        {
            SkipWhite();
            if (Position >= data.Length) throw Short();
            if (data[Position] == '>')
            {
                if (Peek(1) == '>') { Position += 2; return dict; }
                if (Peek(1) < 0) throw Short();
                Position++;
                continue;
            }
            var key = Read(depth + 1);
            if (key is not PdfName name) { if (key is PdfOperator && content) continue; throw new PdfException("A dictionary key that is not a name."); }
            SkipWhite();
            if (Position >= data.Length) throw Short();
            if (data[Position] == '>' && Peek(1) == '>') { dict[name.Value] = null; continue; }
            dict[name.Value] = Normalize(Read(depth + 1));
            if (dict.Count > 1_000_000) throw new PdfException("A dictionary too large.");
        }
    }

    private static object? Normalize(object? value) => value switch
    {
        PdfOperator { Name: "true" } => true,
        PdfOperator { Name: "false" } => false,
        PdfOperator { Name: "null" } => null,
        _ => value,
    };

    /// <summary>After "ID" of an inline image: moves past the image data and its "EI".</summary>
    public void SkipInlineImageData()
    {
        for (var i = Position; i + 2 < data.Length; i++)
            if (data[i] == 'E' && data[i + 1] == 'I' && IsWhite(data[i - 1 < 0 ? 0 : i - 1]) && (i + 2 >= data.Length || IsWhite(data[i + 2])))
            {
                Position = i + 2;
                return;
            }
        Position = data.Length;
    }

    /// <summary>The next object of the file syntax, with true / false / null turned into values.</summary>
    public object? ReadValue() => Normalize(Read());
}
