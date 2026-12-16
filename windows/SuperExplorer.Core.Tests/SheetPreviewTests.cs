using System.Globalization;
using System.Text;

namespace SuperExplorer.Core.Tests;

/// <summary>Builds the small workbooks the tests read, as XML strings in a ZIP (no Office needed).</summary>
internal static class SheetFixtures
{
    public const string Ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
    public const string RNs = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";

    public static ZipFixture Xlsx(string[] sheets, string[]? sheetXml = null, string? shared = null, string? styles = null, string? workbookExtra = "")
    {
        var zip = new ZipFixture();
        var entries = string.Concat(sheets.Select((n, i) => $"<sheet name=\"{n}\" sheetId=\"{i + 1}\" r:id=\"rId{i + 1}\"/>"));
        zip.File("xl/workbook.xml", $"<?xml version=\"1.0\" encoding=\"UTF-8\"?><workbook xmlns=\"{Ns}\" xmlns:r=\"{RNs}\">{workbookExtra}<sheets>{entries}</sheets></workbook>");
        var rels = string.Concat(sheets.Select((_, i) => $"<Relationship Id=\"rId{i + 1}\" Type=\"{RNs}/worksheet\" Target=\"worksheets/sheet{i + 1}.xml\"/>"));
        if (shared != null) rels += $"<Relationship Id=\"rIdS\" Type=\"{RNs}/sharedStrings\" Target=\"sharedStrings.xml\"/>";
        if (styles != null) rels += $"<Relationship Id=\"rIdT\" Type=\"{RNs}/styles\" Target=\"styles.xml\"/>";
        zip.File("xl/_rels/workbook.xml.rels", $"<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">{rels}</Relationships>");
        for (var i = 0; i < sheets.Length; i++)
            zip.File($"xl/worksheets/sheet{i + 1}.xml", $"<?xml version=\"1.0\"?><worksheet xmlns=\"{Ns}\"><sheetData>{(sheetXml != null && i < sheetXml.Length ? sheetXml[i] : "")}</sheetData></worksheet>", deflate: true);
        if (shared != null) zip.File("xl/sharedStrings.xml", $"<?xml version=\"1.0\"?><sst xmlns=\"{Ns}\">{shared}</sst>");
        if (styles != null) zip.File("xl/styles.xml", $"<?xml version=\"1.0\"?><styleSheet xmlns=\"{Ns}\">{styles}</styleSheet>");
        return zip;
    }

    public static string Save(Scratch scratch, string name, ZipFixture zip) => zip.Save(scratch.At(name));
    public static SheetWorkbook Open(string path, SheetFormat format, SheetLimits? limits = null) => SheetWorkbook.Open(path, format, CultureInfo.InvariantCulture, default, limits);

    public static ZipFixture Ods(string tables, string? manifest = null)
    {
        var zip = new ZipFixture();
        zip.File("content.xml", "<?xml version=\"1.0\"?><office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:table=\"urn:oasis:names:tc:opendocument:xmlns:table:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\">" +
            $"<office:body><office:spreadsheet>{tables}</office:spreadsheet></office:body></office:document-content>");
        if (manifest != null) zip.File("META-INF/manifest.xml", manifest);
        return zip;
    }
}

public class SheetCsvTests
{
    private static SheetCsv.Parsed Parse(string text, char? delimiter = null, SheetLimits? limits = null, bool truncated = false) =>
        SheetCsv.Parse(text, "t", delimiter, limits, truncated);

    [Fact]
    public void QuotedFieldsHoldDelimitersQuotesAndLineBreaks()
    {
        var table = Parse("a,b,c\r\n\"x,1\",\"say \"\"hi\"\"\",\"two\nlines\"\r\n").Table;
        Assert.Equal(2, table.RowCount);
        Assert.Equal("x,1", table.Rows[1][0].Text);
        Assert.Equal("say \"hi\"", table.Rows[1][1].Text);
        Assert.Equal("two\nlines", table.Rows[1][2].Text);
    }

    [Theory]
    [InlineData("a;b;c\n1,5;2,5;3\n4;5;6\n", ';')]
    [InlineData("a\tb\tc\n1\t2\t3\n", '\t')]
    [InlineData("a|b|c\n1|2|3\n", '|')]
    [InlineData("a,b,c\n1,2,3\n", ',')]
    [InlineData("just words\n", ',')]
    public void TheDelimiterIsDetected(string text, char expected) => Assert.Equal(expected, Parse(text).Delimiter);

