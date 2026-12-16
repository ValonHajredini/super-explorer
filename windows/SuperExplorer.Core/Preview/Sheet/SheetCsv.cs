using System.Text;

namespace SuperExplorer.Core;

/// <summary>Which encoding a text spreadsheet was read as.</summary>
public enum SheetTextEncoding { Utf8, Utf16LittleEndian, Utf16BigEndian, Windows1252 }

/// <summary>
/// Reads the bytes of a CSV / TSV as text: UTF-8 with or without a BOM, UTF-16 (a BOM, or a clear zero-byte pattern), and anything
/// else as Windows-1252, which never fails, so a legacy export always opens.
/// </summary>
public static class SheetTextDecoding
{
    public sealed record Decoded(string Text, SheetTextEncoding Encoding, bool HadBom);

    public static string Name(SheetTextEncoding encoding) => encoding switch
    {
        SheetTextEncoding.Utf8 => "UTF-8", SheetTextEncoding.Utf16LittleEndian => "UTF-16 LE", SheetTextEncoding.Utf16BigEndian => "UTF-16 BE", _ => "Windows-1252",
    };

    /// <param name="truncated">The bytes are the first part of a longer file, so they may stop in the middle of a character.</param>
    public static Decoded Decode(ReadOnlySpan<byte> bytes, bool truncated = false)
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
        {
            var rest = bytes[3..];
            return new Decoded(Utf8(rest, truncated) ?? Encoding.UTF8.GetString(rest), SheetTextEncoding.Utf8, true);
        }
        if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) return new Decoded(Encoding.Unicode.GetString(bytes[2..]), SheetTextEncoding.Utf16LittleEndian, true);
        if (bytes.Length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) return new Decoded(Encoding.BigEndianUnicode.GetString(bytes[2..]), SheetTextEncoding.Utf16BigEndian, true);
        if (GuessUtf16(bytes) is { } little)
            return new Decoded((little ? Encoding.Unicode : Encoding.BigEndianUnicode).GetString(bytes), little ? SheetTextEncoding.Utf16LittleEndian : SheetTextEncoding.Utf16BigEndian, false);
        if (Utf8(bytes, truncated) is { } text) return new Decoded(text, SheetTextEncoding.Utf8, false);
        return new Decoded(Encoding.GetEncoding(1252).GetString(bytes), SheetTextEncoding.Windows1252, false);
    }

    private static string? Utf8(ReadOnlySpan<byte> bytes, bool truncated)
    {
        var end = truncated ? CompleteLength(bytes) : bytes.Length;
        try { return new UTF8Encoding(false, true).GetString(bytes[..end]); }
        catch (DecoderFallbackException) { return null; }
    }

    /// <summary>The length without a half-written UTF-8 sequence at the end.</summary>
    internal static int CompleteLength(ReadOnlySpan<byte> bytes)
    {
        var index = bytes.Length;
        for (var back = 1; index > 0 && back <= 4; back++)
        {
            index--;
            var b = bytes[index];
            if ((b & 0xC0) == 0x80) continue;
            var expected = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1;
            return expected > back ? index : bytes.Length;
        }
        return bytes.Length;
    }

    /// <summary>True = little-endian, false = big-endian, null = not UTF-16: a zero in (nearly) every second byte and none in the others.</summary>
    private static bool? GuessUtf16(ReadOnlySpan<byte> bytes)
    {
        var sample = Math.Min(bytes.Length, 4096) & ~1;
        if (sample < 4) return null;
        int zeroEven = 0, zeroOdd = 0;
        for (var i = 0; i < sample; i += 2)
        {
            if (bytes[i] == 0) zeroEven++;
            if (bytes[i + 1] == 0) zeroOdd++;
        }
        var pairs = sample / 2;
        if (zeroOdd * 10 >= pairs * 3 && zeroEven == 0) return true;
        if (zeroEven * 10 >= pairs * 3 && zeroOdd == 0) return false;
        return null;
    }
}

/// <summary>
/// CSV / TSV: RFC 4180 and the habits of the files that exist — quoted fields with delimiters and line breaks, <c>""</c> for a quote,
/// CRLF / LF / lone CR, ragged lines, a trailing newline that is not a record, Excel's <c>sep=;</c> first line, and a delimiter
/// detected from the file's own first records.
/// </summary>
public static class SheetCsv
{
    public sealed record Parsed(SheetTable Table, char Delimiter);

    private static readonly char[] Candidates = [',', ';', '\t', '|'];

