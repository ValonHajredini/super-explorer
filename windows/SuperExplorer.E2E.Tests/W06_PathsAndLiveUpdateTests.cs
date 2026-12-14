using System.Diagnostics;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_06 · Windows paths and names done right, and the list follows the disk.</summary>
public class W06_PathsAndLiveUpdateTests
{
    private static bool Lists(IReadOnlyList<UIElement> elements, params string[] names) => elements.EntryNames().SequenceEqual(names);

    [Fact]
    public async Task TheListFollowsTheDisk()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["keep.txt"] = "x" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitUntilAsync("the folder", e => Lists(e, "keep.txt"));

            fixture.Write("made outside.txt", "new");
            var elements = await app.WaitUntilAsync("the new file", e => Lists(e, "keep.txt", "made outside.txt"), TimeSpan.FromSeconds(3));
            Assert.Equal("2 items", elements.Text("status.item-count"));

            File.Move(fixture.At("made outside.txt"), fixture.At("renamed outside.txt"));
            await app.WaitUntilAsync("the new name", e => Lists(e, "keep.txt", "renamed outside.txt"), TimeSpan.FromSeconds(3));

            File.Delete(fixture.At("renamed outside.txt"));
            await app.WaitUntilAsync("it gone", e => Lists(e, "keep.txt"), TimeSpan.FromSeconds(3));
        });
    }

    [Fact]
    public async Task ShortcutsAndJunctionsOpenTheirFolderAndABrokenOneSaysSo()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Photos/beach.jpg"] = "x",
            ["Old"] = Fixture.Dir,
            ["Links/notes.txt"] = "n",
        });
        Shortcut(fixture.At("Links/to Photos.lnk"), fixture.At("Photos"));
        Shortcut(fixture.At("Links/to Old.lnk"), fixture.At("Old"));
        Junction(fixture.At("Links/junction"), fixture.At("Photos"));
        Directory.Delete(fixture.At("Old"));
        try
        {
            await SuperExplorerApp.WithAppAsync(fixture.At("Links"), async app =>
            {
                string[] links = ["junction", "notes.txt", "to Old.lnk", "to Photos.lnk"];
                await app.WaitUntilAsync("the links", e => Lists(e, links));
                await Task.Delay(500); // the icons arrive after the rows, and nothing in the UI tree says when
                app.Screenshot("w_06-links");

                await app.InvokeAsync("entry:" + fixture.At("Links/to Old.lnk"));
                await app.WaitUntilAsync("the sentence", _ => app.LogLines().Any(l => l.StartsWith("told: “to Old.lnk” can’t be opened.")));
            });

            await SuperExplorerApp.WithAppAsync(fixture.At("Links"), async app =>
            {
                await app.InvokeAsync("entry:" + fixture.At("Links/to Photos.lnk"));
                await app.WaitUntilAsync("the shortcut's folder", e => Lists(e, "beach.jpg"));
            });

            await SuperExplorerApp.WithAppAsync(fixture.At("Links"), async app =>
            {
                await app.InvokeAsync("entry:" + fixture.At("Links/junction"));
                await app.WaitUntilAsync("the junction's folder", e => e.WithId("entry:" + fixture.At("Photos/beach.jpg")) != null);
            });
        }
        finally
        {
            Directory.Delete(fixture.At("Links/junction")); // the link alone
        }
    }

    [Fact]
    public async Task AFolderPastTheClassicPathLimitListsAndItsFilesOpen()
    {
        using var fixture = Fixture.Make();
        var deep = string.Join('/', Enumerable.Range(0, 8).Select(i => new string((char)('a' + i), 40)));
        fixture.Write(deep + "/deep.txt", "x");
        var file = fixture.At(deep + "/deep.txt");
        Assert.True(file.Length > 260);
        await SuperExplorerApp.WithAppAsync(fixture.At(deep), async app =>
        {
            await app.WaitUntilAsync("the deep file", e => Lists(e, "deep.txt"));
            await app.InvokeAsync("entry:" + file);
            await app.WaitUntilAsync("it opened", _ => app.LogLines().Contains("open " + file));
        });
    }

    private static void Shortcut(string shortcut, string target)
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell")!)!;
        var link = shell.CreateShortcut(shortcut);
        link.TargetPath = target;
        link.Save();
    }

    private static void Junction(string junction, string target)
    {
        var start = new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{junction}\" \"{target}\"") { CreateNoWindow = true };
        using var process = Process.Start(start)!;
        process.WaitForExit();
        Assert.Equal(0, process.ExitCode);
    }
}
