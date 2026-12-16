namespace SuperExplorer.Shell.Tests;

public class RecursiveFolderWatcherTests
{
    [Fact]
    public async Task ReportsTheFolderThatChangedDeepInside()
    {
        using var temp = new TempFolder();
        temp.Folder("A/B");
        var heard = new List<string>();
        using var watch = RecursiveFolderWatcher.Watch(temp.Path, folder => { lock (heard) heard.Add(folder); });
        Assert.NotNull(watch);

        var deadline = DateTime.UtcNow.AddSeconds(15);
        var n = 0;
        while (DateTime.UtcNow < deadline)
        {
            File.WriteAllText(Path.Combine(temp.Path, "A", "B", $"new{n++}.txt"), "x");
            await Task.Delay(200);
            lock (heard) if (heard.Any(h => h.EndsWith(Path.Combine("A", "B"), StringComparison.OrdinalIgnoreCase))) return;
        }
        Assert.Fail("the change was not reported");
    }
}
