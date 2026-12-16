using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

public class DirectoryListerTests
{
    [Fact]
    public async Task ListsFilesAndFoldersWithWhatTheListShows()
    {
        using var temp = new TempFolder();
        temp.Folder("Alpha");
        temp.File("notes.md", "# notes");
        temp.File("big.bin", new string('x', 5000));
        var before = DateTime.UtcNow.AddMinutes(-1);

        var listing = await new DirectoryLister().ListAsync(temp.Path);

        Assert.False(listing.Failed);
        Assert.Equal(temp.Path, listing.Folder);
        Assert.Equal(["Alpha", "big.bin", "notes.md"], listing.Entries.Select(e => e.Name).Order());
        var alpha = listing.Entries.Single(e => e.Name == "Alpha");
        Assert.True(alpha.IsDirectory);
        Assert.Null(alpha.Size);
        Assert.Equal(Path.Combine(temp.Path, "Alpha"), alpha.Path); // <the folder as asked>\<name>
        var big = listing.Entries.Single(e => e.Name == "big.bin");
        Assert.False(big.IsDirectory);
        Assert.Equal(5000, big.Size);
        Assert.NotNull(big.Modified);
        Assert.InRange(big.Modified!.Value, before, DateTime.UtcNow.AddMinutes(1));
        Assert.Equal(DateTimeKind.Utc, big.Modified.Value.Kind);
        Assert.NotNull(big.Created);
    }

    [Fact]
    public void DotAndDotDotAreNeverEntries()
    {
        using var temp = new TempFolder();
        Assert.Empty(DirectoryLister.List(temp.Path).Entries);
        Assert.False(DirectoryLister.List(temp.Path).Failed);
    }

    [Fact]
    public void HiddenIsTheAttributeAndHiddenItemsAreListedWithTheirFlag()
    {
        using var temp = new TempFolder();
        temp.File(".dotfile");
        var hidden = temp.File("secret.txt");
        var system = temp.File("sys.dat");
        File.SetAttributes(hidden, File.GetAttributes(hidden) | FileAttributes.Hidden);
        File.SetAttributes(system, File.GetAttributes(system) | FileAttributes.System);

        var entries = DirectoryLister.List(temp.Path).Entries.ToDictionary(e => e.Name);

        Assert.Equal(3, entries.Count); // never dropped: showing them is the pane's decision
        Assert.False(entries[".dotfile"].IsHiddenFromList);
        Assert.True(entries["secret.txt"].IsHidden);
        Assert.True(entries["sys.dat"].IsSystem);
        Assert.Equal([".dotfile"], EntryPipeline.Display(entries.Values, false, SortSpec.Default, LogicalNameComparer.Instance).Select(e => e.Name));
    }

    [Fact]
    public void TheFolderIsNamedTheWayItWasAskedFor()
    {
        using var temp = new TempFolder();
        temp.File("a.txt");
        var shouted = temp.Path.ToUpperInvariant() + "\\";
        var listing = DirectoryLister.List(shouted);
        Assert.Equal(PathUtil.Normalize(shouted), listing.Folder);
        Assert.Equal(PathUtil.Combine(shouted, "a.txt"), listing.Entries.Single().Path);
    }

    [Fact]
    public void AMissingFolderIsAnAnswerNotAnException()
    {
        using var temp = new TempFolder();
        var listing = DirectoryLister.List(temp.At("nope"));
        Assert.True(listing.Failed);
        Assert.Empty(listing.Entries);
        Assert.Equal(FolderErrorKind.Gone, FolderError.Describe(listing.Folder, listing.ErrorCode, listing.SystemMessage).Kind);
        Assert.Equal("“nope” no longer exists.", FolderError.Describe(listing.Folder, listing.ErrorCode).Message);
    }

    [Fact]
    public void AFileIsNotAFolder()
    {
        using var temp = new TempFolder();
        var file = temp.File("plain.txt");
        var listing = DirectoryLister.List(file);
        Assert.True(listing.Failed);
        Assert.Equal(FolderErrorKind.NotAFolder, FolderError.Describe(listing.Folder, listing.ErrorCode).Kind);
    }

    [Fact]
    public void AFolderWeMayNotReadSaysPermission()
    {
        using var temp = new TempFolder();
        var locked = temp.Folder("Locked");
        temp.File("Locked/inside.txt");
        var info = new DirectoryInfo(locked);
        var security = info.GetAccessControl();
        var me = System.Security.Principal.WindowsIdentity.GetCurrent().User!;
        var deny = new System.Security.AccessControl.FileSystemAccessRule(
            me, System.Security.AccessControl.FileSystemRights.ListDirectory, System.Security.AccessControl.AccessControlType.Deny);
        security.AddAccessRule(deny);
        info.SetAccessControl(security);
        try
        {
            var listing = DirectoryLister.List(locked);
            Assert.True(listing.Failed);
            Assert.Equal(5, listing.ErrorCode);
            Assert.Equal("You don’t have permission to open “Locked”.", FolderError.Describe(listing.Folder, listing.ErrorCode).Message);
        }
        finally
        {
            security.RemoveAccessRule(deny);
            info.SetAccessControl(security);
        }
    }

    [Fact]
    public void ALongPathIsListed()
    {
        using var temp = new TempFolder();
        var deep = temp.Path;
        for (var i = 0; i < 8; i++) deep = Path.Combine(deep, new string((char)('a' + i), 40));
        Directory.CreateDirectory(@"\\?\" + deep);
        File.WriteAllText(@"\\?\" + Path.Combine(deep, "deep.txt"), "x");
        Assert.True(deep.Length > 260);
        var listing = DirectoryLister.List(deep);
        Assert.False(listing.Failed);
        Assert.Equal("deep.txt", listing.Entries.Single().Name);
        Directory.Delete(@"\\?\" + Path.Combine(temp.Path, new string('a', 40)), true);
    }

    [Fact]
    public void AThousandFilesComeBackInExplorersOrder()
    {
        using var temp = new TempFolder();
        for (var i = 1; i <= 1000; i++) File.WriteAllBytes(temp.At($"file{i}.txt"), []);
        var shown = EntryPipeline.Display(DirectoryLister.List(temp.Path).Entries, false, SortSpec.Default, LogicalNameComparer.Instance);
        Assert.Equal(1000, shown.Count);
        Assert.Equal(["file1.txt", "file2.txt", "file3.txt"], shown.Take(3).Select(e => e.Name));
        Assert.Equal("file10.txt", shown[9].Name);
        Assert.Equal("file1000.txt", shown[^1].Name);
    }

    [Fact]
    public async Task ACancelledListingStops()
    {
        using var temp = new TempFolder();
        temp.File("a.txt");
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => new DirectoryLister().ListAsync(temp.Path, cancel.Token));
    }
}
