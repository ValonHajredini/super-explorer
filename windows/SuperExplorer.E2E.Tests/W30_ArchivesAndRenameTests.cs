using System.IO.Compression;
using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_30 · Compress, Extract here / to…, Rename many and Share. Fixtures only; the Recycle Bin and the clipboard are the app's own
/// files in E2E mode and the share window is never opened (the offer is recorded).
/// </summary>
public class W30_ArchivesAndRenameTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(60);

    private static string Row(string path) => "entry:" + path;

    private static async Task Run(SuperExplorerApp app, string command) => Assert.True(await app.CommandAsync(command), command + " did not run");

    private static async Task Select(SuperExplorerApp app, params string[] paths)
    {
        await app.WaitForElementAsync(Row(paths[0]));
        await app.SelectAsync(Row(paths[0]));
        foreach (var path in paths.Skip(1)) app.AddToSelection(Row(path));
        var names = paths.Select(Path.GetFileName).Order().ToList();
        await app.WaitUntilStateAsync("selected " + string.Join(", ", names), s => s.Pane.SelectedNames.Order().SequenceEqual(names));
    }

    private static JsonElement Archives(AppState s) => s.Feature("archives");

    private static Task JobsDone(SuperExplorerApp app, int count) =>
        app.WaitUntilStateAsync($"{count} archive jobs done", s => Archives(s).GetProperty("jobs").GetArrayLength() >= count
            && s.Feature("transfers").GetProperty("running").GetArrayLength() == 0, Long);

    private static List<string> Names(string folder) =>
        Directory.GetFileSystemEntries(folder).Select(p => Path.GetFileName(p)).Order().ToList();

    private static void MakeZip(string path, Action<ZipArchive> fill)
    {
        using var zip = ZipFile.Open(path, ZipArchiveMode.Create);
        fill(zip);
    }

    private static void Add(ZipArchive zip, string name, string text)
    {
        using var writer = new StreamWriter(zip.CreateEntry(name).Open());
        writer.Write(text);
    }

    [Fact]
    public async Task CompressMakesAZipNextToTheItemsNeverOverOneAndUndoTakesItBack()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["a.txt"] = "alpha", ["b.txt"] = "beta", ["Folder/inner.txt"] = "inner",
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("a.txt"));
            Assert.True((await app.MenuAsync(["File", "Compress “a.txt”"], perform: false)).Enabled);
            await Run(app, "file.compress");
            await JobsDone(app, 1);
            Assert.True(File.Exists(fixture.At("a.zip")));
            await app.WaitUntilStateAsync("the archive is selected", s => s.Pane.SelectedNames.SequenceEqual(["a.zip"]));

            await Select(app, fixture.At("a.txt"), fixture.At("Folder"));
            Assert.True((await app.MenuAsync(["File", "Compress 2 items"], perform: false)).Enabled);
            await Run(app, "file.compress");
            await JobsDone(app, 2);
            await Select(app, fixture.At("a.txt"), fixture.At("Folder"));
            await Run(app, "file.compress"); // the same two again: never over the first
            await JobsDone(app, 3);
            await app.WaitUntilStateAsync("the second archive", s => s.Pane.SelectedNames.SequenceEqual(["Archive (2).zip"]));
            Assert.True(File.Exists(fixture.At("Archive.zip")));
            using (var zip = ZipFile.OpenRead(fixture.At("Archive.zip")))
                Assert.Equal(new[] { "Folder/", "Folder/inner.txt", "a.txt" }, zip.Entries.Select(e => e.FullName).Order(StringComparer.Ordinal).ToArray());
            Assert.Equal(new[] { "Folder", "a.txt", "a.zip", "Archive (2).zip", "Archive.zip", "b.txt" }.Order().ToList(), Names(fixture.Path));
            app.Screenshot("w_30-compress");

            // the creating step is one Ctrl+Z
            await app.WaitUntilStateAsync("undo says so", s => s.Feature("undo").GetProperty("undoTitle").GetString() == "Undo Compress of “Archive (2).zip”");
            await Run(app, "edit.undo");
            await app.WaitUntilStateAsync("the last archive is gone", s => !File.Exists(fixture.At("Archive (2).zip")));
            Assert.True(File.Exists(fixture.At("Archive.zip")));
        });
    }

    [Fact]
    public async Task ExtractHereMakesOneNewFolderAndAHostileArchiveIsRefusedWhole()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["note.txt"] = "n" });
        MakeZip(fixture.At("site.zip"), z => { Add(z, "index.html", "<p>hi</p>"); Add(z, "css/site.css", "body{}"); });
        MakeZip(fixture.At("evil.zip"), z => { Add(z, "good/ok.txt", "fine"); Add(z, "../outside.txt", "evil"); });
        MakeZip(fixture.At("slash.zip"), z => Add(z, "C:\\Windows\\evil.txt", "evil"));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("site.zip"));
            Assert.True((await app.MenuAsync(["File", "Extract here"], perform: false)).Enabled);
            await Run(app, "archive.extract-here");
            await JobsDone(app, 1);
            Assert.Equal("<p>hi</p>", File.ReadAllText(fixture.At("site/index.html")));
            Assert.Equal("body{}", File.ReadAllText(fixture.At("site/css/site.css")));
            await app.WaitUntilStateAsync("the new folder is selected", s => s.Pane.SelectedNames.SequenceEqual(["site"]));
            await Select(app, fixture.At("site.zip"));
            await Run(app, "archive.extract-here");
            await JobsDone(app, 2);
            Assert.True(Directory.Exists(fixture.At("site (2)")));
            app.Screenshot("w_30-extract");

            // a hostile archive: refused whole, in words, and nothing is made anywhere
            var before = Names(fixture.Path);
            await Select(app, fixture.At("evil.zip"));
            await Run(app, "archive.extract-here");
            await app.WaitForElementAsync("dialog");
            await JobsDone(app, 3);
            var job = Archives(await app.StateAsync()).GetProperty("jobs").EnumerateArray().Last();
            Assert.Contains("outside the folder", job.GetProperty("failure").GetString());
            Assert.Equal(JsonValueKind.Null, job.GetProperty("result").ValueKind);
            await app.PressInDialogAsync("OK");
            Assert.Equal(before, Names(fixture.Path));
            Assert.False(File.Exists(Path.Combine(Path.GetDirectoryName(fixture.Path)!, "outside.txt")));

            await Select(app, fixture.At("slash.zip"));
            await Run(app, "archive.extract-here");
            await app.WaitForElementAsync("dialog");
            await app.PressInDialogAsync("OK");
            Assert.Equal(before, Names(fixture.Path));
            app.Screenshot("w_30-hostile-archive");

            // Ctrl+Z takes the folder made by the first extraction (the last step still standing) to the Bin
            await Run(app, "edit.undo");
        });
    }

    [Fact]
    public async Task ExtractToAsksForAFolderAndAFolderlessAnswerDoesNothing()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Target"] = Fixture.Dir });
        MakeZip(fixture.At("pack.zip"), z => { Add(z, "pack/one.txt", "1"); Add(z, "pack/two.txt", "2"); });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("pack.zip"));
            await Run(app, "archive.extract-to"); // no answer in the picker's file: cancelled
            await app.WaitUntilStateAsync("the picker was asked", s => Archives(s).GetProperty("pickerAsked").GetInt32() == 1);
            Assert.False(Directory.Exists(fixture.At("pack")));
            File.WriteAllText(Path.Combine(app.UserData, "e2e-extract-pick.json"), JsonSerializer.Serialize(new { path = fixture.At("Target") }));
            await Run(app, "archive.extract-to");
            await JobsDone(app, 1);
            Assert.Equal("2", File.ReadAllText(fixture.At("Target/pack/two.txt")));
            Assert.False(Directory.Exists(fixture.At("pack")));
        });
    }

    [Fact]
    public async Task ACancelledExtractionLeavesNothingBehind()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Target"] = Fixture.Dir });
        var big = new byte[4 << 20];
        new Random(3).NextBytes(big);
        MakeZip(fixture.At("big.zip"), z =>
        {
            foreach (var name in new[] { "big/a.bin", "big/b.bin" })
            {
                using var s = z.CreateEntry(name, CompressionLevel.NoCompression).Open();
                s.Write(big);
            }
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("big.zip"));
            await Run(app, "archive.extract-here");
            await app.WaitUntilStateAsync("the ring", s => s.Feature("transfers").GetProperty("running").GetArrayLength() == 1
                && s.Feature("transfers").GetProperty("running")[0].GetProperty("bytesDone").GetInt64() > (1 << 20), Long);
            await app.InvokeAsync("toolbar.transfers");
            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(8);
            while (app.Element("transfers.cancel:0") == null && DateTime.UtcNow < deadline)
            {
                await app.CommandAsync("transfers.show");
                await Task.Delay(250);
            }
            await app.InvokeAsync("transfers.cancel:0");
            await JobsDone(app, 1);
            var job = Archives(await app.StateAsync()).GetProperty("jobs").EnumerateArray().Last();
            Assert.True(job.GetProperty("cancelled").GetBoolean());
            Assert.Equal(new[] { "Target", "big.zip" }.Order().ToList(), Names(fixture.Path));
            Assert.Empty(Directory.GetFileSystemEntries(fixture.At("Target")));
            Assert.Null(app.Element("dialog")); // a cancel is not a failure
        }, env: new Dictionary<string, string> { ["SE_COPY_THROTTLE_MS"] = "250" });
    }

    [Fact]
    public async Task RenamingSeveralItemsPreviewsFlagsProblemsAndIsOneUndoStep()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["IMG_1.jpg"] = "1", ["IMG_2.jpg"] = "2", ["IMG_3.jpg"] = "3", ["Holiday_1.jpg"] = "taken",
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("IMG_1.jpg"), fixture.At("IMG_2.jpg"), fixture.At("IMG_3.jpg"));
            await Run(app, "file.rename");
            JsonElement Sheet(AppState s) => s.Feature("batchrename");
            await app.WaitUntilStateAsync("the sheet is open", s => Sheet(s).ValueKind == JsonValueKind.Object);
            await app.WaitForElementAsync("rename.find");

            // a name that is taken is flagged and Rename stays dimmed
            app.SetText("rename.find", "IMG");
            app.SetText("rename.replace-with", "Holiday");
            var state = await app.WaitUntilStateAsync("a problem is flagged", s =>
                Sheet(s).GetProperty("rows").EnumerateArray().Any(r => r.GetProperty("problem").GetString() == "taken"));
            Assert.False(Sheet(state).GetProperty("canRename").GetBoolean());
            Assert.Equal("Holiday_1.jpg", Sheet(state).GetProperty("rows")[0].GetProperty("newName").GetString());
            Assert.Contains("already exists", Sheet(state).GetProperty("rows")[0].GetProperty("message").GetString());
            app.Screenshot("w_30-rename-problem");

            // a way that works: the series shifts and the preview shows it
            app.SetText("rename.replace-with", "Trip");
            state = await app.WaitUntilStateAsync("the preview is clean", s => Sheet(s).GetProperty("canRename").GetBoolean());
            Assert.Equal(["Trip_1.jpg", "Trip_2.jpg", "Trip_3.jpg"],
                Sheet(state).GetProperty("rows").EnumerateArray().Select(r => r.GetProperty("newName").GetString()).ToList());
            app.Screenshot("w_30-rename-many");
            await app.PressInDialogAsync("Rename");

            await app.WaitUntilStateAsync("renamed", s => s.Pane.SelectedNames.Order().SequenceEqual(["Trip_1.jpg", "Trip_2.jpg", "Trip_3.jpg"]));
            Assert.Equal(["Holiday_1.jpg", "Trip_1.jpg", "Trip_2.jpg", "Trip_3.jpg"], Names(fixture.Path));
            Assert.Equal("2", File.ReadAllText(fixture.At("Trip_2.jpg")));

            // ONE undo step takes all three back
            await app.WaitUntilStateAsync("one rename step", s => s.Feature("undo").GetProperty("undoTitle").GetString() == "Undo Rename of 3 items"
                && !s.Feature("undo").GetProperty("busy").GetBoolean());
            await Run(app, "edit.undo");
            await app.WaitUntilStateAsync("all back", s => Names(fixture.Path).SequenceEqual(["Holiday_1.jpg", "IMG_1.jpg", "IMG_2.jpg", "IMG_3.jpg"]));
            await app.WaitUntilStateAsync("nothing left to undo from it", s => s.Feature("undo").GetProperty("redoTitle").GetString() == "Redo Rename of 3 items");
        });
    }

    [Fact]
    public async Task ASeriesCanBeNumberedAndShiftedOverItself()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["p1.txt"] = "1", ["p2.txt"] = "2" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("p1.txt"), fixture.At("p2.txt"));
            await Run(app, "file.rename");
            await app.WaitForElementAsync("rename.find");
            await app.SendAsync("batchrename.e2e-mode", new Dictionary<string, object?> { ["mode"] = "format" });
            await app.WaitForElementAsync("rename.custom-name");
            app.SetText("rename.custom-name", "p");
            app.SetText("rename.start", "2");
            await app.WaitUntilStateAsync("the series is clean", s =>
            {
                var sheet = s.Feature("batchrename");
                return sheet.ValueKind == JsonValueKind.Object && sheet.GetProperty("mode").GetString() == "format"
                    && sheet.GetProperty("canRename").GetBoolean()
                    && sheet.GetProperty("rows").EnumerateArray().Select(r => r.GetProperty("newName").GetString()).SequenceEqual(["p 2.txt", "p 3.txt"]);
            });
            await app.PressInDialogAsync("Rename");
            await app.WaitUntilStateAsync("shifted", s => s.Pane.SelectedNames.Order().SequenceEqual(["p 2.txt", "p 3.txt"]));
            Assert.Equal("1", File.ReadAllText(fixture.At("p 2.txt")));
            Assert.Equal("2", File.ReadAllText(fixture.At("p 3.txt")));
        });
    }

    [Fact]
    public async Task ShareOffersTheSelectedFilesAndNeverSendsAnythingInATest()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "a", ["b.txt"] = "b", ["Folder"] = Fixture.Dir });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, fixture.At("a.txt"), fixture.At("b.txt"));
            Assert.True((await app.MenuAsync(["File", "Share"], perform: false)).Enabled);
            await Run(app, "file.share");
            var state = await app.WaitUntilStateAsync("the offer is recorded", s => s.Feature("share").GetProperty("offers").GetArrayLength() == 1);
            Assert.Equal([fixture.At("a.txt"), fixture.At("b.txt")],
                state.Feature("share").GetProperty("offers")[0].EnumerateArray().Select(p => p.GetString()).Order().ToList());
            Assert.Equal(0, state.Feature("share").GetProperty("shown").GetInt32());

            // a folder can't be shared: the line is dimmed
            await Select(app, fixture.At("Folder"));
            Assert.False((await app.MenuAsync(["File", "Share"], perform: false)).Enabled);
        });
    }
}