    public static Parsed Parse(string text, string name, char? delimiter = null, SheetLimits? limits = null, bool inputTruncated = false, CancellationToken cancel = default)
    {
        limits ??= SheetLimits.Text;
        var start = 0;
        if (SeparatorDirective(text) is { } sep)
        {
            delimiter ??= sep.Delimiter;
            start = sep.Length;
        }
        var chosen = delimiter ?? Detect(text, start);
        var table = new SheetTable(name);
        var rows = new List<SheetCell[]>();
        var cells = 0;
        var widest = 0;
        var i = start;
        var n = text.Length;
        var scratch = new StringBuilder();
        var sinceCheck = 0;
        var row = new List<SheetCell>();

        while (i < n)
        {
            row.Clear();
            while (true)
            {
                string field;
                if (i < n && text[i] == '"')
                {
                    i++;
                    scratch.Clear();
                    while (i < n)
                    {
                        var ch = text[i];
                        if (ch == '"')
                        {
                            if (i + 1 < n && text[i + 1] == '"') { scratch.Append('"'); i += 2; continue; }
                            i++;
                            break;
                        }
                        scratch.Append(ch);
                        i++;
                    }
                    while (i < n && text[i] != chosen && text[i] != '\n' && text[i] != '\r') scratch.Append(text[i++]);
                    field = scratch.ToString();
                }
                else
                {
                    var from = i;
                    while (i < n && text[i] != chosen && text[i] != '\n' && text[i] != '\r') i++;
                    field = text[from..i];
                }
                if (row.Count < limits.MaxColumns)
                {
                    var clipped = limits.Clip(field);
                    row.Add(new SheetCell(clipped, LooksNumeric(clipped)));
                }
                else table.Truncation |= SheetTruncation.Columns;
                if (i < n && text[i] == chosen) { i++; continue; }
                break;
            }
            if (i < n)
            {
                if (text[i] == '\r' && i + 1 < n && text[i + 1] == '\n') i += 2; else i++;
            }
            else if (inputTruncated)
            {
                // the data stopped inside this record: not a whole record
                table.Truncation |= SheetTruncation.Rows;
                break;
            }
            while (row.Count > 0 && row[^1].IsEmpty) row.RemoveAt(row.Count - 1);
            rows.Add([.. row]);
            widest = Math.Max(widest, row.Count);
            cells += row.Count;
            if (rows.Count >= limits.MaxRows || cells >= limits.MaxCells)
            {
                if (i < n) table.Truncation |= SheetTruncation.Rows;
                break;
            }
            if (++sinceCheck >= 4096) { sinceCheck = 0; cancel.ThrowIfCancellationRequested(); }
        }
        if (inputTruncated) table.Truncation |= SheetTruncation.Rows;
        while (rows.Count > 0 && rows[^1].Length == 0) rows.RemoveAt(rows.Count - 1);
        table.Rows.AddRange(rows);
        table.ColumnCount = widest;
        return new Parsed(table, chosen);
    }

    /// <summary><c>sep=;</c> (any single character) alone on the first line.</summary>
    internal static (char Delimiter, int Length)? SeparatorDirective(string text)
    {
        if (text.Length < 5 || !text.StartsWith("sep=", StringComparison.Ordinal)) return null;
        var d = text[4];
        if (d is '\n' or '\r' or '"') return null;
        var i = 5;
        if (i < text.Length && text[i] == '\r') i++;
        if (i != text.Length && text[i] != '\n') return null;
        if (i < text.Length) i++;
        return (d, i);
    }

    /// <summary>
    /// The candidate that splits the first records into the same number of fields most often (quoted delimiters do not count); a
    /// comma when none does. A <c>;</c> wins over a <c>,</c> for a European export, because the comma's counts differ line to line.
    /// </summary>
    internal static char Detect(string text, int from = 0)
    {
        var end = Math.Min(text.Length, from + 64 * 1024);
        var counts = Candidates.Select(_ => new List<int>()).ToArray();
        var current = new int[Candidates.Length];
        var inQuotes = false;
        var atFieldStart = true;
        var records = 0;
        for (var i = from; i < end && records < 40; i++)
        {
            var ch = text[i];
            if (inQuotes)
            {
                if (ch == '"') { if (i + 1 < end && text[i + 1] == '"') i++; else inQuotes = false; }
            }
            else if (ch == '"' && atFieldStart) { inQuotes = true; atFieldStart = false; }
            else if (ch is '\n' or '\r')
            {
                if (ch == '\r' && i + 1 < end && text[i + 1] == '\n') i++;
                for (var c = 0; c < Candidates.Length; c++) { counts[c].Add(current[c]); current[c] = 0; }
                records++;
                atFieldStart = true;
            }
            else if (Array.IndexOf(Candidates, ch) is var index and >= 0) { current[index]++; atFieldStart = true; }
            else atFieldStart = false;
        }
        if (records == 0) for (var c = 0; c < Candidates.Length; c++) counts[c].Add(current[c]);

        var best = Candidates[0];
        var bestFrequency = 0;
        var bestCount = 0;
        for (var c = 0; c < Candidates.Length; c++)
        {
            var histogram = new Dictionary<int, int>();
            foreach (var count in counts[c].Where(x => x > 0)) histogram[count] = histogram.GetValueOrDefault(count) + 1;
            if (histogram.Count == 0) continue;
            var top = histogram.OrderByDescending(p => p.Value).ThenByDescending(p => p.Key).First();
            if (top.Value > bestFrequency || (top.Value == bestFrequency && top.Key > bestCount))
            {
                best = Candidates[c];
                bestFrequency = top.Value;
                bestCount = top.Key;
            }
        }
        return best;
    }

    /// <summary>Does this field read as a number (a sign, digits with a decimal point or comma and grouping, an exponent, a percent sign)? Such cells are right-aligned.</summary>
    internal static bool LooksNumeric(string text)
    {
        int digits = 0;
        bool exponent = false, percent = false, previousExponent = false, previousSeparator = false;
        for (var i = 0; i < text.Length; i++)
        {
            var ch = text[i];
            var isSeparator = ch is '.' or ',';
            if (isSeparator && previousSeparator) return false;
            previousSeparator = isSeparator;
            switch (ch)
            {
                case >= '0' and <= '9':
                    if (percent) return false;
                    digits++;
                    previousExponent = false;
                    break;
                case '+' or '-':
                    if (!(i == 0 || previousExponent)) return false;
                    break;
                case '.' or ',':
                    if (exponent || percent) return false;
                    previousExponent = false;
                    break;
                case 'e' or 'E':
                    if (exponent || digits == 0 || percent) return false;
                    exponent = true;
                    previousExponent = true;
                    break;
                case '%':
                    if (percent || digits == 0) return false;
                    percent = true;
                    break;
                default: return false;
            }
        }
        return digits > 0 && !previousExponent && !previousSeparator;
    }
}
