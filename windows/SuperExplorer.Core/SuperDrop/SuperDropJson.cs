using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// The one JSON reader of the wire (rule book §9.1): strict, small and bounded. It refuses what readers disagree about: a byte-order mark, bytes that are
/// not UTF-8, text after the value, a lone surrogate, a raw control character in a string, a number the JSON grammar does not know, a member name that
/// appears twice in one object (compared after the escapes are read: <c>"\u0074"</c> is <c>t</c>) at any depth, and nesting deeper than <see cref="MaxDepth"/>.
/// Whatever it refuses, it refuses with <see cref="SuperDropJsonException"/> and nothing else. The caller has already cut the input to the frame's limit.
/// </summary>
public static class SuperDropJson
{
    public const int MaxDepth = 32;
    private static readonly UTF8Encoding Strict = new(false, true);

    /// <summary>Reads one JSON value; throws <see cref="SuperDropJsonException"/> when the bytes are not exactly one good JSON value.</summary>
    public static SuperDropJsonNode Parse(ReadOnlySpan<byte> utf8)
    {
        string text;
        try { text = Strict.GetString(utf8); }
        catch (DecoderFallbackException) { throw new SuperDropJsonException("not UTF-8"); }
        var parser = new Parser(text);
        var node = parser.ParseValue(0);
        parser.SkipWhitespace();
        if (!parser.AtEnd) throw new SuperDropJsonException("text after the value");
        return node;
    }

    /// <summary>A JSON string literal: <c>"</c> and <c>\</c> and the control characters escaped, everything else as it is.</summary>
    public static string Quote(string text)
    {
        var sb = new StringBuilder(text.Length + 2);
        sb.Append('"');
        foreach (var c in text)
        {
            switch (c)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                default:
                    if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4"));
                    else sb.Append(c);
                    break;
            }
        }
        return sb.Append('"').ToString();
    }

    private sealed class Parser(string text)
    {
        private int _at;
        public bool AtEnd => _at >= text.Length;

        public void SkipWhitespace()
        {
            while (_at < text.Length && text[_at] is ' ' or '\t' or '\n' or '\r') _at++;
        }

        public SuperDropJsonNode ParseValue(int depth)
        {
            if (depth > MaxDepth) throw new SuperDropJsonException("too deep");
            SkipWhitespace();
            if (AtEnd) throw new SuperDropJsonException("no value");
            switch (text[_at])
            {
                case '{': return ParseObject(depth);
                case '[': return ParseArray(depth);
                case '"': return new SuperDropJsonString(ParseString());
                case 't': Expect("true"); return SuperDropJsonBool.True;
                case 'f': Expect("false"); return SuperDropJsonBool.False;
                case 'n': Expect("null"); return SuperDropJsonNull.Instance;
                default: return ParseNumber();
            }
        }

        private void Expect(string word)
        {
            if (string.CompareOrdinal(text, _at, word, 0, word.Length) != 0) throw new SuperDropJsonException("not a JSON value");
            _at += word.Length;
        }

        private SuperDropJsonObject ParseObject(int depth)
        {
            var obj = new SuperDropJsonObject();
            _at++; // {
            SkipWhitespace();
            if (!AtEnd && text[_at] == '}') { _at++; return obj; }
            while (true)
            {
                SkipWhitespace();
                if (AtEnd || text[_at] != '"') throw new SuperDropJsonException("a member name was expected");
                var name = ParseString();
                SkipWhitespace();
                if (AtEnd || text[_at] != ':') throw new SuperDropJsonException("a colon was expected");
                _at++;
                var value = ParseValue(depth + 1);
                if (!obj.Add(name, value)) throw new SuperDropJsonException("duplicate member");
                SkipWhitespace();
                if (AtEnd) throw new SuperDropJsonException("unfinished object");
                if (text[_at] == ',') { _at++; continue; }
                if (text[_at] == '}') { _at++; return obj; }
                throw new SuperDropJsonException("a comma or } was expected");
            }
        }

        private SuperDropJsonArray ParseArray(int depth)
        {
            var array = new SuperDropJsonArray();
            _at++; // [
            SkipWhitespace();
            if (!AtEnd && text[_at] == ']') { _at++; return array; }
            while (true)
            {
                array.Items.Add(ParseValue(depth + 1));
                SkipWhitespace();
                if (AtEnd) throw new SuperDropJsonException("unfinished array");
                if (text[_at] == ',') { _at++; continue; }
                if (text[_at] == ']') { _at++; return array; }
                throw new SuperDropJsonException("a comma or ] was expected");
            }
        }

        private string ParseString()
        {
            _at++; // opening quote
            var sb = new StringBuilder();
            while (true)
            {
                if (AtEnd) throw new SuperDropJsonException("unfinished string");
                var c = text[_at++];
                if (c == '"') return sb.ToString();
                if (c < 0x20) throw new SuperDropJsonException("a control character in a string");
                if (c != '\\')
                {
                    // a surrogate that the strict UTF-8 reader let through is a proper pair; keep it as it is
                    sb.Append(c);
                    continue;
                }
                if (AtEnd) throw new SuperDropJsonException("unfinished escape");
                var e = text[_at++];
                switch (e)
                {
                    case '"': sb.Append('"'); break;
                    case '\\': sb.Append('\\'); break;
                    case '/': sb.Append('/'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break;
                    case 't': sb.Append('\t'); break;
                    case 'u':
                    {
                        var unit = ReadHex4();
                        if (char.IsHighSurrogate(unit))
                        {
                            if (_at + 1 < text.Length && text[_at] == '\\' && text[_at + 1] == 'u')
                            {
                                _at += 2;
                                var low = ReadHex4();
                                if (!char.IsLowSurrogate(low)) throw new SuperDropJsonException("a lone surrogate");
                                sb.Append(unit).Append(low);
                            }
                            else throw new SuperDropJsonException("a lone surrogate");
                        }
                        else if (char.IsLowSurrogate(unit)) throw new SuperDropJsonException("a lone surrogate");
                        else sb.Append(unit);
                        break;
                    }
                    default: throw new SuperDropJsonException("an escape JSON does not know");
                }
            }
        }

        private char ReadHex4()
        {
            if (_at + 4 > text.Length) throw new SuperDropJsonException("unfinished escape");
            var value = 0;
            for (var i = 0; i < 4; i++)
            {
                var c = text[_at + i];
                int digit = c is >= '0' and <= '9' ? c - '0' : c is >= 'a' and <= 'f' ? c - 'a' + 10 : c is >= 'A' and <= 'F' ? c - 'A' + 10 : -1;
                if (digit < 0) throw new SuperDropJsonException("a bad escape");
                value = value * 16 + digit;
            }
            _at += 4;
            return (char)value;
        }

        private SuperDropJsonNumber ParseNumber()
        {
            var start = _at;
            if (_at < text.Length && text[_at] == '-') _at++;
            if (AtEnd) throw new SuperDropJsonException("not a number");
            if (text[_at] == '0') _at++;
            else if (text[_at] is >= '1' and <= '9') { while (!AtEnd && text[_at] is >= '0' and <= '9') _at++; }
            else throw new SuperDropJsonException("not a JSON value");
            if (!AtEnd && text[_at] == '.')
            {
                _at++;
                var digits = _at;
                while (!AtEnd && text[_at] is >= '0' and <= '9') _at++;
                if (_at == digits) throw new SuperDropJsonException("not a number");
            }
            if (!AtEnd && text[_at] is 'e' or 'E')
            {
                _at++;
                if (!AtEnd && text[_at] is '+' or '-') _at++;
                var digits = _at;
                while (!AtEnd && text[_at] is >= '0' and <= '9') _at++;
                if (_at == digits) throw new SuperDropJsonException("not a number");
            }
            return new SuperDropJsonNumber(text.Substring(start, _at - start));
        }
    }
}

