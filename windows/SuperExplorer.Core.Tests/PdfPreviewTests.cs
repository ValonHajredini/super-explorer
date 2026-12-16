using System.Text;
using SuperExplorer.Core;
using SuperExplorer.E2EKit;

namespace SuperExplorer.Core.Tests;

public class PdfPreviewTests
{
    // MARK: which links may open

    [Theory]
    [InlineData("https://example.com/")]
    [InlineData("http://example.com/a/b?c=d#e")]
    [InlineData("HTTPS://EXAMPLE.COM/PATH")]
    [InlineData("https://example.com:8443/x")]
    [InlineData("https://sub.example.co.uk/a%20b")]
    [InlineData("https://127.0.0.1/")]
    [InlineData("https://example.com/?next=https://other.example/")]
    [InlineData("https://example.com/path@with-at")]
    public void PlainWebAddressesOpen(string address) => Assert.NotNull(PdfPreview.WebLink(address));

    [Theory]
    [InlineData("file:///C:/Windows/System32/calc.exe")]
    [InlineData("file://server/share/a.exe")]
    [InlineData("\\\\server\\share\\a.exe")]
    [InlineData("C:\\Windows\\System32\\cmd.exe")]
    [InlineData("javascript:alert(1)")]
    [InlineData("JaVaScRiPt:alert(1)")]
    [InlineData("mailto:someone@example.com")]
    [InlineData("tel:+4912345")]
    [InlineData("ms-settings:privacy")]
    [InlineData("ms-word:ofe|u|https://evil.example/a.docx")]
    [InlineData("search-ms:query=a")]
    [InlineData("ftp://example.com/x")]
    [InlineData("data:text/html,<script>1</script>")]
    [InlineData("vbscript:msgbox(1)")]
    [InlineData("shell:startup")]
    [InlineData("calc.exe")]
    [InlineData("//example.com/x")]
    [InlineData("/relative/path")]
    [InlineData("../other.pdf")]
    [InlineData("www.example.com")]
    [InlineData("example.com")]
    public void EveryOtherKindOfAddressDoesNothing(string address) => Assert.Null(PdfPreview.WebLink(address));

    [Theory]
    [InlineData("https://apple.com@evil.example/")]
    [InlineData("https://user:password@example.com/")]
    [InlineData("https://user@example.com/")]
    [InlineData("https://@example.com/")]
    [InlineData("http://example.com@evil.example")]
    [InlineData("https://example.com\\@evil.example/")]
    [InlineData("https://example.com\\evil.example/")]
    [InlineData("https:///nohost")]
    [InlineData("https://")]
    [InlineData("https://:80/")]
    [InlineData("https://example.com/a b")]
    [InlineData("https://example.com/a\nb")]
    [InlineData("https://example.com/\u0000")]
    [InlineData(" https://example.com/")]
    [InlineData("https://example.com/\u2028x")]
    [InlineData("https://exa mple.com/")]
    [InlineData("")]
    public void AnAddressThatIsNotWhatItReadsAsDoesNothing(string address) => Assert.Null(PdfPreview.WebLink(address));

    [Fact]
    public void AnOversizedAddressDoesNothingAndTheLimitItselfOpens()
    {
        var prefix = "https://example.com/";
        Assert.NotNull(PdfPreview.WebLink(prefix + new string('a', PdfPreview.MaxLinkLength - prefix.Length)));
        Assert.Null(PdfPreview.WebLink(prefix + new string('a', PdfPreview.MaxLinkLength - prefix.Length + 1)));
        Assert.Null(PdfPreview.WebLink(prefix + new string('a', 10_000)));
        Assert.Null(PdfPreview.WebLink(null));
    }

    [Fact]
    public void OnlyAUriActionWithAWebAddressOpens()
    {
        Assert.True(PdfLinkPolicy.Decide(new PdfLinkAction(PdfActionKind.Uri, "https://example.com/")).Opens);
        Assert.False(PdfLinkPolicy.Decide(new PdfLinkAction(PdfActionKind.Uri, "file:///C:/a.exe")).Opens);
        Assert.False(PdfLinkPolicy.Decide(new PdfLinkAction(PdfActionKind.Uri, null)).Opens);
        // whatever text an action carries, only a URI action is ever asked
        foreach (var kind in Enum.GetValues<PdfActionKind>().Where(k => k != PdfActionKind.Uri))
            Assert.False(PdfLinkPolicy.Decide(new PdfLinkAction(kind, "https://example.com/")).Opens, kind.ToString());
    }

