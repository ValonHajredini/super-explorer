using System.Globalization;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>The kinds of spreadsheet the preview knows by extension (w_35, the Mac's P5).</summary>
public enum SheetFormat { Csv, Tsv, Xlsx, Ods, Xls }

public static class SheetFormats
{
    public static SheetFormat? ForExtension(string extension) => extension.TrimStart('.').ToLowerInvariant() switch
    {
        "csv" => SheetFormat.Csv,
        "tsv" or "tab" => SheetFormat.Tsv,
        "xlsx" or "xlsm" or "xltx" or "xltm" => SheetFormat.Xlsx,
        "ods" or "ots" => SheetFormat.Ods,
        "xls" => SheetFormat.Xls,
        _ => null,
    };

    public static bool IsPlainText(this SheetFormat format) => format is SheetFormat.Csv or SheetFormat.Tsv;
    /// <summary>The old binary format is recognised but not read.</summary>
    public static bool IsReadable(this SheetFormat format) => format != SheetFormat.Xls;
}

/// <summary>What can go wrong reading a spreadsheet. Every kind has plain words (<see cref="SheetText.Message"/>); none is thrown at the user.</summary>
public enum SheetErrorKind { Unreadable, Damaged, PasswordProtected, TooLarge, Unsupported }

public sealed class SheetException(SheetErrorKind kind, string detail = "") : Exception($"{kind}: {detail}")
{
    public SheetErrorKind Kind { get; } = kind;
}

/// <summary>One cell as the grid shows it. A number or date is right-aligned, like Excel.</summary>
public readonly record struct SheetCell(string Text, bool IsNumeric = false)
{
    public static readonly SheetCell Empty = new("");
    public bool IsEmpty => Text.Length == 0;
}

public readonly record struct SheetCellAddress(int Row, int Column);

/// <summary>What a limit cut off.</summary>
[Flags]
public enum SheetTruncation { None = 0, Rows = 1, Columns = 2 }

/// <summary>One sheet: rows of display text and the formulas of the cells that have one. A formula cell's text is its cached value.</summary>
public sealed class SheetTable(string name)
{
    public string Name { get; set; } = name;
    /// <summary>Row-major; a row holds cells up to its last filled one, so it can be shorter than <see cref="ColumnCount"/>.</summary>
    public List<SheetCell[]> Rows { get; } = [];
    public int ColumnCount { get; set; }
    public Dictionary<SheetCellAddress, string> Formulas { get; } = [];
    public SheetTruncation Truncation { get; set; }

    public int RowCount => Rows.Count;
    public bool IsEmpty => Rows.Count == 0;
    public bool HasFormulas => Formulas.Count > 0;

    public SheetCell? Cell(int row, int column) => row >= 0 && row < Rows.Count && column >= 0 && column < Rows[row].Length ? Rows[row][column] : null;

    /// <summary>The text a cell shows: its cached value, or (Formulas mode, for a cell that has one) <c>=formula</c>.</summary>
    public string Text(int row, int column, bool showFormulas) =>
        showFormulas && Formulas.TryGetValue(new SheetCellAddress(row, column), out var formula) ? "=" + formula : Cell(row, column)?.Text ?? "";

    public bool IsNumeric(int row, int column, bool showFormulas) =>
        !(showFormulas && Formulas.ContainsKey(new SheetCellAddress(row, column))) && (Cell(row, column)?.IsNumeric ?? false);

    /// <summary>The first row reads as a header when it has something in it and every filled cell is plain text (no number, no formula).</summary>
    public bool FirstRowLooksLikeHeader
    {
        get
        {
            if (Rows.Count == 0) return false;
            var filled = false;
            for (var c = 0; c < Rows[0].Length; c++)
            {
                if (Rows[0][c].IsEmpty) continue;
                if (Rows[0][c].IsNumeric || Formulas.ContainsKey(new SheetCellAddress(0, c))) return false;
                filled = true;
            }
            return filled;
        }
    }
}

/// <summary>How much of a file the preview reads. A 2 GB spreadsheet is never read whole.</summary>
public sealed record SheetLimits(int MaxCells)
{
    /// <summary>Cells of a whole document read in one pass (an .ods).</summary>
    public int MaxWorkbookCells { get; init; } = 4_000_000;
    public int MaxRows { get; init; } = 1_048_576;
    /// <summary>Columns drawn.</summary>
    public int MaxColumns { get; init; } = 200;
    public int MaxCellCharacters { get; init; } = 1_000;
    /// <summary>Bytes read of a sheet's XML (inflated) or of a CSV file.</summary>
    public long MaxSheetBytes { get; init; } = 50L * 1024 * 1024;
    /// <summary>Bytes of the small parts (workbook, relationships, styles): bigger is refused, not read.</summary>
    public long MaxPartBytes { get; init; } = 8L * 1024 * 1024;
    public long MaxSharedStringsBytes { get; init; } = 50L * 1024 * 1024;

    /// <summary>XLSX / ODS: parsing XML costs, so 200,000 cells.</summary>
    public static SheetLimits Xml => new(200_000);
    /// <summary>CSV / TSV: cheap to read; a 100,000-row export shows all its rows.</summary>
    public static SheetLimits Text => new(1_000_000);

    internal string Clip(string text) => text.Length > MaxCellCharacters ? text[..MaxCellCharacters] + "…" : text;
    internal static string ClipSheetName(string name) => name.Length > 100 ? name[..100] + "…" : name;
}

/// <summary>Spreadsheet column names: 0 is A, 25 Z, 26 AA, 701 ZZ, 702 AAA.</summary>
public static class SheetColumns
{
    public static string Letters(int index)
    {
        var n = Math.Max(0, index) + 1;
        var letters = new StringBuilder();
        while (n > 0)
        {
            letters.Insert(0, (char)('A' + (n - 1) % 26));
            n = (n - 1) / 26;
        }
        return letters.ToString();
    }

    /// <summary><c>B7</c> is (row 6, column 1); <c>AA1</c> is (0, 26). Null when it is not a cell reference.</summary>
    public static SheetCellAddress? Address(string reference)
    {
        long column = 0, row = 0;
        var digits = 0;
        var sawLetter = false;
        foreach (var ch in reference)
        {
            if (ch is >= 'A' and <= 'Z' or >= 'a' and <= 'z')
            {
                if (digits > 0) return null;
                column = column * 26 + (ch & 0xDF) - 64;
                sawLetter = true;
                if (column > 1_000_000) return null;
            }
            else if (ch is >= '0' and <= '9')
            {
                if (!sawLetter) return null;
                row = row * 10 + ch - '0';
                digits++;
                if (row > 100_000_000) return null;
            }
            else if (ch == '$') continue;
            else return null;
        }
        return sawLetter && digits > 0 && row > 0 ? new SheetCellAddress((int)row - 1, (int)column - 1) : null;
    }
}

/// <summary>The words of the spreadsheet preview.</summary>
public static class SheetText
{
    public static string Dimensions(int rows, int columns) =>
        (rows == 1 ? "1 row" : $"{rows:N0} rows") + " × " + (columns == 1 ? "1 column" : $"{columns:N0} columns");

    public static string Truncated(int rows, int columns, SheetTruncation cut) =>
        cut.HasFlag(SheetTruncation.Rows) && cut.HasFlag(SheetTruncation.Columns) ? $"Showing the first {rows:N0} rows and {columns:N0} columns"
        : cut.HasFlag(SheetTruncation.Columns) ? $"Showing the first {columns:N0} columns"
        : $"Showing the first {rows:N0} rows";

    public static string Status(SheetTable table)
    {
        if (table.IsEmpty) return table.Truncation.HasFlag(SheetTruncation.Rows) ? "Too large to preview" : "Empty sheet";
        return table.Truncation != SheetTruncation.None ? Truncated(table.RowCount, table.ColumnCount, table.Truncation) : Dimensions(table.RowCount, table.ColumnCount);
    }

    public static string Message(SheetErrorKind kind) => kind switch
    {
        SheetErrorKind.Unreadable => "This spreadsheet can’t be shown. It may be damaged or unreadable.",
        SheetErrorKind.Damaged => "This spreadsheet can’t be shown. It may be damaged or in an unsupported format.",
        SheetErrorKind.PasswordProtected => "This spreadsheet is protected with a password, so it can’t be shown.",
        SheetErrorKind.TooLarge => "This spreadsheet is too large to preview. Open it to see everything.",
        _ => "Preview not available for this format.",
    };

    /// <summary>A delimiter as the "Delimiter" row says it.</summary>
    public static string DelimiterName(char delimiter) => delimiter switch
    {
        ',' => "Comma", ';' => "Semicolon", '\t' => "Tab", '|' => "Pipe", _ => delimiter.ToString(),
    };
}

/// <summary>How wide the columns are: each fits its widest text among the first rows, within bounds.</summary>
public static class SheetLayout
{
    public const double CharacterWidth = 7, Padding = 16, Minimum = 44, Maximum = 220;
    public const int SampleRows = 200;

    /// <summary>Characters of a text as the grid draws it; a wide (CJK) character counts twice.</summary>
    public static int DisplayLength(string text)
    {
        var length = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            var v = rune.Value;
            if (v is >= 0x1100 and <= 0x115F or >= 0x2E80 and <= 0xA4CF or >= 0xAC00 and <= 0xD7A3 or >= 0xF900 and <= 0xFAFF
                or >= 0xFE30 and <= 0xFE6F or >= 0xFF00 and <= 0xFF60 or >= 0xFFE0 and <= 0xFFE6 or >= 0x1F300 and <= 0x1FAFF or >= 0x20000 and <= 0x3FFFD) length += 2;
            else if (v is 0x200B or 0x200D or 0xFE0F or (>= 0x0300 and <= 0x036F)) { }
            else length++;
        }
        return length;
    }

    /// <summary>A cell's text on one line (a grid row is one line high): its line breaks become spaces.</summary>
    public static string SingleLine(string text) =>
        text.IndexOfAny(['\n', '\r']) < 0 ? text : string.Join(' ', text.Split(['\n', '\r'], StringSplitOptions.RemoveEmptyEntries));

    public static double[] ColumnWidths(SheetTable table, bool showFormulas = false)
    {
        var longest = new int[table.ColumnCount];
        for (var r = 0; r < Math.Min(table.RowCount, SampleRows); r++)
            for (var c = 0; c < Math.Min(table.Rows[r].Length, table.ColumnCount); c++)
                longest[c] = Math.Max(longest[c], DisplayLength(table.Text(r, c, showFormulas)));
        return longest.Select(n => Math.Min(Maximum, Math.Max(Minimum, n * CharacterWidth + Padding))).ToArray();
    }

    public static double GutterWidth(int rowCount) => Math.Max(32, Math.Max(1, rowCount).ToString(CultureInfo.InvariantCulture).Length * CharacterWidth + 16);
}
