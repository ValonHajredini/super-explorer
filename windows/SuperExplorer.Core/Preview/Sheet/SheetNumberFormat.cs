using System.Globalization;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// Excel's number format codes (the ones an .xlsx stores in <c>styles.xml</c>) turned into text: General (ten significant digits),
/// integers and decimals with grouping, percent, scientific, dates and times, durations (<c>[h]:mm</c>), literals, sections
/// (<c>positive;negative;zero;text</c>). The names of months and the separators are the culture's.
/// </summary>
public static class SheetNumberFormat
{
    /// <summary>The built-in formats an .xlsx names only by id.</summary>
    private static readonly Dictionary<int, string> BuiltIn = new()
    {
        [0] = "General", [1] = "0", [2] = "0.00", [3] = "#,##0", [4] = "#,##0.00", [9] = "0%", [10] = "0.00%", [11] = "0.00E+00",
        [14] = "m/d/yyyy", [15] = "d-mmm-yy", [16] = "d-mmm", [17] = "mmm-yy", [18] = "h:mm AM/PM", [19] = "h:mm:ss AM/PM", [20] = "h:mm",
        [21] = "h:mm:ss", [22] = "m/d/yyyy h:mm", [37] = "#,##0;(#,##0)", [38] = "#,##0;(#,##0)", [39] = "#,##0.00;(#,##0.00)",
        [40] = "#,##0.00;(#,##0.00)", [45] = "mm:ss", [46] = "[h]:mm:ss", [47] = "mm:ss.0", [49] = "@",
    };

    public static string? BuiltInCode(int id) => BuiltIn.GetValueOrDefault(id);