    [Fact]
    public void ClicksAreClicksAndDragsAreNot()
    {
        Assert.True(PdfPreview.IsClick(10, 10, 12, 13));
        Assert.True(PdfPreview.IsClick(10, 10, 14, 14));
        Assert.False(PdfPreview.IsClick(10, 10, 15, 10));
        Assert.False(PdfPreview.IsClick(10, 10, 10, 40));
    }

    // MARK: words and numbers

    [Fact]
    public void PageLabelsAndZoom()
    {
        Assert.Equal("Page 2 of 12", PdfPreview.PageLabel(2, 12));
        Assert.Equal("Page 12 of 12", PdfPreview.PageLabel(99, 12));
        Assert.Equal("Page 1 of 1", PdfPreview.PageLabel(0, 0));
        Assert.Equal(1.25, PdfPreview.ZoomStep(1, 1));
        Assert.Equal(0.75, PdfPreview.ZoomStep(1, -1));
        Assert.Equal(8, PdfPreview.ZoomStep(8, 1));
        Assert.False(PdfPreview.CanZoomIn(8));
        Assert.False(PdfPreview.CanZoomOut(0.25));
        Assert.Equal("Fit", PdfPreview.ZoomLabel(1.3, true));
        Assert.Equal("125%", PdfPreview.ZoomLabel(1.25, false));
        Assert.True(PdfPreview.IsPdf(".PDF"));
        Assert.False(PdfPreview.IsPdf("pdfx"));
    }

    [Fact]
    public void TheCurrentPageIsTheOneOnShowOrTheOneThatFillsMostOfTheView()
    {
        PdfPreview.PageExtent[] pages = [new(1, 0, 100), new(2, 110, 210), new(3, 220, 320)];
        Assert.Equal(1, PdfPreview.CurrentPage(1, pages, 0, 100, 3));
        Assert.Equal(2, PdfPreview.CurrentPage(1, pages, 100, 250, 3)); // page 1 is gone from view, 2 fills most
        Assert.Equal(2, PdfPreview.CurrentPage(2, pages, 105, 215, 3)); // 2 is fully in view: stays
        Assert.Equal(3, PdfPreview.CurrentPage(2, pages, 215, 330, 3)); // the end of the document: the last page wins
        Assert.Equal(1, PdfPreview.CurrentPage(1, [], 0, 100, 3));
    }

    [Fact]
    public void FindCountsGrowsAndStopsAtTheCap()
    {
        var find = new PdfFindState();
        Assert.Equal("", find.Label);
        find.Start("   ");
        Assert.Equal("", find.Label);
        Assert.False(find.Found());
        find.Start("word");
        Assert.Equal("Searching…", find.Label);
        Assert.True(find.Found());
        Assert.Equal("1 of 1+", find.Label);
        Assert.True(find.Found());
        find.Finish();
        Assert.Equal("1 of 2", find.Label);
        Assert.Equal(1, find.Next());
        Assert.Equal(0, find.Next());
        Assert.Equal(1, find.Previous());
        find.Start("nothing");
        find.Finish();
        Assert.Equal("No matches", find.Label);
        Assert.Null(find.Next());

        find.Start("the");
        for (var i = 0; i < PdfFindState.MaxMatches; i++) Assert.True(find.Found());
        Assert.False(find.Found());
        Assert.True(find.IsCapped);
        Assert.False(find.IsSearching);
        Assert.Equal("1 of 2000+", find.Label);
        Assert.False(find.Found()); // nothing is kept after the cap
        Assert.Equal(PdfFindState.MaxMatches, find.Count);
    }

    [Fact]
    public void FindIgnoresCaseAccentsAndLineBreaks()
    {
        Assert.Equal(2, PdfFind.Count("Hello hello", "HELLO"));
        Assert.Equal(1, PdfFind.Count("Résumé of the café", "resume"));
        Assert.Equal(1, PdfFind.Count("a phrase that\nwraps over lines", "that wraps"));
        Assert.Equal(1, PdfFind.Count("  spaced   out  ", "spaced out"));
        Assert.Equal(0, PdfFind.Count("nothing here", "needle"));
        Assert.Equal(0, PdfFind.Count("anything", "  "));
        Assert.Equal(3, PdfFind.Count("aaaa aa", "aa") - 0 == 3 ? 3 : -1); // non-overlapping: "aa" "aa" and "aa"
        Assert.Equal(5, PdfFind.Count("x x x x x x x", "x", limit: 5));
    }

