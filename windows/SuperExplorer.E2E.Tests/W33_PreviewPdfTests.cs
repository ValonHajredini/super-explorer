using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_33 · PDFs in the preview pane. Fixture folders only; the PDFs are written byte by byte by <see cref="PdfFixture"/> (the hostile ones
/// too). Everything runs through commands and UI Automation except the one real click on a link and the typing of a password, so a test
/// needs the window in front only for those.
/// </summary>
public class W33_PreviewPdfTests(ITestOutputHelper output)
{
    private static JsonElement Preview(AppState state) => state.Feature("preview");
    private static JsonElement Renderer(AppState state) => Preview(state).GetProperty("rendererState");
    private static string? Str(JsonElement e, string name) => e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;
    private static JsonElement Find(AppState state) => Renderer(state).GetProperty("find");

    private static async Task Show(SuperExplorerApp app)
    {
        await app.CommandAsync("preview.toggle");
        await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
    }

    private static async Task<AppState> Open(SuperExplorerApp app, Fixture fx, string name)
    {
        await app.SelectAsync("entry:" + fx.At(name));
        return await app.WaitUntilStateAsync($"{name} is up", s => Str(Preview(s), "renderer") == "preview.pdf" && Str(Preview(s), "title") == name && Str(Renderer(s), "state") is "loaded" or "locked" or "failed");
    }

    private static byte[] Document(int pages, Func<int, string[]>? lines = null)
    {
        var fixture = new PdfFixture();
        for (var i = 1; i <= pages; i++) fixture.AddPage(lines?.Invoke(i) ?? [$"Chapter {i}", "ordinary text"]);
        return fixture.Build();
    }

    [Fact]
    public async Task PagesScrollAndZoom()
    {
        using var fx = Fixture.Make();
        fx.Write("report.pdf", Document(12));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "report.pdf");
            Assert.Equal("loaded", Str(Renderer(state), "state"));
            Assert.Equal(12, Renderer(state).GetProperty("pageCount").GetInt32());
            Assert.Equal("Page 1 of 12", Str(Renderer(state), "pageLabel"));
            state = await app.WaitUntilStateAsync("page one is drawn", s => Renderer(s).GetProperty("renderedPages").GetInt32() >= 1);
            Assert.Contains(Preview(state).GetProperty("rows").EnumerateArray(), r => r.GetProperty("label").GetString() == "Pages" && r.GetProperty("value").GetString() == "12");
            app.Screenshot("w_33-preview-pdf");

            await app.CommandAsync("preview.pdf.next-page");
            state = await app.WaitUntilStateAsync("page 2", s => Str(Renderer(s), "pageLabel") == "Page 2 of 12");
            await app.CommandAsync("preview.pdf.next-page");
            state = await app.WaitUntilStateAsync("page 3", s => Str(Renderer(s), "pageLabel") == "Page 3 of 12");
            await app.CommandAsync("preview.pdf.previous-page");
            await app.WaitUntilStateAsync("page 2 again", s => Str(Renderer(s), "pageLabel") == "Page 2 of 12");
            // the label changes the moment the jump is asked for; the scroll it starts reports back a little later and may move the
            // page once more (under load). The button counts from the page the view is on, so let the view settle first.
            var settled = DateTime.UtcNow + TimeSpan.FromSeconds(8);
            for (var quiet = 0; quiet < 2 && DateTime.UtcNow < settled;)
            {
                await Task.Delay(300);
                quiet = Str(Renderer(await app.StateAsync()), "pageLabel") == "Page 2 of 12" ? quiet + 1 : 0;
            }
            await app.InvokeAsync("preview.pdf.next-page");
            await app.WaitUntilStateAsync("page 3 by the button", s => Str(Renderer(s), "pageLabel") == "Page 3 of 12");
            // the pages near the view exist, not all twelve
            state = await app.StateAsync();
            Assert.Contains(3, Renderer(state).GetProperty("realizedPages").EnumerateArray().Select(e => e.GetInt32()));

            var fit = Renderer(state).GetProperty("zoomScale").GetDouble();
            await app.CommandAsync("preview.zoom-in");
            state = await app.WaitUntilStateAsync("zoomed in", s => Renderer(s).GetProperty("zoomPercent").ValueKind == JsonValueKind.Number);
            var percent = Renderer(state).GetProperty("zoomPercent").GetDouble();
            Assert.True(percent % 25 == 0);
            await app.CommandAsync("preview.zoom-out");
            state = await app.WaitUntilStateAsync("zoomed out", s => Renderer(s).GetProperty("zoomPercent").GetDouble() < percent);
            await app.CommandAsync("preview.zoom-actual");
            state = await app.WaitUntilStateAsync("100 %", s => Renderer(s).GetProperty("zoomPercent").ValueKind == JsonValueKind.Number && Renderer(s).GetProperty("zoomPercent").GetDouble() == 100);
            Assert.Equal("100%", Str(Renderer(state), "zoomLabel"));
            await app.CommandAsync("preview.zoom-fit");
            state = await app.WaitUntilStateAsync("fit", s => Renderer(s).GetProperty("fit").GetBoolean());
            Assert.Equal(fit, Renderer(state).GetProperty("zoomScale").GetDouble(), 2);
            Assert.Equal("Fit", Str(Renderer(state), "zoomLabel"));
            // the page on show is still the one the reader was on
            Assert.StartsWith("Page 3", Str(Renderer(state), "pageLabel"));
        });
    }

    [Fact]
    public async Task FindCountsMatchesAndStepsThroughThem()
    {
        using var fx = Fixture.Make();
        fx.Write("book.pdf", Document(6, i => i switch
        {
            2 => ["The Needle and another needle"],
            5 => ["a Needle on its own", "Résumé of the café"],
            _ => ["haystack " + i],
        }));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await Open(app, fx, "book.pdf");
            await app.CommandAsync("preview.pdf.find");
            await app.WaitForElementAsync("preview.pdf.find.field");
            app.SetText("preview.pdf.find.field", "needle");
            var state = await app.WaitUntilStateAsync("three matches", s => Find(s).GetProperty("label").GetString() == "1 of 3" && !Find(s).GetProperty("searching").GetBoolean());
            Assert.Equal(2, Find(state).GetProperty("currentPage").GetInt32());
            Assert.Equal("1 of 3", app.Element("preview.pdf.find.count")!.Name ?? app.Value("preview.pdf.find.count"));
            await app.CommandAsync("preview.pdf.find-next");
            state = await app.WaitUntilStateAsync("match 2", s => Find(s).GetProperty("label").GetString() == "2 of 3");
            Assert.Equal(2, Find(state).GetProperty("currentPage").GetInt32());
            await app.CommandAsync("preview.pdf.find-next");
            state = await app.WaitUntilStateAsync("match 3 on page 5", s => Find(s).GetProperty("label").GetString() == "3 of 3" && Str(Renderer(s), "pageLabel") == "Page 5 of 6");
            await app.CommandAsync("preview.pdf.find-next");
            await app.WaitUntilStateAsync("wraps to 1", s => Find(s).GetProperty("label").GetString() == "1 of 3");
            await app.CommandAsync("preview.pdf.find-previous");
            await app.WaitUntilStateAsync("back to 3", s => Find(s).GetProperty("label").GetString() == "3 of 3");
            app.Screenshot("w_33-pdf-find");

            // case and accents do not matter; nothing found says so
            app.SetText("preview.pdf.find.field", "RESUME");
            await app.WaitUntilStateAsync("accents folded", s => Find(s).GetProperty("label").GetString() == "1 of 1");
            app.SetText("preview.pdf.find.field", "zebra");
            await app.WaitUntilStateAsync("none", s => Find(s).GetProperty("label").GetString() == "No matches");
            app.SetText("preview.pdf.find.field", "");
            var cleared = await app.WaitUntilStateAsync("cleared", s => Find(s).GetProperty("label").GetString() == "");
            Assert.Equal(0, Find(cleared).GetProperty("count").GetInt32());
        });
    }

    [Fact]
    public async Task FindStopsCountingAtTwoThousand()
    {
        using var fx = Fixture.Make();
        // 30 pages of 100 lines that each hold the word: 3,000 matches
        fx.Write("many.pdf", Document(30, _ => Enumerable.Range(0, 100).Select(n => $"the line {n}").ToArray()));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await Open(app, fx, "many.pdf");
            await app.CommandAsync("preview.pdf.find");
            await app.WaitForElementAsync("preview.pdf.find.field");
            app.SetText("preview.pdf.find.field", "the line");
            var state = await app.WaitUntilStateAsync("capped", s => Find(s).GetProperty("capped").GetBoolean() && !Find(s).GetProperty("searching").GetBoolean());
            Assert.Equal(2000, Find(state).GetProperty("count").GetInt32());
            Assert.Equal("1 of 2000+", Find(state).GetProperty("label").GetString());
        });
    }

    [Fact]
    public async Task ALockedFileAsksForItsPasswordAndNeverKeepsIt()
    {
        const string password = "s3cr3t-w33-pw";
        using var fx = Fixture.Make();
        fx.Write("locked.pdf", new PdfFixture().Locked(password).AddPage(["Top secret words"]).AddPage(["more"]).Build());
        fx.Write("other.pdf", Document(2));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "locked.pdf");
            Assert.Equal("locked", Str(Renderer(state), "state"));
            Assert.NotNull(app.Element("preview.pdf.password"));
            app.Screenshot("w_33-pdf-locked");

            // a wrong password says so and keeps asking; nothing of the file shows
            await app.TypeAsync("not-it");
            await app.InvokeAsync("preview.pdf.unlock");
            state = await app.WaitUntilStateAsync("wrong", s => Str(Renderer(s), "lockError") == "That password isn’t right.");
            Assert.Equal("locked", Str(Renderer(state), "state"));
            Assert.Equal(0, Renderer(state).GetProperty("pageCount").GetInt32());

            await app.TypeAsync(password);
            await app.InvokeAsync("preview.pdf.unlock");
            state = await app.WaitUntilStateAsync("unlocked", s => Str(Renderer(s), "state") == "loaded");
            Assert.Equal(2, Renderer(state).GetProperty("pageCount").GetInt32());
            await app.CommandAsync("preview.pdf.find");
            await app.WaitForElementAsync("preview.pdf.find.field");
            app.SetText("preview.pdf.find.field", "secret");
            await app.WaitUntilStateAsync("text of a locked file is searchable once unlocked", s => Find(s).GetProperty("label").GetString() == "1 of 1");

            // the password is nowhere: not in the state, not in the log, not in a file the app wrote
            var all = string.Join("\n", (await app.StateAsync()).Features.Values.Select(v => v.ToString()));
            Assert.DoesNotContain(password, all);
            Assert.DoesNotContain("not-it", all);
            Assert.DoesNotContain(password, string.Join("\n", app.LogLines()));
            foreach (var file in Directory.EnumerateFiles(app.UserData, "*", SearchOption.AllDirectories))
            {
                try { Assert.DoesNotContain(password, File.ReadAllText(file)); }
                catch (IOException) { }
            }

            // choosing another file and coming back asks again
            await app.SelectAsync("entry:" + fx.At("other.pdf"));
            await app.WaitUntilStateAsync("the other file", s => Str(Renderer(s), "state") == "loaded" && Renderer(s).GetProperty("pageCount").GetInt32() == 2);
            state = await Open(app, fx, "locked.pdf");
            Assert.Equal("locked", Str(Renderer(state), "state"));
        });
    }

    [Fact]
    public async Task AnAesLockedFileOpensToo()
    {
        using var fx = Fixture.Make();
        fx.Write("aes.pdf", new PdfFixture().Locked("abc", useAes: true).AddPage(["Encrypted with AES words"]).Build());
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "aes.pdf");
            Assert.Equal("locked", Str(Renderer(state), "state"));
            await app.TypeAsync("abc");
            await app.InvokeAsync("preview.pdf.unlock");
            await app.WaitUntilStateAsync("unlocked", s => Str(Renderer(s), "state") == "loaded");
            await app.CommandAsync("preview.pdf.find");
            await app.WaitForElementAsync("preview.pdf.find.field");
            app.SetText("preview.pdf.find.field", "aes words");
            await app.WaitUntilStateAsync("found", s => Find(s).GetProperty("label").GetString() == "1 of 1");
        });
    }

    private static readonly PdfFixture.Link[] Links =
    [
        new(72, 640, 160, 24, "URI", "https://example.com/welcome"),
        new(72, 600, 160, 24, "URI", "file:///C:/Windows/System32/calc.exe"),
        new(72, 560, 160, 24, "URI", "javascript:alert(1)"),
        new(72, 520, 160, 24, "URI", "https://apple.com@evil.example/"),
        new(72, 480, 160, 24, "Launch", "cmd.exe"),
        new(72, 440, 160, 24, "JavaScript", "app.launchURL('https://evil.example')"),
        new(72, 400, 160, 24, "GoToR", "other.pdf"),
        new(72, 360, 160, 24, "Named"),
        new(72, 320, 160, 24, "GoTo"),
        new(72, 280, 160, 24, "URI", "mailto:someone@example.com"),
        new(72, 240, 160, 24, "URI", "https://example.com/" + new string('a', 9000)),
        new(72, 200, 160, 24, "URI", "ms-settings:privacy"),
    ];

    [Fact]
    public async Task OnlyACheckedWebLinkOpensAndOnlyOnAClick()
    {
        using var fx = Fixture.Make();
        fx.Write("hostile.pdf", new PdfFixture().ScriptsOnOpen().AddPage(["Links"], Links).AddPage(["second"]).Build());
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "hostile.pdf");
            // a document whose open action and page actions would run scripts: nothing ran, nothing opened, nothing was blocked either
            state = await app.WaitUntilStateAsync("the links are there", s => Renderer(s).GetProperty("links").EnumerateArray().Any(l => l.GetProperty("page").GetInt32() == 1 && l.GetProperty("count").GetInt32() == Links.Length));
            Assert.Empty(Renderer(state).GetProperty("openedLinks").EnumerateArray());
            Assert.Equal(0, Renderer(state).GetProperty("blockedActions").GetInt32());
            app.Screenshot("w_33-pdf-links");

            // a real click on the one good link, where it is drawn: it opens (recorded: a test never starts a browser)
            await app.ClickAsync("preview.pdf.link:1:1");
            state = await app.WaitUntilStateAsync("the good link opened", s => Renderer(s).GetProperty("openedLinks").GetArrayLength() == 1);
            Assert.Equal("https://example.com/welcome", Renderer(state).GetProperty("openedLinks")[0].GetString());
            Assert.Equal(0, Renderer(state).GetProperty("blockedActions").GetInt32());

            // every other link of the page: activated one by one, none opens, each is counted
            for (var n = 2; n <= Links.Length; n++)
            {
                await app.InvokeAsync($"preview.pdf.link:1:{n}");
                var wanted = n - 1;
                state = await app.WaitUntilStateAsync($"link {n} blocked", s => Renderer(s).GetProperty("blockedActions").GetInt32() == wanted);
                Assert.Equal(1, Renderer(state).GetProperty("openedLinks").GetArrayLength());
            }
            var blocked = Renderer(state).GetProperty("blocked").EnumerateArray().Select(b => Str(b, "kind")).ToList();
            Assert.Equal(["Uri", "Uri", "Uri", "Launch", "JavaScript", "GoToRemote", "Named", "GoTo", "Uri", "Uri", "Uri"], blocked);

            // nothing the pane could do to a file ran, and the log has no "open <path>" for the links
            var recorded = state.Feature("preview.recorded");
            Assert.Empty(recorded.GetProperty("revealed").EnumerateArray());
            Assert.Empty(recorded.GetProperty("openWith").EnumerateArray());
            Assert.DoesNotContain(app.LogLines(), l => l.Contains("calc.exe") && l.Contains("open ") && !l.Contains("blocked"));
            Assert.DoesNotContain(app.LogLines(), l => l.Contains("open ") && l.Contains("evil"));
            Assert.Equal(["pdf link open https://example.com/welcome"], app.LogLines().Where(l => l.Contains("pdf link open")).Select(l => l[l.IndexOf("pdf link open", StringComparison.Ordinal)..]).ToList());
        });
    }

    [Fact]
    public async Task ADamagedPdfSaysSoAndABigOneOpensQuickly()
    {
        using var fx = Fixture.Make();
        var good = Document(2);
        fx.Write("damaged.pdf", good[..(good.Length / 2)]);
        fx.Write("notpdf.pdf", "this is not a PDF at all");
        fx.Write("big.pdf", PdfFixture.Pages(2000));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "damaged.pdf");
            Assert.Equal("failed", Str(Renderer(state), "state"));
            Assert.Equal("This PDF can’t be shown. It may be damaged or unsupported.", Str(Renderer(state), "message"));
            state = await Open(app, fx, "notpdf.pdf");
            Assert.Equal("This PDF can’t be shown. It may be damaged or unsupported.", Str(Renderer(state), "message"));
            Assert.Equal("failed", Str(Renderer(state), "state"));

            state = await Open(app, fx, "big.pdf");
            Assert.Equal("loaded", Str(Renderer(state), "state"));
            Assert.Equal(2000, Renderer(state).GetProperty("pageCount").GetInt32());
            output.WriteLine($"2,000 pages opened in {Renderer(state).GetProperty("openMilliseconds")} ms");
            Assert.True(Renderer(state).GetProperty("openMilliseconds").GetInt32() < 3000);
            Assert.True(Renderer(state).GetProperty("realizedPages").GetArrayLength() < 20); // never one view per page

            await app.SendAsync("preview.pdf.e2e-goto", new Dictionary<string, object?> { ["page"] = 1999 });
            state = await app.WaitUntilStateAsync("page 1999", s => Str(Renderer(s), "pageLabel") == "Page 1999 of 2000" || Str(Renderer(s), "pageLabel") == "Page 2000 of 2000");
            state = await app.WaitUntilStateAsync("it is drawn", s => Renderer(s).GetProperty("renderedPages").GetInt32() >= 1);
            Assert.True(Renderer(state).GetProperty("realizedPages").GetArrayLength() < 20);

            // finding in 2,000 pages
            await app.CommandAsync("preview.pdf.find");
            await app.WaitForElementAsync("preview.pdf.find.field");
            app.SetText("preview.pdf.find.field", "page 1500 of");
            await app.WaitUntilStateAsync("found on page 1500", s => Find(s).GetProperty("label").GetString() == "1 of 1" && Str(Renderer(s), "pageLabel") == "Page 1500 of 2000");
        });
    }

    [Fact]
    public async Task AFileOverFortyEightMegabytesIsReadFromDiskNeverWhole()
    {
        using var fx = Fixture.Make();
        fx.Write("huge.pdf", new PdfFixture().Pad(50L << 20).AddPage(["Page of a big file"]).AddPage(["second page"]).Build());
        fx.Write("small.pdf", Document(1));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "small.pdf");
            Assert.True(Renderer(state).GetProperty("inMemory").GetBoolean());
            state = await Open(app, fx, "huge.pdf");
            Assert.Equal("loaded", Str(Renderer(state), "state"));
            Assert.False(Renderer(state).GetProperty("inMemory").GetBoolean());
            Assert.Equal(2, Renderer(state).GetProperty("pageCount").GetInt32());
            await app.WaitUntilStateAsync("drawn", s => Renderer(s).GetProperty("renderedPages").GetInt32() >= 1);
            await app.CommandAsync("preview.pdf.find");
            await app.WaitForElementAsync("preview.pdf.find.field");
            app.SetText("preview.pdf.find.field", "second page");
            await app.WaitUntilStateAsync("found in a file read page by page", s => Find(s).GetProperty("label").GetString() == "1 of 1");
        });
    }

    [Fact]
    public async Task ArrowingFastThroughManyPdfsOpensOnlyWhatIsNeeded()
    {
        using var fx = Fixture.Make();
        var one = Document(2);
        for (var i = 0; i < 60; i++) File.WriteAllBytes(fx.At($"d{i:D3}.pdf"), one);
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await app.SelectAsync("entry:" + fx.At("d000.pdf"));
            await app.WaitUntilStateAsync("first opened", s => s.Feature("preview-pdf").GetProperty("opened").GetInt32() >= 1);
            for (var i = 0; i < 30; i++) await app.KeyAsync("down");
            var state = await app.WaitUntilStateAsync("settled on the last one", s =>
                Str(Preview(s), "title") == "d030.pdf" && Str(Renderer(s), "state") == "loaded" && s.Feature("preview-pdf").GetProperty("inFlight").GetInt32() == 0);
            var stats = state.Feature("preview-pdf");
            output.WriteLine(stats.ToString());
            Assert.True(stats.GetProperty("peakInFlight").GetInt32() <= 2);
            Assert.Equal(1, stats.GetProperty("liveRenderers").GetInt32());
        }, env: new Dictionary<string, string> { ["SE_PREVIEW_DELAY_MS"] = "150" });
    }
}
