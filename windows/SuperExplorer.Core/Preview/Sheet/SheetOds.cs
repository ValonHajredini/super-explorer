using System.Globalization;
using System.Text;
using System.Xml;

namespace SuperExplorer.Core;

/// <summary>
/// OpenDocument spreadsheet: one pass over <c>content.xml</c>. A cell shows its stored display text (<c>text:p</c>); <c>table:formula</c>
/// feeds the Formulas view. Repeat counts are clamped (a file may write 2^63 there), empty rows and cells at the end are never stored.
/// </summary>
internal static class SheetOds
{
    public static List<SheetTable> Read(SheetZip zip, SheetLimits limits, CancellationToken cancel)
    {
        if (zip.ReadSmall("META-INF/manifest.xml", limits.MaxPartBytes) is { } manifest)
        {
            var encrypted = false;
            SheetXml.Run(() =>
            {
                using var reader = SheetXml.Reader(manifest);
                while (reader.Read())
                    if (reader.NodeType == XmlNodeType.Element && reader.LocalName == "encryption-data") { encrypted = true; break; }
            });
            if (encrypted) throw new SheetException(SheetErrorKind.PasswordProtected);
        }
        using var part = zip.OpenPart("content.xml", limits.MaxSheetBytes, out var cut) ?? throw new SheetException(SheetErrorKind.Damaged, "no content");
        var tables = new List<SheetTable>();
        var workbookCells = 0;
        SheetXml.Run(() =>
        {
            using var reader = SheetXml.Reader(part);
            var nesting = 0; // tables inside tables (an embedded chart's data) are not sheets
            while (reader.Read())
            {
                if (reader.NodeType != XmlNodeType.Element || reader.LocalName != "table" || SheetXml.Attr(reader, "name") is not { } name) continue;
                if (nesting > 0) { reader.Skip(); continue; }
                using var sub = reader.ReadSubtree();
                tables.Add(ReadTable(sub, SheetLimits.ClipSheetName(name), limits, ref workbookCells, cancel));
            }
        }, cut);
        if (cut()) foreach (var t in tables.TakeLast(1)) t.Truncation |= SheetTruncation.Rows;
        if (tables.Count == 0) throw new SheetException(SheetErrorKind.Damaged, "no tables");
        return tables;
    }

    private static SheetTable ReadTable(XmlReader reader, string name, SheetLimits limits, ref int workbookCells, CancellationToken cancel)
    {
        var table = new SheetTable(name);
        var rows = new List<SheetCell[]>();
        var pendingEmptyRows = 0;
        var cells = 0;
        var widest = 0;
        var done = false;
        reader.Read(); // table:table
        var sinceCheck = 0;
        while (!done && reader.Read())
        {
            if (reader.NodeType != XmlNodeType.Element || reader.LocalName != "table-row") continue;
            var repeat = Repeat(SheetXml.Attr(reader, "number-rows-repeated"));
            var row = new List<SheetCell>();
            var pendingEmptyCells = 0;
            using (var rowReader = reader.ReadSubtree())
            {
                rowReader.Read();
                while (rowReader.Read())
                {
                    if (rowReader.NodeType != XmlNodeType.Element || rowReader.LocalName is not ("table-cell" or "covered-table-cell")) continue;
                    var covered = rowReader.LocalName == "covered-table-cell";
                    var cellRepeat = Repeat(SheetXml.Attr(rowReader, "number-columns-repeated"));
                    var cell = covered ? SheetCell.Empty : ReadCell(rowReader, table, rows.Count + pendingEmptyRows, row.Count + pendingEmptyCells, limits);
                    if (cell.IsEmpty && !covered && table.Formulas.ContainsKey(new SheetCellAddress(rows.Count + pendingEmptyRows, row.Count + pendingEmptyCells)) == false) { pendingEmptyCells += (int)Math.Min(cellRepeat, limits.MaxColumns); continue; }
                    if (cell.IsEmpty && covered) { pendingEmptyCells += (int)Math.Min(cellRepeat, limits.MaxColumns); continue; }
                    for (var k = 0; k < Math.Min(cellRepeat, 50 /* a repeated filled cell is a rare fill-down */); k++)
                    {
                        while (pendingEmptyCells > 0) { row.Add(SheetCell.Empty); pendingEmptyCells--; }
                        if (row.Count >= limits.MaxColumns) { table.Truncation |= SheetTruncation.Columns; break; }
                        row.Add(cell);
                    }
                }
            }
            while (row.Count > 0 && row[^1].IsEmpty) row.RemoveAt(row.Count - 1);
            var rowRepeat = row.Count == 0 ? repeat : Math.Min(repeat, 50);
            if (row.Count == 0) { pendingEmptyRows += (int)Math.Min(rowRepeat, limits.MaxRows); continue; }
            for (var k = 0; k < rowRepeat; k++)
            {
                while (pendingEmptyRows > 0 && rows.Count < limits.MaxRows) { rows.Add([]); pendingEmptyRows--; }
                pendingEmptyRows = 0;
                if (rows.Count >= limits.MaxRows) { table.Truncation |= SheetTruncation.Rows; done = true; break; }
                rows.Add([.. row]);
                widest = Math.Max(widest, row.Count);
                cells += row.Count;
                workbookCells += row.Count;
                if (cells >= limits.MaxCells || workbookCells >= limits.MaxWorkbookCells) { table.Truncation |= SheetTruncation.Rows; done = true; break; }
            }
            if (++sinceCheck >= 2000) { sinceCheck = 0; cancel.ThrowIfCancellationRequested(); }
        }
        // a sheet after the document's cell limit shows nothing and says so
        if (workbookCells >= limits.MaxWorkbookCells) table.Truncation |= SheetTruncation.Rows;
        table.Rows.AddRange(rows);
        table.ColumnCount = widest;
        return table;
    }