    [Fact]
    public void ADelimiterInsideQuotesDoesNotVote() => Assert.Equal(';', Parse("\"a,b,c,d\";x;y\n\"e,f,g\";x;y\n").Delimiter);

    [Fact]
    public void ExcelsSepLineNamesTheDelimiterAndIsNotData()
    {
        var parsed = Parse("sep=;\na;b\n1;2\n");
        Assert.Equal(';', parsed.Delimiter);
        Assert.Equal(2, parsed.Table.RowCount);
        Assert.Equal("a", parsed.Table.Rows[0][0].Text);
    }

    [Fact]
    public void RaggedLinesLoneCarriageReturnsAndATrailingNewline()
    {
        var table = Parse("a,b,c\r1\rx,y,z,w\n").Table;
        Assert.Equal(3, table.RowCount);
        Assert.Equal(4, table.ColumnCount);
        Assert.Single(table.Rows[1]);
    }

    [Fact]
    public void NumbersAreRightAlignedTextIsNot()
    {
        var table = Parse("name,qty,rate,note\nbolt,12,3.5%,1e3x\nnut,-4,\"1,5\",12 ").Table;
        Assert.False(table.Rows[1][0].IsNumeric);
        Assert.True(table.Rows[1][1].IsNumeric);
        Assert.True(table.Rows[1][2].IsNumeric);
        Assert.False(table.Rows[1][3].IsNumeric);
        Assert.True(table.Rows[2][1].IsNumeric);
        Assert.False(table.Rows[2][3].IsNumeric);
    }

    [Fact]
    public void AHeaderRowIsRecognisedOnlyWhenItIsAllText()
    {
        Assert.True(Parse("name,qty\nbolt,12\n").Table.FirstRowLooksLikeHeader);
        Assert.False(Parse("1,2\n3,4\n").Table.FirstRowLooksLikeHeader);
    }

    [Fact]
    public void TheCellLimitCutsTheRowsAndSaysSo()
    {
        var text = string.Join('\n', Enumerable.Range(0, 100).Select(i => $"{i},x,y"));
        var table = Parse(text, limits: new SheetLimits(30)).Table;
        Assert.Equal(10, table.RowCount);
        Assert.True(table.Truncation.HasFlag(SheetTruncation.Rows));
        Assert.Equal("Showing the first 10 rows", SheetText.Status(table));
    }

    [Fact]
    public void ColumnsPastTheLimitAreDropped()
    {
        var table = Parse(string.Join(',', Enumerable.Range(0, 300).Select(i => "v" + i)) + "\n").Table;
        Assert.Equal(200, table.ColumnCount);
        Assert.True(table.Truncation.HasFlag(SheetTruncation.Columns));
        Assert.Equal("Showing the first 200 columns", SheetText.Status(table));
    }

    [Fact]
    public void ALongCellIsCutAtAThousandCharacters() => Assert.Equal(1001, Parse(new string('a', 5000)).Table.Rows[0][0].Text.Length);

    [Fact]
    public void AFileCutShortDropsItsLastRecord()
    {
        var table = Parse("a,b\nc,d\ne,", truncated: true).Table;
        Assert.True(table.Truncation.HasFlag(SheetTruncation.Rows));
        Assert.Equal(2, table.RowCount);
    }

    [Fact]
    public void ADeepFileIsCancellable()
    {
        using var source = new CancellationTokenSource();
        source.Cancel();
        var text = string.Join('\n', Enumerable.Range(0, 20_000).Select(i => "a,b"));
        Assert.Throws<OperationCanceledException>(() => SheetCsv.Parse(text, "t", cancel: source.Token));
    }

    [Fact]
    public void EncodingsAreDetected()
    {
        var utf8 = Encoding.UTF8.GetBytes("naïve,€\n");
        Assert.Equal(SheetTextEncoding.Utf8, SheetTextDecoding.Decode(utf8).Encoding);
        var bom = Encoding.UTF8.GetPreamble().Concat(utf8).ToArray();
        var withBom = SheetTextDecoding.Decode(bom);
        Assert.True(withBom.HadBom);
        Assert.Equal("naïve,€\n", withBom.Text);
        var utf16 = Encoding.Unicode.GetPreamble().Concat(Encoding.Unicode.GetBytes("a,b\n")).ToArray();
        Assert.Equal(SheetTextEncoding.Utf16LittleEndian, SheetTextDecoding.Decode(utf16).Encoding);
        var bare16 = Encoding.Unicode.GetBytes("name,qty\nbolt,12\n");
        var guessed = SheetTextDecoding.Decode(bare16);
        Assert.Equal(SheetTextEncoding.Utf16LittleEndian, guessed.Encoding);
        Assert.StartsWith("name,qty", guessed.Text);
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        var legacy = Encoding.GetEncoding(1252).GetBytes("café;€5\n");
        var decoded = SheetTextDecoding.Decode(legacy);
        Assert.Equal(SheetTextEncoding.Windows1252, decoded.Encoding);
        Assert.Equal("café;€5\n", decoded.Text);
        Assert.Equal("Windows-1252", SheetTextDecoding.Name(decoded.Encoding));
    }