/// <summary>What <see cref="SuperDropJson.Parse"/> refuses with: the bytes are not one good JSON value.</summary>
public sealed class SuperDropJsonException(string message) : Exception(message)
{
    /// <summary>True when the reason is a member name used twice.</summary>
    public bool IsDuplicate => Message == "duplicate member";
}

public abstract class SuperDropJsonNode;

public sealed class SuperDropJsonNull : SuperDropJsonNode
{
    public static readonly SuperDropJsonNull Instance = new();
}

public sealed class SuperDropJsonBool(bool value) : SuperDropJsonNode
{
    public static readonly SuperDropJsonBool True = new(true), False = new(false);
    public bool Value { get; } = value;
}

public sealed class SuperDropJsonString(string value) : SuperDropJsonNode
{
    public string Value { get; } = value;
}

public sealed class SuperDropJsonNumber(string raw) : SuperDropJsonNode
{
    /// <summary>Sizes, offsets and dates never go above 2^53 − 1 (§9.1).</summary>
    public const long MaxInteger = 9_007_199_254_740_991;

    public string Raw { get; } = raw;

    /// <summary>The value when the number is a whole number written as one (no fraction, no exponent, no leading zero) of at most 2^53 − 1 in size.</summary>
    public bool TryGetInteger(out long value)
    {
        value = 0;
        var text = Raw;
        var digits = text.StartsWith('-') ? text.AsSpan(1) : text.AsSpan();
        if (digits.IsEmpty || digits.Length > 16) return false;
        foreach (var c in digits) if (c is < '0' or > '9') return false;
        if (!long.TryParse(text, System.Globalization.NumberStyles.AllowLeadingSign, System.Globalization.CultureInfo.InvariantCulture, out value)) return false;
        return value is >= -MaxInteger and <= MaxInteger;
    }

    public bool TryGetDouble(out double value) =>
        double.TryParse(Raw, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out value) && double.IsFinite(value);
}

public sealed class SuperDropJsonArray : SuperDropJsonNode
{
    public List<SuperDropJsonNode> Items { get; } = [];
}

public sealed class SuperDropJsonObject : SuperDropJsonNode
{
    private readonly Dictionary<string, SuperDropJsonNode> _members = new(StringComparer.Ordinal);
    private readonly List<string> _order = [];

    /// <summary>False when the name was there already.</summary>
    public bool Add(string name, SuperDropJsonNode value)
    {
        if (!_members.TryAdd(name, value)) return false;
        _order.Add(name);
        return true;
    }

    public int Count => _members.Count;
    public bool Has(string name) => _members.ContainsKey(name);
    public SuperDropJsonNode? Get(string name) => _members.GetValueOrDefault(name);
    public IEnumerable<KeyValuePair<string, SuperDropJsonNode>> Members => _order.Select(n => new KeyValuePair<string, SuperDropJsonNode>(n, _members[n]));
}
