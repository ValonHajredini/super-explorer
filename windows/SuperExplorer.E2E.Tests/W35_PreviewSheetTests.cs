using System.IO.Compression;
using System.Text;
using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_35 · Spreadsheets in the preview pane. Fixture folders only; the workbooks are XML strings zipped by the test (no Office). Everything
/// runs through commands and the driver's state, so no test needs the window in front.
/// </summary>
public class W35_PreviewSheetTests
{
    private const string Ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
    private const string RNs = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(60);

    private static JsonElement Preview(AppState s) => s.Feature("preview");
    private static JsonElement Sheet(AppState s) => Preview(s).GetProperty("rendererState");
    private static string? Str(JsonElement e, string name) => e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;

    private static async Task Show(SuperExplorerApp app)
    {
        await app.CommandAsync("preview.toggle");
        await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
    }

    private static async Task<AppState> Open(SuperExplorerApp app, Fixture fx, string name, params string[] ready)
    {
        await app.SelectAsync("entry:" + fx.At(name));
        var accept = ready.Length == 0 ? ["loaded"] : ready;
        return await app.WaitUntilStateAsync($"{name} is up", s => Str(Preview(s), "renderer") == "preview.sheet" && Str(Preview(s), "title") == name
            && Sheet(s).ValueKind == JsonValueKind.Object && Str(Sheet(s), "state") is { } st && accept.Contains(st), Long);
    }

