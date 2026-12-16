using System.Globalization;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>How the bytes of a string in one font turn into characters.</summary>
internal sealed class PdfFont
{
    public int CodeBytes = 1;
    public Dictionary<int, string> ToUnicode = [];
    public string?[] Simple = new string?[256];
    public bool HasToUnicode;
}

/// <summary>
/// The text of a page, read from its content stream: the show-text operators, in the order the file draws them, a line break where the
/// baseline moves and a space where the text jumps forward or kerns widely. Characters come from the font's ToUnicode map, else its
/// simple encoding; a font with neither (a composite font with no map) contributes nothing. This is for searching, not for copying
/// layout. Bounded: operators, depth, size.
/// </summary>
internal static class PdfText
{
    private const int MaxOperators = 3_000_000;
    private const int MaxChars = 2_000_000;
    private const int MaxFormDepth = 6;

    private static readonly Encoding WinAnsi;
    private static readonly Encoding MacRoman;

    static PdfText()
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        WinAnsi = Encoding.GetEncoding(1252);
        MacRoman = Encoding.GetEncoding(10000);
    }

    public static string Extract(PdfReader reader, PdfDict page, PdfDict? resources, CancellationToken cancellation)
    {
        var output = new StringBuilder();
        var state = new State(reader, output, cancellation);
        Run(state, reader.ContentOf(page), resources, 0);
        return output.ToString().Normalize(NormalizationForm.FormKC);
    }

    private sealed class State(PdfReader reader, StringBuilder output, CancellationToken cancellation)
    {
        public readonly PdfReader Reader = reader;
        public readonly StringBuilder Output = output;
        public readonly CancellationToken Cancellation = cancellation;
        public int Operators;
        public PdfFont? Font;
        public double FontSize = 10;
        public double X, Y, LineX, LineY, Leading;
        public double LastY = double.NaN;
        public bool NeedSpace, NeedBreak;
    }

    private static void Run(State s, byte[] content, PdfDict? resources, int depth)
    {
        var lexer = new PdfLexer(content, 0, content: true);
        var operands = new List<object?>();
        while (true)
        {
            if (s.Output.Length > MaxChars) return;
            object? token;
            try
            {
                if (lexer.AtEnd) break;
                token = lexer.Read();
            }
            catch (PdfException) { break; }
            catch (PdfNeedMore) { break; }
            if (token is not PdfOperator op || op.Name is "[" or "]" or "{" or "}" or ">" or ")")
            {
                if (operands.Count < 64) operands.Add(token);
                continue;
            }
            if (++s.Operators > MaxOperators) return;
            if ((s.Operators & 0x3FFF) == 0) s.Cancellation.ThrowIfCancellationRequested();
            Apply(s, op.Name, operands, resources, depth, lexer);
            operands.Clear();
        }
    }

    private static double Num(List<object?> operands, int index) =>
        index >= 0 && index < operands.Count ? operands[index] switch { long l => l, double d => d, _ => 0 } : 0;

    private static void Apply(State s, string op, List<object?> a, PdfDict? resources, int depth, PdfLexer lexer)
    {
        switch (op)
        {
            case "BT": s.X = s.Y = s.LineX = s.LineY = 0; break;
            case "Tf":
                if (a.Count >= 2 && a[^2] is PdfName name)
                {
                    s.Font = FontNamed(s.Reader, resources, name.Value);
                    s.FontSize = Math.Abs(Num(a, a.Count - 1)) is var size and > 0 ? size : 10;
                }
                break;
            case "TL": s.Leading = Num(a, 0); break;
            case "Td": Move(s, Num(a, 0), Num(a, 1)); break;
            case "TD": s.Leading = -Num(a, 1); Move(s, Num(a, 0), Num(a, 1)); break;
            case "T*": Move(s, 0, -s.Leading); break;
            case "Tm":
                s.LineX = s.X = Num(a, 4);
                s.LineY = s.Y = Num(a, 5);
                Position(s);
                break;
            case "Tj": Show(s, a.Count > 0 ? a[^1] : null); break;
            case "'":
                Move(s, 0, -s.Leading);
                Show(s, a.Count > 0 ? a[^1] : null);
                break;
            case "\"":
                Move(s, 0, -s.Leading);
                Show(s, a.Count > 0 ? a[^1] : null);
                break;
            case "TJ":
                if (a.Count > 0 && a[^1] is List<object?> items)
                    foreach (var item in items)
                    {
                        if (item is PdfString) Show(s, item);
                        else if ((item is long or double) && Num([item], 0) < -200) s.NeedSpace = true;
                    }
                break;
            case "Do":
                if (depth < MaxFormDepth && a.Count > 0 && a[^1] is PdfName xobject
                    && s.Reader.DictOf(resources?.GetValueOrDefault("XObject")) is { } xobjects
                    && s.Reader.Resolve(xobjects.GetValueOrDefault(xobject.Value)) is PdfStream form
                    && s.Reader.Resolve(form.Dict.GetValueOrDefault("Subtype")) is PdfName { Value: "Form" }
                    && s.Reader.Decode(form) is { } data)
                {
                    var saved = (s.Font, s.FontSize, s.X, s.Y, s.LineX, s.LineY);
                    Run(s, data, s.Reader.DictOf(form.Dict.GetValueOrDefault("Resources")) ?? resources, depth + 1);
                    (s.Font, s.FontSize, s.X, s.Y, s.LineX, s.LineY) = saved;
                }
                break;
            case "BI": SkipInlineImage(lexer); break;
        }
    }

    private static void SkipInlineImage(PdfLexer lexer)
    {
        // BI <dict pairs> ID <data> EI: read to ID, then scan for white EI white
        try
        {
            while (lexer.Read() is not PdfOperator { Name: "ID" }) { if (lexer.Position >= lexer.Length) return; }
        }
        catch (PdfException) { return; }
        catch (PdfNeedMore) { return; }
        lexer.SkipInlineImageData();
    }

    private static void Move(State s, double tx, double ty)
    {
        s.LineX += tx;
        s.LineY += ty;
        s.X = s.LineX;
        s.Y = s.LineY;
        Position(s);
    }

    /// <summary>The text position changed: a new baseline is a line break, a jump forward on the same one a space.</summary>
    private static void Position(State s)
    {
        if (double.IsNaN(s.LastY)) return;
        if (Math.Abs(s.Y - s.LastY) > Math.Max(0.3 * s.FontSize, 1)) s.NeedBreak = true;
        else s.NeedSpace = true;
    }

    private static void Show(State s, object? value)
    {
        if (value is not PdfString text || s.Font == null || s.Output.Length > MaxChars) return;
        var decoded = Decode(s.Font, text.Bytes);
        if (decoded.Length == 0) return;
        if (s.NeedBreak && s.Output.Length > 0 && s.Output[^1] != '\n') s.Output.Append('\n');
        else if (s.NeedSpace && s.Output.Length > 0 && s.Output[^1] is not (' ' or '\n') && decoded[0] != ' ') s.Output.Append(' ');
        s.NeedBreak = s.NeedSpace = false;
        s.Output.Append(decoded);
        s.LastY = s.Y;
    }

    private static string Decode(PdfFont font, byte[] bytes)
    {
        var builder = new StringBuilder(bytes.Length);
        if (font.CodeBytes == 2)
        {
            for (var i = 0; i + 1 < bytes.Length; i += 2)
                if (font.ToUnicode.TryGetValue((bytes[i] << 8) | bytes[i + 1], out var ch)) builder.Append(ch);
            return builder.ToString();
        }
        foreach (var b in bytes)
        {
            if (font.HasToUnicode && font.ToUnicode.TryGetValue(b, out var mapped)) builder.Append(mapped);
            else if (!font.HasToUnicode && font.Simple[b] is { } simple) builder.Append(simple);
        }
        return builder.ToString();
    }

    // MARK: fonts

    private static PdfFont? FontNamed(PdfReader reader, PdfDict? resources, string name)
    {
        var fonts = reader.DictOf(resources?.GetValueOrDefault("Font"));
        if (fonts == null || reader.Resolve(fonts.GetValueOrDefault(name)) is not PdfDict dict) return null;
        if (reader.FontCache.TryGetValue(dict, out var cached)) return cached;
        var font = ReadFont(reader, dict);
        if (reader.FontCache.Count > 2000) reader.FontCache.Clear();
        reader.FontCache[dict] = font;
        return font;
    }

    private static PdfFont ReadFont(PdfReader reader, PdfDict dict)
    {
        var font = new PdfFont();
        var composite = reader.Resolve(dict.GetValueOrDefault("Subtype")) is PdfName { Value: "Type0" };
        font.CodeBytes = composite ? 2 : 1;
        if (reader.Resolve(dict.GetValueOrDefault("ToUnicode")) is PdfStream map && reader.Decode(map) is { } cmap)
        {
            try { ReadCMap(font, cmap); }
            catch (PdfException) { }
            catch (PdfNeedMore) { }
            font.HasToUnicode = font.ToUnicode.Count > 0;
        }
        if (!composite)
        {
            for (var b = 0x20; b < 256; b++) font.Simple[b] = FromEncoding(WinAnsi, b);
            var encoding = reader.Resolve(dict.GetValueOrDefault("Encoding"));
            if (encoding is PdfName { Value: "MacRomanEncoding" })
                for (var b = 0x20; b < 256; b++) font.Simple[b] = FromEncoding(MacRoman, b);
            if (encoding is PdfDict custom)
            {
                if (reader.Resolve(custom.GetValueOrDefault("BaseEncoding")) is PdfName { Value: "MacRomanEncoding" })
                    for (var b = 0x20; b < 256; b++) font.Simple[b] = FromEncoding(MacRoman, b);
                if (reader.Resolve(custom.GetValueOrDefault("Differences")) is List<object?> differences)
                {
                    var code = 0;
                    foreach (var item in differences.Take(2048))
                    {
                        var value = reader.Resolve(item);
                        if (value is long l) code = (int)l;
                        else if (value is PdfName glyph)
                        {
                            if (code is >= 0 and < 256) font.Simple[code] = PdfGlyphs.Unicode(glyph.Value);
                            code++;
                        }
                    }
                }
            }
        }
        return font;
    }

    private static string? FromEncoding(Encoding encoding, int b)
    {
        var s = encoding.GetString([(byte)b]);
        return s.Length == 0 || s[0] == '�' ? null : s;
    }

    private static void ReadCMap(PdfFont font, byte[] data)
    {
        var lexer = new PdfLexer(data, 0, content: true);
        var operands = new List<object?>();
        var codeBytesSet = false;
        var entries = 0;
        while (!lexer.AtEnd)
        {
            var token = lexer.Read();
            if (token is not PdfOperator op || op.Name is "[" or "]") { operands.Add(token); if (operands.Count > 4096) operands.RemoveRange(0, 2048); continue; }
            switch (op.Name)
            {
                case "endcodespacerange":
                    if (!codeBytesSet && operands.OfType<PdfString>().FirstOrDefault() is { Bytes.Length: > 0 and <= 2 } first)
                    {
                        font.CodeBytes = first.Bytes.Length;
                        codeBytesSet = true;
                    }
                    break;
                case "endbfchar":
                    for (var i = 0; i + 1 < operands.Count; i += 2)
                        if (operands[i] is PdfString src && operands[i + 1] is PdfString dst && entries++ < 200_000) font.ToUnicode[Code(src)] = Utf16(dst);
                    break;
                case "endbfrange":
                    for (var i = 0; i + 2 < operands.Count; i += 3)
                    {
                        if (operands[i] is not PdfString lo || operands[i + 1] is not PdfString hi) continue;
                        var from = Code(lo);
                        var to = Math.Min(Code(hi), from + 65535);
                        if (operands[i + 2] is PdfString start)
                        {
                            var text = Utf16(start);
                            for (var c = from; c <= to && entries++ < 200_000; c++)
                                font.ToUnicode[c] = text.Length == 0 ? "" : text[..^1] + (char)(text[^1] + (c - from));
                        }
                        else if (operands[i + 2] is List<object?> array)
                        {
                            var c = from;
                            foreach (var d in array.OfType<PdfString>())
                            {
                                if (c > to || entries++ >= 200_000) break;
                                font.ToUnicode[c++] = Utf16(d);
                            }
                        }
                    }
                    break;
            }
            if (op.Name.StartsWith("end", StringComparison.Ordinal) || op.Name.StartsWith("begin", StringComparison.Ordinal)) operands.Clear();
        }
    }

    private static int Code(PdfString s)
    {
        var value = 0;
        foreach (var b in s.Bytes.Take(4)) value = (value << 8) | b;
        return value;
    }

    private static string Utf16(PdfString s) => s.Bytes.Length >= 2 ? Encoding.BigEndianUnicode.GetString(s.Bytes, 0, s.Bytes.Length & ~1) : s.Bytes.Length == 1 ? ((char)s.Bytes[0]).ToString() : "";
}