    // MARK: reading real structure

    private static PdfReader Open(byte[] bytes, string? password = null) => PdfReader.Open(new PdfMemorySource(bytes), password);

    private static readonly PdfFixture.Link[] Hostile =
    [
        new(72, 600, 100, 20, "URI", "https://example.com/ok"),
        new(72, 560, 100, 20, "URI", "file:///C:/Windows/System32/calc.exe"),
        new(72, 520, 100, 20, "URI", "javascript:alert(1)"),
        new(72, 480, 100, 20, "URI", "https://apple.com@evil.example/"),
        new(72, 440, 100, 20, "Launch", "cmd.exe"),
        new(72, 400, 100, 20, "JavaScript", "app.launchURL('https://evil.example')"),
        new(72, 360, 100, 20, "GoToR", "other.pdf"),
        new(72, 320, 100, 20, "Named"),
        new(72, 280, 100, 20, "GoTo"),
    ];

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ReadsPagesTextAndLinksInBothLayouts(bool modern)
    {
        var fixture = new PdfFixture();
        if (modern) fixture.Modern();
        fixture.AddPage(["Hello world", "second line of page one"], Hostile).AddPage(["The second page"], width: 300, height: 200, rotate: 90);
        using var reader = Open(fixture.Build());
        Assert.Equal(PdfLockState.Open, reader.Lock);
        Assert.Equal(2, reader.PageCount);
        Assert.Equal(612, reader.PageInfo(0)!.DisplayWidth);
        Assert.Equal(200, reader.PageInfo(1)!.DisplayWidth); // turned: width and height swap
        Assert.Equal(300, reader.PageInfo(1)!.DisplayHeight);
        Assert.Null(reader.PageInfo(2));

        Assert.Equal("Hello world\nsecond line of page one", reader.TextOf(0).Trim());
        Assert.Contains("The second page", reader.TextOf(1));
        Assert.Equal("", reader.TextOf(5));

        var links = reader.LinksOf(0);
        Assert.Equal(Hostile.Length, links.Count);
        Assert.Equal(new PdfLinkAction(PdfActionKind.Uri, "https://example.com/ok"), links[0].Action);
        Assert.Equal(PdfActionKind.Uri, links[1].Action.Kind);
        Assert.Equal("file:///C:/Windows/System32/calc.exe", links[1].Action.Address);
        Assert.Equal([PdfActionKind.Launch, PdfActionKind.JavaScript, PdfActionKind.GoToRemote, PdfActionKind.Named, PdfActionKind.GoTo],
            links.Skip(4).Select(l => l.Action.Kind));
        Assert.Equal(72, links[0].Left);
        Assert.Equal(172, links[0].Right);
        // of every link of the file only one opens
        Assert.Equal(["https://example.com/ok"], links.Select(l => PdfLinkPolicy.Decide(l.Action)).Where(d => d.Opens).Select(d => d.Url!.ToString()));
        Assert.Empty(reader.LinksOf(1));
    }

    [Fact]
    public void ScriptsInTheFileAreNeverRunAndNeverAskedFor()
    {
        using var reader = Open(new PdfFixture().ScriptsOnOpen().AddPage(["plain"], Hostile).Build());
        Assert.Equal(1, reader.PageCount);
        Assert.Equal("plain", reader.TextOf(0).Trim());
        // the open action and the page's /AA are not links: only link annotations are described
        Assert.Equal(Hostile.Length, reader.LinksOf(0).Count);
    }