    private static long Repeat(string? text) => long.TryParse(text, out var n) && n >= 1 ? Math.Min(n, 10_000_000) : 1;

    private static SheetCell ReadCell(XmlReader reader, SheetTable table, int row, int column, SheetLimits limits)
    {
        var type = SheetXml.Attr(reader, "value-type");
        var formula = SheetXml.Attr(reader, "formula");
        var value = SheetXml.Attr(reader, "value") ?? SheetXml.Attr(reader, "date-value") ?? SheetXml.Attr(reader, "time-value")
            ?? SheetXml.Attr(reader, "boolean-value") ?? SheetXml.Attr(reader, "string-value");
        var text = new StringBuilder();
        if (!reader.IsEmptyElement)
        {
            using var cell = reader.ReadSubtree();
            cell.Read();
            var paragraphs = 0;
            while (cell.Read())
            {
                if (cell.NodeType == XmlNodeType.Element && cell.LocalName == "p")
                {
                    if (paragraphs++ > 0) text.Append('\n');
                    using var p = cell.ReadSubtree();
                    p.Read();
                    while (p.Read())
                    {
                        if (p.NodeType == XmlNodeType.Text || p.NodeType == XmlNodeType.SignificantWhitespace) { if (text.Length <= limits.MaxCellCharacters) text.Append(p.Value); }
                        else if (p.NodeType == XmlNodeType.Element && p.LocalName == "s") text.Append(' ', (int)Math.Min(Repeat(SheetXml.Attr(p, "c")), 100));
                        else if (p.NodeType == XmlNodeType.Element && p.LocalName == "tab") text.Append('\t');
                        else if (p.NodeType == XmlNodeType.Element && p.LocalName == "line-break") text.Append('\n');
                    }
                }
            }
        }
        var display = text.ToString();
        if (display.Length == 0 && value != null) display = value;
        var numeric = type is "float" or "percentage" or "currency" or "date" or "time";
        if (formula != null)
        {
            var f = formula.StartsWith("of:=", StringComparison.Ordinal) ? formula[4..] : formula.StartsWith("of:", StringComparison.Ordinal) ? formula[3..] : formula;
            f = f.TrimStart('=');
            if (f.Length > 0) table.Formulas[new SheetCellAddress(row, column)] = f.Length > limits.MaxCellCharacters ? f[..limits.MaxCellCharacters] : f;
        }
        return new SheetCell(limits.Clip(display), numeric && display.Length > 0);
    }
}