    [Fact]
    public void ACutInTheMiddleOfACharacterIsStillUtf8()
    {
        var bytes = Encoding.UTF8.GetBytes("aé")[..^1];
        Assert.Equal(SheetTextEncoding.Utf8, SheetTextDecoding.Decode(bytes, truncated: true).Encoding);
    }

    [Fact]
    public void ACsvFileOpensThroughTheWorkbook()
    {
        using var scratch = new Scratch();
        File.WriteAllText(scratch.At("t.csv"), "a;b\n1;2\n");
        using var book = SheetWorkbook.Open(scratch.At("t.csv"), SheetFormat.Csv);
        Assert.Equal(["t"], book.SheetNames);
        Assert.Equal(2, book.Table(0).RowCount);
        Assert.Equal(';', book.Delimiter);
        Assert.Equal(SheetTextEncoding.Utf8, book.Encoding);
    }
}

public class SheetNumberFormatTests
{
    private static string F(double v, string code, bool d1904 = false) => SheetNumberFormat.Format(v, code, d1904, CultureInfo.InvariantCulture).Text;

    [Theory]
    [InlineData(1234.5, "General", "1234.5")]
    [InlineData(0.1 + 0.2, "General", "0.3")]
    [InlineData(1234.5678, "0.00", "1234.57")]
    [InlineData(1234.5, "#,##0", "1,235")]
    [InlineData(1234567.891, "#,##0.00", "1,234,567.89")]
    [InlineData(0.256, "0%", "26%")]
    [InlineData(0.256, "0.0%", "25.6%")]
    [InlineData(12345.678, "0.00E+00", "1.23E+04")]
    [InlineData(-5, "0;(0)", "(5)")]
    [InlineData(5, "\"$\"#,##0.00", "$5.00")]
    [InlineData(3.5, "0.0\" kg\"", "3.5 kg")]
    public void Numbers(double value, string code, string expected) => Assert.Equal(expected, F(value, code));

    [Theory]
    [InlineData(45000, "yyyy-mm-dd", "2023-03-15")]
    [InlineData(45000, "d-mmm-yy", "15-Mar-23")]
    [InlineData(45000.5, "yyyy-mm-dd hh:mm", "2023-03-15 12:00")]
    [InlineData(0.75, "h:mm AM/PM", "6:00 PM")]
    [InlineData(1.5, "[h]:mm:ss", "36:00:00")]
    [InlineData(45000, "mmmm d, yyyy", "March 15, 2023")]
    [InlineData(1, "m/d/yyyy", "1/1/1900")]
    public void Dates(double value, string code, string expected) => Assert.Equal(expected, F(value, code));

    [Fact]
    public void The1904SystemStartsFourYearsLater() => Assert.Equal("1904-01-02", F(1, "yyyy-mm-dd", true));

    [Fact]
    public void ADateOutsideExcelsRangeShowsTheNumberNeverTraps()
    {
        var text = F(1e300, "yyyy-mm-dd");
        Assert.DoesNotContain("-", text.Replace("E+", "").Replace("e+", ""));
        Assert.NotEmpty(F(-5, "yyyy-mm-dd"));
        Assert.NotEmpty(F(double.NaN, "yyyy-mm-dd"));
    }

    [Fact]
    public void BuiltInIdsAndDateDetection()
    {
        Assert.Equal("0.00", SheetNumberFormat.BuiltInCode(2));
        Assert.True(SheetNumberFormat.IsDate(SheetNumberFormat.BuiltInCode(14)!));
        Assert.False(SheetNumberFormat.IsDate("\"day\" 0.00"));
        Assert.False(SheetNumberFormat.IsDate("0.00"));
    }
}

public class SheetXlsxTests
{
    private const string Styles = "<numFmts count=\"1\"><numFmt numFmtId=\"164\" formatCode=\"0.0&quot; kg&quot;\"/></numFmts><cellXfs count=\"4\"><xf numFmtId=\"0\"/><xf numFmtId=\"14\"/><xf numFmtId=\"164\"/><xf numFmtId=\"10\"/></cellXfs>";