    [Fact]
    public void ALockedFileNeedsItsPasswordAndNothingIsReadWithoutIt()
    {
        foreach (var aes in new[] { false, true })
        {
            var bytes = new PdfFixture().Locked("s3cret", aes).AddPage(["Top secret words"], [new(72, 600, 100, 20, "URI", "https://example.com/locked")]).Build();
            using (var none = Open(bytes))
            {
                Assert.Equal(PdfLockState.Locked, none.Lock);
                Assert.Equal(0, none.PageCount);
                Assert.Equal("", none.TextOf(0));
                Assert.Empty(none.LinksOf(0));
            }
            using (var wrong = Open(bytes, "wrong"))
                Assert.Equal(PdfLockState.Locked, wrong.Lock);
            using var right = Open(bytes, "s3cret");
            Assert.Equal(PdfLockState.Open, right.Lock);
            Assert.Equal(1, right.PageCount);
            Assert.Contains("Top secret words", right.TextOf(0));
            Assert.Equal("https://example.com/locked", right.LinksOf(0)[0].Action.Address);
        }
    }

    [Fact]
    public void AFileWithAnEmptyUserPasswordOpensByItself()
    {
        using var reader = Open(new PdfFixture().Locked("").AddPage(["no password needed"]).Build());
        Assert.Equal(PdfLockState.Open, reader.Lock);
        Assert.Contains("no password needed", reader.TextOf(0));
    }

    [Fact]
    public void ToUnicodeMapsDecodeACompositeFont()
    {
        // a Type0 font whose codes are two bytes, mapped by a bfchar and a bfrange
        var cmap = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap\n1 begincodespacerange <0000> <FFFF> endcodespacerange\n" +
                   "2 beginbfchar <0001> <0048> <0002> <0069> endbfchar\n1 beginbfrange <0003> <0005> <0061> endbfrange\nendcmap end end";
        var content = "BT /F1 12 Tf 72 700 Td <0001000200030004> Tj ET";
        var pdf = Raw(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            Stream("", content),
            "<< /Type /Font /Subtype /Type0 /BaseFont /X /Encoding /Identity-H /DescendantFonts [6 0 R] /ToUnicode 7 0 R >>",
            "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /X /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> >>",
            Stream("", cmap));
        using var reader = Open(pdf);
        Assert.Equal("Hiab", reader.TextOf(0).Trim());
    }

    [Fact]
    public void KerningAndNewBaselinesBecomeSpacesAndLines()
    {
        var content = "BT /F1 12 Tf 72 700 Td [(Hel) 20 (lo) -400 (wor) -30 (ld)] TJ 0 -14 Td (next line) Tj 60 0 Td (same line) Tj ET";
        var pdf = Raw(
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            Stream("", content), "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>");
        using var reader = Open(pdf);
        Assert.Equal("Hello world\nnext line same line", reader.TextOf(0).Trim());
    }

    [Fact]
    public void ManyPagesAreCountedWithoutReadingThemAll()
    {
        using var reader = Open(PdfFixture.Pages(2000));
        Assert.Equal(2000, reader.PageCount);
        Assert.Contains("Page 1999 of 2000", reader.TextOf(1998));
        Assert.Equal(1, PdfFind.Count(reader.TextOf(1999), "page 2000 of"));
    }

    // MARK: hostile files

    [Fact]
    public void DamagedFilesAreAnErrorNotACrash()
    {
        var good = new PdfFixture().AddPage(["x"]).Build();
        foreach (var bytes in new[]
                 {
                     Array.Empty<byte>(), "not a pdf at all"u8.ToArray(), good[..(good.Length / 2)], good[..20],
                     Encoding.Latin1.GetBytes("%PDF-1.7\nstartxref\n99999999\n%%EOF"),
                     Encoding.Latin1.GetBytes("%PDF-1.7\nstartxref\n9\n%%EOF"),
                     [.. good[..(good.Length - 40)], .. "startxref\n-5\n%%EOF"u8.ToArray()],
                 })
        {
            try
            {
                using var reader = Open(bytes);
                _ = reader.PageCount;
                _ = reader.TextOf(0);
                _ = reader.LinksOf(0);
            }
            catch (PdfException) { }
        }
    }