/// <summary>The names of glyphs in an /Encoding /Differences list, for the ones a document of plain text uses.</summary>
internal static class PdfGlyphs
{
    private static readonly Dictionary<string, string> Names = new(StringComparer.Ordinal)
    {
        ["space"] = " ", ["exclam"] = "!", ["quotedbl"] = "\"", ["numbersign"] = "#", ["dollar"] = "$", ["percent"] = "%", ["ampersand"] = "&",
        ["quotesingle"] = "'", ["parenleft"] = "(", ["parenright"] = ")", ["asterisk"] = "*", ["plus"] = "+", ["comma"] = ",", ["hyphen"] = "-",
        ["minus"] = "-", ["period"] = ".", ["slash"] = "/", ["colon"] = ":", ["semicolon"] = ";", ["less"] = "<", ["equal"] = "=", ["greater"] = ">",
        ["question"] = "?", ["at"] = "@", ["bracketleft"] = "[", ["backslash"] = "\\", ["bracketright"] = "]", ["asciicircum"] = "^",
        ["underscore"] = "_", ["grave"] = "`", ["braceleft"] = "{", ["bar"] = "|", ["braceright"] = "}", ["asciitilde"] = "~",
        ["quoteright"] = "’", ["quoteleft"] = "‘", ["quotedblleft"] = "“", ["quotedblright"] = "”", ["endash"] = "–", ["emdash"] = "—",
        ["bullet"] = "•", ["ellipsis"] = "…", ["fi"] = "fi", ["fl"] = "fl", ["zero"] = "0", ["one"] = "1", ["two"] = "2", ["three"] = "3",
        ["four"] = "4", ["five"] = "5", ["six"] = "6", ["seven"] = "7", ["eight"] = "8", ["nine"] = "9", ["germandbls"] = "ß", ["eacute"] = "é",
        ["egrave"] = "è", ["agrave"] = "à", ["aacute"] = "á", ["adieresis"] = "ä", ["odieresis"] = "ö", ["udieresis"] = "ü", ["Adieresis"] = "Ä",
        ["Odieresis"] = "Ö", ["Udieresis"] = "Ü", ["ccedilla"] = "ç", ["ntilde"] = "ñ", ["euro"] = "€", ["section"] = "§", ["copyright"] = "©",
    };

    public static string? Unicode(string name)
    {
        if (name.Length == 1) return name;
        if (Names.TryGetValue(name, out var known)) return known;
        if (name.StartsWith("uni", StringComparison.Ordinal) && name.Length == 7
            && int.TryParse(name.AsSpan(3), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var code)) return ((char)code).ToString();
        return null;
    }
}
