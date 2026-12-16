using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

public class LogicalNameComparerTests
{
    private static List<string> Sorted(params string[] names) => names.Order(LogicalNameComparer.Instance).ToList();

    [Fact]
    public void ExplorersOrderPutsFile2BeforeFile10() =>
        Assert.Equal(["file1", "file2", "file10", "file20"], Sorted("file10", "file2", "file1", "file20"));

    [Fact]
    public void CaseDoesNotDecidePlacement() =>
        Assert.Equal(["apple", "Banana", "cherry", "Zebra"], Sorted("Zebra", "cherry", "apple", "Banana"));

    [Fact]
    public void NamesThatDifferOnlyInCaseStillHaveOneOrder()
    {
        var c = LogicalNameComparer.Instance;
        Assert.NotEqual(0, c.Compare("readme", "README"));
        Assert.Equal(-c.Compare("readme", "README"), c.Compare("README", "readme"));
        Assert.Equal(0, c.Compare("same", "same"));
    }

    /// <summary>The plain .NET comparer (Core) and the shell agree on the names tests and fixtures use.</summary>
    [Fact]
    public void TheManagedFallbackAgreesWithTheShellOnPlainNames()
    {
        string[] names = ["file10.txt", "file2.txt", "Alpha", "beta", "a1", "a01b", "a", "1.txt", "10.txt", "9.txt", "notes.md", "Zed", "b.md"];
        Assert.Equal(names.Order(LogicalNameComparer.Instance), names.Order(NaturalNameComparer.Instance));
    }
}

public class ShellTypeNamesAndIconsTests
{
    [Fact]
    public void TheTypeColumnUsesTheShellsWords()
    {
        Assert.Equal(ShellTypeNames.For("Alpha", true), ShellTypeNames.For("Beta.d", true));
        Assert.False(string.IsNullOrWhiteSpace(ShellTypeNames.For("Alpha", true)));
        Assert.False(string.IsNullOrWhiteSpace(ShellTypeNames.For("notes.txt", false)));
        // an extension nobody registered still has a name, and a file without one is a "File"
        Assert.False(string.IsNullOrWhiteSpace(ShellTypeNames.For("thing.se-unknown-ext", false)));
        Assert.Equal("File", ShellTypeNames.For("README", false));
    }

    [Fact]
    public void IconKeysShareTypeIconsAndKeepOwnIconsApart()
    {
        Assert.Equal("folder", ShellIcons.KeyFor(@"C:\t\Alpha", true));
        Assert.Equal("ext:pdf", ShellIcons.KeyFor(@"C:\t\a.PDF", false));
        Assert.Equal(ShellIcons.KeyFor(@"C:\t\a.pdf", false), ShellIcons.KeyFor(@"C:\u\b.pdf", false));
        Assert.Equal(@"path:C:\t\tool.exe", ShellIcons.KeyFor(@"C:\t\tool.exe", false));
        Assert.Equal(@"path:C:\", ShellIcons.KeyFor(@"C:\", true));
        Assert.Equal("ext:", ShellIcons.KeyFor(@"C:\t\README", false));
    }

    [Fact]
    public async Task TheShellHandsOutRealIconsAsPixels()
    {
        var folder = await ShellIcons.SmallIconAsync(@"C:\se-no-such-folder\Alpha", isDirectory: true);
        var text = await ShellIcons.SmallIconAsync(@"C:\se-no-such-folder\a.txt", isDirectory: false);
        Assert.NotNull(folder);
        Assert.NotNull(text);
        Assert.InRange(folder!.Width, 16, 64);
        Assert.Equal(folder.Width * folder.Height * 4, folder.Bgra.Length);
        Assert.Contains(folder.Bgra.Where((_, i) => i % 4 == 3), alpha => alpha == 255); // something is drawn…
        Assert.Contains(folder.Bgra.Where((_, i) => i % 4 == 3), alpha => alpha == 0);   // …and the rest is see-through
        Assert.NotEqual(folder.Bgra, text!.Bgra);
        // asked again, the answer is the cached one
        Assert.Same(folder, await ShellIcons.SmallIconAsync(@"C:\other\Beta", isDirectory: true));
    }
}

public class DrivesTests
{
    [Fact]
    public void TheTestDrivesFolderStandsInForTheRealDrives()
    {
        using var temp = new TempFolder();
        Assert.Empty(Drives.ListFake(temp.Path)); // an empty folder = no drives
        temp.Folder("Backup 10");
        temp.Folder("Backup 2");
        temp.File("not-a-drive.txt");
        var drives = Drives.ListFake(temp.Path);
        Assert.Equal(["Backup 2", "Backup 10"], drives.Select(d => d.Title));
        Assert.Equal(temp.At("Backup 2"), drives[0].Path);
    }

    [Fact]
    public void KnownPlacesAreAbsolutePathsWhenWindowsKnowsThem()
    {
        foreach (var place in new[] { KnownPlaces.Desktop, KnownPlaces.Documents, KnownPlaces.Downloads })
            if (place != null) Assert.True(PathUtil.RootOf(place).Length > 0, place);
    }
}