    private static SheetTable Read(ZipFixture zip, int sheet = 0, SheetLimits? limits = null)
    {
        using var scratch = new Scratch();
        var path = SheetFixtures.Save(scratch, "t.xlsx", zip);
        using var book = SheetFixtures.Open(path, SheetFormat.Xlsx, limits);
        return book.Table(sheet);
    }

    [Fact]
    public void SheetsStringsNumbersDatesAndBooleansAreRead()
    {
        var zip = SheetFixtures.Xlsx(["Sales", "Other"],
            [
                "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c></row>" +
                "<row r=\"2\"><c r=\"A2\"><v>12</v></c><c r=\"B2\" s=\"1\"><v>45000</v></c><c r=\"C2\" s=\"2\"><v>3.25</v></c><c r=\"D2\" t=\"b\"><v>1</v></c><c r=\"E2\" t=\"inlineStr\"><is><t>inline</t></is></c><c r=\"F2\" s=\"3\"><v>0.5</v></c></row>",
            ],
            "<si><t>Item</t></si><si><r><t>Whe</t></r><r><t>n</t></r><rPh><t>PHON</t></rPh></si>", Styles);
        using var scratch = new Scratch();
        var path = SheetFixtures.Save(scratch, "t.xlsx", zip);
        using var book = SheetFixtures.Open(path, SheetFormat.Xlsx);
        Assert.Equal(["Sales", "Other"], book.SheetNames);
        var table = book.Table(0);
        Assert.Equal("Item", table.Rows[0][0].Text);
        Assert.Equal("When", table.Rows[0][1].Text); // rich-text runs joined, phonetic runs dropped
        Assert.Equal("12", table.Rows[1][0].Text);
        Assert.True(table.Rows[1][0].IsNumeric);
        Assert.Equal("3/15/2023", table.Rows[1][1].Text);
        Assert.Equal("3.3 kg", table.Rows[1][2].Text);
        Assert.Equal("TRUE", table.Rows[1][3].Text);
        Assert.Equal("inline", table.Rows[1][4].Text);
        Assert.Equal("50.00%", table.Rows[1][5].Text);
        Assert.True(table.FirstRowLooksLikeHeader);
        Assert.Equal("2 rows × 6 columns", SheetText.Status(table));
    }

    [Fact]
    public void HiddenSheetsAreSkipped()
    {
        using var scratch = new Scratch();
        var zip = new ZipFixture();
        zip.File("xl/workbook.xml", $"<workbook xmlns=\"{SheetFixtures.Ns}\" xmlns:r=\"{SheetFixtures.RNs}\"><sheets><sheet name=\"Shown\" r:id=\"rId1\"/><sheet name=\"Secret\" state=\"hidden\" r:id=\"rId2\"/></sheets></workbook>");
        zip.File("xl/_rels/workbook.xml.rels", $"<Relationships xmlns=\"x\"><Relationship Id=\"rId1\" Type=\"{SheetFixtures.RNs}/worksheet\" Target=\"worksheets/s1.xml\"/><Relationship Id=\"rId2\" Type=\"{SheetFixtures.RNs}/worksheet\" Target=\"worksheets/s2.xml\"/></Relationships>");
        zip.File("xl/worksheets/s1.xml", $"<worksheet xmlns=\"{SheetFixtures.Ns}\"><sheetData/></worksheet>");
        zip.File("xl/worksheets/s2.xml", $"<worksheet xmlns=\"{SheetFixtures.Ns}\"><sheetData/></worksheet>");
        var path = SheetFixtures.Save(scratch, "t.xlsx", zip);
        using var book = SheetFixtures.Open(path, SheetFormat.Xlsx);
        Assert.Equal(["Shown"], book.SheetNames);
        Assert.Equal("Empty sheet", SheetText.Status(book.Table(0)));
    }

    [Fact]
    public void AFormulaShowsItsCachedValueAndItsFormulaOnRequest()
    {
        var table = Read(SheetFixtures.Xlsx(["S"],
        [
            "<row r=\"1\"><c r=\"A1\"><v>2</v></c><c r=\"B1\"><v>3</v></c><c r=\"C1\"><f>A1+B1</f><v>5</v></c><c r=\"D1\"><f>NOW()</f></c></row>",
        ]));
        Assert.Equal("5", table.Rows[0][2].Text);
        Assert.Equal("=A1+B1", table.Text(0, 2, true));
        Assert.Equal("5", table.Text(0, 2, false));
        Assert.True(table.IsNumeric(0, 2, false));
        Assert.False(table.IsNumeric(0, 2, true));
        Assert.True(table.HasFormulas);
        // a formula with no cached value is an empty cell that still reads =NOW() in the Formulas view
        Assert.Equal("", table.Text(0, 3, false));
        Assert.Equal("=NOW()", table.Text(0, 3, true));
    }