    /// <summary>Does the code format dates or times?</summary>
    public static bool IsDate(string code)
    {
        foreach (var section in Sections(code).Take(1))
        {
            var literal = StripLiterals(section);
            foreach (var ch in literal)
                if (ch is 'y' or 'Y' or 'd' or 'D' or 'h' or 'H' or 's' or 'S' or 'm' or 'M') return true;
            if (literal.Contains("AM/PM", StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    /// <summary>Text of a number under a format code. The second result says whether the cell is right-aligned (a number or date).</summary>
    public static (string Text, bool IsNumeric) Format(double value, string code, bool date1904 = false, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        if (double.IsNaN(value) || double.IsInfinity(value)) return (value.ToString(culture), true);
        var sections = Sections(code);
        var first = StripLiterals(sections[0]).Trim();
        if (first.Length == 0 || first == "@" || first.StartsWith("General", StringComparison.OrdinalIgnoreCase))
            return (General(value, culture), true);

        // choose the section: [positive];[negative];[zero]
        var section = sections[0];
        var negative = value < 0;
        if (sections.Count >= 2 && negative) { section = sections[1]; value = -value; }
        else if (sections.Count >= 3 && value == 0) section = sections[2];
        else if (sections.Count == 1 && negative) value = -value;
        var sign = negative && sections.Count < 2 ? "-" : "";

        if (IsDate(section))
        {
            var text = FormatDate(value, section, date1904, culture);
            return text == null ? (General(negative && sections.Count < 2 ? -value : value, culture), true) : (text, true);
        }
        return (sign + FormatNumber(value, section, culture), true);
    }

    public static string General(double value, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        if (value == Math.Floor(value) && Math.Abs(value) < 1e15) return ((long)value).ToString(culture);
        var text = value.ToString("G10", culture);
        // G10 writes E+15 for big numbers; Excel writes 1E+15
        return text;
    }

    private static List<string> Sections(string code)
    {
        var sections = new List<string>();
        var current = new StringBuilder();
        var quoted = false;
        for (var i = 0; i < code.Length; i++)
        {
            var ch = code[i];
            if (ch == '"') { quoted = !quoted; current.Append(ch); }
            else if (ch == '\\' && i + 1 < code.Length) { current.Append(ch).Append(code[++i]); }
            else if (ch == ';' && !quoted) { sections.Add(current.ToString()); current.Clear(); }
            else current.Append(ch);
        }
        sections.Add(current.ToString());
        return sections;
    }

    /// <summary>The code without quoted text, escaped characters, <c>[...]</c> conditions and colours.</summary>
    private static string StripLiterals(string section)
    {
        var sb = new StringBuilder();
        for (var i = 0; i < section.Length; i++)
        {
            var ch = section[i];
            if (ch == '"') { i++; while (i < section.Length && section[i] != '"') i++; }
            else if (ch == '\\') i++;
            else if (ch == '[')
            {
                var close = section.IndexOf(']', i);
                if (close < 0) break;
                var inner = section[(i + 1)..close];
                // [h] [mm] [ss] are elapsed-time marks and count as time letters
                if (inner.Length > 0 && inner.All(c => c is 'h' or 'H' or 'm' or 'M' or 's' or 'S')) sb.Append(inner[0]);
                i = close;
            }
            else if (ch == '_' || ch == '*') i++;
            else sb.Append(ch);
        }
        return sb.ToString();
    }

    // MARK: numbers

    private static string FormatNumber(double value, string section, CultureInfo culture)
    {
        // collect literals and the numeric pattern
        var prefix = new StringBuilder();
        var suffix = new StringBuilder();
        var pattern = new StringBuilder();
        var seenPattern = false;
        var percent = 0;
        for (var i = 0; i < section.Length; i++)
        {
            var ch = section[i];
            StringBuilder? target = null;
            if (ch == '"')
            {
                var end = section.IndexOf('"', i + 1);
                if (end < 0) end = section.Length;
                var lit = section[(i + 1)..end];
                (seenPattern ? suffix : prefix).Append(lit);
                i = end;
                continue;
            }
            if (ch == '\\' && i + 1 < section.Length) { (seenPattern ? suffix : prefix).Append(section[++i]); continue; }
            if (ch == '[') { var close = section.IndexOf(']', i); if (close < 0) break; var inner = section[(i + 1)..close]; if (inner.StartsWith('$')) (seenPattern ? suffix : prefix).Append(inner[1..].Split('-')[0]); i = close; continue; }
            if (ch == '_') { i++; (seenPattern ? suffix : prefix).Append(' '); continue; }
            if (ch == '*') { i++; continue; }
            if (ch == '%') { percent++; (seenPattern ? suffix : prefix).Append('%'); continue; }
            if (ch is '0' or '#' or '?' or '.' or ',' || ((ch is 'E' or 'e') && i + 1 < section.Length && section[i + 1] is '+' or '-'))
            {
                if (suffix.Length > 0 && seenPattern && !(ch is 'E' or 'e')) { suffix.Append(ch); continue; }
                seenPattern = true;
                if (ch is 'E' or 'e') { pattern.Append(char.ToUpperInvariant(ch)).Append(section[++i]); continue; }
                target = pattern;
                target.Append(ch);
                continue;
            }
            (seenPattern ? suffix : prefix).Append(ch);
        }
        if (!seenPattern) return prefix.ToString() + suffix;

        var p = pattern.ToString();
        for (var k = 0; k < percent; k++) value *= 100;
        string body;
        var eAt = p.IndexOf('E');
        if (eAt >= 0)
        {
            var mantissa = p[..eAt];
            var decimals = DecimalsOf(mantissa);
            var exponentDigits = p[(eAt + 2)..].Length;
            var exp = value == 0 ? 0 : (int)Math.Floor(Math.Log10(Math.Abs(value)));
            var m = value / Math.Pow(10, exp);
            var rounded = Math.Round(m, decimals, MidpointRounding.AwayFromZero);
            if (Math.Abs(rounded) >= 10) { rounded /= 10; exp++; }
            body = rounded.ToString("F" + decimals, culture) + "E" + (exp < 0 ? "-" : p[eAt + 1] == '+' ? "+" : "") + Math.Abs(exp).ToString(new string('0', Math.Max(1, exponentDigits)), culture);
        }
        else
        {
            var decimals = DecimalsOf(p);
            var grouping = p.IndexOf(',') is var comma && comma >= 0 && (p.IndexOf('.') < 0 || comma < p.IndexOf('.')) && p[comma..].TrimStart(',').Length > 0 && IsGroupingComma(p);
            // trailing commas before the point scale by 1,000 each
            var scale = 0;
            var intPart = p.Contains('.') ? p[..p.IndexOf('.')] : p;
            for (var q = intPart.Length - 1; q >= 0 && intPart[q] == ','; q--) scale++;
            for (var k = 0; k < scale; k++) value /= 1000;
            var minInt = intPart.Count(c => c == '0');
            var minIntWithSpaces = minInt;
            var rounded = Math.Round(value, decimals, MidpointRounding.AwayFromZero);
            var digits = rounded.ToString("F" + decimals, CultureInfo.InvariantCulture);
            var dot = digits.IndexOf('.');
            var integer = dot < 0 ? digits : digits[..dot];
            var fraction = dot < 0 ? "" : digits[(dot + 1)..];
            if (integer == "0" && minInt == 0) integer = "";
            integer = integer.PadLeft(minIntWithSpaces, '0');
            if (grouping && integer.Length > 3)
            {
                var sb = new StringBuilder();
                for (var k = 0; k < integer.Length; k++)
                {
                    if (k > 0 && (integer.Length - k) % 3 == 0) sb.Append(culture.NumberFormat.NumberGroupSeparator);
                    sb.Append(integer[k]);
                }
                integer = sb.ToString();
            }
            // optional fraction digits (#) drop trailing zeros
            var afterDot = p.Contains('.') ? p[(p.IndexOf('.') + 1)..] : "";
            var keep = fraction.Length;
            for (var k = fraction.Length - 1; k >= 0 && k < afterDot.Length && afterDot[k] == '#' && fraction[k] == '0'; k--) keep = k;
            fraction = fraction[..keep];
            body = fraction.Length > 0 ? integer + culture.NumberFormat.NumberDecimalSeparator + fraction : integer;
        }
        return prefix + body + suffix;
    }

    private static bool IsGroupingComma(string pattern)
    {
        // a comma between digit placeholders groups; a comma after the last one scales
        var comma = pattern.IndexOf(',');
        return comma > 0 && pattern[..comma].Any(c => c is '0' or '#' or '?') && pattern[(comma + 1)..].Any(c => c is '0' or '#' or '?');
    }

    private static int DecimalsOf(string pattern)
    {
        var dot = pattern.IndexOf('.');
        return dot < 0 ? 0 : pattern[(dot + 1)..].Count(c => c is '0' or '#' or '?');
    }

    // MARK: dates

    private static string? FormatDate(double serial, string section, bool date1904, CultureInfo culture)
    {
        var elapsedHours = section.Contains("[h", StringComparison.OrdinalIgnoreCase);
        var elapsedMinutes = section.Contains("[m", StringComparison.OrdinalIgnoreCase);
        var elapsedSeconds = section.Contains("[s", StringComparison.OrdinalIgnoreCase);
        var elapsed = elapsedHours || elapsedMinutes || elapsedSeconds;
        if (serial < 0 || serial > (elapsed ? 1e9 : 2958465.999999)) return null;
        var days = Math.Floor(serial);
        var fractionOfDay = serial - days;
        // round to the millisecond so 0.5 is 12:00:00, not 11:59:59.999
        var milliseconds = (long)Math.Round(fractionOfDay * 86_400_000);
        if (milliseconds >= 86_400_000) { milliseconds -= 86_400_000; days++; }
        DateTime date;
        try
        {
            if (date1904) date = new DateTime(1904, 1, 1).AddDays(days);
            else if (days < 60) date = new DateTime(1899, 12, 31).AddDays(days);
            else if (days == 60) date = new DateTime(1900, 2, 28); // Excel's fictional 29 February 1900
            else date = new DateTime(1899, 12, 30).AddDays(days);
        }
        catch (ArgumentOutOfRangeException) { return null; }
        var time = TimeSpan.FromMilliseconds(milliseconds);
        var totalHours = (long)(days * 24 + time.Hours);
        var hasAmPm = section.Contains("AM/PM", StringComparison.OrdinalIgnoreCase) || section.Contains("A/P", StringComparison.OrdinalIgnoreCase);

        // tokenise
        var tokens = new List<(string Kind, string Text)>();
        for (var i = 0; i < section.Length; i++)
        {
            var ch = section[i];
            if (ch == '"') { var end = section.IndexOf('"', i + 1); if (end < 0) end = section.Length; tokens.Add(("lit", section[(i + 1)..end])); i = end; continue; }
            if (ch == '\\' && i + 1 < section.Length) { tokens.Add(("lit", section[++i].ToString())); continue; }
            if (ch == '[')
            {
                var close = section.IndexOf(']', i);
                if (close < 0) break;
                var inner = section[(i + 1)..close];
                if (inner.Length > 0 && inner.All(c => char.ToLowerInvariant(c) == char.ToLowerInvariant(inner[0])) && inner[0] is 'h' or 'H' or 'm' or 'M' or 's' or 'S')
                    tokens.Add(("elapsed" + char.ToLowerInvariant(inner[0]), inner));
                i = close;
                continue;
            }
            if (ch == '_' || ch == '*') { i++; continue; }
            if (char.ToLowerInvariant(ch) is 'y' or 'm' or 'd' or 'h' or 's')
            {
                var run = 1;
                while (i + run < section.Length && char.ToLowerInvariant(section[i + run]) == char.ToLowerInvariant(ch)) run++;
                tokens.Add((char.ToLowerInvariant(ch).ToString(), new string(char.ToLowerInvariant(ch), run)));
                i += run - 1;
                continue;
            }
            if ((ch is 'A' or 'a') && section.AsSpan(i).StartsWith("AM/PM", StringComparison.OrdinalIgnoreCase)) { tokens.Add(("ampm", "AM/PM")); i += 4; continue; }
            if ((ch is 'A' or 'a') && section.AsSpan(i).StartsWith("A/P", StringComparison.OrdinalIgnoreCase)) { tokens.Add(("ap", "A/P")); i += 2; continue; }
            if (ch == '.' && i + 1 < section.Length && section[i + 1] == '0')
            {
                var run = 1;
                while (i + run < section.Length && section[i + run] == '0') run++;
                tokens.Add(("frac", new string('0', run - 1)));
                i += run - 1;
                continue;
            }
            tokens.Add(("lit", ch.ToString()));
        }

        // "m" is minutes after an hour or before a seconds token
        for (var t = 0; t < tokens.Count; t++)
        {
            if (tokens[t].Kind != "m") continue;
            var prev = tokens.Take(t).LastOrDefault(x => x.Kind != "lit");
            var next = tokens.Skip(t + 1).FirstOrDefault(x => x.Kind != "lit");
            if (prev.Kind is "h" or "elapsedh" || next.Kind is "s" or "elapseds") tokens[t] = ("min", tokens[t].Text);
        }

        var result = new StringBuilder();
        foreach (var (kind, text) in tokens)
        {
            switch (kind)
            {
                case "lit": result.Append(text); break;
                case "y": result.Append(text.Length <= 2 ? (date.Year % 100).ToString("00") : date.Year.ToString("0000")); break;
                case "m":
                    result.Append(text.Length switch
                    {
                        1 => date.Month.ToString(culture),
                        2 => date.Month.ToString("00", culture),
                        3 => culture.DateTimeFormat.GetAbbreviatedMonthName(date.Month),
                        4 => culture.DateTimeFormat.GetMonthName(date.Month),
                        _ => culture.DateTimeFormat.GetMonthName(date.Month)[..1],
                    });
                    break;
                case "d":
                    result.Append(text.Length switch
                    {
                        1 => date.Day.ToString(culture), 2 => date.Day.ToString("00", culture),
                        3 => culture.DateTimeFormat.GetAbbreviatedDayName(date.DayOfWeek), _ => culture.DateTimeFormat.GetDayName(date.DayOfWeek),
                    });
                    break;
                case "h":
                    var hour = time.Hours;
                    if (hasAmPm) { hour %= 12; if (hour == 0) hour = 12; }
                    result.Append(text.Length >= 2 ? hour.ToString("00", culture) : hour.ToString(culture));
                    break;
                case "min": result.Append(text.Length >= 2 ? time.Minutes.ToString("00", culture) : time.Minutes.ToString(culture)); break;
                case "s": result.Append(text.Length >= 2 ? time.Seconds.ToString("00", culture) : time.Seconds.ToString(culture)); break;
                case "elapsedh": result.Append(totalHours.ToString(new string('0', text.Length), culture)); break;
                case "elapsedm": result.Append(((long)(days * 1440 + time.Hours * 60 + time.Minutes)).ToString(new string('0', text.Length), culture)); break;
                case "elapseds": result.Append(((long)(days * 86400 + time.Hours * 3600 + time.Minutes * 60 + time.Seconds)).ToString(new string('0', text.Length), culture)); break;
                case "frac": result.Append(culture.NumberFormat.NumberDecimalSeparator).Append((time.Milliseconds.ToString("000", culture) + "000")[..text.Length]); break;
                case "ampm": result.Append(time.Hours < 12 ? "AM" : "PM"); break;
                case "ap": result.Append(time.Hours < 12 ? "A" : "P"); break;
            }
        }
        return result.ToString();
    }
}
