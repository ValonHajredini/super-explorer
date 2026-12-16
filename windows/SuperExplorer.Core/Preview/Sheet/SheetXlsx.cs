using System.Globalization;
using System.Text;
using System.Xml;

namespace SuperExplorer.Core;

/// <summary>
/// Office Open XML: <c>workbook.xml</c> and its relationships (sheet names, hidden state, the 1900 / 1904 date system),
/// <c>sharedStrings.xml</c>, <c>styles.xml</c> (number formats → <see cref="SheetNumberFormat"/>), then one sheet's rows when its tab is
/// asked for. A formula cell shows the value the file cached; nothing is ever calculated.
/// </summary>
internal sealed class SheetXlsx
{
    private readonly SheetZip zip;
    private readonly SheetLimits limits;
    private readonly CultureInfo culture;
    private readonly List<(string Name, string Part)> sheets = [];
    private bool date1904;
    private string? sharedStringsPart, stylesPart;
    private List<string>? shared;
    private List<(string Code, bool IsDate)>? styles;
    private readonly Dictionary<string, SheetTable> parsed = [];

    public IReadOnlyList<string> SheetNames => sheets.Select(s => s.Name).ToList();

    public SheetXlsx(SheetZip zip, SheetLimits limits, CultureInfo culture)
    {
        this.zip = zip;
        this.limits = limits;
        this.culture = culture;
        ReadWorkbook();
    }