    [Fact]
    public void ASharedFormulaMovesItsReferencesForEachCell()
    {
        var table = Read(SheetFixtures.Xlsx(["S"],
        [
            "<row r=\"1\"><c r=\"C1\"><f t=\"shared\" ref=\"C1:C3\" si=\"0\">A1*$B$1+SUM(A1:A2)</f><v>1</v></c></row>" +
            "<row r=\"2\"><c r=\"C2\"><f t=\"shared\" si=\"0\"/><v>2</v></c></row><row r=\"3\"><c r=\"C3\"><f t=\"shared\" si=\"0\"/><v>3</v></c></row>",
        ]));
        Assert.Equal("=A1*$B$1+SUM(A1:A2)", table.Text(0, 2, true));
        Assert.Equal("=A2*$B$1+SUM(A2:A3)", table.Text(1, 2, true));
        Assert.Equal("=A3*$B$1+SUM(A3:A4)", table.Text(2, 2, true));
        Assert.Equal("A2*\"A1\"", SheetFormulaShift.Shift("A1*\"A1\"", 1, 0));
        Assert.Equal("LOG10(B2)", SheetFormulaShift.Shift("LOG10(B1)", 1, 0));
    }

    [Fact]
    public void GapsInRowsAndColumnsAreKept()
    {
        var table = Read(SheetFixtures.Xlsx(["S"], ["<row r=\"3\"><c r=\"C3\" t=\"str\"><v>x</v></c></row>"]));
        Assert.Equal(3, table.RowCount);
        Assert.Equal(3, table.ColumnCount);
        Assert.Equal("x", table.Rows[2][2].Text);
        Assert.Equal("", table.Text(0, 0, false));
    }

    [Fact]
    public void The1904FlagMovesDates()
    {
        var table = Read(SheetFixtures.Xlsx(["S"], ["<row r=\"1\"><c r=\"A1\" s=\"1\"><v>1</v></c></row>"], styles: Styles, workbookExtra: "<workbookPr date1904=\"1\"/>"));
        Assert.Equal("1/2/1904", table.Rows[0][0].Text);
    }

    [Fact]
    public void TheCellLimitStopsTheReadAndSaysSo()
    {
        var rows = string.Concat(Enumerable.Range(1, 500).Select(i => $"<row r=\"{i}\"><c r=\"A{i}\"><v>{i}</v></c><c r=\"B{i}\"><v>1</v></c></row>"));
        var table = Read(SheetFixtures.Xlsx(["S"], [rows]), limits: new SheetLimits(100));
        Assert.Equal(50, table.RowCount);
        Assert.Equal("Showing the first 50 rows", SheetText.Status(table));
    }

    [Fact]
    public void ASheetPastTheByteLimitShowsItsFirstRows()
    {
        var rows = string.Concat(Enumerable.Range(1, 2000).Select(i => $"<row r=\"{i}\"><c r=\"A{i}\"><v>{i}</v></c></row>"));
        var table = Read(SheetFixtures.Xlsx(["S"], [rows]), limits: SheetLimits.Xml with { MaxSheetBytes = 4000 });
        Assert.InRange(table.RowCount, 10, 1999);
        Assert.True(table.Truncation.HasFlag(SheetTruncation.Rows));
    }

    [Fact]
    public void ColumnsPastTheLimitAreCut()
    {
        var cells = string.Concat(Enumerable.Range(0, 250).Select(i => $"<c r=\"{SheetColumns.Letters(i)}1\"><v>1</v></c>"));
        var table = Read(SheetFixtures.Xlsx(["S"], [$"<row r=\"1\">{cells}</row>"]));
        Assert.Equal(200, table.ColumnCount);
        Assert.True(table.Truncation.HasFlag(SheetTruncation.Columns));
    }

    [Theory]
    [InlineData("A", 0)]
    [InlineData("Z", 25)]
    [InlineData("AA", 26)]
    [InlineData("ZZ", 701)]
    [InlineData("AAA", 702)]
    public void ColumnLetters(string letters, int index)
    {
        Assert.Equal(letters, SheetColumns.Letters(index));
        Assert.Equal(new SheetCellAddress(0, index), SheetColumns.Address(letters + "1"));
    }