    private static void Workbook(string path, string[] sheetNames, string[] sheetXml, string? shared = null, string? styles = null)
    {
        using var zip = ZipFile.Open(path, ZipArchiveMode.Create);
        void Add(string name, string text) { using var w = new StreamWriter(zip.CreateEntry(name).Open(), new UTF8Encoding(false)); w.Write(text); }
        Add("xl/workbook.xml", $"<workbook xmlns=\"{Ns}\" xmlns:r=\"{RNs}\"><sheets>" +
            string.Concat(sheetNames.Select((n, i) => $"<sheet name=\"{n}\" sheetId=\"{i + 1}\" r:id=\"rId{i + 1}\"/>")) + "</sheets></workbook>");
        var rels = string.Concat(sheetNames.Select((_, i) => $"<Relationship Id=\"rId{i + 1}\" Type=\"{RNs}/worksheet\" Target=\"worksheets/sheet{i + 1}.xml\"/>"));
        if (shared != null) rels += $"<Relationship Id=\"rS\" Type=\"{RNs}/sharedStrings\" Target=\"sharedStrings.xml\"/>";
        if (styles != null) rels += $"<Relationship Id=\"rT\" Type=\"{RNs}/styles\" Target=\"styles.xml\"/>";
        Add("xl/_rels/workbook.xml.rels", $"<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">{rels}</Relationships>");
        for (var i = 0; i < sheetNames.Length; i++)
            Add($"xl/worksheets/sheet{i + 1}.xml", $"<worksheet xmlns=\"{Ns}\"><sheetData>{sheetXml[i]}</sheetData></worksheet>");
        if (shared != null) Add("xl/sharedStrings.xml", $"<sst xmlns=\"{Ns}\">{shared}</sst>");
        if (styles != null) Add("xl/styles.xml", $"<styleSheet xmlns=\"{Ns}\">{styles}</styleSheet>");
    }

    private static List<string> Names(JsonElement array) => array.EnumerateArray().Select(x => x.GetString() ?? "").ToList();

    [Fact]
    public async Task ACsvIsAGridWithLettersRowNumbersABoldHeaderAndRightAlignedNumbers()
    {
        using var fx = Fixture.Make();
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        // a legacy export: semicolons, a decimal comma, Windows-1252
        File.WriteAllBytes(fx.At("orders.csv"), Encoding.GetEncoding(1252).GetBytes("Item;Qty;Price;Note\nBolt M8;120;0,35;café\nNut M8;80;0,12;\"two\nlines\"\nWasher;500;0,03;\n"));
        File.WriteAllText(fx.At("tabs.tsv"), "a\tb\n1\t2\n");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var s = await Open(app, fx, "orders.csv");
            var r = Sheet(s);
            Assert.Equal("csv", Str(r, "format"));
            Assert.Equal(4, r.GetProperty("rows").GetInt32());
            Assert.Equal(4, r.GetProperty("columns").GetInt32());
            Assert.Equal(["A", "B", "C", "D"], Names(r.GetProperty("columnLetters")));
            Assert.True(r.GetProperty("headerRow").GetBoolean());
            Assert.Equal("Semicolon", Str(r, "delimiter"));
            Assert.Equal("Windows-1252", Str(r, "encoding"));
            Assert.Equal("4 rows × 4 columns", Str(r, "status"));
            Assert.Equal(["Item", "Qty", "Price", "Note"], Names(r.GetProperty("firstRows")[0]));
            Assert.Equal("café", Names(r.GetProperty("firstRows")[1])[3]);
            Assert.Equal("two\nlines", Names(r.GetProperty("firstRows")[2])[3]);
            Assert.Equal([false, true, true, false], r.GetProperty("numericRight").EnumerateArray().Select(x => x.GetBoolean()).ToList());
            var rows = Preview(s).GetProperty("rows").EnumerateArray().Select(x => x.ToString()).ToList();
            Assert.Contains(rows, x => x.Contains("Semicolon"));
            Assert.Contains(rows, x => x.Contains("Windows-1252"));
            // the row numbers are those of the rows that are mounted: wait for them, and read the state again
            s = await app.WaitUntilStateAsync("cells are on screen", st => Sheet(st).GetProperty("mountedRows").GetInt32() >= 4);
            r = Sheet(s);
            Assert.Equal([1, 2, 3, 4], r.GetProperty("visibleRowNumbers").EnumerateArray().Select(x => x.GetInt32()).ToList());
            Assert.NotNull(app.Element("preview.sheet.table"));
            Assert.NotNull(app.Element("preview.sheet.cell:A1"));
            app.Screenshot("w_35-csv-grid");

            var tsv = Sheet(await Open(app, fx, "tabs.tsv"));
            Assert.Equal("Tab", Str(tsv, "delimiter"));
            Assert.Equal(2, tsv.GetProperty("columns").GetInt32());
            Assert.False(Sheet(await app.StateAsync()).GetProperty("tabsShown").GetBoolean());
        });
    }

    [Fact]
    public async Task AWorkbookHasTabsCachedFormulaValuesAndAValuesFormulasSwitch()
    {
        using var fx = Fixture.Make();
        const string styles = "<cellXfs count=\"2\"><xf numFmtId=\"0\"/><xf numFmtId=\"14\"/></cellXfs>";
        Workbook(fx.At("budget.xlsx"), ["Q1", "Q2"],
        [
            "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c><c r=\"C1\" t=\"s\"><v>2</v></c></row>" +
            "<row r=\"2\"><c r=\"A2\"><v>12</v></c><c r=\"B2\"><v>30</v></c><c r=\"C2\"><f>A2*B2</f><v>360</v></c></row>" +
            "<row r=\"3\"><c r=\"A3\"><v>5</v></c><c r=\"B3\"><v>8</v></c><c r=\"C3\"><f>A3*B3</f><v>40</v></c><c r=\"D3\" s=\"1\"><v>45000</v></c></row>",
            "<row r=\"1\"><c r=\"A1\" t=\"str\"><v>Second sheet</v></c></row>",
        ], "<si><t>Units</t></si><si><t>Price</t></si><si><t>Total</t></si>", styles);
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var s = await Open(app, fx, "budget.xlsx");
            var r = Sheet(s);
            Assert.Equal(["Q1", "Q2"], Names(r.GetProperty("sheets")));
            Assert.True(r.GetProperty("tabsShown").GetBoolean());
            Assert.True(r.GetProperty("headerRow").GetBoolean());
            Assert.True(r.GetProperty("formulasAvailable").GetBoolean());
            Assert.False(r.GetProperty("showFormulas").GetBoolean());
            Assert.Equal("360", Names(r.GetProperty("firstRows")[1])[2]); // the value the file cached; nothing is calculated
            Assert.Equal("3/15/2023", Names(r.GetProperty("firstRows")[2])[3].Replace("15/03/2023", "3/15/2023"));
            Assert.NotNull(app.Element("preview.sheet.tab:0"));
            Assert.NotNull(app.Element("preview.sheet.mode.formulas"));
            Assert.Contains(Preview(s).GetProperty("rows").EnumerateArray().Select(x => x.ToString()), x => x.Contains("Sheets") && x.Contains('2'));

            await app.SendAsync("preview.sheet.e2e-mode", new Dictionary<string, object?> { ["formulas"] = true });
            var formulas = Sheet(await app.WaitUntilStateAsync("formulas are shown", st => Sheet(st).GetProperty("showFormulas").GetBoolean()));
            Assert.Equal("=A2*B2", Names(formulas.GetProperty("firstRows")[1])[2]);
            Assert.Equal("=A3*B3", Names(formulas.GetProperty("firstRows")[2])[2]);
            Assert.Equal("12", Names(formulas.GetProperty("firstRows")[1])[0]);
            await app.WaitUntilStateAsync("the formula cells are drawn", st => Sheet(st).GetProperty("mountedRows").GetInt32() >= 3);
            await Task.Delay(500); // let the new rows paint before the picture
            app.Screenshot("w_35-xlsx-formulas");

            await app.SendAsync("preview.sheet.e2e-mode", new Dictionary<string, object?> { ["formulas"] = false });
            await app.WaitUntilStateAsync("values again", st => !Sheet(st).GetProperty("showFormulas").GetBoolean() && Names(Sheet(st).GetProperty("firstRows")[1])[2] == "360");

            await app.SendAsync("preview.sheet.e2e-tab", new Dictionary<string, object?> { ["index"] = 1 });
            var second = Sheet(await app.WaitUntilStateAsync("the second sheet", st => Str(Sheet(st), "activeSheetName") == "Q2" && Sheet(st).GetProperty("rows").ValueKind == JsonValueKind.Number));
            Assert.Equal("Second sheet", Names(second.GetProperty("firstRows")[0])[0]);
            Assert.False(second.GetProperty("formulasAvailable").GetBoolean());
        });
    }

    [Fact]
    public async Task ALimitCutsTheTableAndSaysShowingTheFirstRows()
    {
        using var fx = Fixture.Make();
        // 3 cells a row, 70,000 rows = 210,000 cells: past the 200,000 an XLSX reads
        var rows = new StringBuilder();
        for (var i = 1; i <= 70_000; i++) rows.Append($"<row r=\"{i}\"><c r=\"A{i}\"><v>{i}</v></c><c r=\"B{i}\"><v>1</v></c><c r=\"C{i}\" t=\"str\"><v>x</v></c></row>");
        Workbook(fx.At("big.xlsx"), ["Data"], [rows.ToString()]);
        var csv = new StringBuilder("id,v\n");
        for (var i = 0; i < 100_000; i++) csv.Append(i).Append(",x\n");
        File.WriteAllText(fx.At("hundred-thousand.csv"), csv.ToString());
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var s = await Open(app, fx, "big.xlsx");
            var r = Sheet(s);
            Assert.True(r.GetProperty("truncatedRows").GetBoolean());
            Assert.Matches(@"^Showing the first 66.667 rows$", Str(r, "status"));
            Assert.True(r.GetProperty("mountedRows").GetInt32() < 200); // a screenful is mounted, not 66,667 rows

            var all = Sheet(await Open(app, fx, "hundred-thousand.csv"));
            Assert.False(all.GetProperty("truncatedRows").GetBoolean()); // a 100,000-row export shows all its rows
            Assert.Equal(100_001, all.GetProperty("rows").GetInt32());
            Assert.True(all.GetProperty("mountedRows").GetInt32() < 200);
            Assert.True(all.GetProperty("gutterWidth").GetDouble() > 40);
        });
    }

    [Fact]
    public async Task HostileAndUnreadableFilesAreRefusedWithASentence()
    {
        using var fx = Fixture.Make();
        var secret = fx.At("secret.txt");
        File.WriteAllText(secret, "TOP-SECRET");
        // an external entity: refused, never resolved
        Workbook(fx.At("xxe.xlsx"), ["S"], ["<row r=\"1\"><c r=\"A1\" t=\"str\"><v>&x;</v></c></row>"]);
        {
            var bad = fx.At("xxe.xlsx");
            using var zip = ZipFile.Open(bad, ZipArchiveMode.Update);
            var entry = zip.GetEntry("xl/worksheets/sheet1.xml")!;
            entry.Delete();
            using var w = new StreamWriter(zip.CreateEntry("xl/worksheets/sheet1.xml").Open());
            w.Write($"<?xml version=\"1.0\"?><!DOCTYPE s [<!ENTITY x SYSTEM \"file:///{secret.Replace('\\', '/')}\">]><worksheet xmlns=\"{Ns}\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"str\"><v>&x;</v></c></row></sheetData></worksheet>");
        }
        var ole = new byte[4096];
        new byte[] { 0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1 }.CopyTo(ole, 0);
        File.WriteAllBytes(fx.At("locked.xlsx"), ole);
        File.WriteAllText(fx.At("fake.xlsx"), "this is not a workbook");
        File.WriteAllBytes(fx.At("legacy.xls"), new byte[200]);
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var xxe = Sheet(await Open(app, fx, "xxe.xlsx", "failed"));
            Assert.Contains("can’t be shown", Str(xxe, "message"));
            Assert.DoesNotContain("TOP-SECRET", Str(xxe, "message"));
            Assert.NotNull(app.Element("preview.message"));
            app.Screenshot("w_35-hostile-refused");

            Assert.Contains("password", Str(Sheet(await Open(app, fx, "locked.xlsx", "failed")), "message"));
            Assert.Contains("damaged", Str(Sheet(await Open(app, fx, "fake.xlsx", "failed")), "message"));
            Assert.Equal("Preview not available for this format.", Str(Sheet(await Open(app, fx, "legacy.xls", "unsupported")), "message"));
        });
    }

    [Fact]
    public async Task ArrowingPastWorkbooksCancelsTheirReads()
    {
        using var fx = Fixture.Make();
        var rows = string.Concat(Enumerable.Range(1, 50).Select(i => $"<row r=\"{i}\"><c r=\"A{i}\"><v>{i}</v></c></row>"));
        for (var i = 0; i < 8; i++) Workbook(fx.At($"book{i}.xlsx"), ["S"], [rows]);
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            for (var i = 0; i < 8; i++) await app.SelectAsync("entry:" + fx.At($"book{i}.xlsx"));
            var s = await Open(app, fx, "book7.xlsx");
            var stats = s.Feature("preview-sheet");
            Assert.True(stats.GetProperty("peakInFlight").GetInt32() <= 2);
            await app.WaitUntilStateAsync("only one renderer is alive", st => st.Feature("preview-sheet").GetProperty("liveRenderers").GetInt32() == 1);
        });
    }
}