    private static string Resolve(string baseFolder, string target)
    {
        if (target.StartsWith('/')) return target.TrimStart('/');
        var parts = new List<string>(baseFolder.Split('/', StringSplitOptions.RemoveEmptyEntries));
        foreach (var piece in target.Split('/'))
        {
            if (piece == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); }
            else if (piece != "." && piece.Length > 0) parts.Add(piece);
        }
        return string.Join('/', parts);
    }

    private void ReadWorkbook()
    {
        var workbookPart = "xl/workbook.xml";
        if (zip.ReadSmall("_rels/.rels", limits.MaxPartBytes) is { } rootRels)
            SheetXml.Run(() =>
            {
                using var reader = SheetXml.Reader(rootRels);
                while (reader.Read())
                    if (reader.NodeType == XmlNodeType.Element && reader.LocalName == "Relationship"
                        && (SheetXml.Attr(reader, "Type") ?? "").EndsWith("/officeDocument", StringComparison.Ordinal) && SheetXml.Attr(reader, "Target") is { } target)
                        workbookPart = Resolve("", target);
            });
        var workbook = zip.ReadSmall(workbookPart, limits.MaxPartBytes) ?? throw new SheetException(SheetErrorKind.Damaged, "no workbook");
        var folder = workbookPart.Contains('/') ? workbookPart[..workbookPart.LastIndexOf('/')] : "";
        var fileName = workbookPart[(workbookPart.LastIndexOf('/') + 1)..];

        var relationships = new Dictionary<string, (string Type, string Target)>();
        if (zip.ReadSmall((folder.Length > 0 ? folder + "/" : "") + "_rels/" + fileName + ".rels", limits.MaxPartBytes) is { } rels)
            SheetXml.Run(() =>
            {
                using var reader = SheetXml.Reader(rels);
                while (reader.Read())
                    if (reader.NodeType == XmlNodeType.Element && reader.LocalName == "Relationship" && SheetXml.Attr(reader, "Id") is { } id && SheetXml.Attr(reader, "Target") is { } target
                        && !string.Equals(SheetXml.Attr(reader, "TargetMode"), "External", StringComparison.OrdinalIgnoreCase)) // an external target is never followed
                        relationships[id] = (SheetXml.Attr(reader, "Type") ?? "", Resolve(folder, target));
            });

        SheetXml.Run(() =>
        {
            using var reader = SheetXml.Reader(workbook);
            while (reader.Read())
            {
                if (reader.NodeType != XmlNodeType.Element) continue;
                if (reader.LocalName == "workbookPr") date1904 = SheetXml.Attr(reader, "date1904") is "1" or "true";
                else if (reader.LocalName == "sheet")
                {
                    var state = SheetXml.Attr(reader, "state");
                    if (state is "hidden" or "veryHidden") continue;
                    var name = SheetXml.Attr(reader, "name") ?? "Sheet" + (sheets.Count + 1);
                    if (SheetXml.Attr(reader, "id", "r") is { } rid && relationships.TryGetValue(rid, out var rel)) sheets.Add((SheetLimits.ClipSheetName(name), rel.Target));
                }
            }
        });
        foreach (var rel in relationships.Values)
        {
            if (rel.Type.EndsWith("/sharedStrings", StringComparison.Ordinal)) sharedStringsPart = rel.Target;
            else if (rel.Type.EndsWith("/styles", StringComparison.Ordinal)) stylesPart = rel.Target;
        }
        if (sheets.Count == 0) throw new SheetException(SheetErrorKind.Damaged, "no sheets");
    }

    private List<(string Code, bool IsDate)> Styles()
    {
        if (styles != null) return styles;
        var result = new List<(string, bool)>();
        var custom = new Dictionary<int, string>();
        var ids = new List<int>();
        if (stylesPart != null && zip.ReadSmall(stylesPart, limits.MaxPartBytes) is { } bytes)
            SheetXml.Run(() =>
            {
                using var reader = SheetXml.Reader(bytes);
                var inCellXfs = false;
                while (reader.Read())
                {
                    if (reader.NodeType == XmlNodeType.Element)
                    {
                        if (reader.LocalName == "numFmt" && int.TryParse(SheetXml.Attr(reader, "numFmtId"), out var id) && SheetXml.Attr(reader, "formatCode") is { } code && custom.Count < 1000)
                            custom[id] = code.Length > 1024 ? code[..1024] : code;
                        else if (reader.LocalName == "cellXfs") inCellXfs = true;
                        else if (inCellXfs && reader.LocalName == "xf") ids.Add(int.TryParse(SheetXml.Attr(reader, "numFmtId"), out var n) ? n : 0);
                    }
                    else if (reader.NodeType == XmlNodeType.EndElement && reader.LocalName == "cellXfs") inCellXfs = false;
                }
            });
        foreach (var id in ids)
        {
            var code = custom.TryGetValue(id, out var c) ? c : SheetNumberFormat.BuiltInCode(id) ?? "General";
            result.Add((code, SheetNumberFormat.IsDate(code)));
        }
        return styles = result;
    }

    private List<string> SharedStrings()
    {
        if (shared != null) return shared;
        var list = new List<string>();
        if (sharedStringsPart != null && zip.Has(sharedStringsPart))
        {
            using var part = zip.OpenPart(sharedStringsPart, limits.MaxSharedStringsBytes, out var cut)!;
            SheetXml.Run(() =>
            {
                using var reader = SheetXml.Reader(part);
                var text = new StringBuilder();
                var depthInSi = false;
                var inT = false;
                var inPhonetic = 0;
                while (reader.Read())
                {
                    if (reader.NodeType == XmlNodeType.Element)
                    {
                        switch (reader.LocalName)
                        {
                            case "si": depthInSi = true; text.Clear(); break;
                            case "rPh": inPhonetic++; break;
                            case "t": inT = depthInSi && inPhonetic == 0; if (reader.IsEmptyElement) inT = false; break;
                        }
                    }
                    else if ((reader.NodeType is XmlNodeType.Text or XmlNodeType.SignificantWhitespace or XmlNodeType.Whitespace) && inT)
                    {
                        if (text.Length <= limits.MaxCellCharacters) text.Append(reader.Value);
                    }
                    else if (reader.NodeType == XmlNodeType.EndElement)
                    {
                        switch (reader.LocalName)
                        {
                            case "t": inT = false; break;
                            case "rPh": inPhonetic--; break;
                            case "si": list.Add(limits.Clip(text.ToString())); depthInSi = false; break;
                        }
                    }
                }
            }, cut);
        }
        return shared = list;
    }

    public SheetTable Table(int index, CancellationToken cancel)
    {
        var (name, part) = sheets[index];
        if (parsed.TryGetValue(part, out var cached)) return cached;
        var strings = SharedStrings();
        var styleTable = Styles();
        var table = new SheetTable(name);
        using var stream = zip.OpenPart(part, limits.MaxSheetBytes, out var cut) ?? throw new SheetException(SheetErrorKind.Damaged, "missing sheet");
        var rows = new List<SheetCell[]>();
        var cells = 0;
        var widest = 0;
        var shareds = new Dictionary<string, (string Formula, SheetCellAddress At)>();
        var nextRow = 0;
        var stop = false;

        SheetXml.Run(() =>
        {
            using var reader = SheetXml.Reader(stream);
            var sinceCheck = 0;
            while (!stop && reader.Read())
            {
                if (reader.NodeType != XmlNodeType.Element || reader.LocalName != "row") continue;
                var rowIndex = int.TryParse(SheetXml.Attr(reader, "r"), out var r) && r >= 1 ? r - 1 : nextRow;
                nextRow = rowIndex + 1;
                if (rowIndex >= limits.MaxRows) { table.Truncation |= SheetTruncation.Rows; break; }
                var cellsOfRow = new List<SheetCell>();
                using (var rowReader = reader.ReadSubtree())
                {
                    var nextColumn = 0;
                    rowReader.Read(); // the row element itself
                    while (rowReader.Read())
                    {
                        if (rowReader.NodeType != XmlNodeType.Element || rowReader.LocalName != "c") continue;
                        using var cellReader = rowReader.ReadSubtree();
                        ReadCell(cellReader, rowIndex, ref nextColumn, cellsOfRow, table, strings, styleTable, shareds);
                    }
                }
                while (rows.Count < rowIndex) rows.Add([]);
                while (cellsOfRow.Count > 0 && cellsOfRow[^1].IsEmpty) cellsOfRow.RemoveAt(cellsOfRow.Count - 1);
                if (rows.Count == rowIndex) rows.Add([.. cellsOfRow]); else rows[rowIndex] = [.. cellsOfRow];
                widest = Math.Max(widest, cellsOfRow.Count);
                cells += cellsOfRow.Count;
                // every cell a row stores up to its last filled one counts, and so does every formula: that is what the table keeps in memory
                if (cells >= limits.MaxCells || table.Formulas.Count >= limits.MaxCells) { table.Truncation |= SheetTruncation.Rows; stop = true; }
                if (++sinceCheck >= 2000) { sinceCheck = 0; cancel.ThrowIfCancellationRequested(); }
            }
        }, cut);
        if (cut()) table.Truncation |= SheetTruncation.Rows;
        while (rows.Count > 0 && rows[^1].Length == 0) rows.RemoveAt(rows.Count - 1);
        table.Rows.AddRange(rows);
        table.ColumnCount = widest;
        if (parsed.Count >= 3) parsed.Remove(parsed.Keys.First());
        parsed[part] = table;
        return table;
    }

    private void ReadCell(XmlReader reader, int rowIndex, ref int nextColumn, List<SheetCell> row, SheetTable table, List<string> strings,
        List<(string Code, bool IsDate)> styleTable, Dictionary<string, (string Formula, SheetCellAddress At)> shareds)
    {
        reader.Read(); // onto the c element, whose attributes are read first
        var address = SheetXml.Attr(reader, "r") is { } reference && SheetColumns.Address(reference) is { } a ? a : new SheetCellAddress(rowIndex, nextColumn);
        var column = address.Column;
        nextColumn = column + 1;
        var type = SheetXml.Attr(reader, "t");
        var style = int.TryParse(SheetXml.Attr(reader, "s"), out var s) ? s : 0;
        string? value = null, formula = null, formulaType = null, sharedId = null, inline = null;
        while (!reader.EOF && reader.NodeType != XmlNodeType.None)
        {
            if (reader.NodeType == XmlNodeType.Element)
            {
                switch (reader.LocalName)
                {
                    case "v": if (reader.IsEmptyElement) { value = ""; reader.Read(); } else value = reader.ReadElementContentAsString(); continue;
                    case "f":
                        formulaType = SheetXml.Attr(reader, "t");
                        sharedId = SheetXml.Attr(reader, "si");
                        if (reader.IsEmptyElement) { formula = ""; reader.Read(); } else formula = reader.ReadElementContentAsString();
                        continue;
                    case "is":
                        var sb = new StringBuilder();
                        using (var isReader = reader.ReadSubtree())
                            while (isReader.Read())
                                if (isReader.NodeType == XmlNodeType.Element && isReader.LocalName == "t" && !isReader.IsEmptyElement && sb.Length <= limits.MaxCellCharacters)
                                    sb.Append(isReader.ReadElementContentAsString());
                        inline = sb.ToString();
                        break;
                }
            }
            if (!reader.Read()) break;
        }
        if (column >= limits.MaxColumns) { table.Truncation |= SheetTruncation.Columns; return; }

        SheetCell cell;
        switch (type)
        {
            case "s":
                cell = new SheetCell(int.TryParse(value, out var si) && si >= 0 && si < strings.Count ? strings[si] : "");
                break;
            case "str": cell = new SheetCell(limits.Clip(value ?? "")); break;
            case "inlineStr": cell = new SheetCell(limits.Clip(inline ?? value ?? "")); break;
            case "b": cell = new SheetCell(value == "1" ? "TRUE" : value == null ? "" : "FALSE"); break;
            case "e": cell = new SheetCell(limits.Clip(value ?? "")); break;
            case "d": cell = new SheetCell(limits.Clip(value ?? "")); break;
            default:
                if (value == null || value.Length == 0) { cell = SheetCell.Empty; break; }
                if (double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out var number))
                {
                    var code = style >= 0 && style < styleTable.Count ? styleTable[style].Code : "General";
                    var (text, numeric) = SheetNumberFormat.Format(number, code, date1904, culture);
                    cell = new SheetCell(limits.Clip(text), numeric);
                }
                else cell = new SheetCell(limits.Clip(value));
                break;
        }
        while (row.Count < column) row.Add(SheetCell.Empty);
        if (row.Count == column) row.Add(cell); else row[column] = cell;

        // formulas: a shared one is written once, on its first cell
        if (formula != null)
        {
            string? text = null;
            if (formulaType == "shared" && sharedId != null)
            {
                if (formula.Length > 0) { shareds[sharedId] = (formula, address); text = formula; }
                else if (shareds.TryGetValue(sharedId, out var master)) text = SheetFormulaShift.Shift(master.Formula, address.Row - master.At.Row, address.Column - master.At.Column);
            }
            else if (formula.Length > 0) text = formula;
            if (!string.IsNullOrEmpty(text)) table.Formulas[address] = text.Length > limits.MaxCellCharacters ? text[..limits.MaxCellCharacters] : text;
        }
    }
}