    [Fact]
    public void AddressesReadAndRefuse()
    {
        Assert.Equal(new SheetCellAddress(6, 1), SheetColumns.Address("B7"));
        Assert.Null(SheetColumns.Address("7B"));
        Assert.Null(SheetColumns.Address("B"));
        Assert.Null(SheetColumns.Address("B0"));
    }

    [Fact]
    public void ColumnWidthsFitTheirTextWithinBounds()
    {
        var table = new SheetTable("t");
        table.Rows.Add([new SheetCell("a"), new SheetCell(new string('w', 100)), new SheetCell("日本語テキスト")]);
        table.ColumnCount = 3;
        var widths = SheetLayout.ColumnWidths(table);
        Assert.Equal(SheetLayout.Minimum, widths[0]);
        Assert.Equal(SheetLayout.Maximum, widths[1]);
        Assert.True(widths[2] > widths[0]);
        Assert.Equal(14, SheetLayout.DisplayLength("日本語テキスト"));
        Assert.Equal("a b", SheetLayout.SingleLine("a\nb"));
        Assert.True(SheetLayout.GutterWidth(100000) > SheetLayout.GutterWidth(5));
    }
}

public class SheetOdsTests
{
    private const string Head = "<table:table table:name=\"Sheet1\">";

    private static SheetTable Read(string tables, string? manifest = null, SheetLimits? limits = null)
    {
        using var scratch = new Scratch();
        var path = SheetFixtures.Ods(tables, manifest).Save(scratch.At("t.ods"));
        using var book = SheetFixtures.Open(path, SheetFormat.Ods, limits);
        return book.Table(0);
    }

    [Fact]
    public void CellsFormulasAndTypesAreRead()
    {
        var table = Read(Head +
            "<table:table-row><table:table-cell office:value-type=\"string\"><text:p>Item</text:p></table:table-cell><table:table-cell office:value-type=\"string\"><text:p>Qty</text:p></table:table-cell></table:table-row>" +
            "<table:table-row><table:table-cell office:value-type=\"string\"><text:p>bolt</text:p><text:p>line two</text:p></table:table-cell><table:table-cell office:value-type=\"float\" office:value=\"12\" table:formula=\"of:=[.A1]*2\"><text:p>12</text:p></table:table-cell></table:table-row></table:table>");
        Assert.Equal("Item", table.Rows[0][0].Text);
        Assert.Equal("bolt\nline two", table.Rows[1][0].Text);
        Assert.Equal("12", table.Rows[1][1].Text);
        Assert.True(table.Rows[1][1].IsNumeric);
        Assert.Equal("=[.A1]*2", table.Text(1, 1, true));
        Assert.True(table.FirstRowLooksLikeHeader);
    }

    [Fact]
    public void RepeatCountsAreClampedAndTrailingEmptiesDropped()
    {
        var table = Read(Head +
            "<table:table-row><table:table-cell table:number-columns-repeated=\"9223372036854775807\"/></table:table-row>" +
            "<table:table-row table:number-rows-repeated=\"3\"><table:table-cell office:value-type=\"string\"><text:p>r</text:p></table:table-cell><table:table-cell table:number-columns-repeated=\"2\"/><table:table-cell office:value-type=\"string\"><text:p>z</text:p></table:table-cell></table:table-row>" +
            "<table:table-row table:number-rows-repeated=\"1048000\"><table:table-cell/></table:table-row></table:table>");
        Assert.Equal(4, table.RowCount); // an empty first row, the row three times, the empty tail dropped
        Assert.Equal(4, table.ColumnCount);
        Assert.Equal("z", table.Rows[3][3].Text);
    }

    [Fact]
    public void ADocumentSavedWithAPasswordIsRefused()
    {
        var ex = Assert.Throws<SheetException>(() => Read(Head + "</table:table>",
            "<manifest:manifest xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\"><manifest:file-entry manifest:full-path=\"content.xml\"><manifest:encryption-data/></manifest:file-entry></manifest:manifest>"));
        Assert.Equal(SheetErrorKind.PasswordProtected, ex.Kind);
        Assert.Contains("password", SheetText.Message(ex.Kind));
    }

