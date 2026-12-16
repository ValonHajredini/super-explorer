using System.Diagnostics;
using System.Runtime.InteropServices;
using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

public class LongPathTests
{
    private static string Deep(TempFolder temp)
    {
        var deep = temp.Path;
        for (var i = 0; i < 8; i++) deep = Path.Combine(deep, new string((char)('a' + i), 40));
        Directory.CreateDirectory(deep);
        return deep;
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void RenamesAndCopiesPastTheClassicLimit(bool onAShare)
    {
        using var temp = new TempFolder();
        var deep = Deep(temp);
        if (onAShare)
        {
            var share = $@"\\localhost\{deep[0]}$" + deep[2..];
            if (!Directory.Exists(share)) return; // only an administrator's account reaches it
            deep = share;
        }
        var file = Path.Combine(deep, "before.txt");
        File.WriteAllText(file, "kept");
        Assert.True(file.Length > 260);

        Assert.Null(FileCalls.Rename(file, "after.txt"));
        var after = Path.Combine(deep, "after.txt");
        Assert.Null(FileCalls.CopyFile(after, Path.Combine(deep, "copy.txt")));

        Assert.Equal(["after.txt", "copy.txt"], DirectoryLister.List(deep).Entries.Select(e => e.Name).Order());
        Assert.Equal("kept", File.ReadAllText(Path.Combine(deep, "copy.txt")));

        // a change of case alone, a taken name, and a copy out of the deep folder and back into it
        Assert.Null(FileCalls.Rename(after, "After.txt"));
        Assert.Equal("There is already an item named “COPY.txt” in this folder.", FileCalls.Rename(after, "COPY.txt"));
        Assert.Null(FileCalls.CopyFile(after, temp.At("out.txt")));
        Assert.Null(FileCalls.CopyFile(temp.At("out.txt"), Path.Combine(deep, "back.txt")));
        Assert.Equal(["After.txt", "back.txt", "copy.txt"], DirectoryLister.List(deep).Entries.Select(e => e.Name).Order(StringComparer.OrdinalIgnoreCase));
        Assert.Equal("kept", File.ReadAllText(Path.Combine(deep, "back.txt")));

        // a folder that is itself past the limit
        var inner = Directory.CreateDirectory(Path.Combine(deep, "inner")).FullName;
        Assert.Null(FileCalls.Rename(inner, "Inner folder"));
        Assert.Contains("Inner folder", DirectoryLister.List(deep).Entries.Select(e => e.Name));
    }

    /// <summary>
    /// A type the shell opens itself. Notepad is started hidden and closed again by the id of the process the call started;
    /// where .txt is another program's, nothing is started. Folders named within 8.3 have no shorter name, as on a volume
    /// that keeps none.
    /// </summary>
    [Theory]
    [InlineData(false, false)]
    [InlineData(true, false)]
    [InlineData(false, true)]
    [InlineData(true, true)]
    public async Task TheRegisteredAppGetsAFilePastTheClassicLimit(bool withoutShortNames, bool onAShare)
    {
        var notepad = Path.Combine(Environment.SystemDirectory, "notepad.exe");
        if (!string.Equals(FileOpener.OpenCommand(".txt")?.Split(' ')[0].Trim('"'), notepad, StringComparison.OrdinalIgnoreCase)) return;

        using var temp = new TempFolder();
        var deep = temp.Path;
        if (withoutShortNames)
        {
            for (var i = 0; i < 30; i++) deep = Path.Combine(deep, $"level{i:00}");
            Directory.CreateDirectory(deep);
        }
        else deep = Deep(temp);
        var name = "se-long-" + Guid.NewGuid().ToString("N")[..6];
        var file = Path.Combine(deep, name + ".txt");
        File.WriteAllText(file, "x");
        Assert.True(file.Length > 260);
        if (withoutShortNames) Assert.Null(FileOpener.ForShell(file));
        if (onAShare)
        {
            var share = $@"\\localhost\{file[0]}$" + file[2..];
            if (!File.Exists(share)) return; // only an administrator's account reaches it
            file = share;
        }

        var (error, id) = FileOpener.OpenItem(file, hidden: true);
        Assert.Equal(0, error);
        Assert.NotEqual(0, id);
        using var started = Process.GetProcessById(id);
        try
        {
            // Notepad names a file in its title once it has read it
            var titled = false;
            for (var i = 0; i < 200 && !(titled = Windows.Titles(id).Any(t => t.StartsWith(name, StringComparison.Ordinal))); i++)
                await Task.Delay(50);
            Assert.True(titled, "Notepad did not show the file: " + string.Join(", ", Windows.Titles(id)));
        }
        finally
        {
            started.Kill();
            started.WaitForExit();
        }
    }

    [Fact]
    public async Task OpensAFilePastTheClassicLimit()
    {
        using var temp = new TempFolder();
        var marker = temp.At("ran.txt");
        var script = Path.Combine(Deep(temp), "a script with a long name.cmd");
        File.WriteAllText(script, $"@echo ran> \"{marker}\"\r\n");
        Assert.True(script.Length > 260);

        var why = FileOpener.Open(script, ProcessWindowStyle.Hidden);
        if (FileOpener.ForShell(script) == null) // a volume without short names: a sentence, not a crash
        {
            Assert.StartsWith("Its path is too long", why);
            return;
        }
        Assert.Null(why);
        for (var i = 0; i < 200 && !File.Exists(marker); i++) await Task.Delay(50);
        Assert.True(File.Exists(marker), "the script did not run");
        await Task.Delay(200); // cmd.exe lets go of its folder
    }

    [Fact]
    public void AFileThatIsGoneIsNotBlamedOnItsLongPath()
    {
        using var temp = new TempFolder();
        var why = FileOpener.Open(Path.Combine(Deep(temp), "gone.txt"), ProcessWindowStyle.Hidden);
        Assert.NotNull(why);
        Assert.DoesNotContain("too long", why);
    }

    [Theory]
    [InlineData(@"""C:\Program Files\App\app.exe"" ""%1""", @"C:\Program Files\App\app.exe", @"""C:\f.txt""")]
    [InlineData(@"C:\Windows\system32\NOTEPAD.EXE %1", @"C:\Windows\system32\NOTEPAD.EXE", @"C:\f.txt")]
    [InlineData(@"""C:\app.exe"" /open", @"C:\app.exe", @"/open ""C:\f.txt""")]
    [InlineData(@"""%1"" %*", @"C:\f.txt", "")]
    public void ARegisteredCommandIsFilledWithTheFile(string command, string program, string arguments) =>
        Assert.Equal((program, arguments), FileOpener.Fill(command, @"C:\f.txt"));

    [Fact]
    public void AFolderNamedLikeADeviceOrEndingInADotIsListedAsItself()
    {
        using var temp = new TempFolder();
        var odd = temp.Path + @"\dot.";
        Directory.CreateDirectory(@"\\?\" + odd);
        File.WriteAllText(@"\\?\" + odd + @"\inside.txt", "x");
        File.WriteAllText(@"\\?\" + temp.Path + @"\aux.c", "x");
        try
        {
            Assert.Equal("inside.txt", DirectoryLister.List(odd).Entries.Single().Name);
            // and it can be given a proper name
            Assert.Null(FileCalls.Rename(temp.Path + @"\aux.c", "helper.c"));
            Assert.True(File.Exists(temp.At("helper.c")));
        }
        finally
        {
            Directory.Delete(@"\\?\" + odd, true);
        }
    }
}

public class RenameTests
{
    private static string[] Names(TempFolder temp) => DirectoryLister.List(temp.Path).Entries.Select(e => e.Name).Order(StringComparer.Ordinal).ToArray();

    [Fact]
    public void ARenameThatOnlyChangesCaseWorksForFilesAndFolders()
    {
        using var temp = new TempFolder();
        temp.File("readme.md");
        temp.Folder("photos");
        temp.File("photos/a.jpg");
        Assert.Null(FileCalls.Rename(temp.At("readme.md"), "README.md"));
        Assert.Null(FileCalls.Rename(temp.At("photos"), "Photos"));
        Assert.Equal(["Photos", "README.md"], Names(temp));
    }

    [Fact]
    public void ANameAnotherItemHasInAnyCaseIsRefusedAndNothingIsOverwritten()
    {
        using var temp = new TempFolder();
        temp.File("one.txt", "1");
        temp.File("two.txt", "2");
        Assert.Equal("There is already an item named “TWO.txt” in this folder.", FileCalls.Rename(temp.At("one.txt"), "TWO.txt"));
        Assert.Equal("There is already an item named “Two.txt” in this folder.", FileCalls.CopyFile(temp.At("one.txt"), temp.At("Two.txt")));
        Assert.Equal("2", File.ReadAllText(temp.At("two.txt")));
        Assert.Equal(["one.txt", "two.txt"], Names(temp));
    }

    [Fact]
    public void ABadNameIsRefusedBeforeTheDiskIsTouched()
    {
        using var temp = new TempFolder();
        temp.File("one.txt");
        foreach (var bad in new[] { "CON", "a:b", "end.", "end ", @"a\b", "what?" })
        {
            var why = FileCalls.Rename(temp.At("one.txt"), bad);
            Assert.StartsWith($"The name “{bad}” can’t be used.", why);
        }
        Assert.Equal(["one.txt"], Names(temp));
        Assert.Equal("“nope” no longer exists.", FileCalls.Rename(temp.At("nope"), "yes"));
    }
}

public class ShellLinksTests
{
    private static LinkTarget Resolve(TempFolder temp, string name) =>
        ShellLinks.Resolve(DirectoryLister.List(temp.Path).Entries.Single(e => e.Name == name));

    [Fact]
    public void ShortcutsAndJunctionsAreListedAsLinks()
    {
        using var temp = new TempFolder();
        temp.File("Photos/a.jpg");
        LinkFixtures.Shortcut(temp.At("to photos.lnk"), temp.At("Photos"));
        LinkFixtures.Junction(temp.At("junction"), temp.At("Photos"));
        var entries = DirectoryLister.List(temp.Path).Entries.ToDictionary(e => e.Name);
        Assert.Equal(LinkKind.Shortcut, entries["to photos.lnk"].Link);
        Assert.Equal(LinkKind.Junction, entries["junction"].Link);
        Assert.True(entries["junction"].IsDirectory);
        Assert.False(entries["Photos"].IsLink);

        var expected = new LinkTarget(LinkTargetKind.Folder, temp.At("Photos"));
        Assert.Equal(expected, Resolve(temp, "to photos.lnk"), TargetComparer.Instance);
        Assert.Equal(expected, Resolve(temp, "junction"), TargetComparer.Instance);
        Directory.Delete(temp.At("junction"));
    }

    [Fact]
    public void AFileShortcutIsLeftToWindowsAndABrokenOneSaysSo()
    {
        using var temp = new TempFolder();
        temp.File("note.txt");
        temp.Folder("Old");
        temp.Folder("Target");
        LinkFixtures.Shortcut(temp.At("note.lnk"), temp.At("note.txt"));
        LinkFixtures.Shortcut(temp.At("old.lnk"), temp.At("Old"));
        LinkFixtures.Junction(temp.At("junction"), temp.At("Target"));
        LinkFixtures.Shortcut(temp.At("via junction.lnk"), temp.At("junction"));
        temp.File("damaged.lnk", "not a shortcut at all");
        Directory.Delete(temp.At("Old"));

        Assert.Equal(LinkTargetKind.Shell, Resolve(temp, "note.lnk").Kind);
        Assert.Equal(LinkTargetKind.Broken, Resolve(temp, "old.lnk").Kind);
        Assert.Equal(LinkTargetKind.Folder, Resolve(temp, "via junction.lnk").Kind);
        Assert.Equal(LinkTargetKind.Shell, Resolve(temp, "damaged.lnk").Kind);

        Directory.Delete(temp.At("Target"));
        Assert.Equal(LinkTargetKind.Broken, Resolve(temp, "junction").Kind);
        Assert.Equal(LinkTargetKind.Broken, Resolve(temp, "via junction.lnk").Kind);
        Directory.Delete(temp.At("junction"));
    }

    [Fact]
    public async Task ALinksIconCarriesTheArrow()
    {
        using var temp = new TempFolder();
        temp.Folder("Photos");
        var shortcut = LinkFixtures.Shortcut(temp.At("p.lnk"), temp.At("Photos"));
        var plain = await ShellIcons.SmallIconAsync(temp.At("Photos"), isDirectory: true);
        var junction = await ShellIcons.SmallIconAsync(temp.At("j"), isDirectory: true, isLink: true);
        var lnk = await ShellIcons.SmallIconAsync(shortcut, isDirectory: false, isLink: true);
        Assert.NotEqual(plain!.Bgra, junction!.Bgra);
        Assert.NotEqual(plain.Bgra, lnk!.Bgra);
    }

    private sealed class TargetComparer : IEqualityComparer<LinkTarget>
    {
        public static readonly TargetComparer Instance = new();
        public bool Equals(LinkTarget a, LinkTarget b) => a.Kind == b.Kind && PathUtil.Same(a.Path, b.Path);
        public int GetHashCode(LinkTarget target) => (int)target.Kind;
    }
}

/// <summary>A share of this computer (the administrative one), so nothing is mapped or shared for the test.</summary>
public class NetworkPathTests
{
    private static string? Share(string local)
    {
        var unc = $@"\\localhost\{local[0]}$" + local[2..];
        return Directory.Exists(unc) ? unc : null; // only an administrator's account reaches it: else nothing to test
    }

    [Fact]
    public async Task ASharesFolderListsIsFollowedAndRenames()
    {
        using var temp = new TempFolder();
        temp.File("a.txt");
        if (Share(temp.Path) is not { } unc) return;

        var model = new BrowserModel(new BrowserState(unc), new DirectoryStore(new DirectoryLister(), new FolderWatcher()));
        var pane = model.Entries(model.ActivePane.Id);
        await model.StartAsync();
        Assert.Equal(["a.txt"], pane.Entries.Select(e => e.Name));
        temp.File("b.txt");
        await Watching.Until(() => pane.Entries.Count == 2);
        Assert.Null(FileCalls.Rename(PathUtil.Combine(unc, "a.txt"), "A.txt"));
        await Watching.Until(() => pane.Entries.Any(e => e.Name == "A.txt"));
        pane.Dispose();
    }

    [Fact]
    public void AShareRootIsAFolderWithNothingAboveIt()
    {
        var root = $@"\\localhost\{Path.GetTempPath()[0]}$";
        if (!Directory.Exists(root)) return;
        Assert.True(PathUtil.IsRoot(root));
        Assert.False(DirectoryLister.List(root).Failed);
    }
}

internal static class Windows
{
    private delegate bool Each(nint window, nint unused);

    [DllImport("user32.dll")] private static extern bool EnumWindows(Each each, nint unused);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint window, out int process);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(nint window, char[] text, int length);

    /// <summary>The titles of a process's top-level windows, hidden ones too.</summary>
    public static List<string> Titles(int processId)
    {
        var titles = new List<string>();
        var text = new char[512];
        EnumWindows((window, _) =>
        {
            GetWindowThreadProcessId(window, out var owner);
            if (owner == processId) titles.Add(new string(text, 0, GetWindowText(window, text, text.Length)));
            return true;
        }, 0);
        return titles;
    }
}

internal static class Watching
{
    public static async Task<TimeSpan> Until(Func<bool> condition)
    {
        var clock = Stopwatch.StartNew();
        while (!condition() && clock.Elapsed < TimeSpan.FromSeconds(5)) await Task.Delay(10);
        Assert.True(condition(), "not seen within 5 s");
        return clock.Elapsed;
    }
}

public class FolderWatcherTests
{
    [Fact]
    public async Task AnExternalCreateRenameAndDeleteShowWithinHalfASecond()
    {
        using var temp = new TempFolder();
        var model = new BrowserModel(new BrowserState(temp.Path), new DirectoryStore(new DirectoryLister(), new FolderWatcher()));
        var pane = model.Entries(model.ActivePane.Id);
        await model.StartAsync();
        bool Shows(params string[] names) => pane.Entries.Select(e => e.Name).SequenceEqual(names);
        var limit = TimeSpan.FromMilliseconds(500);

        temp.File("new.txt");
        Assert.InRange(await Watching.Until(() => Shows("new.txt")), TimeSpan.Zero, limit);
        File.Move(temp.At("new.txt"), temp.At("renamed.txt"));
        Assert.InRange(await Watching.Until(() => Shows("renamed.txt")), TimeSpan.Zero, limit);
        File.WriteAllText(temp.At("renamed.txt"), "longer than before");
        Assert.InRange(await Watching.Until(() => pane.Entries[0].Size == 18), TimeSpan.Zero, limit);
        File.Delete(temp.At("renamed.txt"));
        Assert.InRange(await Watching.Until(() => Shows()), TimeSpan.Zero, limit);
        pane.Dispose();
    }

    [Fact]
    public async Task ABurstOfManyChangesEndsUpComplete()
    {
        using var temp = new TempFolder();
        var model = new BrowserModel(new BrowserState(temp.Path), new DirectoryStore(new DirectoryLister(), new FolderWatcher()));
        var pane = model.Entries(model.ActivePane.Id);
        await model.StartAsync();
        for (var i = 0; i < 3000; i++) File.WriteAllBytes(temp.At($"a rather long file name to fill the buffer {i}.txt"), []);
        await Watching.Until(() => pane.Entries.Count == 3000);
        pane.Dispose();
    }

    [Fact]
    public async Task ALongFolderIsFollowedToo()
    {
        using var temp = new TempFolder();
        var deep = Path.Combine(temp.Path, new string('a', 100), new string('b', 100), new string('c', 100));
        Directory.CreateDirectory(deep);
        var model = new BrowserModel(new BrowserState(deep), new DirectoryStore(new DirectoryLister(), new FolderWatcher()));
        var pane = model.Entries(model.ActivePane.Id);
        await model.StartAsync();
        File.WriteAllText(Path.Combine(deep, "x.txt"), "x");
        await Watching.Until(() => pane.Entries.Count == 1);
        pane.Dispose();
    }

    [Fact]
    public async Task TheShownFolderCanStillBeDeletedAndThePaneSaysItIsGone()
    {
        using var temp = new TempFolder();
        var shown = temp.Folder("Shown");
        temp.File("Shown/a.txt");
        var store = new DirectoryStore(new DirectoryLister(), new FolderWatcher());
        var model = new BrowserModel(new BrowserState(shown), store);
        var pane = model.Entries(model.ActivePane.Id);
        await model.StartAsync();
        Directory.Delete(shown, true);
        await Watching.Until(() => pane.State == LoadState.Failed);
        Assert.Equal(FolderErrorKind.Gone, pane.Error!.Kind);
        Assert.Equal(0, store.WatchedCount);
    }
}
