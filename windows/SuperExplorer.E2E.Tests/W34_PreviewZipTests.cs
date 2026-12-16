using System.IO.Compression;
using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_34 · a ZIP in the preview pane: the table of contents as a tree, read from the central directory only; Extract here / Extract to… run w_30's commands.</summary>
public class W34_PreviewZipTests
{
    private static JsonElement Preview(AppState s) => s.Feature("preview");
    private static JsonElement Renderer(AppState s) => Preview(s).GetProperty("rendererState");
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(40);

    private static void MakeZip(string path, Action<ZipArchive> fill)
    {
        using var zip = ZipFile.Open(path, ZipArchiveMode.Create);
        fill(zip);
    }

    private static void Add(ZipArchive z, string name, string text)
    {
        using var w = new StreamWriter(z.CreateEntry(name).Open());
        w.Write(text);
    }

    private static async Task Show(SuperExplorerApp app, string path)
    {
        if (!Preview(await app.StateAsync()).GetProperty("shown").GetBoolean()) await app.CommandAsync("preview.toggle");
        await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
        await app.SelectAsync("entry:" + path);
        await app.WaitUntilStateAsync("the archive is listed", s => Preview(s).GetProperty("renderer").GetString() == "preview.archive" && Preview(s).GetProperty("title").GetString() == Path.GetFileName(path)
            && Renderer(s).TryGetProperty("state", out var st) && st.GetString() == "ready", Long);
    }

    [Fact]
    public async Task TheContentsAreATreeWithSizes_ReadFromTheDirectoryOnly_AndNothingIsExtracted()
    {
        using var fx = Fixture.Make();
        MakeZip(fx.At("site.zip"), z =>
        {
            Add(z, "site/index.html", "<html></html>");
            Add(z, "site/css/style.css", "body{}");
            Add(z, "site/css/print.css", "p{}");
            Add(z, "__MACOSX/site/._index.html", "junk");
            Add(z, "site/.DS_Store", "x");
        });
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            var before = Directory.GetFileSystemEntries(fx.Path).Length;
            await Show(app, fx.At("site.zip"));
            var r = Renderer(await app.StateAsync());
            Assert.Equal(4, r.GetProperty("files").GetInt32()); // __MACOSX is neither shown nor counted
            Assert.Equal(1, r.GetProperty("folders").GetInt32() >= 2 ? 1 : 0);
            Assert.False(r.GetProperty("truncated").GetBoolean());
            Assert.Equal("Inside the archive (not extracted)", r.GetProperty("header").GetString());
            var rows = r.GetProperty("rows").EnumerateArray().Select(x => x.GetProperty("name").GetString()).ToList();
            Assert.Contains("site", rows);
            Assert.DoesNotContain("__MACOSX", rows);
            Assert.Contains("index.html", rows); // a lone top folder is shown open
            Assert.Equal(before, Directory.GetFileSystemEntries(fx.Path).Length); // selecting extracted nothing
            Assert.NotNull(app.Element("preview.archive.extract-here"));
            Assert.NotNull(app.Element("preview.archive.extract-to"));
            app.Screenshot("w_34-zip-tree");
        });
    }

    [Fact]
    public async Task TenThousandEntriesAreShown_TheRestIsAndNMore()
    {
        using var fx = Fixture.Make();
        MakeZip(fx.At("many.zip"), z => { for (var i = 0; i < 10_050; i++) z.CreateEntry($"f{i:00000}.txt"); });
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app, fx.At("many.zip"));
            var r = Renderer(await app.StateAsync());
            Assert.Equal(10_000, r.GetProperty("files").GetInt32());
            Assert.Equal(50, r.GetProperty("more").GetInt32());
            Assert.True(r.GetProperty("truncated").GetBoolean());
            Assert.Contains("50 more", r.GetProperty("count").GetString() + r.GetProperty("detail").GetString());
        });
    }

    [Fact]
    public async Task TheButtonsRunExtractHereAndExtractTo_AndAHostileArchiveIsListedButRefused()
    {
        using var fx = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Target"] = Fixture.Dir });
        MakeZip(fx.At("pack.zip"), z => { Add(z, "pack/one.txt", "1"); Add(z, "pack/two.txt", "2"); });
        MakeZip(fx.At("evil.zip"), z => Add(z, "../outside.txt", "x"));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app, fx.At("pack.zip"));
            await app.ClickAsync("preview.archive.extract-here");
            await app.WaitUntilStateAsync("extracted", s => s.Feature("archives").GetProperty("jobs").GetArrayLength() >= 1 && Directory.Exists(fx.At("pack")), Long);
            Assert.Equal("2", File.ReadAllText(fx.At("pack/two.txt")));

            await Show(app, fx.At("pack.zip")); // Extract here selected the new folder: back to the archive
            File.WriteAllText(Path.Combine(app.UserData, "e2e-extract-pick.json"), JsonSerializer.Serialize(new { path = fx.At("Target") }));
            await app.ClickAsync("preview.archive.extract-to");
            await app.WaitUntilStateAsync("extracted to the folder", s => File.Exists(fx.At("Target/pack/one.txt")), Long);

            // a zip-slip archive still lists (only the directory is read); extracting is w_30's refusal
            await Show(app, fx.At("evil.zip"));
            Assert.Equal("ready", Renderer(await app.StateAsync()).GetProperty("state").GetString());
            Assert.False(File.Exists(Path.Combine(Path.GetDirectoryName(fx.Path)!, "outside.txt")));
        });
    }

    [Fact]
    public async Task ADamagedArchiveSaysSoInWords()
    {
        using var fx = Fixture.Make();
        File.WriteAllText(fx.At("broken.zip"), "this is not a zip file at all");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.CommandAsync("preview.toggle");
            await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
            await app.SelectAsync("entry:" + fx.At("broken.zip"));
            var s = await app.WaitUntilStateAsync("a message", st => Preview(st).TryGetProperty("rendererState", out var r) && r.ValueKind == JsonValueKind.Object
                && r.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String, Long);
            Assert.False(string.IsNullOrWhiteSpace(Renderer(s).GetProperty("message").GetString()));
        });
    }
}