    [Fact]
    public void TheCellLimitMarksTheTable()
    {
        var rows = string.Concat(Enumerable.Range(0, 200).Select(_ => "<table:table-row><table:table-cell office:value-type=\"float\" office:value=\"1\"><text:p>1</text:p></table:table-cell></table:table-row>"));
        var table = Read(Head + rows + "</table:table>", limits: new SheetLimits(50));
        Assert.Equal(50, table.RowCount);
        Assert.True(table.Truncation.HasFlag(SheetTruncation.Rows));
    }
}

public class SheetHostileTests
{
    private static void Refuses(string path, SheetFormat format, SheetErrorKind kind, SheetLimits? limits = null)
    {
        var ex = Assert.Throws<SheetException>(() =>
        {
            using var book = SheetFixtures.Open(path, format, limits);
            book.Table(0);
        });
        Assert.Equal(kind, ex.Kind);
        Assert.False(string.IsNullOrWhiteSpace(SheetText.Message(ex.Kind)));
    }

    private static string Workbook(Scratch scratch, string sheetXml, string? workbookPrefix = null)
    {
        var hostile = new ZipFixture();
        var workbook = $"<workbook xmlns=\"{SheetFixtures.Ns}\" xmlns:r=\"{SheetFixtures.RNs}\"><sheets><sheet name=\"S\" r:id=\"rId1\"/></sheets></workbook>";
        hostile.File("xl/workbook.xml", (workbookPrefix ?? "") + workbook);
        hostile.File("xl/_rels/workbook.xml.rels", $"<Relationships xmlns=\"x\"><Relationship Id=\"rId1\" Type=\"{SheetFixtures.RNs}/worksheet\" Target=\"worksheets/s.xml\"/></Relationships>");
        hostile.File("xl/worksheets/s.xml", sheetXml);
        return hostile.Save(scratch.At("hostile.xlsx"));
    }

    [Fact]
    public void AnExternalEntityIsRefusedNotResolved()
    {
        using var scratch = new Scratch();
        var secret = scratch.File("secret.txt", "TOP-SECRET");
        var xxe = $"<?xml version=\"1.0\"?><!DOCTYPE s [<!ENTITY x SYSTEM \"file:///{secret.Replace('\\', '/')}\">]><worksheet xmlns=\"{SheetFixtures.Ns}\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"str\"><v>&x;</v></c></row></sheetData></worksheet>";
        Refuses(Workbook(scratch, xxe), SheetFormat.Xlsx, SheetErrorKind.Damaged);
    }

    [Fact]
    public void AnEntityBombIsRefusedBeforeItExpands()
    {
        using var scratch = new Scratch();
        var bomb = "<?xml version=\"1.0\"?><!DOCTYPE lolz [<!ENTITY lol \"lol\"><!ENTITY lol2 \"&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;\"><!ENTITY lol3 \"&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;\">]>" +
            $"<worksheet xmlns=\"{SheetFixtures.Ns}\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"str\"><v>&lol3;</v></c></row></sheetData></worksheet>";
        Refuses(Workbook(scratch, bomb), SheetFormat.Xlsx, SheetErrorKind.Damaged);
    }

    [Fact]
    public void ADoctypeInTheWorkbookItselfIsRefusedToo()
    {
        using var scratch = new Scratch();
        Refuses(Workbook(scratch, $"<worksheet xmlns=\"{SheetFixtures.Ns}\"/>", "<?xml version=\"1.0\"?><!DOCTYPE w [<!ENTITY a \"b\">]>"), SheetFormat.Xlsx, SheetErrorKind.Damaged);
    }

    [Fact]
    public void AnOddlyDeclaredEncodingIsRefused()
    {
        using var scratch = new Scratch();
        Refuses(Workbook(scratch, $"<?xml version=\"1.0\" encoding=\"UTF-7\"?><worksheet xmlns=\"{SheetFixtures.Ns}\"/>"), SheetFormat.Xlsx, SheetErrorKind.Damaged);
    }