    [Fact]
    public void LoopsAndBombsAreBounded()
    {
        // a page tree that contains itself, an xref that points back at itself, a very deep array, a flate bomb
        var pdf = Raw(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 5 /Kids [2 0 R 2 0 R 3 0 R 5 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>",
            Stream("", "BT (x) Tj ET"),
            "<< /Type /Page /Parent 2 0 R /Annots [" + new string('[', 5000) + "] >>");
        using var reader = Open(pdf);
        Assert.NotNull(reader.PageInfo(0));
        Assert.Null(reader.PageInfo(1)); // the page whose dictionary nests 5,000 deep is not read
        Assert.Empty(reader.LinksOf(0));

        var bomb = new byte[200 * 1024 * 1024];
        using var squeezed = new MemoryStream();
        using (var z = new System.IO.Compression.ZLibStream(squeezed, System.IO.Compression.CompressionLevel.SmallestSize, true)) z.Write(bomb);
        var bombPdf = Raw(
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>",
            "<< /Length " + squeezed.Length + " /Filter /FlateDecode >>\nstream\n" + Encoding.Latin1.GetString(squeezed.ToArray()) + "\nendstream");
        using var bombReader = Open(bombPdf);
        Assert.Equal("", bombReader.TextOf(0));
        Assert.True(GC.GetTotalMemory(false) < 1_500_000_000);
    }

    [Fact]
    public void ACrossReferenceChainThatLoopsEnds()
    {
        var good = new PdfFixture().AddPage(["loop"]).Build();
        var text = Encoding.Latin1.GetString(good);
        var trailer = text.LastIndexOf("trailer", StringComparison.Ordinal);
        var start = text.LastIndexOf("startxref", StringComparison.Ordinal);
        var offset = text[(start + 10)..].Split('\n')[0];
        var looped = text[..trailer] + $"trailer\n<< /Size 99 /Root 1 0 R /Prev {offset} >>\nstartxref\n{offset}\n%%EOF\n";
        using var reader = Open(Encoding.Latin1.GetBytes(looped));
        Assert.Equal(1, reader.PageCount);
    }

    // MARK: helpers

    private static string Stream(string dict, string content) => $"<< /Length {content.Length} {dict} >>\nstream\n{content}\nendstream";

    /// <summary>A classic PDF of the objects 1…n, written as they are (hostile ones included).</summary>
    private static byte[] Raw(params string[] objects)
    {
        var output = new StringBuilder("%PDF-1.7\n");
        var offsets = new List<int>();
        for (var i = 0; i < objects.Length; i++)
        {
            offsets.Add(output.Length);
            output.Append($"{i + 1} 0 obj\n{objects[i]}\nendobj\n");
        }
        var start = output.Length;
        output.Append($"xref\n0 {objects.Length + 1}\n0000000000 65535 f \n");
        foreach (var offset in offsets) output.Append($"{offset:D10} 00000 n \n");
        output.Append($"trailer\n<< /Size {objects.Length + 1} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n");
        return Encoding.Latin1.GetBytes(output.ToString());
    }
}

public class PdfGeometryTests
{
    private static void Near((double, double, double, double) actual, double l, double t, double r, double b)
    {
        Assert.Equal(l, actual.Item1, 4);
        Assert.Equal(t, actual.Item2, 4);
        Assert.Equal(r, actual.Item3, 4);
        Assert.Equal(b, actual.Item4, 4);
    }

    [Fact]
    public void ALinkLandsWhereItIsDrawnWhateverTheTurn()
    {
        // a 200 x 100 page; a link in the top-left corner (x 0…20, y 80…100 in PDF space, y up)
        Near(PdfGeometry.ToDisplay(new PdfPageInfo(0, 0, 200, 100, 0), 0, 80, 20, 100), 0, 0, 0.1, 0.2);
        // turned 90 clockwise the top-left corner is the top-right one, and the page is 100 wide, 200 tall
        Near(PdfGeometry.ToDisplay(new PdfPageInfo(0, 0, 200, 100, 90), 0, 80, 20, 100), 0.8, 0, 1, 0.1);
        Near(PdfGeometry.ToDisplay(new PdfPageInfo(0, 0, 200, 100, 180), 0, 80, 20, 100), 0.9, 0.8, 1, 1);
        Near(PdfGeometry.ToDisplay(new PdfPageInfo(0, 0, 200, 100, 270), 0, 80, 20, 100), 0, 0.9, 0.2, 1);
        // a box that does not start at the origin, and a link half off the page
        Near(PdfGeometry.ToDisplay(new PdfPageInfo(50, 50, 250, 150, 0), 40, 40, 60, 60), 0, 0.9, 0.05, 1);
        Assert.Equal(2, PdfGeometry.ToDisplay(new PdfPageInfo(0, 0, 0, 0, 0), 0, 0, 1, 1).Item3 + 2);
    }
}