    [Fact]
    public void AZipBombStopsAtTheLimitWhateverTheHeaderSays()
    {
        using var scratch = new Scratch();
        // 40 MB of rows inflated from a few kilobytes, declared as 1,000 bytes: the read stops at what was declared
        var zip = new ZipFixture();
        zip.File("xl/workbook.xml", $"<workbook xmlns=\"{SheetFixtures.Ns}\" xmlns:r=\"{SheetFixtures.RNs}\"><sheets><sheet name=\"S\" r:id=\"rId1\"/></sheets></workbook>");
        zip.File("xl/_rels/workbook.xml.rels", $"<Relationships xmlns=\"x\"><Relationship Id=\"rId1\" Type=\"{SheetFixtures.RNs}/worksheet\" Target=\"worksheets/s.xml\"/></Relationships>");
        var row = $"<worksheet xmlns=\"{SheetFixtures.Ns}\"><sheetData>" + string.Concat(Enumerable.Repeat("<row><c t=\"str\"><v>aaaaaaaaaaaaaaaaaaaa</v></c></row>", 1_000_000));
        zip.Add(new ZipFixture.Item("xl/worksheets/s.xml", Encoding.UTF8.GetBytes(row), Deflate: true, DeclaredSize: 1000));
        var path = zip.Save(scratch.At("bomb.xlsx"));
        var watch = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            using var book = SheetFixtures.Open(path, SheetFormat.Xlsx);
            var table = book.Table(0); // a cut file: whatever rows it holds, never a crash and never 40 MB
            Assert.True(table.RowCount < 100);
        }
        catch (SheetException) { }
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(10));
    }

    [Fact]
    public void ASmallPartThatClaimsToBeHugeIsRefusedBeforeItIsInflated()
    {
        using var scratch = new Scratch();
        var zip = new ZipFixture();
        zip.Add(new ZipFixture.Item("xl/workbook.xml", Encoding.UTF8.GetBytes("<workbook/>"), DeclaredSize: 20UL * 1024 * 1024));
        Refuses(zip.Save(scratch.At("big.xlsx")), SheetFormat.Xlsx, SheetErrorKind.TooLarge);
    }

    [Fact]
    public void AnEncryptedEntryAndAnOleContainerAreRefusedAsPasswordProtected()
    {
        using var scratch = new Scratch();
        var zip = new ZipFixture();
        zip.Add(new ZipFixture.Item("xl/workbook.xml", [1, 2, 3], Encrypted: true));
        Refuses(zip.Save(scratch.At("enc.xlsx")), SheetFormat.Xlsx, SheetErrorKind.PasswordProtected);
        var ole = new byte[2048];
        new byte[] { 0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1 }.CopyTo(ole, 0);
        File.WriteAllBytes(scratch.At("ole.xlsx"), ole);
        Refuses(scratch.At("ole.xlsx"), SheetFormat.Xlsx, SheetErrorKind.PasswordProtected);
    }

    [Fact]
    public void NotAZipAndAMissingWorkbookAreDamaged()
    {
        using var scratch = new Scratch();
        File.WriteAllText(scratch.At("junk.xlsx"), "this is not a zip file at all, only words in a file");
        Refuses(scratch.At("junk.xlsx"), SheetFormat.Xlsx, SheetErrorKind.Damaged);
        Refuses(new ZipFixture().File("readme.txt", "x").Save(scratch.At("empty.xlsx")), SheetFormat.Xlsx, SheetErrorKind.Damaged);
        Refuses(new ZipFixture().File("readme.txt", "x").Save(scratch.At("empty.ods")), SheetFormat.Ods, SheetErrorKind.Damaged);
    }

    [Fact]
    public void TheOldBinaryFormatIsRecognisedButNotRead()
    {
        using var scratch = new Scratch();
        File.WriteAllBytes(scratch.At("old.xls"), new byte[100]);
        Refuses(scratch.At("old.xls"), SheetFormat.Xls, SheetErrorKind.Unsupported);
        Assert.Equal("Preview not available for this format.", SheetText.Message(SheetErrorKind.Unsupported));
        Assert.Equal(SheetFormat.Xls, SheetFormats.ForExtension("XLS"));
    }

    [Fact]
    public void ADeeplyNestedSheetNeverTakesTheProcessDown()
    {
        using var scratch = new Scratch();
        var nested = string.Concat(Enumerable.Repeat("<x>", 20000)) + string.Concat(Enumerable.Repeat("</x>", 20000));
        var xml = $"<worksheet xmlns=\"{SheetFixtures.Ns}\"><sheetData><row r=\"1\"><c r=\"A1\"><v>1</v>{nested}</c></row></sheetData></worksheet>";
        var path = Workbook(scratch, xml);
        try { using var book = SheetFixtures.Open(path, SheetFormat.Xlsx); book.Table(0); }
        catch (SheetException) { }
    }

    [Fact]
    public void FormatsByExtension()
    {
        Assert.Equal(SheetFormat.Csv, SheetFormats.ForExtension(".csv"));
        Assert.Equal(SheetFormat.Tsv, SheetFormats.ForExtension("tab"));
        Assert.Equal(SheetFormat.Xlsx, SheetFormats.ForExtension("xlsm"));
        Assert.Equal(SheetFormat.Ods, SheetFormats.ForExtension("ots"));
        Assert.Null(SheetFormats.ForExtension("docx"));
    }
}
